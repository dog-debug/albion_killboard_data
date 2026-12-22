import 'dart:convert';
import 'dart:io';

import 'package:albion_killboard/core/classification.dart';
import 'package:albion_killboard/core/event_importer.dart';
import 'package:albion_killboard/core/models.dart';
import 'package:albion_killboard/core/server_config.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class CloudArchiveProcessor {
  CloudArchiveProcessor({
    required this.inputRoot,
    required this.outputRoot,
    required this.region,
    required this.from,
    required this.to,
  });

  final Directory inputRoot;
  final Directory outputRoot;
  final AlbionServer region;
  final DateTime from;
  final DateTime to;

  Future<Map<String, Object?>> process() async {
    if (await outputRoot.exists()) {
      await outputRoot.delete(recursive: true);
    }
    await outputRoot.create(recursive: true);

    final records = <String, _ArchiveRecord>{};
    final malformed = <String>[];
    final inputFiles = <String>[];
    await _verifyRawManifests(inputRoot, from: from, to: to);
    final files =
        await inputRoot
              .list(recursive: true, followLinks: false)
              .where(
                (entity) =>
                    entity is File && entity.path.endsWith('.ndjson.gz'),
              )
              .cast<File>()
              .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    for (final file in files) {
      inputFiles.add(p.relative(file.path, from: inputRoot.parent.path));
      final lines = utf8.decoder
          .bind(gzip.decoder.bind(file.openRead()))
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final wrapper = jsonDecode(line);
          if (wrapper is! Map || '${wrapper['server_id']}' != region.id) {
            continue;
          }
          final rawValue = wrapper['event'];
          if (rawValue is! Map) continue;
          final raw = Map<String, Object?>.from(rawValue);
          final event = EventImporter.parse(raw, region.id);
          if (event == null ||
              event.timestamp.isBefore(from.toUtc()) ||
              !event.timestamp.isBefore(to.toUtc())) {
            continue;
          }
          records.putIfAbsent(
            '${region.id}:${event.eventId}',
            () => _ArchiveRecord(
              event: event,
              wrapper: Map<String, Object?>.from(wrapper),
              raw: raw,
            ),
          );
        } on Object catch (failure) {
          malformed.add('$failure in ${file.path}');
        }
      }
    }

    final sorted = records.values.toList()
      ..sort((a, b) => a.event.timestamp.compareTo(b.event.timestamp));
    if (malformed.isNotEmpty) {
      throw StateError(
        'Refusing partial archive: ${malformed.length} malformed records. '
        'First: ${malformed.first}',
      );
    }
    final deduplicatedFile = File(
      p.join(outputRoot.path, '${region.id}-events.ndjson.gz'),
    );
    await _writeNdjsonGzip(
      deduplicatedFile,
      sorted.map((record) => record.wrapper),
    );

    sqfliteFfiInit();
    final databasePath = p.absolute(
      p.join(outputRoot.path, '${region.id}.sqlite'),
    );
    final db = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: _createArchiveDatabase,
      ),
    );
    await db.execute('PRAGMA journal_mode=DELETE');
    await db.execute('PRAGMA foreign_keys=ON');
    await _insertEvents(db, sorted);

    final playerRows = _playerReports(sorted);
    final duels = _duelReports(sorted);
    final battles = _battleReports(sorted);
    await _writeJsonGzip(
      File(p.join(outputRoot.path, 'players.ndjson.gz')),
      playerRows,
    );
    await _writeJsonArrayGzip(
      File(p.join(outputRoot.path, 'duels.json.gz')),
      duels,
    );
    await _writeJsonArrayGzip(
      File(p.join(outputRoot.path, 'battles.json.gz')),
      battles,
    );
    await db.close();
    final databaseFile = File(databasePath);
    if (!await databaseFile.exists()) {
      throw StateError('SQLite processor did not create $databasePath');
    }

    final dataFiles = await outputRoot
        .list(recursive: true, followLinks: false)
        .where((entity) => entity is File)
        .cast<File>()
        .toList();
    final hashes = <Map<String, Object?>>[];
    for (final file in dataFiles) {
      final length = await file.length();
      final digest = await sha256.bind(file.openRead()).single;
      hashes.add({
        'path': p.relative(file.path, from: outputRoot.path),
        'bytes': length,
        'sha256': digest.toString(),
      });
    }
    final manifest = <String, Object?>{
      'schema_version': 1,
      'kind': 'albion-killboard-processed-window',
      'region': region.id,
      'from': from.toUtc().toIso8601String(),
      'to': to.toUtc().toIso8601String(),
      'unique_events': sorted.length,
      'imported_events': sorted.length,
      'malformed_records': malformed.length,
      'malformed_examples': malformed.take(20).toList(),
      'players': playerRows.length,
      'duel_builds': duels.length,
      'battles': battles.length,
      'input_files': inputFiles,
      'files': hashes,
    };
    await File(
      p.join(outputRoot.path, 'manifest.json'),
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(manifest));
    return manifest;
  }

  static Future<void> _createArchiveDatabase(Database db, int version) async {
    await db.execute('''
      CREATE TABLE events(
        server_id TEXT NOT NULL,event_id INTEGER NOT NULL,battle_id INTEGER NOT NULL,
        occurred_at TEXT NOT NULL,kill_fame INTEGER NOT NULL,
        credited_kill_fame INTEGER NOT NULL,victim_death_fame INTEGER NOT NULL,
        killer_id TEXT NOT NULL,killer_name TEXT NOT NULL,
        victim_id TEXT NOT NULL,victim_name TEXT NOT NULL,
        killer_ip REAL,victim_ip REAL,location TEXT,kill_area TEXT,
        category TEXT,content_class TEXT NOT NULL,group_size INTEGER,
        participant_count INTEGER,source_url TEXT,raw_json TEXT NOT NULL,
        PRIMARY KEY(server_id,event_id)
      )
    ''');
    await db.execute('''
      CREATE TABLE event_items(
        server_id TEXT NOT NULL,event_id INTEGER NOT NULL,player_id TEXT NOT NULL,
        role TEXT NOT NULL,item_type TEXT NOT NULL,count INTEGER NOT NULL,
        quality INTEGER NOT NULL,enchantment INTEGER NOT NULL,
        slot TEXT NOT NULL,container TEXT NOT NULL,
        active_spells TEXT NOT NULL,passive_spells TEXT NOT NULL,
        FOREIGN KEY(server_id,event_id) REFERENCES events(server_id,event_id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE event_participants(
        server_id TEXT NOT NULL,event_id INTEGER NOT NULL,player_id TEXT NOT NULL,
        damage REAL,healing REAL,average_item_power REAL,
        PRIMARY KEY(server_id,event_id,player_id),
        FOREIGN KEY(server_id,event_id) REFERENCES events(server_id,event_id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX archive_events_time_idx '
      'ON events(server_id,occurred_at)',
    );
    await db.execute(
      'CREATE INDEX archive_events_battle_idx '
      'ON events(server_id,battle_id)',
    );
    await db.execute(
      'CREATE INDEX archive_items_event_idx '
      'ON event_items(server_id,event_id,player_id)',
    );
  }

  Future<void> _verifyRawManifests(
    Directory root, {
    required DateTime from,
    required DateTime to,
  }) async {
    final manifests = await root
        .list(recursive: true, followLinks: false)
        .where(
          (entity) =>
              entity is File && p.basename(entity.path) == 'manifest.json',
        )
        .cast<File>()
        .toList();
    if (manifests.isEmpty) {
      throw StateError('No raw manifests found under ${root.path}.');
    }
    final intervals = <({DateTime from, DateTime to})>[];
    for (final manifestFile in manifests) {
      final manifest = jsonDecode(await manifestFile.readAsString());
      if (manifest is! Map || manifest['kind'] != 'albion-gameinfo-raw-run') {
        throw StateError('Invalid raw manifest: ${manifestFile.path}');
      }
      if (manifest['complete'] == false) {
        continue;
      }
      if ('${manifest['region']}' != region.id) continue;
      final files = manifest['files'];
      if (files is! List || files.isEmpty) {
        continue;
      }
      var legacyManifest = false;
      var pollTimes = (manifest['successful_poll_times'] as List?)
          ?.map((value) => DateTime.tryParse('$value')?.toUtc())
          .whereType<DateTime>()
          .toList();
      if (pollTimes == null || pollTimes.isEmpty) {
        final legacyStarted = DateTime.tryParse(
          '${manifest['started_at']}',
        )?.toUtc();
        final legacyEnded = DateTime.tryParse(
          '${manifest['ended_at']}',
        )?.toUtc();
        final legacyComplete =
            (manifest['rate_limits'] as num?)?.toInt() == 0 &&
            (manifest['failures'] as num?)?.toInt() == 0;
        if (!legacyComplete ||
            legacyStarted == null ||
            legacyEnded == null ||
            !legacyEnded.isAfter(legacyStarted)) {
          throw StateError(
            'Legacy raw manifest cannot prove successful coverage: '
            '${manifestFile.path}',
          );
        }
        legacyManifest = true;
        pollTimes = [legacyStarted, legacyEnded];
      }
      pollTimes.sort();
      for (
        var index = 1;
        !legacyManifest && index < pollTimes.length;
        index++
      ) {
        if (pollTimes[index].difference(pollTimes[index - 1]) >
            const Duration(minutes: 3)) {
          throw StateError(
            'Raw collector successful-poll gap between '
            '${pollTimes[index - 1].toIso8601String()} and '
            '${pollTimes[index].toIso8601String()}.',
          );
        }
      }
      final intervalFrom = DateTime.tryParse(
        '${manifest['started_at']}',
      )?.toUtc();
      final intervalTo = DateTime.tryParse('${manifest['ended_at']}')?.toUtc();
      if (intervalFrom == null ||
          intervalTo == null ||
          !intervalTo.isAfter(intervalFrom)) {
        throw StateError('Invalid raw manifest interval: ${manifestFile.path}');
      }
      intervals.add(
        legacyManifest
            ? (from: intervalFrom, to: intervalTo)
            : (
                from: pollTimes.first.isBefore(intervalFrom)
                    ? pollTimes.first
                    : intervalFrom,
                to: pollTimes.last.isAfter(intervalTo)
                    ? pollTimes.last
                    : intervalTo,
              ),
      );
      for (final value in files) {
        if (value is! Map) continue;
        final shard = File(
          p.join(manifestFile.parent.path, '${value['path']}'),
        );
        if (!await shard.exists()) {
          throw StateError('Missing raw shard: ${shard.path}');
        }
        final bytes = await _hashFile(shard);
        if (bytes.length != value['bytes'] ||
            bytes.digest.toString() != value['sha256']) {
          throw StateError('Raw shard checksum mismatch: ${shard.path}');
        }
      }
    }
    if (intervals.isEmpty) {
      throw StateError(
        'No successful raw collector windows found for ${region.id}.',
      );
    }
    intervals.sort((a, b) => a.from.compareTo(b.from));
    var coveredUntil = from.toUtc();
    for (final interval in intervals) {
      if (interval.to.isBefore(from.toUtc()) ||
          interval.from.isAfter(to.toUtc())) {
        continue;
      }
      if (interval.from.isAfter(
        coveredUntil.add(const Duration(seconds: 90)),
      )) {
        throw StateError(
          'Raw collector coverage gap before ${interval.from.toIso8601String()} '
          'for ${region.id}.',
        );
      }
      if (interval.to.isAfter(coveredUntil)) coveredUntil = interval.to;
      if (!coveredUntil.isBefore(to.toUtc())) return;
    }
    throw StateError(
      'Raw collector coverage ends at ${coveredUntil.toIso8601String()}, '
      'before required ${to.toUtc().toIso8601String()} for ${region.id}.',
    );
  }

  Future<({int length, Digest digest})> _hashFile(File file) async {
    return (
      length: await file.length(),
      digest: await sha256.bind(file.openRead()).single,
    );
  }

  Future<void> _insertEvents(Database db, List<_ArchiveRecord> records) async {
    const batchSize = 250;
    for (var offset = 0; offset < records.length; offset += batchSize) {
      final end = (offset + batchSize).clamp(0, records.length);
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final record in records.sublist(offset, end)) {
          final event = record.event;
          batch.insert('events', {
            'server_id': event.serverId,
            'event_id': event.eventId,
            'battle_id': event.battleId ?? 0,
            'occurred_at': event.timestamp.toUtc().toIso8601String(),
            'kill_fame': event.killFame,
            'credited_kill_fame': event.creditedKillFame,
            'victim_death_fame': event.deathFame,
            'killer_id': event.killer.id,
            'killer_name': event.killer.name,
            'victim_id': event.victim.id,
            'victim_name': event.victim.name,
            'killer_ip': event.killer.averageItemPower,
            'victim_ip': event.victim.averageItemPower,
            'location': event.location,
            'kill_area': event.killArea,
            'category': event.category,
            'content_class': ContentClassifier.classify(event),
            'group_size': event.groupSize,
            'participant_count': event.participantCount,
            'source_url': record.wrapper['source_url'],
            'raw_json': jsonEncode(record.raw),
          });
          _insertPlayerItems(batch, event, event.killer, 'killer');
          _insertPlayerItems(batch, event, event.victim, 'victim');
          for (final member in event.groupMembers) {
            _insertPlayerItems(batch, event, member, 'group_member');
          }
          for (final participant in event.participants) {
            _insertPlayerItems(batch, event, participant.player, 'participant');
            batch.insert('event_participants', {
              'server_id': event.serverId,
              'event_id': event.eventId,
              'player_id': participant.player.id,
              'damage': participant.damage,
              'healing': participant.healing,
              'average_item_power': participant.player.averageItemPower,
            });
          }
        }
        await batch.commit(noResult: true);
      });
    }
  }

  void _insertPlayerItems(
    Batch batch,
    KillEvent event,
    PlayerSnapshot player,
    String role,
  ) {
    for (final item in player.items) {
      batch.insert('event_items', {
        'server_id': event.serverId,
        'event_id': event.eventId,
        'player_id': player.id,
        'role': role,
        'item_type': item.type,
        'count': item.count,
        'quality': item.quality,
        'enchantment': item.enchantment,
        'slot': item.slot,
        'container': item.container,
        'active_spells': item.activeSpells.join('|'),
        'passive_spells': item.passiveSpells.join('|'),
      });
    }
  }

  List<Map<String, Object?>> _playerReports(List<_ArchiveRecord> records) {
    final reports = <String, _PlayerReport>{};
    for (final record in records) {
      final event = record.event;
      final killer = reports.putIfAbsent(
        event.killer.id,
        () => _PlayerReport(event.killer),
      );
      killer.kills++;
      killer.killFame += event.creditedKillFame;
      final victim = reports.putIfAbsent(
        event.victim.id,
        () => _PlayerReport(event.victim),
      );
      victim.deaths++;
      victim.deathFame += event.deathFame;
      for (final participant in event.participants) {
        final id = participant.player.id;
        if (id == event.killer.id || id == event.victim.id) continue;
        reports
            .putIfAbsent(id, () => _PlayerReport(participant.player))
            .assists++;
      }
    }
    final output = reports.values.map((report) => report.toJson()).toList()
      ..sort((a, b) {
        final kills = (b['kills'] as int).compareTo(a['kills'] as int);
        return kills != 0
            ? kills
            : (b['kill_fame'] as int).compareTo(a['kill_fame'] as int);
      });
    return output;
  }

  List<Map<String, Object?>> _duelReports(List<_ArchiveRecord> records) {
    final buckets = <String, List<KillEvent>>{};
    for (final record in records) {
      final event = record.event;
      final killerIp = event.killer.averageItemPower;
      final victimIp = event.victim.averageItemPower;
      if (event.groupSize != 1 ||
          event.participantCount == null ||
          event.participantCount! < 1 ||
          event.participantCount! > 2 ||
          killerIp == null ||
          victimIp == null ||
          killerIp >= victimIp ||
          victimIp - killerIp >= 100 ||
          event.participants.any(
            (participant) => participant.player.id != event.killer.id,
          )) {
        continue;
      }
      final equipment = event.killer.items
          .where((item) => item.container == 'equipment')
          .toList();
      final weapon = equipment
          .where(
            (item) =>
                item.slot == 'MainHand' ||
                item.type.contains('_2H_') ||
                item.type.contains('_MAIN_'),
          )
          .firstOrNull
          ?.type;
      if (weapon == null) continue;
      final build =
          equipment
              .map(
                (item) =>
                    '${item.type}@${item.enchantment}:${item.quality}:${item.count}',
              )
              .toList()
            ..sort();
      buckets
          .putIfAbsent('$weapon\u0000${build.join('|')}', () => [])
          .add(event);
    }
    final output = <Map<String, Object?>>[];
    for (final entry in buckets.entries) {
      final parts = entry.key.split('\u0000');
      final matches = entry.value;
      final samples = matches
          .map(
            (event) => {
              'event_id': event.eventId,
              'player_id': event.killer.id,
              'player_name': event.killer.name,
              'kill_fame': event.creditedKillFame,
              'ip_difference':
                  event.victim.averageItemPower! -
                  event.killer.averageItemPower!,
            },
          )
          .toList();
      output.add({
        'weapon': parts.first,
        'build': parts.last,
        'qualifying_kills': matches.length,
        'total_kill_fame': matches.fold<int>(
          0,
          (sum, event) => sum + event.creditedKillFame,
        ),
        'average_ip_difference':
            matches.fold<double>(
              0.0,
              (sum, event) =>
                  sum +
                  event.victim.averageItemPower! -
                  event.killer.averageItemPower!,
            ) /
            matches.length,
        'samples': samples,
      });
    }
    output.sort((a, b) {
      final kills = (b['qualifying_kills'] as int).compareTo(
        a['qualifying_kills'] as int,
      );
      return kills != 0
          ? kills
          : (b['total_kill_fame'] as int).compareTo(
              a['total_kill_fame'] as int,
            );
    });
    return output;
  }

  List<Map<String, Object?>> _battleReports(List<_ArchiveRecord> records) {
    final grouped = <int, List<KillEvent>>{};
    for (final record in records) {
      final battleId = record.event.battleId ?? 0;
      if (battleId > 0) {
        grouped.putIfAbsent(battleId, () => []).add(record.event);
      }
    }
    final output = <Map<String, Object?>>[];
    for (final entry in grouped.entries) {
      final events = entry.value;
      if (events.length < 2) continue;
      final identities = <String>{};
      final parties = <String, String>{};
      final names = <String, String>{};
      final hostile = <(String, String), int>{};
      final stats = <String, _BattlePlayerReport>{};
      for (final event in events) {
        final killerParty = _party(event.killer);
        final victimParty = _party(event.victim);
        identities
          ..add(killerParty)
          ..add(victimParty);
        parties[event.killer.id] = killerParty;
        parties[event.victim.id] = victimParty;
        names[event.killer.id] = event.killer.name;
        names[event.victim.id] = event.victim.name;
        final key = killerParty.compareTo(victimParty) <= 0
            ? (killerParty, victimParty)
            : (victimParty, killerParty);
        hostile[key] = (hostile[key] ?? 0) + 1;
        stats
            .putIfAbsent(
              event.killer.id,
              () => _BattlePlayerReport(event.killer.id, event.killer.name),
            )
            .kills++;
        stats
            .putIfAbsent(
              event.victim.id,
              () => _BattlePlayerReport(event.victim.id, event.victim.name),
            )
            .deaths++;
        for (final participant in event.participants) {
          identities.add(_party(participant.player));
          parties[participant.player.id] = _party(participant.player);
          names[participant.player.id] = participant.player.name;
          final report = stats.putIfAbsent(
            participant.player.id,
            () => _BattlePlayerReport(
              participant.player.id,
              participant.player.name,
            ),
          );
          report.damage += participant.damage ?? 0;
          report.healing += participant.healing ?? 0;
          if (participant.player.id != event.killer.id &&
              participant.player.id != event.victim.id) {
            report.assists++;
          }
        }
        for (final member in event.groupMembers) {
          identities.add(_party(member));
          parties[member.id] = _party(member);
          names[member.id] = member.name;
          stats.putIfAbsent(
            member.id,
            () => _BattlePlayerReport(member.id, member.name),
          );
        }
      }

      final sideA = <String>[];
      final sideB = <String>[];
      final sorted = identities.toList()
        ..sort((a, b) => _edgeCount(hostile, b) - _edgeCount(hostile, a));
      if (sorted.isEmpty) continue;
      sideA.add(sorted.first);
      for (final party in sorted.skip(1)) {
        final hostileWithA = hostile.entries
            .where(
              (edge) =>
                  (edge.key.$1 == party && sideA.contains(edge.key.$2)) ||
                  (edge.key.$2 == party && sideA.contains(edge.key.$1)),
            )
            .fold(0, (sum, edge) => sum + edge.value);
        final total = _edgeCount(hostile, party);
        if (total > 0 && hostileWithA / total >= .6) {
          sideB.add(party);
        } else {
          sideA.add(party);
        }
      }
      final sidePlayers = <String, List<String>>{
        'Side A': parties.entries
            .where((entry) => sideA.contains(entry.value))
            .map((entry) => entry.key)
            .toList(),
        'Side B': parties.entries
            .where((entry) => sideB.contains(entry.value))
            .map((entry) => entry.key)
            .toList(),
      };
      if (sidePlayers['Side A']!.length < 3 ||
          sidePlayers['Side B']!.length < 3) {
        continue;
      }
      for (final report in stats.values) {
        report.side = sidePlayers['Side A']!.contains(report.playerId)
            ? 'Side A'
            : 'Side B';
      }
      final playerRows = stats.values.map((report) => report.toJson()).toList()
        ..sort((a, b) {
          final kills = (b['kills'] as int).compareTo(a['kills'] as int);
          if (kills != 0) return kills;
          final damage = (b['damage'] as double).compareTo(
            a['damage'] as double,
          );
          return damage != 0
              ? damage
              : (b['assists'] as int).compareTo(a['assists'] as int);
        });
      final loadouts = <String, List<Map<String, Object?>>>{};
      final seenItems = <String>{};
      for (final event in events) {
        final players = <PlayerSnapshot>[
          event.killer,
          event.victim,
          ...event.groupMembers,
          ...event.participants.map((participant) => participant.player),
        ];
        for (final player in players) {
          for (final item in player.items) {
            final key =
                '${player.id}|${item.type}|${item.quality}|${item.enchantment}|'
                '${item.slot}|${item.container}|'
                '${item.activeSpells.join('|')}|${item.passiveSpells.join('|')}';
            if (!seenItems.add(key)) continue;
            loadouts.putIfAbsent(player.id, () => []).add({
              'type': item.type,
              'count': item.count,
              'quality': item.quality,
              'enchantment': item.enchantment,
              'slot': item.slot,
              'container': item.container,
              'active_spells': item.activeSpells,
              'passive_spells': item.passiveSpells,
            });
          }
        }
      }
      output.add({
        'battle_id': entry.key,
        'start_at': events
            .map((event) => event.timestamp)
            .reduce((a, b) => a.isBefore(b) ? a : b)
            .toUtc()
            .toIso8601String(),
        'end_at': events
            .map((event) => event.timestamp)
            .reduce((a, b) => a.isAfter(b) ? a : b)
            .toUtc()
            .toIso8601String(),
        'kills': events.length,
        'fame': events.fold<int>(0, (sum, event) => sum + event.killFame),
        'players': playerRows,
        'side_parties': {'Side A': sideA, 'Side B': sideB},
        'side_players': sidePlayers,
        'loadouts': loadouts,
        'total_reported_damage': stats.values.fold<double>(
          0.0,
          (sum, report) => sum + report.damage,
        ),
        'total_reported_healing': stats.values.fold<double>(
          0.0,
          (sum, report) => sum + report.healing,
        ),
      });
    }
    return output;
  }

  String _party(PlayerSnapshot player) {
    if (player.allianceName.isNotEmpty) return player.allianceName;
    if (player.guildName.isNotEmpty) return player.guildName;
    return player.name;
  }

  int _edgeCount(Map<(String, String), int> edges, String party) => edges
      .entries
      .where((entry) => entry.key.$1 == party || entry.key.$2 == party)
      .fold<int>(0, (sum, entry) => sum + entry.value);

  Future<void> _writeJsonGzip(
    File file,
    List<Map<String, Object?>> rows,
  ) async {
    await _writeNdjsonGzip(file, rows);
  }

  Future<void> _writeNdjsonGzip(
    File file,
    Iterable<Map<String, Object?>> rows,
  ) async {
    final source = Stream<List<int>>.fromIterable(
      rows.map((row) => utf8.encode('${jsonEncode(row)}\n')),
    );
    final sink = file.openWrite();
    await sink.addStream(gzip.encoder.bind(source));
    await sink.close();
  }

  Future<void> _writeJsonArrayGzip(
    File file,
    Iterable<Map<String, Object?>> rows,
  ) async {
    final source = Stream<List<int>>.multi((controller) {
      controller.add(utf8.encode('['));
      var first = true;
      for (final row in rows) {
        if (!first) controller.add(utf8.encode(','));
        controller.add(utf8.encode(jsonEncode(row)));
        first = false;
      }
      controller.add(utf8.encode(']'));
      controller.close();
    });
    final sink = file.openWrite();
    await sink.addStream(gzip.encoder.bind(source));
    await sink.close();
  }
}

class _ArchiveRecord {
  const _ArchiveRecord({
    required this.event,
    required this.wrapper,
    required this.raw,
  });
  final KillEvent event;
  final Map<String, Object?> wrapper;
  final Map<String, Object?> raw;
}

class _PlayerReport {
  _PlayerReport(PlayerSnapshot player)
    : playerId = player.id,
      name = player.name,
      guildId = player.guildId,
      guildName = player.guildName,
      allianceName = player.allianceName;
  final String playerId;
  final String name;
  final String guildId;
  final String guildName;
  final String allianceName;
  int kills = 0;
  int deaths = 0;
  int assists = 0;
  int killFame = 0;
  int deathFame = 0;

  Map<String, Object?> toJson() => {
    'player_id': playerId,
    'name': name,
    'guild_id': guildId,
    'guild_name': guildName,
    'alliance_name': allianceName,
    'kills': kills,
    'deaths': deaths,
    'assists': assists,
    'kill_fame': killFame,
    'death_fame': deathFame,
  };
}

class _BattlePlayerReport {
  _BattlePlayerReport(this.playerId, this.name);
  final String playerId;
  final String name;
  int kills = 0;
  int deaths = 0;
  int assists = 0;
  double damage = 0;
  double healing = 0;
  String side = 'Unclassified';

  Map<String, Object?> toJson() => {
    'player_id': playerId,
    'name': name,
    'kills': kills,
    'deaths': deaths,
    'assists': assists,
    'damage': damage,
    'healing': healing,
    'side': side,
  };
}

import 'models.dart';

class MalformedEventException implements Exception {
  MalformedEventException(this.message);
  final String message;
  @override
  String toString() => 'MalformedEventException: $message';
}

class EventImporter {
  static KillEvent? parse(Object? raw, String serverId) {
    if (raw is! Map) return null;
    final eventId = _int(raw['EventId']);
    final killFame = _requiredNonnegativeInt(raw['TotalVictimKillFame']);
    final creditedKillFame = raw['Killer'] is Map
        ? _requiredNonnegativeInt((raw['Killer'] as Map)['KillFame'])
        : null;
    final deathFame = raw['Victim'] is Map
        ? _requiredNonnegativeInt((raw['Victim'] as Map)['DeathFame'])
        : null;
    final timestamp = _date(raw['TimeStamp']);
    final killer = _player(raw['Killer']);
    final victim = _player(raw['Victim']);
    if (eventId == null ||
        eventId <= 0 ||
        creditedKillFame == null ||
        deathFame == null ||
        timestamp == null ||
        killer == null ||
        victim == null) {
      throw MalformedEventException(
        'Event $eventId is missing required fields',
      );
    }
    final participants = <EventParticipant>[];
    final groupMembers = <PlayerSnapshot>[];
    final participantRaw = raw['Participants'];
    if (participantRaw is List) {
      for (final value in participantRaw) {
        final player = _player(value);
        if (player != null && value is Map) {
          participants.add(
            EventParticipant(
              player: player,
              damage: _optionalDouble(value['DamageDone']),
              healing: _optionalDouble(value['SupportHealingDone']),
            ),
          );
        }
      }
    }
    final groupMembersRaw = raw['GroupMembers'];
    if (groupMembersRaw is List) {
      for (final value in groupMembersRaw) {
        final member = _player(value);
        if (member != null) groupMembers.add(member);
      }
    }
    return KillEvent(
      eventId: eventId,
      serverId: serverId,
      timestamp: timestamp,
      battleId: _optionalInt(raw['BattleId']),
      killFame: killFame,
      creditedKillFame: creditedKillFame,
      deathFame: deathFame,
      location: _nullableString(raw['Location']),
      killArea: _string(raw['KillArea']),
      category: _nullableString(raw['Category']),
      groupSize: _optionalNonnegativeInt(raw['groupMemberCount']),
      participantCount: _optionalNonnegativeInt(raw['numberOfParticipants']),
      killer: killer,
      victim: victim,
      participants: participants,
      groupMembers: groupMembers,
    );
  }

  static PlayerSnapshot? _player(Object? raw) {
    if (raw is! Map) return null;
    final id = _string(raw['Id']);
    final name = _string(raw['Name']);
    if (id.isEmpty || name.isEmpty) return null;
    return PlayerSnapshot(
      id: id,
      name: name,
      guildId: _string(raw['GuildId']),
      guildName: _string(raw['GuildName']),
      allianceId: _string(raw['AllianceId']),
      allianceName: _string(raw['AllianceName']),
      averageItemPower: _optionalDouble(raw['AverageItemPower']),
      killFame: _optionalNonnegativeInt(raw['KillFame']),
      deathFame: _optionalNonnegativeInt(raw['DeathFame']),
      items: _items(raw),
    );
  }

  static List<EventItem> _items(Map raw) {
    final result = <EventItem>[];
    final equipment = raw['Equipment'];
    if (equipment is Map) {
      for (final entry in equipment.entries) {
        final parsed = _item(entry.value, '${entry.key}', 'equipment');
        if (parsed != null) result.add(parsed);
      }
    }
    final inventory = raw['Inventory'];
    if (inventory is List) {
      for (var index = 0; index < inventory.length; index++) {
        final parsed = _item(
          inventory[index],
          'inventory_${index + 1}',
          'inventory',
        );
        if (parsed != null) result.add(parsed);
      }
    }
    return result;
  }

  static EventItem? _item(Object? raw, String slot, String container) {
    if (raw is! Map) return null;
    final type = _string(raw['Type']);
    if (type.isEmpty) return null;
    final match = RegExp(r'^(.*)@(\d+)$').firstMatch(type);
    final count = _optionalNonnegativeInt(raw['Count']) ?? 1;
    final quality = _optionalNonnegativeInt(raw['Quality']) ?? 0;
    if (count == 0 || quality > 5) return null;
    return EventItem(
      type: match?.group(1) ?? type,
      enchantment: match == null ? 0 : int.parse(match.group(2)!),
      slot: slot,
      container: container,
      count: count,
      quality: quality,
      activeSpells: _strings(raw['ActiveSpells']),
      passiveSpells: _strings(raw['PassiveSpells']),
    );
  }

  static List<String> _strings(Object? value) => value is List
      ? value.whereType<String>().toList(growable: false)
      : const [];
  static String _string(Object? value) => value is String ? value : '';
  static String? _nullableString(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;
  static int? _int(Object? value) {
    if (value == null) return null;
    if (value is! int) {
      throw MalformedEventException(
        'Expected integer, received ${value.runtimeType}',
      );
    }
    return value;
  }

  static int? _optionalInt(Object? value) => value is int ? value : null;

  static int? _optionalNonnegativeInt(Object? value) {
    final number = _optionalInt(value);
    return number != null && number >= 0 ? number : null;
  }

  static double? _optionalDouble(Object? value) =>
      value is num ? value.toDouble() : null;

  static int _requiredNonnegativeInt(Object? value) {
    final number = _int(value);
    if (number == null || number < 0) {
      throw MalformedEventException('Expected a non-negative integer');
    }
    return number;
  }

  static DateTime? _date(Object? value) {
    if (value is! String) return null;
    final normalized = value.replaceFirstMapped(
      RegExp(r'(\.\d{6})\d+(?=Z$)'),
      (match) => match.group(1)!,
    );
    return DateTime.tryParse(normalized);
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import 'package:albion_killboard/core/server_config.dart';

typedef ArchivePageLoader = Future<List<Object?>> Function(String sourceUrl);
typedef ArchiveSleeper = Future<void> Function(Duration duration);
typedef ArchiveClock = DateTime Function();

class ArchiveRateLimitException implements Exception {
  ArchiveRateLimitException(this.retryAfter);
  final Duration retryAfter;
}

class CloudArchiveCollector {
  CloudArchiveCollector({
    required this.region,
    required this.outputRoot,
    required this.duration,
    this.pollInterval = const Duration(seconds: 15),
    this.maxPagesPerPoll = 20,
    ArchivePageLoader? pageLoader,
    ArchiveSleeper? sleeper,
    ArchiveClock? clock,
    this.minInterval = const Duration(seconds: 15),
    this.maxInterval = const Duration(seconds: 120),
  }) : _pageLoader = pageLoader,
       _sleeper = sleeper ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now;

  final AlbionServer region;
  final Directory outputRoot;
  final Duration duration;
  final Duration pollInterval;
  final Duration minInterval;
  final Duration maxInterval;
  final int maxPagesPerPoll;
  final ArchivePageLoader? _pageLoader;
  final ArchiveSleeper _sleeper;
  final ArchiveClock _clock;

  final _seenIds = <int>{};
  final _pending = <String>[];
  final _files = <Map<String, Object?>>[];
  final _successfulPolls = <DateTime>[];
  final _outages = <Map<String, Object?>>[];
  var _checkpoint = 0;
  var _shard = 0;
  var _polls = 0;
  var _requests = 0;
  var _duplicates = 0;
  var _rateLimits = 0;
  var _failures = 0;
  var _newEvents = 0;
  Duration? _finalInterval;

  Future<Map<String, Object?>> run() async {
    final startedAt = _clock().toUtc();
    final runDirectory = Directory(
      p.join(
        outputRoot.path,
        startedAt.toIso8601String().replaceAll(':', '-'),
        region.id,
      ),
    );
    await runDirectory.create(recursive: true);

    var currentInterval = pollInterval;
    var successfulPolls = 0;
    var consecutiveFailures = 0;
    Dio? dio;
    if (_pageLoader == null) {
      dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 12),
          receiveTimeout: const Duration(seconds: 20),
          headers: const {
            'Accept': 'application/json',
            'Accept-Encoding': 'gzip, deflate',
            'User-Agent': 'AlbionKillboard-CloudArchive/1.0',
          },
        ),
      );
    }

    try {
      do {
        var skipNormalSleep = false;
        try {
          await _poll(runDirectory, dio);
          _successfulPolls.add(_clock().toUtc());
          consecutiveFailures = 0;
          successfulPolls++;
          if (successfulPolls >= 4 && currentInterval > minInterval) {
            currentInterval = _bounded(
              Duration(milliseconds: currentInterval.inMilliseconds ~/ 2),
            );
            successfulPolls = 0;
          }
        } on ArchiveRateLimitException catch (error) {
          _outages.add({
            'at': _clock().toUtc().toIso8601String(),
            'kind': 'rate_limit',
            'seconds': error.retryAfter.inSeconds,
          });
          _rateLimits++;
          consecutiveFailures++;
          successfulPolls = 0;
          currentInterval = _bounded(currentInterval * 2);
          await _sleepWithinRun(error.retryAfter, startedAt, _clock().toUtc());
          skipNormalSleep = true;
          if (consecutiveFailures >= 12) rethrow;
        } on Object {
          _outages.add({
            'at': _clock().toUtc().toIso8601String(),
            'kind': 'request_failure',
          });
          _failures++;
          consecutiveFailures++;
          successfulPolls = 0;
          currentInterval = _bounded(currentInterval * 2);
          await _sleepWithinRun(
            const Duration(seconds: 10) + _jitter(),
            startedAt,
            _clock().toUtc(),
          );
          skipNormalSleep = true;
          if (consecutiveFailures >= 12) rethrow;
        }
        await _flush(runDirectory, startedAt);
        await _writeCheckpoint(runDirectory, startedAt);
        if (_clock().toUtc().difference(startedAt) >= duration) break;
        if (skipNormalSleep) continue;
        final remaining = duration - _clock().toUtc().difference(startedAt);
        await _sleep(
          remaining < currentInterval + _jitter()
              ? remaining
              : currentInterval + _jitter(),
        );
      } while (_clock().toUtc().difference(startedAt) < duration);
    } finally {
      _finalInterval = currentInterval;
      await _flush(runDirectory, startedAt, force: true);
      await _writeCheckpoint(runDirectory, startedAt);
      dio?.close(force: true);
    }

    final endedAt = _clock().toUtc();
    final manifest = <String, Object?>{
      'schema_version': 1,
      'kind': 'albion-gameinfo-raw-run',
      'region': region.id,
      'region_host': region.gameInfoBase,
      'started_at': startedAt.toIso8601String(),
      'ended_at': endedAt.toIso8601String(),
      'requested_duration_seconds': duration.inSeconds,
      'poll_interval_seconds': pollInterval.inSeconds,
      'final_poll_interval_seconds': (_finalInterval ?? pollInterval).inSeconds,
      'polls': _polls,
      'requests': _requests,
      'new_events': _newEvents,
      'duplicates': _duplicates,
      'rate_limits': _rateLimits,
      'failures': _failures,
      'successful_poll_times': _successfulPolls
          .map((time) => time.toIso8601String())
          .toList(),
      'outages': _outages,
      'highest_event_id': _checkpoint,
      'complete': _failures == 0 && _rateLimits == 0,
      'files': _files,
      'limitations': [
        'Gameinfo does not publish a fixed request quota.',
        'Events that leave the public recent-event window before collection cannot be recovered.',
        'Overlapping workflow runs are required for gap resistance and are deduplicated during processing.',
      ],
    };
    final manifestFile = File(p.join(runDirectory.path, 'manifest.json'));
    await manifestFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
    return manifest;
  }

  Future<void> _poll(Directory runDirectory, Dio? dio) async {
    _polls++;
    var offset = 0;
    var firstPage = true;
    final previousCheckpoint = _checkpoint;
    for (var page = 0; page < maxPagesPerPoll; page++) {
      final url = '${region.gameInfoBase}/events?limit=51&offset=$offset';
      final capturedAt = _clock().toUtc().toIso8601String();
      final data = await _request(url, dio);
      if (data.isEmpty) break;
      var overlap = false;
      for (final raw in data) {
        if (raw is! Map) continue;
        final idValue = raw['EventId'];
        final eventId = idValue is num ? idValue.toInt() : 0;
        if (eventId <= 0) continue;
        if (_seenIds.contains(eventId)) {
          _duplicates++;
          if (previousCheckpoint > 0 && eventId <= previousCheckpoint) {
            overlap = true;
          }
          continue;
        }
        if (previousCheckpoint > 0 && eventId <= previousCheckpoint) {
          _seenIds.add(eventId);
          overlap = true;
          continue;
        }
        _seenIds.add(eventId);
        if (eventId > _checkpoint) _checkpoint = eventId;
        _newEvents++;
        _pending.add(
          jsonEncode(<String, Object?>{
            'captured_at': capturedAt,
            'source_url': url,
            'server_id': region.id,
            'event': raw,
          }),
        );
      }
      if (firstPage && previousCheckpoint == 0) break;
      firstPage = false;
      if (overlap || data.length < 51) break;
      offset += 51;
      await _sleep(const Duration(milliseconds: 750) + _jitter());
    }
  }

  Future<List<Object?>> _request(String url, Dio? dio) async {
    _requests++;
    if (_pageLoader != null) return _pageLoader(url);
    try {
      final response = await dio!.get<Object>(url);
      final value = response.data;
      if (value is! List) {
        throw FormatException('Expected event list from $url');
      }
      return value.cast<Object?>();
    } on DioException catch (error) {
      if (error.response?.statusCode == 429) {
        final raw = error.response?.headers.value('retry-after');
        final seconds = int.tryParse(raw ?? '');
        final resetAt = DateTime.tryParse(raw ?? '');
        final untilReset = resetAt?.toUtc().difference(_clock().toUtc());
        throw ArchiveRateLimitException(
          seconds != null
              ? Duration(seconds: seconds)
              : untilReset == null || untilReset.isNegative
              ? const Duration(seconds: 60)
              : untilReset,
        );
      }
      rethrow;
    }
  }

  Future<void> _flush(
    Directory runDirectory,
    DateTime startedAt, {
    bool force = false,
  }) async {
    if (_pending.isEmpty || (!force && _pending.length < 100)) return;
    _shard++;
    final name =
        'events-${_shard.toString().padLeft(5, '0')}-'
        '${_clock().toUtc().toIso8601String().replaceAll(':', '-')}.ndjson.gz';
    final bytes = GZipCodec(
      level: 9,
    ).encode(utf8.encode('${_pending.join('\n')}\n'));
    final file = File(p.join(runDirectory.path, name));
    await file.writeAsBytes(bytes, flush: true);
    _files.add({
      'path': p.relative(file.path, from: runDirectory.path),
      'bytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'lines': _pending.length,
    });
    _pending.clear();
  }

  Future<void> _writeCheckpoint(
    Directory runDirectory,
    DateTime startedAt,
  ) async {
    final file = File(p.join(runDirectory.path, 'checkpoint.json'));
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'region': region.id,
        'started_at': startedAt.toIso8601String(),
        'updated_at': _clock().toUtc().toIso8601String(),
        'highest_event_id': _checkpoint,
        'new_events': _newEvents,
        'duplicates': _duplicates,
      }),
      flush: true,
    );
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  Duration _bounded(Duration value) {
    if (value < minInterval) return minInterval;
    if (value > maxInterval) return maxInterval;
    return value;
  }

  Duration _jitter() => Duration(milliseconds: _clock().millisecond % 1201);

  Future<void> _sleep(Duration duration) async {
    final safe = duration.isNegative ? Duration.zero : duration;
    if (safe == Duration.zero) return;
    await _sleeper(safe);
  }

  Future<void> _sleepWithinRun(
    Duration duration,
    DateTime startedAt,
    DateTime now,
  ) async {
    final remaining = durationBoundedByRun(startedAt, now, duration);
    await _sleep(remaining);
  }

  Duration durationBoundedByRun(
    DateTime startedAt,
    DateTime now,
    Duration requested,
  ) {
    final elapsed = now.difference(startedAt);
    final remaining = duration - elapsed;
    if (remaining <= Duration.zero) return Duration.zero;
    return requested > remaining ? remaining : requested;
  }
}

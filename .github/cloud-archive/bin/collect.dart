// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';

import 'package:albion_killboard/core/server_config.dart';

import '../lib/cloud_archive.dart';

Future<void> main(List<String> args) async {
  final values = _arguments(args);
  final regionName = values['region'];
  if (regionName == null) {
    stderr.writeln(
      'Usage: collect.dart --region americas|europe|asia '
      '[--duration-minutes 57] [--output data/raw]',
    );
    exitCode = 64;
    return;
  }
  final region = AlbionServer.byId(regionName);
  final durationSeconds = int.parse(
    values['duration-seconds'] ??
        '${int.parse(values['duration-minutes'] ?? '57') * 60}',
  );
  final intervalSeconds = int.parse(values['poll-interval-seconds'] ?? '15');
  final initialIntervalSeconds = int.parse(
    values['initial-interval-seconds'] ?? '$intervalSeconds',
  );
  final output = Directory(values['output'] ?? 'data/raw');
  ArchivePageLoader? pageLoader;
  final fixturePath = values['fixture'];
  if (fixturePath != null) {
    final fixture = jsonDecode(await File(fixturePath).readAsString());
    if (fixture is! List) {
      throw FormatException('Fixture must contain a JSON array');
    }
    pageLoader = (_) async => fixture.cast<Object?>();
  }
  final collector = CloudArchiveCollector(
    region: region,
    outputRoot: output,
    duration: Duration(seconds: durationSeconds),
    pollInterval: Duration(seconds: initialIntervalSeconds),
    pageLoader: pageLoader,
  );
  final manifest = await collector.run();
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(manifest));
}

Map<String, String> _arguments(List<String> args) {
  final values = <String, String>{};
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (!arg.startsWith('--')) continue;
    final name = arg.substring(2);
    if (index + 1 < args.length && !args[index + 1].startsWith('--')) {
      values[name] = args[++index];
    } else {
      values[name] = 'true';
    }
  }
  return values;
}

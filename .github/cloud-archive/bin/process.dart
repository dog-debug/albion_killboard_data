// ignore_for_file: avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';

import 'package:albion_killboard/core/server_config.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../lib/cloud_archive_processor.dart';

Future<void> main(List<String> args) async {
  sqfliteFfiInit();
  final values = _arguments(args);
  final regionName = values['region'];
  final from = DateTime.tryParse(values['from'] ?? '');
  final to = DateTime.tryParse(values['to'] ?? '');
  if (regionName == null || from == null || to == null) {
    stderr.writeln(
      'Usage: process.dart --region asia|europe|americas '
      '--from 2026-01-01T00:00:00Z --to 2026-01-02T00:00:00Z '
      '[--input data/raw] [--output data/processed/window]',
    );
    exitCode = 64;
    return;
  }
  if (!to.isAfter(from)) {
    stderr.writeln('--to must be after --from');
    exitCode = 64;
    return;
  }
  final processor = CloudArchiveProcessor(
    inputRoot: Directory(values['input'] ?? 'data/raw'),
    outputRoot: Directory(
      values['output'] ?? 'data/processed/$regionName-${to.toUtc()}',
    ),
    region: AlbionServer.byId(regionName),
    from: from.toUtc(),
    to: to.toUtc(),
  );
  final manifest = await processor.process();
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(manifest));
}

Map<String, String> _arguments(List<String> args) {
  final values = <String, String>{};
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (!arg.startsWith('--')) continue;
    if (index + 1 >= args.length || args[index + 1].startsWith('--')) continue;
    values[arg.substring(2)] = args[++index];
  }
  return values;
}

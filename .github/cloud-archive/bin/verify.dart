import 'dart:convert';
import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: verify.dart <processed-archive-directory>');
    exitCode = 64;
    return;
  }
  final root = Directory(args.single);
  final manifestFile = File(p.join(root.path, 'manifest.json'));
  if (!await manifestFile.exists()) {
    throw StateError('Missing processed manifest.');
  }
  final manifest = jsonDecode(await manifestFile.readAsString());
  if (manifest is! Map) throw StateError('Invalid processed manifest.');
  final files = manifest['files'];
  if (files is! List || files.isEmpty) {
    throw StateError('Processed manifest has no files.');
  }
  for (final value in files) {
    if (value is! Map) throw StateError('Invalid file entry.');
    final file = File(p.join(root.path, '${value['path']}'));
    if (!await file.exists()) {
      throw StateError('Missing ${value['path']}');
    }
    if (!files.cast<Map>().any(
      (value) => '${value['path']}' == '${manifest['region']}.sqlite',
    )) {
      throw StateError('Processed manifest omits the SQLite archive.');
    }
    final bytes = await file.readAsBytes();
    final digest = sha256.convert(bytes).toString();
    if (digest != value['sha256']) {
      throw StateError('Checksum mismatch: ${value['path']}');
    }
    if (bytes.length != value['bytes']) {
      throw StateError('Byte count mismatch: ${value['path']}');
    }
  }
  final imported = (manifest['imported_events'] as num).toInt();
  final unique = (manifest['unique_events'] as num).toInt();
  if (imported != unique) {
    throw StateError('Expected $unique imports, received $imported.');
  }
  if (unique <= 0) {
    throw StateError('Archive contains no events for the maintenance window.');
  }
  if ((manifest['malformed_records'] as num?)?.toInt() != 0) {
    throw StateError('Archive contains malformed records.');
  }
  sqfliteFfiInit();
  final databaseFile = File(
    p.absolute(p.join(root.path, '${manifest['region']}.sqlite')),
  );
  if (!await databaseFile.exists()) {
    throw StateError('Missing processed SQLite archive.');
  }
  final database = await databaseFactoryFfi.openDatabase(databaseFile.path);
  try {
    final count = (await database.rawQuery(
      'SELECT COUNT(*) count,COUNT(DISTINCT server_id||char(31)||event_id) distinct_count FROM events',
    )).single;
    if (count['count'] != unique || count['distinct_count'] != unique) {
      throw StateError('SQLite event count or idempotency check failed.');
    }
  } finally {
    await database.close();
  }
  stdout.writeln(
    'Verified ${manifest['region']} archive: $unique unique events, '
    '${manifest['players']} players, ${manifest['battles']} battles.',
  );
}

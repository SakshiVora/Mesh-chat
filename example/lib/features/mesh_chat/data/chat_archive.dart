import 'dart:convert';

import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:sqflite/sqflite.dart';

/// A conversation archive independent of the router's expiring relay queue.
class ChatArchive {
  Future<Database>? _db;

  Future<Database> get _database => _db ??= _open();

  static Future<Database> _open() async {
    final directory = await getDatabasesPath();
    return openDatabase(
      '$directory/mesh_chat_archive.db',
      version: 2,
      onCreate: (db, _) async {
        await db.execute(
          'CREATE TABLE chat (id TEXT PRIMARY KEY, message TEXT NOT NULL)',
        );
        await _createSettings(db);
      },
      onUpgrade: (db, from, _) async {
        if (from < 2) await _createSettings(db);
      },
    );
  }

  static Future<void> _createSettings(Database db) => db.execute(
    'CREATE TABLE chat_settings (name TEXT PRIMARY KEY, value INTEGER NOT NULL)',
  );

  static MeshMessage _decode(Map<String, Object?> row) => MeshMessage.fromJson(
    jsonDecode(row['message']! as String) as Map<String, dynamic>,
  );

  static bool isCleared(MeshMessage message, int? cutoff) =>
      cutoff != null &&
      message.type == MessageType.text &&
      message.isBroadcast &&
      message.createdAt.millisecondsSinceEpoch <= cutoff;

  static Future<int?> _readCutoff(DatabaseExecutor db) async {
    final rows = await db.query(
      'chat_settings',
      columns: ['value'],
      where: 'name = ?',
      whereArgs: ['nearby_cleared_at'],
    );
    return rows.firstOrNull?['value'] as int?;
  }

  Future<({List<MeshMessage> messages, int? cutoff})> load() async {
    final db = await _database;
    final rows = await db.query('chat', columns: ['message']);
    return (
      messages: rows.map(_decode).toList(),
      cutoff: await _readCutoff(db),
    );
  }

  Future<int> clearNearby(DateTime now) async {
    return (await _database).transaction((txn) async {
      final previous = await _readCutoff(txn);
      final current = now.millisecondsSinceEpoch;
      final cutoff = previous != null && previous > current
          ? previous
          : current;
      final batch = txn.batch();
      for (final row in await txn.query('chat')) {
        if (isCleared(_decode(row), cutoff)) {
          batch.delete('chat', where: 'id = ?', whereArgs: [row['id']]);
        }
      }
      batch.insert('chat_settings', {
        'name': 'nearby_cleared_at',
        'value': cutoff,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await batch.commit(noResult: true);
      return cutoff;
    });
  }

  Future<void> save(Iterable<MeshMessage> messages) async {
    await (await _database).transaction((txn) async {
      final cutoff = await _readCutoff(txn);
      final batch = txn.batch();
      for (final message in messages) {
        if (isCleared(message, cutoff)) continue;
        batch.insert('chat', {
          'id': message.id,
          'message': jsonEncode(message.toJson()),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> close() async {
    final opening = _db;
    if (opening == null) return;
    final Database database;
    try {
      database = await opening;
    } catch (_) {
      return;
    }
    await database.close();
  }
}

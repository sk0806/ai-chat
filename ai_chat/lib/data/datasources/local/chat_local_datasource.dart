import 'package:sqflite/sqflite.dart';

import '../../../core/storage/app_database.dart';
import '../../../domain/models/chat_message.dart';
import '../../../domain/models/message_status.dart';
import '../../models/message_record.dart';

/// 聊天记录本地 SQLite 数据源。
///
/// 负责消息表 CRUD、单行增量更新以及 App 冷启动异常中断消息恢复。
class ChatLocalDataSource {
  ChatLocalDataSource({required AppDatabase database}) : _database = database;

  final AppDatabase _database;

  /// 按 `sequence ASC, created_at ASC` 有序查询全部消息。
  Future<List<ChatMessage>> getAllMessages() async {
    final db = await _database.database;
    final rows = await db.query(
      AppDatabase.messagesTable,
      orderBy: 'sequence ASC, created_at ASC',
    );
    return rows.map(MessageRecordMapper.fromRow).toList(growable: false);
  }

  /// App 冷启动恢复兜底并加载全部有序历史记录。
  ///
  /// 在同一事务内扫描 `pending` / `streaming` 状态的异常残留消息：
  /// - 已有部分非空内容：修正为 `stopped` 并保留已有文本落盘；
  /// - 内容为空（含纯空白）：修正为 `failed`（附带“上次生成意外中断”提示）并落盘。
  Future<List<ChatMessage>> loadMessagesWithRecovery({DateTime? now}) async {
    final db = await _database.database;
    final recoveryTime = (now ?? DateTime.now()).toUtc();

    return db.transaction((txn) async {
      final interruptedRows = await txn.query(
        AppDatabase.messagesTable,
        where: 'status IN (?, ?)',
        whereArgs: <Object>[
          MessageStatus.pending.wireValue,
          MessageStatus.streaming.wireValue,
        ],
      );

      for (final row in interruptedRows) {
        final original = MessageRecordMapper.fromRow(row);
        final recovered = original.recoverFromCrash(now: recoveryTime);
        if (recovered != original) {
          await txn.update(
            AppDatabase.messagesTable,
            MessageRecordMapper.toRow(recovered),
            where: 'id = ?',
            whereArgs: <Object>[recovered.id],
          );
        }
      }

      final allRows = await txn.query(
        AppDatabase.messagesTable,
        orderBy: 'sequence ASC, created_at ASC',
      );
      return allRows.map(MessageRecordMapper.fromRow).toList(growable: false);
    });
  }

  /// 插入单条消息（主键冲突时替换）。
  Future<void> insertMessage(ChatMessage message) async {
    final db = await _database.database;
    await db.insert(
      AppDatabase.messagesTable,
      MessageRecordMapper.toRow(message),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 在单个事务中批量写入多条消息（如发送时原子写入 user 与 pending assistant）。
  Future<void> saveMessages(List<ChatMessage> messages) async {
    if (messages.isEmpty) {
      return;
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final message in messages) {
        batch.insert(
          AppDatabase.messagesTable,
          MessageRecordMapper.toRow(message),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// 单行更新消息内容与状态（用于流式节流落盘与终态刷盘）。
  Future<void> updateMessage(ChatMessage message) async {
    final db = await _database.database;
    final updatedCount = await db.update(
      AppDatabase.messagesTable,
      MessageRecordMapper.toRow(message),
      where: 'id = ?',
      whereArgs: <Object>[message.id],
    );
    if (updatedCount == 0) {
      await db.insert(
        AppDatabase.messagesTable,
        MessageRecordMapper.toRow(message),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  /// 删除指定 ID 的消息。
  Future<void> deleteMessage(String id) async {
    final db = await _database.database;
    await db.delete(
      AppDatabase.messagesTable,
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  /// 获取下一个单调递增的消息序号。
  Future<int> getNextSequence() async {
    final db = await _database.database;
    final result = await db.rawQuery(
      'SELECT COALESCE(MAX(sequence), 0) + 1 AS next_seq '
      'FROM ${AppDatabase.messagesTable}',
    );
    final value = result.first['next_seq'];
    return (value as int?) ?? 1;
  }

  /// 清空全部本地消息记录。
  Future<void> clearAllMessages() async {
    final db = await _database.database;
    await db.delete(AppDatabase.messagesTable);
  }
}

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// 本地 SQLite 数据库管理类。
///
/// 支持通过 [databaseFactory] 与 [dbPath] 注入内存数据库（如 `sqflite_common_ffi`），
/// 便于单元测试直接验证真实 SQLite 行为与事务一致性。
class AppDatabase {
  AppDatabase({
    DatabaseFactory? databaseFactory,
    String? dbPath,
  }) : _databaseFactory = databaseFactory,
       _dbPath = dbPath;

  static const String defaultDbName = 'ai_chat.db';
  static const int currentVersion = 1;
  static const String messagesTable = 'messages';

  final DatabaseFactory? _databaseFactory;
  final String? _dbPath;

  Database? _database;

  Future<Database> get database async {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      return existing;
    }

    final factory = _databaseFactory ?? databaseFactory;
    final resolvedPath = _dbPath ?? await _resolveDefaultPath(factory);

    _database = await factory.openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: currentVersion,
        onCreate: _onCreate,
      ),
    );
    return _database!;
  }

  Future<String> _resolveDefaultPath(DatabaseFactory factory) async {
    final databasesPath = await factory.getDatabasesPath();
    return p.join(databasesPath, defaultDbName);
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE $messagesTable (
        id TEXT PRIMARY KEY,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        status TEXT NOT NULL,
        error_type TEXT,
        error_message TEXT,
        error_http_status INTEGER,
        error_raw_code TEXT,
        sequence INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE INDEX idx_messages_order
      ON $messagesTable (sequence ASC, created_at ASC)
    ''');
  }

  Future<void> close() async {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      await existing.close();
    }
    _database = null;
  }
}

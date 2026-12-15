import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/storage/app_database.dart';
import '../../core/storage/secure_config_storage.dart';
import '../../data/datasources/local/chat_local_datasource.dart';
import '../../data/datasources/remote/chat_api_client.dart';
import '../../data/repositories/chat_repository_impl.dart';
import '../../domain/repositories/chat_repository.dart';
import 'chat_state.dart';
import 'chat_viewmodel.dart';
import 'settings_viewmodel.dart';

/// 本地 SQLite 数据库单例 Provider，销毁时自动关闭连接。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() {
    db.close();
  });
  return db;
});

final chatLocalDataSourceProvider = Provider<ChatLocalDataSource>((ref) {
  return ChatLocalDataSource(database: ref.watch(appDatabaseProvider));
});

final chatApiClientProvider = Provider<ChatApiClient>((ref) {
  final client = OpenAiCompatibleChatApiClient();
  ref.onDispose(() {
    client.close();
  });
  return client;
});

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepositoryImpl(
    localDataSource: ref.watch(chatLocalDataSourceProvider),
    apiClient: ref.watch(chatApiClientProvider),
  );
});

final secureConfigStorageProvider = Provider<SecureConfigStorage>((ref) {
  return SecureConfigStorage();
});

final settingsViewModelProvider =
    NotifierProvider<SettingsViewModel, SettingsState>(
      SettingsViewModel.new,
    );

/// UI 合并与磁盘持久化节流窗口 Provider，便于测试时覆盖为短窗口。
final chatTimingConfigProvider = Provider<ChatTimingConfig>((ref) {
  return const ChatTimingConfig();
});

/// ID 生成器 Provider，便于测试时注入确定性 ID。
final messageIdGeneratorProvider = Provider<String Function()>((ref) {
  const uuid = Uuid();
  return uuid.v4;
});

final chatViewModelProvider = NotifierProvider<ChatViewModel, ChatState>(
  ChatViewModel.new,
);

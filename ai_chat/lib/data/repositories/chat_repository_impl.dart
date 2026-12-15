import 'package:dio/dio.dart';

import '../../core/config/ai_provider_config.dart';
import '../../domain/models/ai_stream_delta.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/repositories/chat_repository.dart';
import '../datasources/local/chat_local_datasource.dart';
import '../datasources/remote/chat_api_client.dart';

/// 聊天数据仓库实现：协调本地 SQLite 持久化与远端/Mock SSE 流式客户端。
class ChatRepositoryImpl implements ChatRepository {
  ChatRepositoryImpl({
    required ChatLocalDataSource localDataSource,
    required ChatApiClient apiClient,
    this.maxContextMessages = 20,
  }) : _localDataSource = localDataSource,
       _apiClient = apiClient;

  final ChatLocalDataSource _localDataSource;
  final ChatApiClient _apiClient;

  /// 单次请求发送的最大历史上下文条数，防止长对话超出模型上下文限制。
  final int maxContextMessages;

  @override
  Future<List<ChatMessage>> loadMessagesWithRecovery() {
    return _localDataSource.loadMessagesWithRecovery();
  }

  @override
  Future<void> saveMessages(List<ChatMessage> messages) {
    return _localDataSource.saveMessages(messages);
  }

  @override
  Future<void> updateMessage(ChatMessage message) {
    return _localDataSource.updateMessage(message);
  }

  @override
  Future<void> deleteMessage(String id) {
    return _localDataSource.deleteMessage(id);
  }

  @override
  Future<int> nextSequence() {
    return _localDataSource.getNextSequence();
  }

  @override
  Future<void> clearAllMessages() {
    return _localDataSource.clearAllMessages();
  }

  @override
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    required CancelToken cancelToken,
  }) {
    final trimmedContext = selectContextWindow(
      contextMessages,
      maxCount: maxContextMessages,
    );
    return _apiClient.streamChat(
      contextMessages: trimmedContext,
      config: config,
      cancelToken: cancelToken,
    );
  }

  /// 过滤无效消息（`failed` / 空 `stopped` / `pending`）并截取最近 [maxCount] 条合法上下文。
  static List<ChatMessage> selectContextWindow(
    List<ChatMessage> allMessages, {
    int maxCount = 20,
  }) {
    final valid = allMessages
        .where((msg) => msg.isIncludedInContext)
        .toList(growable: false);
    if (valid.length <= maxCount) {
      return valid;
    }
    return valid.sublist(valid.length - maxCount);
  }
}

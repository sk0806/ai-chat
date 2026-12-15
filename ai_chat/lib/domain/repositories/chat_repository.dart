import 'package:dio/dio.dart';

import '../../core/config/ai_provider_config.dart';
import '../models/ai_stream_delta.dart';
import '../models/chat_message.dart';

/// 聊天数据仓库抽象接口。
///
/// 协调本地持久化（SQLite）与远端/Mock 流式数据源，隔离底层实现细节。
abstract class ChatRepository {
  /// 启动加载历史消息（并在读取前自动修复强杀遗留的未完成状态）。
  Future<List<ChatMessage>> loadMessagesWithRecovery();

  /// 在单事务中写入单条或多条消息（例如发送时同步写入 user 与 pending assistant）。
  Future<void> saveMessages(List<ChatMessage> messages);

  /// 增量更新单条消息（用于流式节流落盘与终态刷盘）。
  Future<void> updateMessage(ChatMessage message);

  /// 删除单条消息。
  Future<void> deleteMessage(String id);

  /// 获取下一个单调递增的消息序号。
  Future<int> nextSequence();

  /// 清空当前会话的全部本地记录。
  Future<void> clearAllMessages();

  /// 发起流式对话请求，输出协议无关的 [AiStreamDelta] 流。
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    required CancelToken cancelToken,
  });
}

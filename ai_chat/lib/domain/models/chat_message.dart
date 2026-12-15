import 'package:flutter/foundation.dart';

import '../../core/error/chat_error_type.dart';
import 'message_role.dart';
import 'message_status.dart';

/// 不可变聊天消息领域模型。
///
/// 所有状态变更必须通过本类的领域方法（[appendDelta]、[markCompleted]、
/// [markStopped]、[markFailed]、[resetForRetry]、[recoverFromCrash]）触发，
/// 以确保严格遵守 [MessageStatus] 状态机流转约束。
@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.status,
    required this.sequence,
    required this.createdAt,
    required this.updatedAt,
    this.error,
    this.retryCount = 0,
  });

  /// 创建一条已落定发送的用户消息。
  factory ChatMessage.user({
    required String id,
    required String content,
    required int sequence,
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: MessageRole.user,
      content: content,
      status: MessageStatus.completed,
      sequence: sequence,
      createdAt: timestamp,
      updatedAt: timestamp,
    );
  }

  /// 创建一条处于 `pending` 状态的 AI 占位消息。
  factory ChatMessage.assistantPending({
    required String id,
    required int sequence,
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: MessageRole.assistant,
      content: '',
      status: MessageStatus.pending,
      sequence: sequence,
      createdAt: timestamp,
      updatedAt: timestamp,
    );
  }

  final String id;
  final MessageRole role;
  final String content;
  final MessageStatus status;

  /// 单调递增序号，保证同一毫秒内创建的 user/assistant 消息顺序严格稳定。
  final int sequence;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ChatErrorInfo? error;
  final int retryCount;

  bool get isUser => role == MessageRole.user;
  bool get isAssistant => role == MessageRole.assistant;
  bool get isActive => status.isActive;
  bool get hasContent => content.trim().isNotEmpty;

  /// 决定该条消息是否应纳入后续多轮对话请求上下文。
  ///
  /// - `user` / `system`：非空即纳入上下文。
  /// - `assistant`：仅 `completed` 或有实际内容的 `stopped` 消息纳入上下文；
  ///   `failed`、`pending`、`streaming` 或空白 `stopped` 消息自动剔除。
  bool get isIncludedInContext {
    if (!hasContent) {
      return false;
    }
    switch (role) {
      case MessageRole.system:
      case MessageRole.user:
        return true;
      case MessageRole.assistant:
        return status == MessageStatus.completed ||
            status == MessageStatus.stopped;
    }
  }

  /// 收到流式文本增量：`pending -> streaming` 或 `streaming -> streaming`。
  ChatMessage appendDelta(String delta, {DateTime? now}) {
    _assertAssistantRole('appendDelta');
    status.assertCanTransitionTo(
      MessageStatus.streaming,
      reason: 'only pending or streaming assistant messages can receive deltas',
    );
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: role,
      content: '$content$delta',
      status: MessageStatus.streaming,
      sequence: sequence,
      createdAt: createdAt,
      updatedAt: timestamp,
      error: null,
      retryCount: retryCount,
    );
  }

  /// 收到协议正常结束标志：`streaming -> completed`。
  ChatMessage markCompleted({DateTime? now}) {
    _assertAssistantRole('markCompleted');
    status.assertCanTransitionTo(
      MessageStatus.completed,
      reason: 'only streaming assistant messages can complete normally',
    );
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: role,
      content: content,
      status: MessageStatus.completed,
      sequence: sequence,
      createdAt: createdAt,
      updatedAt: timestamp,
      error: null,
      retryCount: retryCount,
    );
  }

  /// 用户手动停止或带内容强杀恢复：`pending | streaming -> stopped`。
  ChatMessage markStopped({ChatErrorInfo? reason, DateTime? now}) {
    _assertAssistantRole('markStopped');
    status.assertCanTransitionTo(
      MessageStatus.stopped,
      reason: 'only active assistant messages can be stopped',
    );
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: role,
      content: content,
      status: MessageStatus.stopped,
      sequence: sequence,
      createdAt: createdAt,
      updatedAt: timestamp,
      error: reason,
      retryCount: retryCount,
    );
  }

  /// 发生错误：`pending | streaming -> failed`，保留已接收的部分内容供查看。
  ChatMessage markFailed(ChatErrorInfo errorInfo, {DateTime? now}) {
    _assertAssistantRole('markFailed');
    status.assertCanTransitionTo(
      MessageStatus.failed,
      reason: 'only active assistant messages can transition to failed',
    );
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: role,
      content: content,
      status: MessageStatus.failed,
      sequence: sequence,
      createdAt: createdAt,
      updatedAt: timestamp,
      error: errorInfo,
      retryCount: retryCount,
    );
  }

  /// 原地重试/重新生成：`failed | stopped -> pending`，清空残缺内容与旧错误并递增重试次数。
  ChatMessage resetForRetry({DateTime? now}) {
    _assertAssistantRole('resetForRetry');
    status.assertCanTransitionTo(
      MessageStatus.pending,
      reason: 'only failed or stopped assistant messages can be retried',
    );
    final timestamp = (now ?? DateTime.now()).toUtc();
    return ChatMessage(
      id: id,
      role: role,
      content: '',
      status: MessageStatus.pending,
      sequence: sequence,
      createdAt: createdAt,
      updatedAt: timestamp,
      error: null,
      retryCount: retryCount + 1,
    );
  }

  /// App 冷启动异常恢复：将强杀遗留的 `pending` / `streaming` 消息收敛到安全状态。
  ///
  /// - 已有部分落盘内容：转为 `stopped`（保留已生成文本）。
  /// - 无任何有效内容：转为 `failed`（引导用户重试，避免出现空白气泡）。
  ChatMessage recoverFromCrash({DateTime? now}) {
    if (!isAssistant || !status.isActive) {
      return this;
    }
    if (hasContent) {
      return markStopped(
        reason: const ChatErrorInfo(
          type: ChatErrorType.appTerminated,
          message: '生成因应用关闭而中断',
        ),
        now: now,
      );
    }
    return markFailed(
      const ChatErrorInfo(
        type: ChatErrorType.appTerminated,
        message: '上次生成意外中断，请点击重试',
      ),
      now: now,
    );
  }

  void _assertAssistantRole(String action) {
    if (role != MessageRole.assistant) {
      throw StateError(
        'Cannot execute $action on a ${role.wireValue} message (id: $id)',
      );
    }
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ChatMessage &&
            other.id == id &&
            other.role == role &&
            other.content == content &&
            other.status == status &&
            other.sequence == sequence &&
            other.createdAt == createdAt &&
            other.updatedAt == updatedAt &&
            other.error == error &&
            other.retryCount == retryCount);
  }

  @override
  int get hashCode => Object.hash(
    id,
    role,
    content,
    status,
    sequence,
    createdAt,
    updatedAt,
    error,
    retryCount,
  );

  @override
  String toString() {
    return 'ChatMessage(id: $id, role: ${role.wireValue}, '
        'status: ${status.wireValue}, seq: $sequence, '
        'len: ${content.length}, retry: $retryCount)';
  }
}

import 'package:flutter/foundation.dart';

import '../../domain/models/chat_message.dart';

/// 聊天页面核心状态（不可变）。
@immutable
class ChatState {
  const ChatState({
    this.messages = const <ChatMessage>[],
    this.isInitializing = true,
    this.isGenerating = false,
    this.activeMessageId,
    this.globalError,
  });

  /// 当前会话的有序消息列表。
  final List<ChatMessage> messages;

  /// 是否正在冷启动加载/恢复历史记录。
  final bool isInitializing;

  /// 是否存在正在进行的生成请求（含提交落盘瞬间与流式接收期，用于并发互斥）。
  final bool isGenerating;

  /// 当前活跃（`pending` / `streaming`）AI 消息的 ID。
  final String? activeMessageId;

  /// 全局级错误提示（如本地数据库初始化异常）。
  final String? globalError;

  /// 当前是否允许发起新发送或重试。
  bool get canSubmit => !isInitializing && !isGenerating;

  /// 判断某条消息当前是否允许触发重试/重新生成。
  bool canRetryMessage(ChatMessage message) {
    return canSubmit && message.isAssistant && message.status.canResetToPending;
  }

  ChatState copyWith({
    List<ChatMessage>? messages,
    bool? isInitializing,
    bool? isGenerating,
    Object? activeMessageId = _sentinel,
    Object? globalError = _sentinel,
  }) {
    return ChatState(
      messages: messages ?? this.messages,
      isInitializing: isInitializing ?? this.isInitializing,
      isGenerating: isGenerating ?? this.isGenerating,
      activeMessageId: identical(activeMessageId, _sentinel)
          ? this.activeMessageId
          : activeMessageId as String?,
      globalError: identical(globalError, _sentinel)
          ? this.globalError
          : globalError as String?,
    );
  }

  static const Object _sentinel = Object();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ChatState &&
            listEquals(other.messages, messages) &&
            other.isInitializing == isInitializing &&
            other.isGenerating == isGenerating &&
            other.activeMessageId == activeMessageId &&
            other.globalError == globalError);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(messages),
    isInitializing,
    isGenerating,
    activeMessageId,
    globalError,
  );
}

/// 流式节流时间窗口配置（支持在单元测试中注入短间隔验证节流行为）。
@immutable
class ChatTimingConfig {
  const ChatTimingConfig({
    this.uiFlushInterval = const Duration(milliseconds: 32),
    this.persistThrottleInterval = const Duration(milliseconds: 400),
  });

  /// UI 状态刷新合并窗口，避免高频 token 引发逐字整帧重绘。
  final Duration uiFlushInterval;

  /// 磁盘持久化节流窗口，避免每来一个字就写一次 SQLite。
  final Duration persistThrottleInterval;
}

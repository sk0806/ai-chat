/// 尝试执行非法消息状态流转时抛出的异常。
class InvalidMessageStatusTransitionException implements Exception {
  const InvalidMessageStatusTransitionException({
    required this.from,
    required this.to,
    this.reason,
  });

  final MessageStatus from;
  final MessageStatus to;
  final String? reason;

  @override
  String toString() {
    final suffix = reason == null ? '' : ' ($reason)';
    return 'InvalidMessageStatusTransitionException: '
        'cannot transition from ${from.wireValue} to ${to.wireValue}$suffix';
  }
}

/// 消息生命周期状态枚举与合法状态机流转约束。
///
/// 合法流转矩阵：
/// - `pending`   -> `streaming` | `stopped` | `failed`
/// - `streaming` -> `streaming` | `completed` | `stopped` | `failed`
/// - `completed` -> (严格终态，禁止流转)
/// - `stopped`   -> `pending` (仅允许主动重新生成)
/// - `failed`    -> `pending` (仅允许原地重试)
enum MessageStatus {
  /// 请求已发出，尚未收到首个有效 token。
  pending('pending'),

  /// 已收到首个有效 token，正在增量接收内容。
  streaming('streaming'),

  /// 已收到协议正常结束标志并完成落盘（严格终态）。
  completed('completed'),

  /// 用户主动停止，或生成中途应用被强杀且已有部分落盘内容。
  stopped('stopped'),

  /// 请求失败（网络异常、超时、非 2xx、SSE 解析失败或强杀无内容）。
  failed('failed');

  const MessageStatus(this.wireValue);

  final String wireValue;

  /// 是否处于活跃生成中（用于发送互斥与冷启动恢复检测）。
  bool get isActive => this == pending || this == streaming;

  /// 是否处于非活跃/结束态。
  bool get isFinished => !isActive;

  /// 是否允许直接触发失败重试。
  bool get canRetry => this == failed;

  /// 是否允许原地重置为 `pending` 重新生成。
  bool get canResetToPending => this == failed || this == stopped;

  /// 返回当前状态允许流转的目标状态集合。
  Set<MessageStatus> get allowedNextStatuses {
    switch (this) {
      case MessageStatus.pending:
        return const {
          MessageStatus.streaming,
          MessageStatus.stopped,
          MessageStatus.failed,
        };
      case MessageStatus.streaming:
        return const {
          MessageStatus.streaming,
          MessageStatus.completed,
          MessageStatus.stopped,
          MessageStatus.failed,
        };
      case MessageStatus.completed:
        return const {};
      case MessageStatus.stopped:
        return const {MessageStatus.pending};
      case MessageStatus.failed:
        return const {MessageStatus.pending};
    }
  }

  /// 校验从当前状态流转到 [target] 是否合法。
  bool canTransitionTo(MessageStatus target) {
    return allowedNextStatuses.contains(target);
  }

  /// 强制断言状态流转合法，不合法则抛出 [InvalidMessageStatusTransitionException]。
  void assertCanTransitionTo(MessageStatus target, {String? reason}) {
    if (!canTransitionTo(target)) {
      throw InvalidMessageStatusTransitionException(
        from: this,
        to: target,
        reason: reason,
      );
    }
  }

  static MessageStatus fromWireValue(String value) {
    return MessageStatus.values.firstWhere(
      (status) => status.wireValue == value,
      orElse: () => throw ArgumentError.value(
        value,
        'value',
        'Unsupported MessageStatus wire value',
      ),
    );
  }
}

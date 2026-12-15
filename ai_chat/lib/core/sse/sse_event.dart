import 'package:flutter/foundation.dart';

/// 标准 Server-Sent Events (SSE) 帧模型。
@immutable
class SseEvent {
  const SseEvent({
    required this.data,
    this.event,
    this.id,
    this.retry,
  });

  final String data;
  final String? event;
  final String? id;
  final int? retry;

  bool get isDoneSignal => data.trim() == '[DONE]';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SseEvent &&
            other.data == data &&
            other.event == event &&
            other.id == id &&
            other.retry == retry);
  }

  @override
  int get hashCode => Object.hash(data, event, id, retry);

  @override
  String toString() {
    return 'SseEvent(event: $event, id: $id, retry: $retry, '
        'dataLen: ${data.length})';
  }
}

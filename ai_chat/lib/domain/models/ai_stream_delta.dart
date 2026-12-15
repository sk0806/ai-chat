import 'package:flutter/foundation.dart';

/// 协议无关的单次流式增量事件模型。
///
/// OpenAI 兼容协议、Anthropic、Gemini 等适配器均应将各自 SSE 帧映射为本模型，
/// 供上层仓库与 ViewModel 统一消费。
@immutable
class AiStreamDelta {
  const AiStreamDelta({
    this.textDelta = '',
    this.finishReason,
    this.isDone = false,
  });

  const AiStreamDelta.done({this.finishReason})
    : textDelta = '',
      isDone = true;

  final String textDelta;
  final String? finishReason;
  final bool isDone;

  bool get hasText => textDelta.isNotEmpty;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is AiStreamDelta &&
            other.textDelta == textDelta &&
            other.finishReason == finishReason &&
            other.isDone == isDone);
  }

  @override
  int get hashCode => Object.hash(textDelta, finishReason, isDone);

  @override
  String toString() {
    return 'AiStreamDelta(textLen: ${textDelta.length}, '
        'finishReason: $finishReason, isDone: $isDone)';
  }
}

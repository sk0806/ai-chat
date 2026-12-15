import 'dart:async';
import 'dart:convert';

import '../error/chat_error_type.dart';
import '../error/chat_exception.dart';
import 'sse_event.dart';

/// 将原始 HTTP 字节流（`Stream<List<int>>`）可靠转换为 [SseEvent] 流。
///
/// 处理管线：
/// 1. `Utf8Decoder(allowMalformed: false)`：有状态流式解码，自动缓存末尾不完整的多字节
///    UTF-8 序列（中文 3 字节 / Emoji 4 字节跨 TCP chunk 截断不乱码）。
/// 2. `LineSplitter`：有状态流式行切分，兼容 `\r\n` / `\n` / `\r`，解决 TCP 粘包与半包。
/// 3. SSE 帧状态机：忽略 `:` 注释心跳行，聚合多行 `data:`，遇空行派发完整 [SseEvent]，
///    流结束时 flush 缓冲残留事件。
class SseByteStreamTransformer extends StreamTransformerBase<List<int>, SseEvent> {
  const SseByteStreamTransformer();

  @override
  Stream<SseEvent> bind(Stream<List<int>> stream) {
    return Stream<SseEvent>.eventTransformed(
      stream
          .transform(const Utf8Decoder(allowMalformed: false))
          .transform(const LineSplitter()),
      (sink) => _SseLineEventSink(sink),
    );
  }
}

class _SseLineEventSink implements EventSink<String> {
  _SseLineEventSink(this._outputSink);

  final EventSink<SseEvent> _outputSink;

  final List<String> _dataLines = <String>[];
  String? _eventType;
  String? _eventId;
  int? _retryMs;

  @override
  void add(String line) {
    // 兼容部分网关在 UTF-8 流开头注入的 BOM
    final normalizedLine = line.startsWith('\uFEFF') ? line.substring(1) : line;

    // 空行代表当前 SSE 事件帧结束，触发派发
    if (normalizedLine.isEmpty) {
      _dispatchIfNeeded();
      return;
    }

    // `:` 开头属于 SSE 注释/心跳保活行，规范要求忽略
    if (normalizedLine.startsWith(':')) {
      return;
    }

    final colonIndex = normalizedLine.indexOf(':');
    final String field;
    String value;

    if (colonIndex == -1) {
      field = normalizedLine;
      value = '';
    } else {
      field = normalizedLine.substring(0, colonIndex);
      value = normalizedLine.substring(colonIndex + 1);
      // WHATWG SSE 规范：仅剥离冒号后的单个可选前导空格
      if (value.startsWith(' ')) {
        value = value.substring(1);
      }
    }

    switch (field) {
      case 'data':
        _dataLines.add(value);
      case 'event':
        _eventType = value;
      case 'id':
        if (!value.contains('\u0000')) {
          _eventId = value;
        }
      case 'retry':
        final parsed = int.tryParse(value);
        if (parsed != null && parsed >= 0) {
          _retryMs = parsed;
        }
      default:
        // 规范要求忽略未识别字段
        break;
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (error is FormatException) {
      _outputSink.addError(
        ChatException(
          type: ChatErrorType.sseParse,
          message: 'SSE 流字节解码失败（非法 UTF-8 序列）',
          cause: error,
        ),
        stackTrace,
      );
      return;
    }
    _outputSink.addError(error, stackTrace);
  }

  @override
  void close() {
    // 流关闭前 flush 最后一条尚未以空行结束的缓冲帧
    _dispatchIfNeeded();
    _outputSink.close();
  }

  void _dispatchIfNeeded() {
    if (_dataLines.isEmpty) {
      _resetMetadata();
      return;
    }

    final event = SseEvent(
      data: _dataLines.join('\n'),
      event: _eventType,
      id: _eventId,
      retry: _retryMs,
    );
    _dataLines.clear();
    _resetMetadata();
    _outputSink.add(event);
  }

  void _resetMetadata() {
    _eventType = null;
    _eventId = null;
    _retryMs = null;
  }
}

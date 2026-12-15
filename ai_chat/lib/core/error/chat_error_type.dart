import 'package:flutter/foundation.dart';

/// 聊天链路中可区分的错误类型，用于驱动 UI 提示与重试策略。
enum ChatErrorType {
  /// 网络不可达、DNS 失败、连接重置或流式传输中途断流。
  network('network'),

  /// 建立 TCP/TLS 连接超时。
  connectTimeout('connect_timeout'),

  /// 等待响应头或流式块间读取超时。
  readTimeout('read_timeout'),

  /// 服务端返回非 2xx HTTP 状态码（如 401/429/500）。
  httpStatus('http_status'),

  /// SSE 帧格式非法或 JSON 解析失败。
  sseParse('sse_parse'),

  /// 流正常结束但未收到任何有效内容。
  emptyResponse('empty_response'),

  /// 流式生成中途应用被强杀，冷启动恢复时标记。
  appTerminated('app_terminated'),

  /// 用户主动取消生成。
  cancelled('cancelled'),

  /// 未归类异常。
  unknown('unknown');

  const ChatErrorType(this.wireValue);

  final String wireValue;

  static ChatErrorType fromWireValue(String? value) {
    if (value == null || value.isEmpty) {
      return ChatErrorType.unknown;
    }
    return ChatErrorType.values.firstWhere(
      (type) => type.wireValue == value,
      orElse: () => ChatErrorType.unknown,
    );
  }
}

/// 持久化在消息上的结构化错误信息。
@immutable
class ChatErrorInfo {
  const ChatErrorInfo({
    required this.type,
    required this.message,
    this.httpStatusCode,
    this.rawCode,
  });

  final ChatErrorType type;
  final String message;
  final int? httpStatusCode;
  final String? rawCode;

  Map<String, Object?> toMap() => {
    'type': type.wireValue,
    'message': message,
    'httpStatusCode': httpStatusCode,
    'rawCode': rawCode,
  };

  factory ChatErrorInfo.fromMap(Map<String, Object?> map) {
    return ChatErrorInfo(
      type: ChatErrorType.fromWireValue(map['type'] as String?),
      message: (map['message'] as String?) ?? '未知错误',
      httpStatusCode: map['httpStatusCode'] as int?,
      rawCode: map['rawCode'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ChatErrorInfo &&
            other.type == type &&
            other.message == message &&
            other.httpStatusCode == httpStatusCode &&
            other.rawCode == rawCode);
  }

  @override
  int get hashCode => Object.hash(type, message, httpStatusCode, rawCode);

  @override
  String toString() {
    return 'ChatErrorInfo(type: ${type.wireValue}, '
        'httpStatusCode: $httpStatusCode, rawCode: $rawCode, message: $message)';
  }
}

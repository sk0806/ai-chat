import 'chat_error_type.dart';

/// 聊天数据链路（网络、SSE 解析、协议适配）统一抛出的业务异常。
class ChatException implements Exception {
  const ChatException({
    required this.type,
    required this.message,
    this.httpStatusCode,
    this.rawCode,
    this.cause,
  });

  final ChatErrorType type;
  final String message;
  final int? httpStatusCode;
  final String? rawCode;
  final Object? cause;

  ChatErrorInfo toErrorInfo() {
    return ChatErrorInfo(
      type: type,
      message: message,
      httpStatusCode: httpStatusCode,
      rawCode: rawCode,
    );
  }

  @override
  String toString() {
    return 'ChatException(type: ${type.wireValue}, '
        'httpStatusCode: $httpStatusCode, message: $message)';
  }
}

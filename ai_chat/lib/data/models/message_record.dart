import '../../core/error/chat_error_type.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/message_role.dart';
import '../../domain/models/message_status.dart';

/// SQLite `messages` 表行记录与领域模型 [ChatMessage] 的映射转换器。
class MessageRecordMapper {
  const MessageRecordMapper._();

  static Map<String, Object?> toRow(ChatMessage message) {
    final error = message.error;
    return <String, Object?>{
      'id': message.id,
      'role': message.role.wireValue,
      'content': message.content,
      'status': message.status.wireValue,
      'error_type': error?.type.wireValue,
      'error_message': error?.message,
      'error_http_status': error?.httpStatusCode,
      'error_raw_code': error?.rawCode,
      'sequence': message.sequence,
      'created_at': message.createdAt.toUtc().millisecondsSinceEpoch,
      'updated_at': message.updatedAt.toUtc().millisecondsSinceEpoch,
      'retry_count': message.retryCount,
    };
  }

  static ChatMessage fromRow(Map<String, Object?> row) {
    final errorTypeRaw = row['error_type'] as String?;
    final errorMessage = row['error_message'] as String?;

    ChatErrorInfo? error;
    if (errorTypeRaw != null || errorMessage != null) {
      error = ChatErrorInfo(
        type: ChatErrorType.fromWireValue(errorTypeRaw),
        message: errorMessage ?? '未知错误',
        httpStatusCode: row['error_http_status'] as int?,
        rawCode: row['error_raw_code'] as String?,
      );
    }

    return ChatMessage(
      id: row['id']! as String,
      role: MessageRole.fromWireValue(row['role']! as String),
      content: row['content']! as String,
      status: MessageStatus.fromWireValue(row['status']! as String),
      sequence: row['sequence']! as int,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row['created_at']! as int,
        isUtc: true,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        row['updated_at']! as int,
        isUtc: true,
      ),
      error: error,
      retryCount: (row['retry_count'] as int?) ?? 0,
    );
  }
}

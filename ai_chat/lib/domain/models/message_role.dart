/// 对话消息角色枚举，直接对齐主流大模型协议角色命名。
enum MessageRole {
  system('system'),
  user('user'),
  assistant('assistant');

  const MessageRole(this.wireValue);

  final String wireValue;

  static MessageRole fromWireValue(String value) {
    return MessageRole.values.firstWhere(
      (role) => role.wireValue == value,
      orElse: () => throw ArgumentError.value(
        value,
        'value',
        'Unsupported MessageRole wire value',
      ),
    );
  }
}

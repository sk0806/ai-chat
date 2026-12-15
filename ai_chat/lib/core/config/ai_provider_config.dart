import 'package:flutter/foundation.dart';

/// AI 协议模式枚举，便于后续扩展其他主流大模型协议。
enum AiProviderMode {
  /// 默认本地 Mock SSE 服务（兼容 OpenAI Chat Completions SSE 协议）。
  mockSse('mock_sse'),

  /// 真实 OpenAI 兼容接口（如火山方舟 / OpenAI / DeepSeek 等）。
  openAiCompatible('openai_compatible');

  const AiProviderMode(this.wireValue);

  final String wireValue;

  static AiProviderMode fromWireValue(String? value) {
    return AiProviderMode.values.firstWhere(
      (mode) => mode.wireValue == value,
      orElse: () => AiProviderMode.mockSse,
    );
  }
}

/// 接口连接配置。
///
/// 不在代码中硬编码任何真实 API Key；默认模式为本地 Mock SSE，
/// 真实接口凭证通过 `--dart-define` 或运行期安全存储注入。
@immutable
class AiProviderConfig {
  const AiProviderConfig({
    required this.mode,
    required this.baseUrl,
    required this.model,
    this.apiKey = '',
    this.connectTimeout = const Duration(seconds: 15),
    this.readTimeout = const Duration(seconds: 30),
  });

  /// 本地 Mock SSE 默认模型名（与 mock_server 服务保持一致）。
  static const String defaultMockModel = 'ai-chat-mock-sse';

  /// 默认本地 Mock SSE 配置（iOS 模拟器可用 127.0.0.1，Android 模拟器可用 10.0.2.2）。
  factory AiProviderConfig.defaultMock({
    String baseUrl = const String.fromEnvironment(
      'MOCK_SSE_BASE_URL',
      defaultValue: 'http://127.0.0.1:8787/v1',
    ),
    String model = defaultMockModel,
  }) {
    return AiProviderConfig(
      mode: AiProviderMode.mockSse,
      baseUrl: baseUrl,
      model: model,
      apiKey: '',
    );
  }

  /// OpenAI 兼容接口默认空配置（不预设写死的地址、模型或密钥，仅读取构建期注入值）。
  factory AiProviderConfig.defaultOpenAiCompatible() {
    return const AiProviderConfig(
      mode: AiProviderMode.openAiCompatible,
      baseUrl: String.fromEnvironment('AI_BASE_URL', defaultValue: ''),
      model: String.fromEnvironment('AI_MODEL', defaultValue: ''),
      apiKey: String.fromEnvironment('AI_API_KEY', defaultValue: ''),
    );
  }

  /// 从构建期 `--dart-define` 读取当前激活模式对应配置（不写死真实密钥）。
  factory AiProviderConfig.fromEnvironment() {
    const rawMode = String.fromEnvironment(
      'AI_PROVIDER_MODE',
      defaultValue: 'mock_sse',
    );
    final mode = AiProviderMode.fromWireValue(rawMode);
    if (mode == AiProviderMode.mockSse) {
      return AiProviderConfig.defaultMock();
    }
    return AiProviderConfig.defaultOpenAiCompatible();
  }

  final AiProviderMode mode;
  final String baseUrl;
  final String model;
  final String apiKey;
  final Duration connectTimeout;
  final Duration readTimeout;

  bool get isMock => mode == AiProviderMode.mockSse;

  AiProviderConfig copyWith({
    AiProviderMode? mode,
    String? baseUrl,
    String? model,
    String? apiKey,
    Duration? connectTimeout,
    Duration? readTimeout,
  }) {
    return AiProviderConfig(
      mode: mode ?? this.mode,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      apiKey: apiKey ?? this.apiKey,
      connectTimeout: connectTimeout ?? this.connectTimeout,
      readTimeout: readTimeout ?? this.readTimeout,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is AiProviderConfig &&
            other.mode == mode &&
            other.baseUrl == baseUrl &&
            other.model == model &&
            other.apiKey == apiKey &&
            other.connectTimeout == connectTimeout &&
            other.readTimeout == readTimeout);
  }

  @override
  int get hashCode =>
      Object.hash(mode, baseUrl, model, apiKey, connectTimeout, readTimeout);
}

/// 按数据源模式独立保存的完整配置集合，避免切换模式时覆盖或清空另一模式已保存的参数。
@immutable
class AiProviderSettings {
  const AiProviderSettings({
    required this.activeMode,
    required this.mockConfig,
    required this.openAiConfig,
  });

  factory AiProviderSettings.fromEnvironment() {
    const rawMode = String.fromEnvironment(
      'AI_PROVIDER_MODE',
      defaultValue: 'mock_sse',
    );
    return AiProviderSettings(
      activeMode: AiProviderMode.fromWireValue(rawMode),
      mockConfig: AiProviderConfig.defaultMock(),
      openAiConfig: AiProviderConfig.defaultOpenAiCompatible(),
    );
  }

  final AiProviderMode activeMode;
  final AiProviderConfig mockConfig;
  final AiProviderConfig openAiConfig;

  /// 当前生效的数据源配置。
  AiProviderConfig get activeConfig =>
      activeMode == AiProviderMode.mockSse ? mockConfig : openAiConfig;

  AiProviderConfig configFor(AiProviderMode mode) =>
      mode == AiProviderMode.mockSse ? mockConfig : openAiConfig;

  AiProviderSettings copyWith({
    AiProviderMode? activeMode,
    AiProviderConfig? mockConfig,
    AiProviderConfig? openAiConfig,
  }) {
    return AiProviderSettings(
      activeMode: activeMode ?? this.activeMode,
      mockConfig: mockConfig ?? this.mockConfig,
      openAiConfig: openAiConfig ?? this.openAiConfig,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is AiProviderSettings &&
            other.activeMode == activeMode &&
            other.mockConfig == mockConfig &&
            other.openAiConfig == openAiConfig);
  }

  @override
  int get hashCode => Object.hash(activeMode, mockConfig, openAiConfig);
}

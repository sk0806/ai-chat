import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../config/ai_provider_config.dart';

/// 接口参数与 API Key 安全存储（基于 iOS Keychain / Android Keystore）。
///
/// 将「本地 Mock SSE」与「OpenAI 兼容接口」参数分命名空间独立持久化，
/// 确保切换数据源模式时不会覆盖或清空另一模式已保存的配置。
class SecureConfigStorage {
  SecureConfigStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const String _keyMode = 'ai_chat.provider.mode';

  // 分模式独立存储键
  static const String _keyMockBaseUrl = 'ai_chat.provider.mock.base_url';
  static const String _keyMockModel = 'ai_chat.provider.mock.model';
  static const String _keyOpenAiBaseUrl = 'ai_chat.provider.openai.base_url';
  static const String _keyOpenAiModel = 'ai_chat.provider.openai.model';
  static const String _keyOpenAiApiKey = 'ai_chat.provider.openai.api_key';

  // 兼容旧版单组存储键（首次读取平滑迁移）
  static const String _legacyBaseUrl = 'ai_chat.provider.base_url';
  static const String _legacyModel = 'ai_chat.provider.model';
  static const String _legacyApiKey = 'ai_chat.provider.api_key';

  /// 加载完整的多模式配置集合。
  Future<AiProviderSettings> loadSettings() async {
    final fallback = AiProviderSettings.fromEnvironment();
    final savedModeRaw = await _storage.read(key: _keyMode);
    if (savedModeRaw == null) {
      return fallback;
    }

    final activeMode = AiProviderMode.fromWireValue(savedModeRaw);

    final savedMockBaseUrl = await _storage.read(key: _keyMockBaseUrl);
    final savedMockModel = await _storage.read(key: _keyMockModel);
    final savedOpenAiBaseUrl = await _storage.read(key: _keyOpenAiBaseUrl);
    final savedOpenAiModel = await _storage.read(key: _keyOpenAiModel);
    final savedOpenAiApiKey = await _storage.read(key: _keyOpenAiApiKey);

    // 若新版分模式键均未写入，则兼容迁移旧版单组键
    final hasScopedData =
        savedMockBaseUrl != null ||
        savedMockModel != null ||
        savedOpenAiBaseUrl != null ||
        savedOpenAiModel != null ||
        savedOpenAiApiKey != null;

    var mockConfig = fallback.mockConfig;
    var openAiConfig = fallback.openAiConfig;

    if (hasScopedData) {
      mockConfig = mockConfig.copyWith(
        baseUrl: (savedMockBaseUrl != null && savedMockBaseUrl.isNotEmpty)
            ? savedMockBaseUrl
            : mockConfig.baseUrl,
        model: (savedMockModel != null && savedMockModel.isNotEmpty)
            ? savedMockModel
            : mockConfig.model,
        apiKey: '',
      );
      openAiConfig = openAiConfig.copyWith(
        baseUrl: savedOpenAiBaseUrl ?? openAiConfig.baseUrl,
        model: savedOpenAiModel ?? openAiConfig.model,
        apiKey: savedOpenAiApiKey ?? openAiConfig.apiKey,
      );
    } else {
      final legacyBaseUrl = await _storage.read(key: _legacyBaseUrl);
      final legacyModel = await _storage.read(key: _legacyModel);
      final legacyApiKey = await _storage.read(key: _legacyApiKey);
      if (activeMode == AiProviderMode.mockSse) {
        mockConfig = mockConfig.copyWith(
          baseUrl: (legacyBaseUrl != null && legacyBaseUrl.isNotEmpty)
              ? legacyBaseUrl
              : mockConfig.baseUrl,
          model: (legacyModel != null && legacyModel.isNotEmpty)
              ? legacyModel
              : mockConfig.model,
          apiKey: '',
        );
      } else {
        openAiConfig = openAiConfig.copyWith(
          baseUrl: legacyBaseUrl ?? openAiConfig.baseUrl,
          model: legacyModel ?? openAiConfig.model,
          apiKey: legacyApiKey ?? openAiConfig.apiKey,
        );
      }
    }

    return AiProviderSettings(
      activeMode: activeMode,
      mockConfig: mockConfig,
      openAiConfig: openAiConfig,
    );
  }

  /// 持久化完整的多模式配置集合。
  Future<void> saveSettings(AiProviderSettings settings) async {
    await _storage.write(key: _keyMode, value: settings.activeMode.wireValue);
    await _storage.write(
      key: _keyMockBaseUrl,
      value: settings.mockConfig.baseUrl,
    );
    await _storage.write(
      key: _keyMockModel,
      value: settings.mockConfig.model,
    );
    await _storage.write(
      key: _keyOpenAiBaseUrl,
      value: settings.openAiConfig.baseUrl,
    );
    await _storage.write(
      key: _keyOpenAiModel,
      value: settings.openAiConfig.model,
    );
    await _storage.write(
      key: _keyOpenAiApiKey,
      value: settings.openAiConfig.apiKey,
    );
  }

  /// 兼容接口：读取当前激活模式的配置。
  Future<AiProviderConfig> loadConfig() async {
    final settings = await loadSettings();
    return settings.activeConfig;
  }

  Future<void> clearConfig() async {
    await _storage.delete(key: _keyMode);
    await _storage.delete(key: _keyMockBaseUrl);
    await _storage.delete(key: _keyMockModel);
    await _storage.delete(key: _keyOpenAiBaseUrl);
    await _storage.delete(key: _keyOpenAiModel);
    await _storage.delete(key: _keyOpenAiApiKey);
    await _storage.delete(key: _legacyBaseUrl);
    await _storage.delete(key: _legacyModel);
    await _storage.delete(key: _legacyApiKey);
  }
}

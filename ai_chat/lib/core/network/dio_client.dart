import 'package:dio/dio.dart';

/// 构造统一配置的 [Dio] 实例。
///
/// 不在全局写死任何业务 BaseURL 或 API Key，单次请求根据当前配置动态注入，
/// 便于在本地 Mock SSE 与真实接口之间即时切换。
Dio createChatDio({
  Duration connectTimeout = const Duration(seconds: 15),
  Duration receiveTimeout = const Duration(seconds: 30),
  HttpClientAdapter? httpClientAdapter,
}) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: connectTimeout,
      sendTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      headers: const <String, Object>{
        'Accept': 'text/event-stream',
        'Content-Type': 'application/json; charset=utf-8',
      },
    ),
  );

  if (httpClientAdapter != null) {
    dio.httpClientAdapter = httpClientAdapter;
  }

  return dio;
}

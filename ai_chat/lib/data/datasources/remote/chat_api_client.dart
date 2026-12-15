import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../../core/config/ai_provider_config.dart';
import '../../../core/error/chat_error_type.dart';
import '../../../core/error/chat_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/sse/sse_event.dart';
import '../../../core/sse/sse_transformer.dart';
import '../../../domain/models/ai_stream_delta.dart';
import '../../../domain/models/chat_message.dart';

/// 协议无关的 AI 流式对话客户端抽象。
///
/// 当前默认提供 OpenAI 兼容协议实现（适配火山方舟、OpenAI 及本地 Mock SSE），
/// 后续扩展 Anthropic、Gemini 等协议时仅需新增实现类。
abstract class ChatApiClient {
  /// 发起流式对话请求并返回协议无关的 [AiStreamDelta] 流。
  ///
  /// 取消方式：
  /// 1. 触发传入的 [cancelToken.cancel()]（立即中断底层 HTTP 流并抛出 `ChatErrorType.cancelled`）；
  /// 2. 直接取消返回流的 `StreamSubscription`（静默中断底层 HTTP 流并释放所有资源）。
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    CancelToken? cancelToken,
  });

  /// 释放底层 HTTP 客户端连接池资源。
  void close({bool force = false}) {}
}

/// OpenAI Chat Completions 兼容协议流式客户端（兼容火山方舟与本地 Mock SSE）。
class OpenAiCompatibleChatApiClient implements ChatApiClient {
  OpenAiCompatibleChatApiClient({Dio? dio}) : _dio = dio ?? createChatDio();

  final Dio _dio;

  static const int _maxErrorBodyBytes = 16 * 1024;
  static const Duration _errorBodyReadTimeout = Duration(seconds: 5);

  @override
  void close({bool force = false}) {
    _dio.close(force: force);
  }

  @override
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    CancelToken? cancelToken,
  }) {
    late final StreamController<AiStreamDelta> controller;
    final internalCancelToken = CancelToken();
    StreamSubscription<SseEvent>? sseSubscription;

    var cancelledByUser = false;
    var disposed = false;
    var finished = false;
    String? lastFinishReason;

    Future<void> abortUnderlying(String reason) async {
      if (!internalCancelToken.isCancelled) {
        internalCancelToken.cancel(reason);
      }
      final sub = sseSubscription;
      sseSubscription = null;
      if (sub != null) {
        await sub.cancel();
      }
    }

    void emitErrorAndClose(ChatException exception, [StackTrace? stackTrace]) {
      if (disposed || finished || controller.isClosed) {
        return;
      }
      finished = true;
      unawaited(abortUnderlying('stream_failed_${exception.type.wireValue}'));
      controller.addError(exception, stackTrace);
      unawaited(controller.close());
    }

    void emitDoneAndClose({String? finishReason}) {
      if (disposed || finished || controller.isClosed) {
        return;
      }
      finished = true;
      controller.add(AiStreamDelta.done(finishReason: finishReason));
      unawaited(abortUnderlying('stream_completed'));
      unawaited(controller.close());
    }

    void handleExternalCancel() {
      if (cancelledByUser || disposed || finished) {
        return;
      }
      cancelledByUser = true;
      unawaited(abortUnderlying('user_cancelled'));
      if (!controller.isClosed) {
        finished = true;
        controller.addError(
          const ChatException(
            type: ChatErrorType.cancelled,
            message: '已停止生成',
          ),
        );
        unawaited(controller.close());
      }
    }

    if (cancelToken != null) {
      if (cancelToken.isCancelled) {
        cancelledByUser = true;
      } else {
        cancelToken.whenCancel.then((_) => handleExternalCancel());
      }
    }

    Future<void> startRequest() async {
      if (cancelledByUser || disposed) {
        handleExternalCancel();
        return;
      }

      final String endpoint;
      final String model;
      try {
        endpoint = resolveCompletionsEndpoint(config.baseUrl);
        model = config.model.trim();
        if (model.isEmpty) {
          throw const ChatException(
            type: ChatErrorType.unknown,
            message: '模型名称（Model / Endpoint ID）不能为空，请在右上角接口配置中填写',
          );
        }
      } on ChatException catch (error, stackTrace) {
        emitErrorAndClose(error, stackTrace);
        return;
      } catch (error, stackTrace) {
        emitErrorAndClose(_mapGenericError(error), stackTrace);
        return;
      }

      final headers = <String, Object>{
        'Accept': 'text/event-stream',
        'Content-Type': 'application/json; charset=utf-8',
      };
      if (config.apiKey.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${config.apiKey.trim()}';
      }

      final requestPayload = <String, Object>{
        'model': model,
        'stream': true,
        'messages': contextMessages
            .where((msg) => msg.isIncludedInContext)
            .map(
              (msg) => <String, String>{
                'role': msg.role.wireValue,
                'content': msg.content,
              },
            )
            .toList(growable: false),
      };

      Response<ResponseBody> response;
      try {
        response = await _dio.post<ResponseBody>(
          endpoint,
          data: requestPayload,
          cancelToken: internalCancelToken,
          options: Options(
            headers: headers,
            responseType: ResponseType.stream,
            sendTimeout: config.connectTimeout,
            receiveTimeout: config.readTimeout,
            validateStatus: (status) =>
                status != null && status >= 200 && status < 300,
          ),
        );
      } on DioException catch (error, stackTrace) {
        if (cancelledByUser || disposed) {
          handleExternalCancel();
          return;
        }
        final mapped = await _mapDioException(error);
        emitErrorAndClose(mapped, stackTrace);
        return;
      } catch (error, stackTrace) {
        if (cancelledByUser || disposed) {
          handleExternalCancel();
          return;
        }
        emitErrorAndClose(_mapGenericError(error), stackTrace);
        return;
      }

      if (cancelledByUser || disposed) {
        // 若在拿到响应头瞬间被取消，主动退订响应流以确保底层 Socket 立即释放
        final bodyStream = response.data?.stream;
        if (bodyStream != null) {
          unawaited(bodyStream.listen((_) {}, onError: (_, _) {}).cancel());
        }
        unawaited(abortUnderlying('cancelled_after_headers'));
        handleExternalCancel();
        return;
      }

      final responseBody = response.data;
      if (responseBody == null) {
        emitErrorAndClose(
          const ChatException(
            type: ChatErrorType.emptyResponse,
            message: '服务端未返回有效响应流',
          ),
        );
        return;
      }

      final sseStream = responseBody.stream
          .cast<List<int>>()
          .transform(const SseByteStreamTransformer())
          .timeout(config.readTimeout);

      sseSubscription = sseStream.listen(
        (event) {
          if (cancelledByUser || disposed || finished) {
            return;
          }

          if (event.isDoneSignal) {
            emitDoneAndClose(finishReason: lastFinishReason);
            return;
          }

          try {
            final delta = _parseOpenAiEvent(event);
            if (delta == null) {
              return;
            }
            if (delta.finishReason != null && delta.finishReason!.isNotEmpty) {
              lastFinishReason = delta.finishReason;
            }
            if (delta.hasText && !cancelledByUser && !disposed && !finished) {
              controller.add(delta);
            }
          } on ChatException catch (parseError, stackTrace) {
            emitErrorAndClose(parseError, stackTrace);
          } catch (error, stackTrace) {
            emitErrorAndClose(
              ChatException(
                type: ChatErrorType.sseParse,
                message: 'SSE 数据解析失败：$error',
                cause: error,
              ),
              stackTrace,
            );
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (cancelledByUser || disposed || finished) {
            return;
          }
          if (error is ChatException) {
            emitErrorAndClose(error, stackTrace);
            return;
          }
          if (error is TimeoutException) {
            emitErrorAndClose(
              ChatException(
                type: ChatErrorType.readTimeout,
                message: '流式读取超时，服务端长时间未推送新内容',
                cause: error,
              ),
              stackTrace,
            );
            return;
          }
          if (error is DioException) {
            unawaited(
              _mapDioException(error).then(
                (mapped) => emitErrorAndClose(mapped, stackTrace),
              ),
            );
            return;
          }
          emitErrorAndClose(_mapGenericError(error), stackTrace);
        },
        onDone: () {
          if (cancelledByUser || disposed || finished) {
            return;
          }
          // 若服务端已明确给出 finish_reason 后正常关闭流，视为完成
          if (lastFinishReason != null) {
            emitDoneAndClose(finishReason: lastFinishReason);
            return;
          }
          // 既无 [DONE] 也无 finish_reason 即提前关闭，判定为服务端异常断流
          emitErrorAndClose(
            const ChatException(
              type: ChatErrorType.network,
              message: '服务端连接异常中断，未收到完整结束标记',
            ),
          );
        },
        cancelOnError: true,
      );
    }

    controller = StreamController<AiStreamDelta>(
      onListen: () {
        unawaited(startRequest());
      },
      onCancel: () {
        disposed = true;
        return abortUnderlying('subscription_cancelled');
      },
    );

    return controller.stream;
  }

  /// 规范化 OpenAI 兼容接口地址，兼容是否带尾部 `/` 或是否已包含 `/chat/completions`。
  static String resolveCompletionsEndpoint(String rawBaseUrl) {
    final trimmed = rawBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      throw const ChatException(
        type: ChatErrorType.unknown,
        message: '接口地址（Base URL）不能为空',
      );
    }
    if (trimmed.endsWith('/chat/completions')) {
      return trimmed;
    }
    return '$trimmed/chat/completions';
  }

  AiStreamDelta? _parseOpenAiEvent(SseEvent event) {
    final trimmed = event.data.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (e) {
      throw ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE JSON 解析失败',
        cause: e,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw const ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE 数据格式错误：根节点不是 JSON 对象',
      );
    }

    // 兼容部分网关在 200 SSE 流中内嵌返回 error 对象
    final errorObj = decoded['error'];
    if (errorObj is Map<String, dynamic>) {
      final errMessage = (errorObj['message'] as String?)?.trim();
      final errCode = errorObj['code']?.toString();
      throw ChatException(
        type: ChatErrorType.httpStatus,
        message: (errMessage != null && errMessage.isNotEmpty)
            ? errMessage
            : '服务端返回流内错误',
        rawCode: errCode,
      );
    }

    final choices = decoded['choices'];
    if (choices is! List) {
      throw const ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE 数据格式错误：缺少 choices 列表',
      );
    }
    if (choices.isEmpty) {
      return null;
    }

    final firstChoice = choices.first;
    if (firstChoice is! Map<String, dynamic>) {
      throw const ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE 数据格式错误：choices[0] 不是对象',
      );
    }

    final finishReason = firstChoice['finish_reason'] as String?;
    final deltaObj = firstChoice['delta'];
    if (deltaObj != null && deltaObj is! Map<String, dynamic>) {
      throw const ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE 数据格式错误：delta 字段格式非法',
      );
    }

    final contentObj = (deltaObj as Map<String, dynamic>?)?['content'];
    if (contentObj != null && contentObj is! String) {
      throw const ChatException(
        type: ChatErrorType.sseParse,
        message: 'SSE 数据格式错误：delta.content 不是字符串',
      );
    }

    final textDelta = (contentObj as String?) ?? '';
    if (textDelta.isEmpty && (finishReason == null || finishReason.isEmpty)) {
      return null;
    }

    return AiStreamDelta(
      textDelta: textDelta,
      finishReason: finishReason,
    );
  }

  Future<ChatException> _mapDioException(DioException error) async {
    switch (error.type) {
      case DioExceptionType.cancel:
        return const ChatException(
          type: ChatErrorType.cancelled,
          message: '已停止生成',
        );
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
        return ChatException(
          type: ChatErrorType.connectTimeout,
          message: '连接服务器超时，请检查网络或接口地址',
          cause: error,
        );
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return ChatException(
          type: ChatErrorType.readTimeout,
          message: '服务器响应超时，请稍后重试',
          cause: error,
        );
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        final extracted = await _extractHttpErrorPayload(error.response);
        final fallbackMsg = statusCode != null
            ? '请求失败（HTTP $statusCode）'
            : '服务端返回异常状态码';
        return ChatException(
          type: ChatErrorType.httpStatus,
          httpStatusCode: statusCode,
          rawCode: extracted.rawCode,
          message: extracted.message ?? fallbackMsg,
          cause: error,
        );
      case DioExceptionType.connectionError:
      case DioExceptionType.badCertificate:
        return ChatException(
          type: ChatErrorType.network,
          message: '网络连接失败，请检查网络设置或服务是否已启动',
          cause: error,
        );
      case DioExceptionType.unknown:
        return _mapGenericError(error.error ?? error);
    }
  }

  ChatException _mapGenericError(Object error) {
    if (error is ChatException) {
      return error;
    }
    if (error is TimeoutException) {
      return ChatException(
        type: ChatErrorType.readTimeout,
        message: '流式读取超时，请稍后重试',
        cause: error,
      );
    }
    if (error is SocketException ||
        error is HttpException ||
        error is HandshakeException) {
      return ChatException(
        type: ChatErrorType.network,
        message: '网络连接中断，请检查网络后重试',
        cause: error,
      );
    }
    if (error is FormatException) {
      return ChatException(
        type: ChatErrorType.sseParse,
        message: '响应数据解析失败',
        cause: error,
      );
    }
    return ChatException(
      type: ChatErrorType.unknown,
      message: '请求异常：$error',
      cause: error,
    );
  }

  Future<_ExtractedHttpError> _extractHttpErrorPayload(
    Response<dynamic>? response,
  ) async {
    if (response == null) {
      return const _ExtractedHttpError();
    }

    final data = response.data;
    String rawText = '';

    try {
      if (data is ResponseBody) {
        final bytes = <int>[];
        await for (final chunk in data.stream.timeout(_errorBodyReadTimeout)) {
          final remaining = _maxErrorBodyBytes - bytes.length;
          if (remaining <= 0) {
            break;
          }
          if (chunk.length <= remaining) {
            bytes.addAll(chunk);
          } else {
            bytes.addAll(chunk.sublist(0, remaining));
            break;
          }
        }
        rawText = utf8.decode(bytes, allowMalformed: true).trim();
      } else if (data is Map<String, dynamic>) {
        return _parseErrorJsonMap(data);
      } else if (data is String) {
        rawText = data.trim();
      }
    } catch (_) {
      return const _ExtractedHttpError();
    }

    if (rawText.isEmpty) {
      return const _ExtractedHttpError();
    }

    try {
      final decoded = jsonDecode(rawText);
      if (decoded is Map<String, dynamic>) {
        final parsed = _parseErrorJsonMap(decoded);
        if (parsed.message != null) {
          return parsed;
        }
      }
    } catch (_) {
      // 非 JSON 文本，直接截取原始错误文本作为提示
    }

    final compact = rawText.length > 200
        ? '${rawText.substring(0, 200)}...'
        : rawText;
    return _ExtractedHttpError(message: compact);
  }

  _ExtractedHttpError _parseErrorJsonMap(Map<String, dynamic> map) {
    final nestedError = map['error'];
    if (nestedError is Map<String, dynamic>) {
      final msg = (nestedError['message'] as String?)?.trim();
      final code = nestedError['code']?.toString();
      return _ExtractedHttpError(
        message: (msg != null && msg.isNotEmpty) ? msg : null,
        rawCode: code,
      );
    }
    final topMsg = (map['message'] as String?)?.trim();
    final topCode = map['code']?.toString();
    return _ExtractedHttpError(
      message: (topMsg != null && topMsg.isNotEmpty) ? topMsg : null,
      rawCode: topCode,
    );
  }
}

class _ExtractedHttpError {
  const _ExtractedHttpError({this.message, this.rawCode});

  final String? message;
  final String? rawCode;
}

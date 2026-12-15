import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/core/config/ai_provider_config.dart';
import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/core/error/chat_exception.dart';
import 'package:ai_chat/core/network/dio_client.dart';
import 'package:ai_chat/data/datasources/remote/chat_api_client.dart';
import 'package:ai_chat/domain/models/ai_stream_delta.dart';
import 'package:ai_chat/domain/models/chat_message.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _MockFetchHandler =
    Future<ResponseBody> Function(
      RequestOptions options,
      Stream<Uint8List>? requestStream,
      Future<void>? cancelFuture,
    );

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this._handler);

  final _MockFetchHandler _handler;
  bool isClosed = false;
  bool closedForce = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return _handler(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    isClosed = true;
    closedForce = force;
  }
}

void main() {
  final defaultConfig = AiProviderConfig(
    mode: AiProviderMode.openAiCompatible,
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3/',
    model: 'ep-test-model',
    apiKey: 'test-secret-key',
    connectTimeout: const Duration(seconds: 5),
    readTimeout: const Duration(seconds: 5),
  );

  final sampleContext = <ChatMessage>[
    ChatMessage.user(id: 'u-1', content: '你好', sequence: 1),
  ];

  group('OpenAiCompatibleChatApiClient', () {
    test('规范化 Base URL 并正确注入 Authorization 与过滤上下文', () async {
      RequestOptions? capturedOptions;
      final adapter = _FakeHttpClientAdapter((options, _, _) async {
        capturedOptions = options;
        final body = [
          ': heartbeat\n\n',
          'data: {"choices":[{"delta":{"role":"assistant"},"finish_reason":null}]}\n\n',
          'data: {"choices":[{"delta":{"content":"你好"},"finish_reason":null}]}\n\n',
          'data: {"choices":[]}\n\n', // usage-only 空 choices 块
          'data: {"choices":[{"delta":{"content":"世界"},"finish_reason":"stop"}]}\n\n',
          'data: [DONE]\n\n',
        ].join();
        return ResponseBody(
          Stream<Uint8List>.value(Uint8List.fromList(utf8.encode(body))),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/event-stream; charset=utf-8'],
          },
        );
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      final failedMsg = ChatMessage.assistantPending(
        id: 'a-fail',
        sequence: 2,
      ).markFailed(
        const ChatErrorInfo(type: ChatErrorType.network, message: 'err'),
      );
      final stoppedWithContent = ChatMessage.assistantPending(
        id: 'a-stop',
        sequence: 3,
      ).appendDelta('部分回复').markStopped();

      final deltas = await client
          .streamChat(
            contextMessages: [...sampleContext, failedMsg, stoppedWithContent],
            config: defaultConfig,
          )
          .toList();

      expect(
        capturedOptions?.path,
        'https://ark.cn-beijing.volces.com/api/v3/chat/completions',
      );
      expect(capturedOptions?.headers['Authorization'], 'Bearer test-secret-key');
      final sentData = capturedOptions?.data as Map<String, Object>;
      final sentMessages = sentData['messages'] as List<Map<String, String>>;
      // 过滤掉 failedMsg，保留 user 与有内容的 stopped 消息
      expect(sentMessages, hasLength(2));
      expect(sentMessages[0]['role'], 'user');
      expect(sentMessages[1]['content'], '部分回复');

      expect(deltas, [
        const AiStreamDelta(textDelta: '你好'),
        const AiStreamDelta(textDelta: '世界', finishReason: 'stop'),
        const AiStreamDelta.done(finishReason: 'stop'),
      ]);
    });

    test('HTTP 非 2xx（如 500/429）流式错误体保留状态码与服务端错误信息', () async {
      final adapter = _FakeHttpClientAdapter((options, _, _) async {
        const errJson =
            '{"error":{"message":"模拟限流错误","type":"rate_limit_error","code":"rate_limit_exceeded"}}';
        return ResponseBody(
          Stream<Uint8List>.value(Uint8List.fromList(utf8.encode(errJson))),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      await expectLater(
        client
            .streamChat(contextMessages: sampleContext, config: defaultConfig)
            .toList(),
        throwsA(
          isA<ChatException>()
              .having((e) => e.type, 'type', ChatErrorType.httpStatus)
              .having((e) => e.httpStatusCode, 'httpStatusCode', 429)
              .having((e) => e.rawCode, 'rawCode', 'rate_limit_exceeded')
              .having((e) => e.message, 'message', '模拟限流错误'),
        ),
      );
    });

    test('非法 JSON chunk 触发 ChatException(sseParse)', () async {
      final adapter = _FakeHttpClientAdapter((_, _, _) async {
        final chunks = <Uint8List>[
          Uint8List.fromList(
            utf8.encode(
              'data: {"choices":[{"delta":{"content":"正常前段"}}]}\n\n',
            ),
          ),
          Uint8List.fromList(
            utf8.encode('data: {"choices":[{"delta":{"content":"broken\n\n'),
          ),
        ];
        return ResponseBody(Stream<Uint8List>.fromIterable(chunks), 200);
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      final received = <AiStreamDelta>[];
      Object? caught;

      final completer = Completer<void>();
      client
          .streamChat(contextMessages: sampleContext, config: defaultConfig)
          .listen(
            received.add,
            onError: (Object err) {
              caught = err;
              completer.complete();
            },
            onDone: () {
              if (!completer.isCompleted) completer.complete();
            },
          );
      await completer.future;

      expect(received, [const AiStreamDelta(textDelta: '正常前段')]);
      expect(
        caught,
        isA<ChatException>().having((e) => e.type, 'type', ChatErrorType.sseParse),
      );
    });

    test('服务端异常断流（无 [DONE] 与 finish_reason 即关闭流）触发 network 异常', () async {
      final adapter = _FakeHttpClientAdapter((_, _, _) async {
        final partial = utf8.encode(
          'data: {"choices":[{"delta":{"content":"半截回答"}}]}\n\n',
        );
        return ResponseBody(
          Stream<Uint8List>.value(Uint8List.fromList(partial)),
          200,
        );
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      final received = <AiStreamDelta>[];
      Object? caught;
      final done = Completer<void>();

      client
          .streamChat(contextMessages: sampleContext, config: defaultConfig)
          .listen(
            received.add,
            onError: (Object err) {
              caught = err;
              done.complete();
            },
            onDone: () {
              if (!done.isCompleted) done.complete();
            },
          );
      await done.future;

      expect(received, [const AiStreamDelta(textDelta: '半截回答')]);
      expect(
        caught,
        isA<ChatException>().having((e) => e.type, 'type', ChatErrorType.network),
      );
    });

    test('底层流式传输抛出 SocketException 时映射为 network 异常', () async {
      final controller = StreamController<Uint8List>();
      final adapter = _FakeHttpClientAdapter((_, _, _) async {
        Future<void>.microtask(() {
          controller.add(
            Uint8List.fromList(
              utf8.encode('data: {"choices":[{"delta":{"content":"前段"}}]}\n\n'),
            ),
          );
          controller.addError(const SocketException('Connection reset by peer'));
        });
        return ResponseBody(controller.stream, 200);
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      await expectLater(
        client
            .streamChat(contextMessages: sampleContext, config: defaultConfig)
            .toList(),
        throwsA(
          isA<ChatException>().having((e) => e.type, 'type', ChatErrorType.network),
        ),
      );
      await controller.close();
    });

    test('连接超时与流式块间读取超时分别映射为 connectTimeout 与 readTimeout', () async {
      // 1. 连接超时
      final connectTimeoutAdapter = _FakeHttpClientAdapter((options, _, _) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionTimeout,
        );
      });
      final connectClient = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: connectTimeoutAdapter),
      );
      await expectLater(
        connectClient
            .streamChat(contextMessages: sampleContext, config: defaultConfig)
            .toList(),
        throwsA(
          isA<ChatException>().having(
            (e) => e.type,
            'type',
            ChatErrorType.connectTimeout,
          ),
        ),
      );

      // 2. 流式块间读取超时
      final stalledController = StreamController<Uint8List>();
      var cancelTriggered = false;
      final readTimeoutAdapter = _FakeHttpClientAdapter((_, _, cancelFuture) async {
        cancelFuture?.then((_) => cancelTriggered = true);
        stalledController.add(
          Uint8List.fromList(
            utf8.encode('data: {"choices":[{"delta":{"content":"首块"}}]}\n\n'),
          ),
        );
        return ResponseBody(stalledController.stream, 200);
      });
      final readClient = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: readTimeoutAdapter),
      );

      await expectLater(
        readClient
            .streamChat(
              contextMessages: sampleContext,
              config: defaultConfig.copyWith(
                readTimeout: const Duration(milliseconds: 60),
              ),
            )
            .toList(),
        throwsA(
          isA<ChatException>().having(
            (e) => e.type,
            'type',
            ChatErrorType.readTimeout,
          ),
        ),
      );
      expect(cancelTriggered, isTrue);
      await stalledController.close();
    });

    test('CancelToken 取消后立即屏蔽所有后续残余 token 并触发 cancelled', () async {
      final rawController = StreamController<Uint8List>();
      var underlyingCancelled = false;

      final adapter = _FakeHttpClientAdapter((_, _, cancelFuture) async {
        cancelFuture?.then((_) => underlyingCancelled = true);
        return ResponseBody(rawController.stream, 200);
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      final cancelToken = CancelToken();
      final received = <AiStreamDelta>[];
      Object? caught;
      final firstTokenReady = Completer<void>();
      final streamClosed = Completer<void>();

      client
          .streamChat(
            contextMessages: sampleContext,
            config: defaultConfig,
            cancelToken: cancelToken,
          )
          .listen(
            (delta) {
              received.add(delta);
              if (!firstTokenReady.isCompleted) {
                firstTokenReady.complete();
              }
            },
            onError: (Object err) {
              caught = err;
            },
            onDone: () {
              if (!streamClosed.isCompleted) {
                streamClosed.complete();
              }
            },
          );

      // 发送首包
      rawController.add(
        Uint8List.fromList(
          utf8.encode('data: {"choices":[{"delta":{"content":"第一段"}}]}\n\n'),
        ),
      );
      await firstTokenReady.future;

      // 触发取消，然后模拟底层又冲进来 2 条残余 chunk
      cancelToken.cancel('user_clicked_stop');
      rawController.add(
        Uint8List.fromList(
          utf8.encode('data: {"choices":[{"delta":{"content":"残余不应到达1"}}]}\n\n'),
        ),
      );
      rawController.add(
        Uint8List.fromList(
          utf8.encode('data: {"choices":[{"delta":{"content":"残余不应到达2"}}]}\n\n'),
        ),
      );

      await streamClosed.future;

      expect(received, [const AiStreamDelta(textDelta: '第一段')]);
      expect(
        caught,
        isA<ChatException>().having((e) => e.type, 'type', ChatErrorType.cancelled),
      );
      expect(underlyingCancelled, isTrue);
      await rawController.close();
    });

    test('直接取消 StreamSubscription 时中断底层连接且不泄漏回调', () async {
      final rawController = StreamController<Uint8List>();
      var underlyingCancelled = false;

      final adapter = _FakeHttpClientAdapter((_, _, cancelFuture) async {
        cancelFuture?.then((_) => underlyingCancelled = true);
        return ResponseBody(rawController.stream, 200);
      });

      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      final received = <AiStreamDelta>[];
      final firstTokenReady = Completer<void>();

      final sub = client
          .streamChat(contextMessages: sampleContext, config: defaultConfig)
          .listen((delta) {
            received.add(delta);
            if (!firstTokenReady.isCompleted) firstTokenReady.complete();
          });

      rawController.add(
        Uint8List.fromList(
          utf8.encode('data: {"choices":[{"delta":{"content":"首字"}}]}\n\n'),
        ),
      );
      await firstTokenReady.future;

      await sub.cancel();
      rawController.add(
        Uint8List.fromList(
          utf8.encode('data: {"choices":[{"delta":{"content":"取消后的残余"}}]}\n\n'),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(received, [const AiStreamDelta(textDelta: '首字')]);
      expect(underlyingCancelled, isTrue);
      await rawController.close();
    });

    test('Base URL 或 Model 为空时通过错误流优雅报错，不产生未捕获异常', () async {
      final adapter = _FakeHttpClientAdapter(
        (_, _, _) async => ResponseBody.fromString('', 200),
      );
      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      await expectLater(
        client
            .streamChat(
              contextMessages: sampleContext,
              config: defaultConfig.copyWith(baseUrl: '   '),
            )
            .toList(),
        throwsA(
          isA<ChatException>()
              .having((e) => e.type, 'type', ChatErrorType.unknown)
              .having((e) => e.message, 'message', contains('Base URL')),
        ),
      );

      await expectLater(
        client
            .streamChat(
              contextMessages: sampleContext,
              config: defaultConfig.copyWith(model: ''),
            )
            .toList(),
        throwsA(
          isA<ChatException>()
              .having((e) => e.type, 'type', ChatErrorType.unknown)
              .having((e) => e.message, 'message', contains('模型名称')),
        ),
      );
    });

    test('close() 正确释放底层 Dio 与 HttpClientAdapter 连接资源', () {
      final adapter = _FakeHttpClientAdapter(
        (_, _, _) async => ResponseBody.fromString('', 200),
      );
      final client = OpenAiCompatibleChatApiClient(
        dio: createChatDio(httpClientAdapter: adapter),
      );

      expect(adapter.isClosed, isFalse);
      client.close(force: true);
      expect(adapter.isClosed, isTrue);
      expect(adapter.closedForce, isTrue);
    });
  });
}

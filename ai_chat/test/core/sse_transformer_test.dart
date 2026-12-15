import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/core/error/chat_exception.dart';
import 'package:ai_chat/core/sse/sse_transformer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SseByteStreamTransformer', () {
    test('正确解析标准 SSE 帧、心跳注释、空行、CRLF、多行 data 与 [DONE]', () async {
      final raw = [
        '\uFEFF: mock-sse-connected\r\n\r\n',
        ': keep-alive\n\n',
        'event: message\r\n',
        'id: evt-1\r\n',
        'retry: 3000\r\n',
        'data: {"text":"第一行"}\r\n',
        'data: {"text":"第二行"}\r\n',
        '\r\n',
        'data: [DONE]\n\n',
      ].join();

      final events = await Stream<List<int>>.value(
        utf8.encode(raw),
      ).transform(const SseByteStreamTransformer()).toList();

      expect(events, hasLength(2));
      expect(events[0].event, 'message');
      expect(events[0].id, 'evt-1');
      expect(events[0].retry, 3000);
      expect(events[0].data, '{"text":"第一行"}\n{"text":"第二行"}');
      expect(events[1].isDoneSignal, isTrue);
      expect(events[1].data, '[DONE]');
    });

    test('UTF-8 多字节中文（3字节）与 Emoji（4字节）跨 chunk 截断无乱码', () async {
      // 显式构造被切开的字节：'中' = [0xE4, 0xB8, 0xAD], '🚀' = [0xF0, 0x9F, 0x9A, 0x80]
      final prefix = utf8.encode('data: {"c":"测试');
      final zhong = utf8.encode('中'); // 3 bytes
      final rocket = utf8.encode('🚀'); // 4 bytes
      final suffix = utf8.encode('完成"}\n\n');

      expect(zhong.length, 3);
      expect(rocket.length, 4);

      final chunks = <Uint8List>[
        Uint8List.fromList([...prefix, zhong[0]]), // 截断在 '中' 第1字节后
        Uint8List.fromList([zhong[1], zhong[2], rocket[0], rocket[1]]), // 截断在 '🚀' 第2字节后
        Uint8List.fromList([rocket[2]]), // 单字节续传
        Uint8List.fromList([rocket[3], ...suffix]),
      ];

      final events = await Stream<List<int>>.fromIterable(
        chunks,
      ).transform(const SseByteStreamTransformer()).toList();

      expect(events, hasLength(1));
      expect(events.first.data, '{"c":"测试中🚀完成"}');
    });

    test('极端半包：整条中文 SSE 响应按单字节逐个发送依然完整还原', () async {
      const payload =
          ': ping\n\n'
          'data: {"delta":"你好，Flutter 流式渲染！"}\n\n'
          'data: {"delta":"第二帧 ✅"}\n\n'
          'data: [DONE]\n\n';
      final allBytes = utf8.encode(payload);
      final singleByteChunks = allBytes
          .map((b) => Uint8List.fromList(<int>[b]))
          .toList(growable: false);

      final events = await Stream<List<int>>.fromIterable(
        singleByteChunks,
      ).transform(const SseByteStreamTransformer()).toList();

      expect(events, hasLength(3));
      expect(events[0].data, '{"delta":"你好，Flutter 流式渲染！"}');
      expect(events[1].data, '{"delta":"第二帧 ✅"}');
      expect(events[2].isDoneSignal, isTrue);
    });

    test('TCP 粘包与跨包拼接：单次 chunk 含多条完整事件加下一条半包', () async {
      final chunk1 = utf8.encode(
        'data: {"n":1}\n\n'
        'data: {"n":2}\n\n'
        'data: {"n":',
      );
      final chunk2 = utf8.encode(
        '3,"text":"粘包中文"}\n\n'
        'data: [DONE]', // 刻意省略末尾 \n\n，验证 EOF flush
      );

      final events = await Stream<List<int>>.fromIterable(<List<int>>[
        chunk1,
        chunk2,
      ]).transform(const SseByteStreamTransformer()).toList();

      expect(events, hasLength(4));
      expect(events[0].data, '{"n":1}');
      expect(events[1].data, '{"n":2}');
      expect(events[2].data, '{"n":3,"text":"粘包中文"}');
      expect(events[3].isDoneSignal, isTrue);
    });

    test('遇到非法 UTF-8 字节序列时抛出 ChatException(sseParse)', () async {
      final invalidUtf8 = Uint8List.fromList(<int>[0x64, 0x61, 0x74, 0x61, 0xFF, 0xFE]);

      await expectLater(
        Stream<List<int>>.value(
          invalidUtf8,
        ).transform(const SseByteStreamTransformer()).toList(),
        throwsA(
          isA<ChatException>().having(
            (e) => e.type,
            'type',
            ChatErrorType.sseParse,
          ),
        ),
      );
    });
  });
}

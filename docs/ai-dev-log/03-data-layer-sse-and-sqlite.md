# 阶段 03：Data 层 SSE 网络客户端与本地 SQLite 持久化

- **来源会话**：主开发会话（阶段 2）
- **日期**：2026-12-15

---

## 一、本阶段任务目标

1. 实现 `ChatApiClient` 流式 SSE 客户端：流式 UTF-8 解码 + 行切分、兼容火山方舟与本地 Mock SSE、细化 `ChatException` 分类、可靠取消且无残余回调与内存泄漏。
2. 实现 `ChatRepository` 本地 SQLite 持久化：增删改查、按序号/时间有序排序、App 冷启动强杀残留消息自动恢复并落盘。
3. 补充覆盖半包、粘包、中文/Emoji 跨包截断、非法 JSON 与强杀恢复的单元测试。

---

## 二、核心设计与实现

### 1. 有状态 SSE 解析管线
- 文件：[sse_event.dart](../../ai_chat/lib/core/sse/sse_event.dart)、[sse_transformer.dart](../../ai_chat/lib/core/sse/sse_transformer.dart)
- 管线设计：`Stream<List<int>>` → `Utf8Decoder(allowMalformed: false)` → `LineSplitter` → `_SseLineEventSink`。
- 处理要点：
  - 兼容流开头 UTF-8 BOM、`\r\n`/`\n`/`\r` 混合换行；
  - 忽略 `:` 开头的心跳/注释行，剥离字段冒号后的单个可选前导空格，聚合多行 `data:`，遇空行派发完整 `SseEvent`，流结束前 flush 缓冲残留事件；
  - 非法 UTF-8 序列抛出 `ChatException(type: ChatErrorType.sseParse)`。

### 2. OpenAI 兼容流式客户端
- 文件：[dio_client.dart](../../ai_chat/lib/core/network/dio_client.dart)、[chat_api_client.dart](../../ai_chat/lib/data/datasources/remote/chat_api_client.dart)
- 关键实现：
  - 自动规范化 Base URL（兼容末尾 `/` 与是否已包含 `/chat/completions`），按需附加 `Authorization: Bearer`；
  - 流式读取叠加 `.timeout(config.readTimeout)`，覆盖块间空闲超时；
  - 非 2xx 状态码主动读取流式 `ResponseBody`（上限 16KB），提取并保留 HTTP 状态码、`rawCode` 与服务端错误文案；
  - 兼容 `choices: []`（usage 统计块）、仅含 `role` 的首包及流内 `error` 对象；若流在既未收到 `[DONE]` 也未收到 `finish_reason` 时提前关闭，显式判定为 `ChatErrorType.network` 异常断流；
  - 双重取消保护：外部 `CancelToken.cancel()` 与取消 `StreamSubscription` 均会立即置位哨兵并中断内部 `CancelToken` 与底层订阅，确保取消后零残余 token 回调；
  - 适配 Dio 5.11 新增的 `DioExceptionType.transformTimeout`，映射为 `ChatErrorType.readTimeout`。

### 3. SQLite 持久化与冷启动强杀恢复
- 文件：[app_database.dart](../../ai_chat/lib/core/storage/app_database.dart)、[message_record.dart](../../ai_chat/lib/data/models/message_record.dart)、[chat_local_datasource.dart](../../ai_chat/lib/data/datasources/local/chat_local_datasource.dart)、[chat_repository_impl.dart](../../ai_chat/lib/data/repositories/chat_repository_impl.dart)、[secure_config_storage.dart](../../ai_chat/lib/core/storage/secure_config_storage.dart)
- 建表与索引：建立 `messages` 表及 `(sequence ASC, created_at ASC)` 复合索引，避免同毫秒创建的 user/assistant 顺序错乱；支持注入 `DatabaseFactory` 以便单测直连真实 SQLite 内存库。
- `loadMessagesWithRecovery()`：单事务内查找并修正所有 `status IN ('pending', 'streaming')` 记录：
  - 已有非空内容 → 修正为 `stopped` 并保留原文落盘；
  - 空内容或纯空白 → 修正为 `failed`（附带“上次生成意外中断，请点击重试”）并落盘；
- 上下文窗口裁剪：`selectContextWindow` 过滤 `failed` 与空 `stopped`，保留有内容的 `stopped` 回复，默认保留最近 20 条合法上下文。

---

## 三、测试与验收结果

- 新增 3 组单元测试，累计 **27/27** 全部通过，`flutter analyze` 零告警：
  - `test/core/sse_transformer_test.dart`（5 项）：标准帧、3 字节中文与 4 字节 Emoji 精确跨包截断、单字节极端半包、TCP 粘包与 EOF flush、非法 UTF-8 异常。
  - `test/data/chat_api_client_test.dart`（8 项）：URL 规范化与上下文过滤、HTTP 429 流式错误体提取、非法 JSON chunk、无 `[DONE]` 异常断流、`SocketException`、连接/流式读取超时、`CancelToken` 与 `StreamSubscription` 取消无残余回调。
  - `test/data/chat_repository_test.dart`（3 项，基于 `sqflite_common_ffi` 真实 SQLite）：CRUD 与有序排序、冷启动强杀恢复并二次查库确认落盘、上下文窗口裁剪。

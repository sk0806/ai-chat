# 阶段 01：需求拆解与技术方案评审

- **来源会话**：主开发会话（阶段 0）
- **日期**：2026-12-15

---

## 一、原始需求输入

目标：完成一个面向 Android / iOS 的 Flutter AI 聊天页面项目，先进行需求拆解与技术方案评审，再分阶段实现。

核心功能要求：
1. **对话界面**：输入框、发送按钮、消息列表，区分用户与 AI 消息。
2. **SSE 流式渲染**：对接 OpenAI 兼容协议（如火山方舟 Chat API），预留多协议扩展抽象；逐字流式渲染，支持本地 Mock SSE 与真实接口切换（不硬编码 API Key）。
3. **停止生成**：生成中可随时中断请求，保留已生成的部分内容。
4. **失败与重试**：感知网络错误、连接/读取超时、非 2xx 状态码、SSE 数据解析失败，并支持重试。
5. **自动滚动**：新内容到达时自动滚到底部。
6. **记录持久化**：聊天记录落盘，杀掉进程重启 App 后可恢复。

---

## 二、技术选型与架构评审结论

### 1. 核心技术栈

| 层次 | 选定方案 | 选型理由 |
| --- | --- | --- |
| 网络层 | `dio` (`^5.x`) | 支持 `ResponseType.stream` 输出 `Stream<Uint8List>`；内置 `CancelToken` 即时中断底层流；需在流上叠加 `.timeout()` 作为块间读取超时，且非 2xx 时需主动消费流式 `ResponseBody` 提取错误信息 |
| SSE 解析 | 自研 `StreamTransformer`（基于 `dart:convert`） | 基于 `Utf8Decoder(allowMalformed: false)` + `LineSplitter` + SSE 帧状态机，零第三方黑盒依赖，Mock 与真实接口共用同一解析管线 |
| 状态管理 | `flutter_riverpod`（手写 `Notifier`） | 零 codegen 负担，支持 `select` 局部刷新与 Provider 覆盖单测 |
| 本地持久化 | `sqflite` + `path` | 支持单行 `UPDATE` 增量落盘与事务一致性，配合 `sqflite_common_ffi` 可在单测直连真实 SQLite 内存库 |
| 密钥安全 | `flutter_secure_storage` + `--dart-define` | 运行期 Key 存入系统 Keychain / Keystore，源码零硬编码 |
| 内容渲染 | `flutter_markdown_plus` | 轻量支持标题、列表、引用与代码块渲染 |

### 2. 消息状态机定义

AI 消息包含 5 个状态：`pending`、`streaming`、`completed`、`stopped`、`failed`。

- `pending` → `streaming` | `stopped` | `failed`（禁止跳过 `streaming` 直接 `completed`）
- `streaming` → `streaming` | `completed` | `stopped` | `failed`
- `completed` → 严格终态，禁止任何后续流转
- `stopped` / `failed` → `pending`（仅用于原地重试 / 重新生成）

### 3. 六大关键边界策略评审

1. **强杀重启恢复**：发送前同步落盘 `user + pending`，冷启动加载前单事务扫描 `pending/streaming`——有内容修正为 `stopped` 保留文本，无内容修正为 `failed` 引导重试。
2. **TCP 粘包/半包与 UTF-8 跨 chunk 截断**：绝不对单块 `Uint8List` 调用 `utf8.decode()`，统一走有状态流式 `Utf8Decoder` + `LineSplitter` + 空行分帧状态机。
3. **上滑浏览历史不抢滚动条**：维护吸底开关 `_isAtBottom`（阈值 40px~60px），区分用户拖动与程序滚动；上滑即暂停跟滚并展示右下角「回到底部」按钮。
4. **连续双击与并发互斥**：UI 层生成中切换「发送」为「停止」；ViewModel 在首个 `await` 前同步加锁并递增 `requestId` 代际令牌隔离旧流残余回调。
5. **高频 token 防写盘风暴与卡顿**：UI 帧级合并刷新 + 磁盘 300ms~500ms 节流批量写盘 + 终态与退后台强制串行刷盘。
6. **原地失败重试与中断上下文处理**：失败重试原地重置目标 AI 消息（不产生重复用户消息）；后续对话保留有内容的 `stopped` 回复，剔除 `failed` 与空白 `stopped` 占位。

---

## 三、评审确认项落地

用户确认以下 3 项后进入第一阶段实施：
1. 暂不考虑多会话侧边栏切换，聚焦单会话体验；
2. 集成轻量 Markdown 渲染；
3. 默认使用本地 Mock SSE 服务，支持在配置页切换真实接口。

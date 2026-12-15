# 阶段 04：业务逻辑与状态管理层（ViewModel）

- **来源会话**：主开发会话（阶段 3）
- **日期**：2026-12-15

---

## 一、本阶段任务目标

实现核心业务编排与状态管理层，重点解决以下并发与生命周期边界：
1. 发送过滤纯空白输入、生成中互斥禁并发、立即写入状态并落盘、递增 `requestId` 防止旧流污染新状态；
2. 收到首字切 `streaming`，流式过程按 300ms~500ms 节流批量落盘，完成/停止/失败终态强制落盘；
3. 停止生成立即中断底层请求与订阅，保留已生成内容（首字未到停止提供明确取消状态标识）；
4. 失败捕获 `ChatException` 保留部分内容，重试原地复用上下文不产生重复用户消息；
5. 控制器销毁（`dispose`）时释放流订阅、`CancelToken` 与计时器，防止内存泄漏。

---

## 二、核心设计与实现

- [chat_state.dart](../../ai_chat/lib/presentation/viewmodels/chat_state.dart)：不可变 `ChatState` 与可注入时间窗口配置 `ChatTimingConfig`（默认 UI 合并刷新 32ms、磁盘节流落盘 400ms）。
- [chat_providers.dart](../../ai_chat/lib/presentation/viewmodels/chat_providers.dart) & [settings_viewmodel.dart](../../ai_chat/lib/presentation/viewmodels/settings_viewmodel.dart)：组装 Riverpod Provider 依赖图并管理数据源配置状态。
- [chat_viewmodel.dart](../../ai_chat/lib/presentation/viewmodels/chat_viewmodel.dart)：
  - **同步互斥锁与代际令牌**：在 `sendMessage()` 与 `retryMessage()` 首个 `await` 之前同步置位 `_isRequestLocked = true` 并递增 `_currentRequestId`；所有流回调与异步恢复点均先校验 `_isStaleOrDisposed(requestId)`，彻底屏蔽双击竞态与旧流迟到事件。
  - **双通道节流 + 串行写盘队列**：
    - 首字到达立即将 `pending` 切换为 `streaming` 刷新 UI 并落盘一次；
    - 后续高频 token 按 `uiFlushInterval` 合并 UI 通知，按 `persistThrottleInterval` 批量触发 SQLite `UPDATE`；
    - 引入 `_persistQueue` 串行异步队列，保证终态（`completed` / `stopped` / `failed`）强制刷盘严格排在早先节流写之后，防止旧快照反向覆盖终态；
    - 提供 `flushOnBackground()` 供页面退后台时主动刷盘且不中断生成。
  - **停止与原地重试**：
    - `stopGeneration()` 立即递增 `_currentRequestId`、取消计时器与订阅及 `CancelToken`，有内容标记“已停止生成”，无内容标记“已取消生成”并强制落盘；
    - `retryMessage(id)` 原地复用消息 `id` 与 `sequence`，仅截取该条消息之前的历史列表作为请求上下文，不新增重复用户气泡。
  - **生命周期安全**：在 `ref.onDispose` 注册 `_disposeResources()`，销毁时置位 `_disposed`、取消所有 `Timer` / `StreamSubscription` / `CancelToken` 并尽最大努力刷出未落盘缓冲。

---

## 三、测试与验收结果

- 新增 [chat_viewmodel_test.dart](../../ai_chat/test/presentation/chat_viewmodel_test.dart)（9 项核心测试），全量累计 **36/36** 通过，`flutter analyze` 零告警：
  - 空白输入过滤与零副作用验证；
  - 25 个高频单字流式输出在 300ms 节流窗内仅写库 3 次（首字 + 节流批写 + 终态强制落盘）；
  - 异步落盘间隙双击连点与生成中并发发送拦截；
  - `streaming` 停止保留内容并隔离旧流残余 token / 错误；
  - `pending` 首字未到停止生成明确 `已取消生成` 状态标识；
  - 失败保留部分内容 + 原地重试不产生重复用户消息 + 复用前置上下文 + 重试期间并发保护；
  - 非法重试拦截、退后台刷盘与 `ProviderContainer.dispose()` 销毁零泄漏验证。

# nullclaw A2D Acceptance Todo

以下所有条目都是必须完成项。任意一项未完成，A2D 视为重大事故，不允许宣称完成。

## 1. Lease Contract

- device 必须把 `lease_id` 作为唯一 runtime baseline version signal。
- `context.assign` 必须刷新并持久化当前 runtime baseline。
- 收到 execution message 时，必须校验入站 `lease_id` 是否等于当前 active baseline 的 `lease_id`。
- 若 `lease_id` 不匹配，必须拒绝执行并返回 `lease_mismatch`，不得继续运行旧 baseline。
- `context.invalidate` 后，旧 lease 必须立刻失效。

验收标准：

- 旧 lease 下发送 `task.execute` / `tool.execute` 时，device 稳定返回 `lease_mismatch`。
- `context.assign` 后 device 真实切换 runtime baseline，而不是只缓存消息。
- `context.invalidate` 后旧 lease 无法继续执行。

## 2. Context Flow

- `context.assign` 必须可解析、可应用、可测试。
- `context.invalidate` 必须可解析、可应用、可测试。
- device 启动、刷新、失效恢复场景必须能主动发送 `context.request`。
- `known_lease_id` 必须在 device 已有 baseline 时正确带出。

验收标准：

- `context.request` 出站序列化有测试。
- `context.assign` / `context.invalidate` 入站处理有测试。
- device 重启后仍能通过 `context.request` 恢复 baseline。

## 3. Ingress Contract

- device ingress 只接受协议允许的 inbound msgtype。
- outbound-only msgtype 入站时，必须显式返回协议错误。
- 不允许 silent drop。
- 不允许半处理半忽略。

验收标准：

- 对 `task.accepted`、`task.progress`、`task.result`、`tool.accepted`、`tool.progress`、`tool.output`、`tool.result`、`capability.*.result`、`error` 等非法入站消息都有明确错误测试。

## 4. Task Lifecycle

- `task.execute` 必须可解析、可执行。
- `task.accepted` 必须真实发出。
- `task.progress` 若保留在支持面中，必须真实发出并可被上游消费。
- `task.result` 必须作为唯一终态结果发出。
- `task.cancel` 不能继续返回 unsupported；必须真正取消或返回协议定义内的稳定失败结果。

验收标准：

- task happy path 测试通过。
- cancel 路径测试通过。
- 若 task.progress 支持面保留，则存在真实 progress 行为测试。

## 5. Tool Lifecycle

- `tool.execute` 必须可解析、可执行。
- `tool.accepted` 必须真实发出。
- `tool.progress` 若保留在支持面中，必须真实实现，不能继续 unsupported。
- `tool.output` 若保留在支持面中，必须真实实现，不能继续 unsupported。
- `tool.result` 必须作为唯一终态结果发出。
- `tool.cancel` 不能继续返回 unsupported；必须真正取消或返回协议定义内的稳定失败结果。

验收标准：

- tool happy path 测试通过。
- cancel / progress / output 若在支持面中，则都有真实测试。
- 不存在仍以 unsupported 作为正式行为的已声明支持消息。

## 6. Capability Flow

- `capability.list` 必须可解析、可处理、可返回 `capability.list.result`。
- `capability.describe` 必须可解析、可处理、可返回 `capability.describe.result`。
- `capability.list` / `capability.describe` 是 lease-bound request，必须携带当前 active `lease_id`。
- 缺失 `lease_id` 的 capability request 必须返回协议错误，不允许按旧宽松路径继续处理。
- stale capability lease 必须返回 `lease_mismatch`，并触发新的 `context.request` 刷新。
- 返回的 capability descriptor 必须与真实执行边界一致。
- `direct_callable`、`requires_agent`、`invoke_via`、`invoke_name` 必须自洽。
- skills 出现在 capability 结果中时，其 version metadata 必须稳定。

验收标准：

- `capability.list` / `capability.describe` happy path 测试通过。
- 缺失 lease / stale lease 的 capability request 都有测试。
- tool capability 与 skill capability 都有覆盖。

## 7. skill.* Extension

- 只能二选一：
- 完整支持 `skill.*`
- 完全不支持 `skill.*`
- 如果选择完整支持，必须补齐：
- parser
- msgtype dispatch
- handler
- result serializer
- error semantics
- tests
- 如果选择不支持，则必须：
- 在 ingress 对所有 `skill.*` 稳定返回 `skill_extension_not_supported`
- 不允许缺 parser、缺 dispatch、缺错误语义

验收标准：

- 不存在协议文档支持 `skill.*`、而 runtime 完全没有 msgtype 的状态。
- 若支持 `skill.*`，至少覆盖 `skill.catalog`、`skill.entries`、`skill.entry.stat`、`skill.entry.read` 全套。

## 8. Serializer / Parser Consistency

- 所有支持的 msgtype 必须同时存在于：
- msgtype parser
- content parser
- outbound serializer
- device_host dispatch
- tests
- 任何一层缺失都视为未完成。

验收标准：

- 不存在 schema 文档支持但 parser 不认识的 msgtype。
- 不存在 parser 认识但 runtime dispatch 不处理的 msgtype。

## 9. Error Semantics

- `lease_mismatch` 必须带明确 expected / received 信息。
- `lease_missing` 必须在 lease-bound request 无法校验 active baseline 时稳定返回。
- `unsupported_msgtype`、`unsupported_control_message`、`invalid_payload` 必须稳定。
- 若 `skill.*` 不支持，必须返回 `skill_extension_not_supported`。
- protocol error 的 envelope 字段必须符合协议要求。

验收标准：

- lease mismatch、lease missing、unsupported msgtype、malformed payload 都有测试。
- error 序列化字段可被上游正确消费。

## 10. Idempotency

- device 必须按 `(agent_id, id)` 做幂等。
- 重复 `task.execute` / `tool.execute` 不能二次执行。
- 同 id 不同 payload 必须返回协议错误。
- 已完成请求重复到达时，必须返回稳定终态回复。
- 进行中请求重复到达时，必须返回最新已知状态。

验收标准：

- message tracker 与 ingress 协作行为有测试。
- 不存在重复执行问题。

## 11. Mandatory Test Matrix

- `context.assign` apply
- `context.invalidate` apply
- `context.request` serialize
- `task.execute -> task.accepted -> task.result`
- `tool.execute -> tool.accepted -> tool.result`
- `capability.list -> capability.list.result`
- `capability.describe -> capability.describe.result`
- capability missing lease reject
- capability stale lease reject
- `lease_mismatch`
- duplicate replay
- unsupported inbound msgtype
- malformed payload
- `task.cancel`
- `tool.cancel`
- `skill.*` 全套，若选择支持

最终通过条件：

- 上述全部条目完成。
- 测试全部通过。
- runtime、parser、serializer、文档语义完全一致。

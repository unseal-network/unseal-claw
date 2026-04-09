# 2026-04-09 Unseal A2D Three-Layer Runtime Refactor

目标：把当前 A2D 路径收成清晰的三层架构，并从生产路径中移除 `src/unseal/channel.zig`。

## Task List

- [x] Task 1: 拆出 `src/unseal/a2d/**` 协议层模块，沉淀 envelope / types / reply / replay。
- [x] Task 2: 让 runtime 通过协议层类型工作，保留 runtime 兼容 shim。
- [x] Task 3: 把 `DeviceRuntimeHost` 收成 typed business boundary，不再依赖隐式 verified-sender 状态。
- [x] Task 4: 重接 `IngressRuntime`，直接使用 `A2DIngress + A2DSender + DeviceRuntimeHost`。
- [x] Task 5: 移除 `channel.zig` 的生产 wiring，并删除 dead transport/business bridge。
- [x] Task 6: 跑验证、补 reviewer 收口、核对 A2D 三层边界和剩余文档。

## 当前状态

- `channel.zig` 已经不在生产 A2D 路径里。
- 新主链是：`MatrixDaemon -> A2DIngress -> DeviceRuntimeHost`。
- 验证已完成：
  - `zig build test --summary all`
  - `zig build`
  - `zig build -Doptimize=ReleaseSmall`
- `runtime/root` 里原先的 child-process bridge 测试已替换为轻量导出桥，避免递归调用整套 build test。

# 验证记录

## Mistty 原生迁移 · 2026-12-13

本地 ReleaseLocal 0.6.2（构建号 52）已在无 Zig 的构建环境中验证。四个模块共用同一应用目标。原 87 个接口、存储表和 7 个过渡入口均通过迁移检查。复验命令见[开发与测试](HACKING.md)和[架构说明](ARCHITECTURE.md)。

- Xcode 原生测试通过 879 项，失败 0 项，跳过 0 项。此命令不含交互式 UI 测试。
- 18 套终端回归分别通过 AddressSanitizer 和优化构建。925 条输入流覆盖 3,582 个状态检查点，另核对 342 份基准报告和 100 次尺寸变化。
- 对照旧版 cghostty 0.6.2 时统一了渲染跟踪目录名称。913 组配置、主题与快捷键用例中，912 组文本一致。另 1 组的两条独立快捷键输出顺序不同，交叉载入后绑定和各自动作链一致。
- 用临时用户目录验证了首次启动、旧设置导入、重复升级、新旧配置优先级和 AppleScript 查询。打包后验证了 ZIP 校验和、应用签名、arm64 架构和兼容命令。

## 历史验证

以下记录保留对应版本的工程目录、工具链和命令。当前构建方式以 [README](README.md) 为准。

设置后台解析、草稿版本保护及保存冲突验证见
[2026-10-08 设置后台解析与草稿发布](docs/validation/2026-10-08-settings-async.md)。

App/renderer 批次预算、消费者重新唤醒及整套原生验证见
[2026-10-08 App 与 renderer 消息调度](docs/validation/2026-10-08-mailbox-scheduling.md)。

全项目主链路检查、搜索调度和配置交接重构见
[2026-10-08 项目主链路与重构顺序](docs/architecture/2026-10-08-project-review.md)。

图片存储、解码/背景加载峰值和 GPU 提交足迹计量见
[2026-10-08 图片与提交资源](docs/validation/2026-10-08-image-resources.md)。

资源所有权、共享 CF 释放服务及隐藏终端测量见
[2026-10-08 资源与共享释放服务](docs/validation/2026-10-08-resource-services.md)。

生命周期、shader 释放、输入背压、配置恢复及原生异步缩略图验证见
[2026-10-08 生命周期与输入背压](docs/validation/2026-10-08-lifecycle-backpressure.md)。

Mac 恢复显示候选机制、队列退出、关闭撤销及设置/搜索回归见
[2026-10-03 Mac 恢复显示与审查回归](docs/validation/2026-10-03-native-recovery-review.md)。

宽字符选词、中文标点边界及反向换行修复见
[2026-09-27 选词与反向换行](docs/validation/2026-09-27-word-selection-wrap.md)。

核心测试分离、职责拆分与 GPU 光标文字覆盖层测量见
[2026-09-27 核心测试分离与光标覆盖层优化](docs/validation/2026-09-27-test-separation-overlay.md)。

缓存、输入与标签页整理见
[2026-09-27 渲染缓存、输入状态与批量关闭整理](docs/validation/2026-09-27-render-input-refactor.md)。

光标连续搜索的时长修复与当前 120Hz 回调测量见
[2026-09-26 连续搜索重定向与刷新节奏](docs/validation/2026-09-26-cursor-retarget.md)。

改动见 [2026-09-23 字体所有权、窗口时序及测试产物维护](docs/validation/2026-09-23-lifecycle-cleanup.md)，此前记录见 [核心精简与原生异步修复](docs/validation/2026-09-23-maintenance.md)、[续传跟踪移除](docs/validation/2026-09-23-stream-cleanup.md) 和 [核心收敛与内嵌字体](docs/validation/2026-09-23-core-cleanup.md)。

历史记录保留当时的实现和验证边界，不代表当前功能或资源布局：

- [截至 0.2.1 的验证历史](docs/validation/history-through-0.2.1.md)
- [第一轮优化与外置字体方案（已被内嵌方案替代）](docs/validation/optimization-validation-2026-09-23.md)
- [Inspector 移除与依赖清理](docs/validation/inspector-removal-2026-09-23.md)

历史 `/tmp` 路径仅用于标识当时的运行，构建副本、结果包和截图已清理，不承诺文件仍存在。后续临时产物遵循 [开发说明](HACKING.md#构建缓存与磁盘占用)，复用目录并在汇总后清理。

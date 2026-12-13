# 验证记录

## Mistty 0.7.0（构建号 56）· 2026-12-13

在隔离目录解压 ReleaseLocal 交付包，验证 SHA-256、arm64 架构、版本、构建号、应用标识和本地 ad-hoc 签名。未安装。已安装 0.6.3 的主程序、Info.plist、签名资源清单及正式版和调试版的四个配置文件校验值均未改变。

- Xcode 原生测试最终为 881 项通过，0 失败、0 跳过。旧 SSH 缓存缺少版本时标为未知，测试确认不会误判为已安装新终端定义。未运行独立交互式 UI 测试。
- 70 项脚本测试、18 套优化构建终端回归、11 项 Swift 契约、独立 TerminalCore 的 AddressSanitizer 检查、配置迁移自测和 87 个接口的迁移审计通过。SwiftLint 检查 741 个文件，0 违规。
- 从正式版当前、上一版及调试版当前设置的临时副本分别运行 `+validate-config` 和 `+show-config`。除移除的 Claude 开关外，两版有效配置相同。新包内含旧产品名的路径从 18 个降至 0 个（不计 ZIP 的扩展属性元数据）。资源正文仅 MIT 许可保留上游署名。
- 用临时主目录、应用绝对路径和窗口标题确认目标后，外部 AppleScript 返回 `Mistty, 0.7.0, 1, 1`。新事件代码下的输入文本和发送回车均由实际 PTY 收到，应用正常退出。
- `xterm-mistty` 和 `mistty` 与旧版的 270 项终端能力一致。Vim、Neovim、tmux、Bash、Zsh、Fish、Nushell 和 Elvish 已在本地验证。使用替身命令检查子进程身份，未访问在线 Claude 服务。原有三套 Claude 配色仅含主题数据。
- SSH 检查在隔离目录用本地替身执行实际的 `tic` 和 `infocmp` 命令，验证首次安装、二次缓存命中和失败回退。未连接真实远端。

## Mistty 0.6.3（构建号 55）· 2026-12-13

在可见桌面上完成 ReleaseLocal 本地验收。测试使用独立构建目录，交付包在临时目录解压运行。保留了正在运行的 0.6.2（构建号 54），已安装应用的主程序、Info.plist、签名资源清单以及正式版和调试版的四个配置文件校验值均未改变。

- Xcode 原生测试 880 项通过，0 失败、0 跳过。覆盖此前待复验的 16 项 WindowCompositorTests 和 5 项 SurfaceBridgeTests。此命令不含独立的交互式 UI 测试。
- 通过临时应用绝对路径及独立窗口标题确认目标后，外部 `osascript` 成功激活应用，查询返回 `Mistty, 0.6.3, 1, 1`（应用、版本、窗口数、终端数），随后正常退出。PTY 及资源路径均指向解压目录。
- 18 套优化构建终端回归、11 项 Swift 契约、69 项脚本测试、配置迁移自测和 87 个接口的迁移审计通过。SwiftLint 检查 741 个文件，0 违规。
- 已复核 ZIP 的 SHA-256、arm64 架构、本地 ad-hoc 签名、资源、版本及构建号。新旧版本的 `+show-config` 输出一致。

~~~sh
nu macos/build.nu --action test --configuration ReleaseLocal --resource-probe-surfaces 4
~~~

## Mistty 终端与自动化复验 · 2026-12-13

ReleaseLocal 0.6.2（构建号 54）已验证安装包签名、SHA-256 和安装后的 PTY 启动。与构建 53 对比，正式版的有效配置输出一致，正式版及调试版的设置文件与文本配置校验值均未变化。

- 加入像素尺寸变化的独立回归。修复前可复现无障碍文本重复生成。修复后，行列数不变时保留原文本对象，像素尺寸正常更新。独立终端 18 套回归在优化构建和 AddressSanitizer 下均通过。
- 342 份终端回放报告、100 次尺寸变化、69 项脚本测试、11 项 Swift 契约和 87 个接口的迁移审计均通过。
- Xcode 分组运行的 859 项通过，含应用进程内的 AppleScript 窗口、终端和 ID 查询。另有 16 项 WindowCompositorTests 和 5 项 SurfaceBridgeTests 需要可见窗口，未纳入该组。锁屏时单独复测首帧提交仍超时。
- 外部 `osascript` 激活命令成功，查询窗口数及终端数时超时。解锁后运行[完整原生测试](HACKING.md)及 [AppleScript 查询](README.md#验证-applescript)，检查自动化授权。

## Mistty 独立标识和 Swift 类型迁移 · 2026-12-13

ReleaseLocal 0.6.2（构建号 53）从干净源码构建，验证了 arm64、签名、ZIP 校验和、安装后命令行输出和连续两次启动的 PTY。正式版、调试版及正式版上一份设置的有效配置均与升级前一致。迁移工具的重复执行、冲突保护和删除前复核可用以下命令复验。

~~~sh
swift -swift-version 6 Scripts/MigrateProfile.swift --self-test
~~~

- 独立终端的 18 套回归在优化构建和 AddressSanitizer 下均通过。342 份回放报告、100 次尺寸变化、11 项独立 Swift 契约和 69 项脚本测试均通过。
- 913 组配置、主题和快捷键与构建 52 的命令行输出一致。原 87 个接口的迁移审计通过。
- 本次 Xcode 测试通过 858 项，失败 21 项，跳过 0 项。失败集中在 SurfaceBridgeTests 和 WindowCompositorTests。测试时 macOS 处于锁屏状态，窗口未能按期提交首帧。离屏渲染通过。需要在可见桌面上复验这两个套件及 AppleScript 查询。

## Mistty 原生迁移 · 2026-12-13

本地 ReleaseLocal 0.6.2（构建号 52）已在无 Zig 的构建环境中验证。四个模块共用同一应用目标。原 87 个接口、存储表和 7 个过渡入口均通过迁移检查。复验命令见[开发与测试](HACKING.md)和[架构说明](ARCHITECTURE.md)。

- Xcode 原生测试通过 879 项，失败 0 项，跳过 0 项。此命令不含交互式 UI 测试。
- 18 套终端回归分别通过 AddressSanitizer 和优化构建。925 条输入流覆盖 3,582 个状态检查点，另核对 342 份基准报告和 100 次尺寸变化。
- 对照旧版 cghostty 0.6.2 时统一了渲染跟踪目录名称。913 组配置、主题与快捷键用例中，912 组文本一致。另 1 组的两条独立快捷键输出顺序不同，交叉载入后绑定和各自动作链一致。
- 用临时用户目录验证了首次启动、旧设置导入、重复升级、新旧配置优先级和 AppleScript 查询。打包后验证了 ZIP 校验和、应用签名、arm64 架构和兼容命令。

## 历史验证

以下记录保留对应版本的工程目录、工具链和命令。当前构建方式以 [README](README.md) 为准。

设置后台解析、草稿版本保护及保存冲突验证见
[2026-10-08 设置后台解析与草稿发布](Docs/validation/2026-10-08-settings-async.md)。

App/renderer 批次预算、消费者重新唤醒及整套原生验证见
[2026-10-08 App 与 renderer 消息调度](Docs/validation/2026-10-08-mailbox-scheduling.md)。

全项目主链路检查、搜索调度和配置交接重构见
[2026-10-08 项目主链路与重构顺序](Docs/architecture/2026-10-08-project-review.md)。

图片存储、解码/背景加载峰值和 GPU 提交足迹计量见
[2026-10-08 图片与提交资源](Docs/validation/2026-10-08-image-resources.md)。

资源所有权、共享 CF 释放服务及隐藏终端测量见
[2026-10-08 资源与共享释放服务](Docs/validation/2026-10-08-resource-services.md)。

生命周期、shader 释放、输入背压、配置恢复及原生异步缩略图验证见
[2026-10-08 生命周期与输入背压](Docs/validation/2026-10-08-lifecycle-backpressure.md)。

Mac 恢复显示候选机制、队列退出、关闭撤销及设置/搜索回归见
[2026-10-03 Mac 恢复显示与审查回归](Docs/validation/2026-10-03-native-recovery-review.md)。

宽字符选词、中文标点边界及反向换行修复见
[2026-09-27 选词与反向换行](Docs/validation/2026-09-27-word-selection-wrap.md)。

核心测试分离、职责拆分与 GPU 光标文字覆盖层测量见
[2026-09-27 核心测试分离与光标覆盖层优化](Docs/validation/2026-09-27-test-separation-overlay.md)。

缓存、输入与标签页整理见
[2026-09-27 渲染缓存、输入状态与批量关闭整理](Docs/validation/2026-09-27-render-input-refactor.md)。

光标连续搜索的时长修复与当前 120Hz 回调测量见
[2026-09-26 连续搜索重定向与刷新节奏](Docs/validation/2026-09-26-cursor-retarget.md)。

改动见 [2026-09-23 字体所有权、窗口时序及测试产物维护](Docs/validation/2026-09-23-lifecycle-cleanup.md)，此前记录见 [核心精简与原生异步修复](Docs/validation/2026-09-23-maintenance.md)、[续传跟踪移除](Docs/validation/2026-09-23-stream-cleanup.md) 和 [核心收敛与内嵌字体](Docs/validation/2026-09-23-core-cleanup.md)。

历史记录保留当时的实现和验证边界，不代表当前功能或资源布局：

- [截至 0.2.1 的验证历史](Docs/validation/history-through-0.2.1.md)
- [第一轮优化与外置字体方案（已被内嵌方案替代）](Docs/validation/optimization-validation-2026-09-23.md)
- [Inspector 移除与依赖清理](Docs/validation/inspector-removal-2026-09-23.md)

历史 `/tmp` 路径仅用于标识当时的运行，构建副本、结果包和截图已清理，不承诺文件仍存在。后续临时产物遵循 [开发说明](HACKING.md#构建缓存与磁盘占用)，复用目录并在汇总后清理。

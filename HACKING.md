# Mistty 开发

仅支持 macOS 27+、Apple Silicon，使用 Xcode 27+ 与 MSL 4.1。工具安装和首次构建见 README。

## 构建与验证

```sh
# 默认同时准备第三方依赖和资源并构建 Swift 应用
python3 Scripts/build.py native
# 仅生成 Xcode 需要的依赖和资源
python3 Scripts/build.py native --inputs-only
# 校验并复用相同配置的原生构建输入
python3 Scripts/build.py native --skip-core
# Swift 单元测试；自动跳过需要桌面交互的 UI 测试
python3 Scripts/build.py native --action test
# 指定一个尚不存在的结果包路径，便于在 Xcode 中查看测试结果
python3 Scripts/build.py native --action test --result-bundle macos/build/TestResults.xcresult
# 真实桌面 UI 回归；需要可交互的 macOS 会话
python3 Scripts/build.py native --action test --ui-tests --only-testing MisttyUITests/MisttyObservationUITests
# 与 CI 一致的 Swift 格式检查
swiftlint lint --strict --no-cache
# Pure input/bridge/transaction tests; no app or window is launched.
python3 Scripts/check-native-contracts.py
# 显式启用隐藏终端资源/线程探针；1...32 个 surface，普通测试默认不启用。
python3 Scripts/build.py native --action test --resource-probe-surfaces 8 \
  --only-testing MisttyTests/RendererResourceProbeTests
# 原生终端回归和内存检查
python3 Scripts/build.py test-native
python3 Scripts/build.py test-native --sanitize --suite grid --suite images
python3 Scripts/check-versions.py
python3 Scripts/check-swift6.py
# 工作流校验（brew install actionlint shellcheck；actionlint 会调用 PATH 上的 ShellCheck）
actionlint
# 单独编译 TerminalCore，使用 AddressSanitizer 验证屏幕、历史页和 Unicode
sh Scripts/check-terminal-core.sh
# 配置、快捷键和字体直接运行原生测试
python3 Scripts/build.py native --action test --only-testing MisttyTests/ConfigTests,MisttyTests/CoreTextFontCollectionTests
# 验证构建入口拒绝其他平台、Intel Mac 和被移除的独立产物
python3 Scripts/check-scope.py
# 只检查原生业务层与内部 C 桥接边界（范围检查也会运行）
python3 Scripts/check-bridge.py
# 对实际发布包增加身份、arm64、资源、签名检查
python3 Scripts/check-scope.py --app macos/build/ReleaseLocal/Mistty.app
```

原生测试共享 `NSApp` 和窗口。PTY 剪贴板回归使用私有粘贴板。测试计划串行执行，桌面测试使用单一交互会话。

`--action test` 默认将应用、测试 runner 和 DerivedData 放到 `$TMPDIR/mistty-tests-<checkout-hash>`，避免运行时读取文稿目录中的构建资源。`--build-dir /absolute/path` 可覆盖产物目录；测试配置及工作目录也使用非受保护路径。源码仍可留在文稿目录。Xcode 直接运行使用用户主目录作为工作目录；日常使用请运行安装到“应用程序”的发行版。终端命令主动读取文稿中的项目仍受 macOS 权限管理，若不希望授权，请将项目放在 `~/Developer` 等非受保护目录。

应用的构建、原生测试和打包只需要 Xcode、Metal 工具链和 Python 3。首次构建会下载六份依赖，并按 `Dependencies/native-dependencies.json` 校验 SHA-256。下载归档保存在 `.native-cache/`。Apple Clang 编译 PCRE2 和 Wuffs。Xcode 链接 `native-out/lib/libpcre2-wuffs.a` 中的 32 个第三方对象，使用 `include/module.modulemap` 中的私有布局，并将两份字体和 Unicode 表写入只读段。

Swift 生成器读取 `Resources/Config/options.json`、`Resources/Input/actions.json` 和 `Resources/CLI/commands.json`，生成设置目录、帮助、命令定义和编辑器补全。构建时会核对配置项和快捷键动作与 Swift 定义一致。`--docs` 额外生成 HTML 和 man 手册，需要安装 Pandoc。

版本取自 `VERSION`。`native-out/.manifest` 记录工具链、SDK、版本、优化模式、手册选项、源码与全部产物的摘要。默认按需重建。`--skip-core` 只复用匹配的输入，遇到缺失或变化就退出。`python3 Scripts/build.py core` 是 `native --inputs-only` 的兼容入口。

Swift 改动使用 `swiftlint lint --strict --fix`。终端测试默认使用 Swift 优化编译。传入 `--sanitize` 启用 AddressSanitizer 和 `-Onone`。可重复使用 `--suite` 在一次编译中选择多组测试。

应用端的 `BenchmarkTests.nativeTerminalStream` 在原生测试中默认运行。它先生成 1,200 行包含中文、组合字符和颜色的固定输入，经真实 PTY 读入，核对退出备用屏后的完整行序和内容。用 Instruments 分析这项测试时，耗时包含调度和轮询。独立回放工具直接编译生产 Swift 代码。`MISTTY_REPLAY` 省去应用事件和窗口绑定。

### 原生终端回归

`python3 Scripts/build.py test-native` 编译生产 Swift 代码并运行终端回归，无需 Zig 或窗口。可重复传入 `--suite` 组合选择 `grid`、`images`、`keyboard`、`launch`、`pty`、`editing`、`effects`、`clipboard`、`export`、`utf8`、`base64`、`osc`、`tmux`、`selection`、`search`、`links`、`accessibility` 和 `lz4`。测试程序放在 `macos/build/bin/terminal-tests`，不打入应用包。

```sh
python3 Scripts/build.py test-native --sanitize
python3 Scripts/build.py test-native --suite osc --suite tmux
python3 Scripts/build.py test-native --suite editing --suite effects --suite clipboard --suite export
python3 Scripts/build.py test-native --suite search --suite links --suite accessibility
GHOSTTY_LZ4_SLOW=1 python3 Scripts/build.py test-native --suite lz4
```

新增用例放在 [终端回归目录](Tests/Fixtures/Terminal/tests/README.md)。涉及剪贴板授权、窗口、PTY 或 GPU 的行为还需运行应用测试。

### 原生终端回放与基准

```sh
python3 Scripts/build.py bench
python3 Scripts/check-native-bench.py macos/build/bin/mistty-bench
macos/build/bin/mistty-gen +styled --seed=64 --records=5000 --style-rate=0.5 --weight-three=1 > /tmp/styled.vt
macos/build/bin/mistty-bench +terminal-formatter --mode=report --pin-map=true --data=/tmp/styled.vt
macos/build/bin/mistty-bench +screen-clone --mode=hold-partial --data=/tmp/styled.vt
```

`bench` 默认使用 Swift `-O`。`--sanitize` 构建带 AddressSanitizer 的调试工具。`mistty-gen` 支持 `+ascii`、`+utf8`、`+styled`、`+osc` 和 `+kitty`。`--records` 限制输出的块、行或指令数量，省略时持续输出。先生成数据，再用相同文件、尺寸和参数串行测量。中文和样式数据可用固定种子复现。`+screen-clone --iterations=N` 可缩短功能检查。`clone` 复制可见行所在的物理页，`render-locked` 计入实际加锁开销，`hold-*` 测量原生帧和图片捕获。迁移后的计时需要重新建立基线。

`check-native-bench.py` 核对 19 份输入、两种列宽、三个区域和三种输出格式组成的 342 份旧版结果，覆盖行列数、字节数、内容及原始位置哈希。它也运行全部 13 条基准命令和 5 类生成器。固定参考值放在 `Scripts/benchmark-fixtures`，日常运行无需旧可执行文件。

用 `python3 Scripts/build.py bench --prefix /tmp/mistty-before` 保存改动前的回放工具，再用同一条命令将候选工具输出到另一个目录。该构建目标生成 `bin/mistty-bench` 和 `bin/mistty-gen`。运行 `python3 Scripts/check-terminal-replay.py /tmp/mistty-before/bin/mistty-bench /tmp/mistty-after/bin/mistty-bench` 默认回放宽字符与组合字符编辑、备用屏、主屏恢复和带样式与链接的长历史，共 48 项对照。命令末尾传入一个或多个 VT 文件路径时，只回放指定输入。工具按两种列宽分别对照活动屏、历史和全屏的纯文本、VT 输出及源坐标映射摘要，任一组合有差异都会列出并返回失败。PTY 回包、剪贴板授权等副作用由对应的集成测试覆盖。

## 构建缓存与磁盘占用

应用、原生终端测试和基准工具使用同一把 `.mistty-build.lock`，避免并发修改生成目录。构建进程退出后系统释放锁。依赖归档保存在 `.native-cache/`，校验过的生成文件位于 `native-out/`。

应用构建默认复用 `macos/build`，原生测试默认复用 `$TMPDIR/mistty-tests-<checkout-hash>`。日常验证沿用这些固定目录，不要为每次修改另建 `*-build` 或 `*-v2` 目录。只有需要同时保留修改前后两个版本作比较时才指定不同的 `--build-dir`，比较结束后删除这些独立构建目录。

未指定结果包或自定义构建目录时，原生测试把结果存入测试构建目录的 `ManagedTestResults`。构建入口在项目锁内提取摘要，并保留最近 1 次成功、2 次失败的结果包，结果包总量不超过 512 MiB；超大结果也可能删除，但保留最近 20 份小型 JSON 摘要。中断后的不完整结果视为失败。清理只识别此入口生成的命名，不跟随符号链接。

显式指定的 `--result-bundle` 和自定义 `--build-dir` 由调用者管理，不参与自动保留策略。指定的结果包路径必须尚不存在，Xcode 不会覆盖旧结果包。重复验证应在确认上一轮测试已结束、摘要已记录后，清理上一轮结果包及导出附件，再复用同一路径。旧的 `DerivedData/Logs/Test` 结果不自动迁移或删除；导出的截图也需要单独管理。

清理后同时检查目录大小和卷的实际可用空间。打开文件的进程（包括共享项目目录的虚拟机）可能继续占用已经删除的缓存；此时目录变小并不等于磁盘空间已释放。用 `lsof +L1` 查明持有者，待相关任务结束、进程关闭文件后再核实空闲空间，不要自动终止应用或虚拟机。

原生应用和终端测试任务只缓存 `.native-cache/*.tar.gz`，键由依赖清单决定。

## 工具链与依赖

C 依赖版本表直接从 `Dependencies/native-dependencies.json` 生成，见 `Dependencies/README.md`。更新依赖及生成文件后运行 `python3 Scripts/check-versions.py --update-docs`，再运行默认检查。检查同时核对版本与源码归档 URL；默认模式只读，表格过期时给出更新命令。Wuffs 按源码提交快照记录，维护状态和生成说明保留为人工维护的正文。

链接与路径识别使用 PCRE2，渲染高亮和点击定位共用 UTF-8 匹配及资源预算。修改匹配行为时运行 `python3 Scripts/build.py test-native --suite links`，核对 URL 与路径、Unicode 字节位置、命中缓存和高亮范围；tmux 控制消息由字节字段解析器处理，对应 `python3 Scripts/build.py test-native --suite tmux`。封装和升级说明见 `Dependencies/pcre2/README.md`。

原生界面直接使用 macOS 27 基线可用的 API，不再保留旧系统 Backport 或 Ventura 标签栏资源。`SelectionTextField` 仅负责搜索模型的字符串选区与 SwiftUI `TextSelection` 之间的绑定转换。

### TerminalCore 独立验证

`Scripts/check-terminal-core.sh` 只需要 Xcode 工具链和锁定版本的 Wuffs 源码与 Unicode 数据。默认查找已下载的源码。也可显式传入两个路径。

```sh
sh Scripts/check-terminal-core.sh /path/to/wuffs-v0.4.c /path/to/ucd
```

验证脚本在临时目录里编译 Swift 生成器、Unicode 常量、Wuffs 和 TerminalCore 的全部 Swift 源文件。测试程序让宿主回调保持为空，校验字符宽度和字素边界，并循环执行光标所在页扩容、超链接、主备屏切换、缩放、重置及释放。通过 `-Demit-unicode-table-gen` 导出的 `props-unigen` 现在使用 `props-unigen /path/to/ucd` 生成同一份 Unicode 常量表。升级依赖时，先检查 Wuffs 源码摘要、全量字符属性、字素边界和字体使用的 Emoji 区间，再同步更新脚本里的摘要。应用集成仍需运行 Xcode 测试和链接审计。

## Swift 6 并发约定

所有原生 target 的 Debug、Release、ReleaseLocal 均使用 Swift 6 语言模式、完整并发检查和 Swift warnings-as-errors。主应用和单元测试默认隔离到 MainActor，启用 Approachable Concurrency；XCTest UI 测试保留非隔离默认值，UI 测试的界面入口显式标记 MainActor。CI 的 `Scripts/check-swift6.py` 读取 Xcode 项目检查这些构建约束。迁移原则参考 [Swift 官方并发迁移指南](https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/incrementaladoption/)。

- UI 状态、窗口恢复、定时器和 UI 析构留在 MainActor；析构使用 `isolated deinit`，不假定任意线程释放对象都安全。
- 颜色转换和输入枚举等纯值操作显式 `nonisolated`。
- 核心的 `wakeup_cb` 是明确非隔离的 Sendable C 回调，只负责把 tick 排入主队列。其他 UI 回调遵守核心主线程调用约定。通知权限等系统后台回调必须主动切回主线程。
- `MainActor.assumeIsolated` 只用于已注册在主运行循环/主队列的同步回调，以及 AppKit 的同步加载、Cocoa scripting 入口。少量 `nonisolated(unsafe)` 局部引用用于传递尚无隔离标注的 Objective-C 参数/返回值；作用域只覆盖同步调用，配合运行时主线程断言，不声明这些系统对象可以任意跨线程共享。
- 拖放提供器通过 `Mutex` 保护异步加载结果，再完成 AppKit 要求的同步返回。终端详情通过 Observation 同时观察标题和路径，以一秒为失败截止时间，元数据就绪后立即继续。快捷指令缩略图直接生成最长边 256 像素的 PNG，在实体中保存编码结果供重复展示复用。
- Swift Testing 的参数化数据必须能安全传递；依赖 UI 隔离的泛型类型在测试函数内部构建，保持原有案例覆盖。

## 内部名称

Xcode 工程、scheme 和 Swift 模块均为 `Mistty`。应用业务类型由 Swift 声明。终端协议、TERM 和转义序列遵循各自规范。旧配置的单次迁移见 [README](README.md#从-cghostty-升级)。

## 手动运行验证

使用应用的绝对路径启动，避免命中另外安装的 Ghostty。验证终端可执行命令、UTF-8 输出、分屏、标签页，以及修改配置后重启应用生效。AppleScript 必须继续受 `macos-applescript` 设置保护。

独立测试配置在 Debug 下可通过 `MISTTY_CONFIG_PATH` 指定；该文件仅作为首次迁移种子，内部设置隔离在其同级 `.settings-state-<文件名>` 目录。重启测试需要通过设置 UI 保存，不能继续修改已迁移的旧文件。ReleaseLocal 使用 `--config-default-files=false --config-file=/absolute/path/test.ghostty` 启动可执行文件。Release 不读取这个 Debug 专用环境变量，不要把个人 shell 的标题更新误判为隔离故障。

## 构建服务

构建脚本准备 arm64 第三方静态库、命令目录、Unicode 数据、字体和应用资源。版本来自 `VERSION` 或显式 `--version`。

命令面板使用 `Sources/App/Features/Command Palette/CommandPalette.xcstrings`，支持英文、简体中文、繁体中文和日文，随 macOS 应用语言选择译文。新增内置命令时同步标题、说明和三套译文，运行 `python3 Scripts/check-localizations.py` 检查覆盖。自定义命令文本及动作标识不参与翻译。原有译者署名见 `Docs/TRANSLATORS.md`；其他语言可从 Git 历史查询。构建无需 gettext。

默认文楷 Medium 使用 `@embedFile` 编入核心，由 CoreText 直接从内存加载，不依赖应用 Resources 中的 TTF 文件。字体测试校验嵌入数据的 SHA-256，并覆盖中文、合成粗体与斜体。OFL 许可仍随应用分发。终端字体统一使用 CoreText。Inspector 及 Dear ImGui、FreeType、libpng、独立 zlib 依赖已移除；常规日志和自动化测试保留。Kitty 图像的 PNG 解码与 zlib 解压均由 Swift 直接调用 Wuffs。

Inspector 菜单、命令面板入口和默认 `super+alt+i` 绑定已移除。旧配置里的 `inspector:toggle/show/hide` 动作会报无效动作，应删除对应绑定；其他快捷键和配置继续生效。

`+list-themes`、`+list-colors`、`+list-keybinds` 只输出文本，`--plain` 保留兼容。主题名称、主题文件加载及配置中的 `theme = ...` 不变；不再提供终端交互预览或自动写入主题配置。

Metal 编译通过 `xcrun --toolchain Metal` 调用安装的工具链。缺失时先执行 `xcodebuild -downloadComponent MetalToolchain`。无需 Linux 容器、Nix、Flatpak、Snap、独立 CMake SDK 或网站数据生成环境。

## Surface 渲染会话回归

`python3 Scripts/build.py test-native --suite keyboard --suite launch --suite pty --suite effects`
覆盖按键和鼠标编码、环境变量与 Shell 集成、启动输入顺序、真实 PTY 背压及终端应答。
加上 `--sanitize` 可在 AddressSanitizer 下复查。独立测量写入资源时，停止其他构建和基准，
运行 `python3 Scripts/benchmark-pty-write.py after --out /tmp/mistty-pty-after`，使用尚不存在的输出目录。

原生 `SessionWorkerTests` 和 `TerminalRenderWorkerTests` 验证启动失败后的重试、并发关闭、故障传递和定时任务。
Swift `SessionGrid` 持有网格、互斥锁和渲染队列。关闭时先封闭队列，唤醒等待空位的
生产者，停止搜索，再等待会话和渲染线程退出。随后释放场景、选区锚点和网格。
原生 `SessionMailboxTests`、`PaneUpdateCycleTests` 和 `SurfaceLifecycleTests`
覆盖锁交接、历史压缩复查、回调清空和队列背压下的关闭。

原生 `renderSessionReleasesAfterQueuedFontAndDisplayChanges` 验证连续字体、尺寸、
可见性与焦点切换后立即释放。桌面 `MisttyCursorMotionUITests` 和
`MisttySurfaceLifecycleUITests` 分别验证实际绘制与标签/分屏撤销后的会话连续性。

## Surface 搜索会话回归

`python3 Scripts/build.py test-native --suite search` 检查请求合并与顺序、分配失败恢复、
压缩历史、跨页匹配、窗口重排、前后台切换和关闭时清空高亮。
应用和回放共用 SessionSearch 管理查询、刷新与退出，
TerminalSearchIndex 负责页面缓存、选中项定位与跨屏幕状态。先解除变更订阅，
再等待搜索队列退出，最后释放网格和场景。独立验证脚本还检查跨页重叠匹配、
渲染坐标、选择及重置后的锚点释放。

原生 searchTracksHistoryReflowAndAlternateScreen 检查 600 行中英文历史、
反向定位、首尾循环、窗口缩放、备用屏幕及多行搜索。
searchRefreshesFromPTYChangesAndAfterVisibilityRestoration 覆盖快速替换和隐藏后的刷新。

原生 `activeSearchReleasesWithSurfaceAfterReplacingLongQueries` 检查长查询替换、
清空重启和活动搜索随最终 Surface 释放。桌面
`MisttyObservationUITests/testSearchCountsNavigateClearRestartAndClose` 检查结果计数、
前后导航、无结果、清空后重启及关闭搜索所在分屏后继续输入。

## 渲染与光标回归

`nu macos/build.nu --action test` 中的 `TerminalFrameSchedulerTests` 覆盖光标闪烁、
Kitty 动画的绝对截止时间、持续输入不推迟已有唤醒、隐藏取消与停止后的回调。
Swift Renderer 为每个 surface 管理计时器，窗口合成器负责 DisplayLink。

原生测试中的 `TerminalCursorSolverTests`、`TerminalCursorTrailTests` 和
`TerminalCursorMotionTests` 覆盖八方向运动、12% 形变、单格持续输入、改向、
隐藏与恢复、Vim 形状切换，以及帧提交、取消和失效后的历史。
`Sources/Renderer/Bridge/GlyphAtlas.swift` 中的 `rasterizeGridSprite` 负责分派字形。
`TerminalDecoration.swift` 定义光标和文字装饰使用的私有码点。矩形使用灰度遮罩，点状和波浪下划线使用路径栅格化。
修改后运行 `TerminalGlyphGeometryTests` 和 `TerminalGlyphOffscreenTests` 核对字形覆盖、光标绘制行和离屏栅格化。
长距离从静止逐渐加速，单格输入保持快速响应，主体最长 160ms。
连续搜索重定向同时考虑目标间距与主体剩余距离，避免把未完成的长跳压入单格时长。
尾部使用最近 40ms 的历史位置，最多保留 32 个记录；不设像素长度上限。
检查 30/60/120/240Hz 下八方向、三种光标的连续帧轨迹接回上一帧主体，
以及快速转向、绘制中断、未提交采样不记入历史、恢复后收拢和形状切换清空。
连续输入覆盖 8、16、33、60、100ms 间隔；每段检查整个时间序列，
而非只检查重定向时的位置连续或某一帧前沿更宽。

`python3 Scripts/build.py native --action test --ui-tests --only-testing MisttyUITests/MisttyCursorMotionUITests`
使用 16pt 字体和单格 PTY 移动，分别启用和关闭垂直同步。
两组分别使用较大留白和零留白，防止屏幕坐标重复投影裁切光标。
检查左右上下、斜向及最小化恢复后的连续帧。
逐帧查找完整主体并验证内部实心区域，防止尾部的包围盒掩盖主体压窄；
同时检查快速重复输入时实际出现尾部。
长距离横向、竖向、斜向跳转逐帧检查像素连通，尾部不得与主体脱离；
三种光标均须拍到超过旧长度上限的尾部。
增加每 32ms 转向的连续跳转，检查历史轨迹转弯处的真实 Metal 连通性。
跨帧连接由核心的连续提交序列验证；桌面截图不是逐显示帧录像。
细线和下划线均验证原生 3 像素、移动时放大和停止后精确恢复。
它不替代实际 Vim 物理按键、输入法及不同显示器的手动验收。

同向重定向检查速度接续、到达期限与无过冲；强反向取消旧方向惯性，
转弯侧向偏移限制在四分之一个单元格宽度以内。
尾部渐细按路径长度计算，直线中间点压缩后仍保留上一帧位置和转折。
帧缓存回归检查每个轮换槽独立更新、上传失败不提交版本和资源重建失效；
桌面像素回归交替修改文字/背景颜色，并检查闪烁与常亮切换。

### 前台完整终端帧时钟实验

普通构建只编译 CAMetalDisplayLink。帧时钟实验须显式使用 ReleaseLocal 编译条件：

```sh
python3 Scripts/build.py native --configuration ReleaseLocal --clock-experiment metal \
  --build-dir /private/tmp/mistty-clock-build
python3 Scripts/run-window-clock-experiment.py \
  /private/tmp/mistty-clock-build/ReleaseLocal/Mistty.app \
  /private/tmp/clock-metal-run1 --samples 200 --drawables 3
python3 Scripts/summarize-window-clock-experiment.py /private/tmp/clock-metal-run1
```

正式构建和诊断构建都只使用 CAMetalDisplayLink；`metal` 编译条件只启用自动化负载入口。
动画使用系统提供的预计呈现时间，实际呈现回调仅用于测量，不反馈校正动画时钟。

脚本创建隔离配置、偏好、工作目录和真实 PTY/nvim 会话，以正常应用进程运行前台窗口，
不使用 XCTest 作为延迟测量宿主，也不修改用户配置。需要保持桌面解锁且实验窗口处于前台。
`--phases echo-active,mixed` 可选择扩样本场景；完整矩阵默认包含所有场景。
`--rate system` 使用与正式构建相同的系统默认帧率策略；默认 `--rate max` 请求屏幕最高帧率。
窗口 GPU 时间线按同一帧序号关联首次提交、开头清屏的 GPU 开始、末尾屏障的 GPU 结束和呈现时间。
新增清屏反馈仅在 `render-trace` 已开启的 surface 上注册；关闭诊断时不增加该反馈。
`enqueue_to_gpu_start_ms` 包含队列/drawable 等待；`gpu_window_span_ms` 包含中间 CPU 提交间隙，
不是纯 GPU 执行时间；`gpu_end_to_display_ms` 表示 GPU 完成后到系统报告呈现的时间。
缺失、零呈现或时间顺序异常分别计数，不补零或钳制；异步反馈按帧序号归入原阶段。
运行目录必须不存在。保存每次 `result.json`、trace 和汇总，失败轮次不得覆盖或静默忽略。
暂停间隔不计作连续呈现掉帧；`clock_wakes` 只表示窗口信号处理次数，不是进程唤醒或能耗。
预先约定与结果见 [窗口帧时钟验证](Docs/validation/2026-09-27-window-clock-plan.md)。

### 渲染性能对比

使用相同的 ReleaseLocal 配置运行优化前后负载：

```sh
python3 Scripts/build.py native --configuration ReleaseLocal --action test --ui-tests \
  --only-testing MisttyUITests/MisttyRendererPerformanceUITests \
  --result-bundle /private/tmp/renderer-perf.xcresult
xcrun xcresulttool export attachments \
  --path /private/tmp/renderer-perf.xcresult \
  --output-path /private/tmp/renderer-perf-attachments
python3 Scripts/summarize-render-trace.py /private/tmp/renderer-perf-attachments
```

测试依次运行静止、持续输入、长跳、Kitty 动图并行和随后新增分屏。
每场景预热 1 秒、观测 6 秒；等待窗口标题与窗格就绪后才计时。
测试动作启用 `MISTTY_TESTING`，隔离配置和偏好；普通发布构建不启用。
记录 draw 路径墙钟耗时（包含等待帧槽，不是进程 CPU 使用率）、
Metal GPU 执行时间、帧间隔、复制字节、尾部段数和动画定时器唤醒。
诊断开销也在结果中，单次 GPU/CPU 波动不能用于承诺耗电或全面提速。
配置 `render-trace = true` 启用记录，默认 `false`。
`render-trace-directory` 指定绝对输出目录（默认 `/tmp/mistty-render-trace`，自动创建）。
只设置目录不会开启记录；旧的 `CGHOSTTY_RENDER_TRACE` 环境变量不再启用记录。
修改后重启 Mistty 生效。
关闭时不创建日志线程或缓冲区，也不采集新增时间戳。开启时，每个 surface
使用有界的 256 条内存缓冲和一个 utility 优先级写入线程，累计 64 条后批量写盘；
退出时刷新剩余记录。刷新回调、GPU 完成回调和绘制线程只尝试写入缓冲，
遇到锁竞争或缓冲已满就丢弃并计数，不等待磁盘。`trace_records_dropped`
非零时应将统计视为不完整；开启诊断仍有计时、原子操作和后台 I/O 开销。

新增 `vsync_interval_ms`（不跨 DisplayLink 停启统计）、`draw_lock_wait_ms`、
`draw_total_ms`、`swap_chain_rebuild_ms` 和 `main_queue_wait_ms`。
`present` 记录的是 CALayer 接受画面的时刻，不是显示器实际扫描输出；
同步重绘单独计数，不以零排队时间稀释异步帧的等待分布。
原始 CSV 中 `state` 的两个值分别为 focused、visible，可用于对照前后台切换。
`presentation_drops` 区分过期、合并、尺寸不匹配、隐藏/关闭失效和缓冲复用。
合并帧数不等同于屏幕掉帧数。

手工排查时可直接启动指定构建并汇总本地目录，无需导出 xcresult：

```sh
./macos/build/ReleaseLocal/Mistty.app/Contents/MacOS/mistty \
  --render-trace=true --render-trace-directory=/private/tmp/mistty-render-trace
# 退出这个诊断实例后，最后一个不足 64 条的批次也会写入。
python3 Scripts/summarize-render-trace.py /private/tmp/mistty-render-trace
```

帧提交使用一个主线程待处理任务和最新帧邮箱。序号在 GPU 提交前分配，
同步重绘、隐藏/关闭与缓冲复用会淘汰旧提交；排队任务独立持有 layer 和邮箱，
不持有已释放 renderer 的裸引用。`PresentationQueue`、`Trace` 核心测试
分别覆盖乱序/合并/失效和非阻塞丢弃/并发计数/退出刷新；原生
`focusVisibilityChangesAndSynchronousDisplayKeepRendering` 覆盖真实 Metal
绘制下的焦点、可见性和同步重绘交错，但不替代电影并行播放时的实测。
报告见 `RENDERER_PERFORMANCE.md`。

Metal 4 每个在途帧独占可复用的命令缓冲区、分配器、参数表与 residency set，GPU 完成后才允许重用。
开启 `MTL_DEBUG_LAYER=1` 运行应用可检查 Metal API；交互验收需覆盖单步、快速输入、连续导航、斜向移动、中文宽字符、选区、失焦和缩放。
CI 使用 GitHub `xcode-27` arm64 预览镜像，并在运行测试前验证系统为 macOS 27+。
`Scripts/metal-capabilities.swift` 单独报告运行时设备的 Metal 4 能力与编译器创建结果。
两项真实 GPU 帧/图片测试在没有支持 Metal 4 的设备时明确跳过；设备声明支持而初始化失败时仍失败。
其余原生测试照常执行。CI 摘要列出失败断言和跳过项；跳过 GPU 测试不代表渲染验证通过，
发布前应在具备 Metal 4 的 Apple Silicon Mac 上完成原生回归。

原生 CI 检查严格 SwiftLint、版本记录和工作流语法。独立的 terminal 任务运行原生内存检查与优化构建对照测试。打标签发布需要两个任务都通过。`.github/actionlint.yaml` 补充校验器尚未内置的 `xcode-27` 官方预览标签，不改变 runner 的选择方式。日志与指定的 `.xcresult` 结果包以 `mistty-ci-diagnostics` 产物保存 14 天，失败时也尝试上传；打包 ZIP 和校验文件仍使用独立的 `mistty-macos-arm64` 产物。Action 的实际提交由 `.github/workflows/actions.lock` 固定，缓存键包含 SDK 构建号和工具链记录。

工具安装后，`Scripts/record-build-environment.py` 记录 macOS、架构、Xcode、SDK、Swift、Metal、Clang、Nushell、SwiftLint、actionlint 和 Python 的实际版本。报告写入 `macos/build/ci-logs/environment.md`，同时显示在 Actions 运行摘要中，并随诊断产物上传。工具安装失败时也尝试记录，缺失或失败的命令标记为 `Unavailable`；报告本身不替代构建检查。Homebrew 工具随安装时可用版本变化，环境记录用于定位差异，不代表整个构建环境已完全固定。仅记录选定的公开 runner 元数据，不导出完整环境变量。

本地可运行 `python3 Scripts/record-build-environment.py` 查看相同格式的报告。

### Actions 依赖锁文件

`.github/workflows/actions.lock` 由 GitHub 官方 `github/gh-actions-lock` 生成，记录工作流依赖的提交及来源仓库身份。修改 `uses`、新增或删除工作流时，在同一批改动中更新锁文件并审查完整 diff。首次迁移以现有 SHA 为基线，不顺便升级 Action；工具可能重写引用，因此同时核对工作流及锁文件里的实际提交。不要手工填写或修补锁文件。

工具固定版本和 Apple Silicon 二进制 SHA-256 保存在 `Scripts/actions-lock-toolchain.json`。安装器在将下载文件安装到目标路径前验证摘要，缓存文件也重新检查；直接运行官方扩展的同一个二进制，无需修改全局 gh 扩展目录。更新工具时，核验官方发行资产及摘要，再修改这份记录并执行安装器测试。该工具目前处于 Public Preview，升级时须核对命令和锁文件格式兼容性。

联网生成和验证需要 GitHub 认证。安装 GitHub CLI 并通过 `gh auth login --hostname github.com` 登录；确保 `gh` 在 PATH 上，以便工具读取系统凭据存储中的登录。然后在仓库根目录运行：

```bash
actions_lock_bin="$(bash Scripts/install-actions-lock.sh)"
"$actions_lock_bin" --version
"$actions_lock_bin" --no-interactive
"$actions_lock_bin" --verify --no-interactive
git diff -- .github/workflows
```

`--verify` 是只读在线检查；`--verify-local` 是无需登录的离线覆盖检查，不验证锁定提交和仓库身份，不能替代 CI 的在线检查。`--relock` 仅用于有意更新上游引用；遇到提交不可达、身份变化或标签移动时先调查原因，不把 `--accept-moved` 作为常规修复命令。

CI 在 checkout 后、安装编译工具和运行测试前执行在线检查，使用当前 job 的只读 `GITHUB_TOKEN`；校验失败即停止该 job。工具版本写入日志与环境报告，校验日志保存在 `macos/build/ci-logs/actions-lock.log` 并随诊断产物上传。checkout 不持久化 Git 凭据；release job 仍通过其步骤环境里的令牌创建草稿 Release。

验收依次包括：安装器正常下载/缓存与失败回归、`--verify-local`、`--verify`、actionlint，以及推送获准后使用现有 `workflow_dispatch` 手动运行。仅 `v*` 标签推送自动构建，普通分支与 PR 不新增触发。锁文件由开发阶段生成并提交，CI 不自动写回；成功接入并验证后，再按仓库实际可用能力评估 Require lockfile 策略。后续修改策略或启用依赖更新机器人单独处理。

锁文件范围是 Actions 依赖；Homebrew 工具、Xcode/SDK/Metal 和其他 `run` 命令下载的程序各自维护版本与完整性。参考 [GitHub 锁文件文档](https://docs.github.com/en/actions/concepts/security/workflow-dependency-lockfiles)、[官方生成器](https://github.com/github/gh-actions-lock) 和 [强制策略指南](https://docs.github.com/en/actions/how-tos/administer/enforce-workflow-lockfiles)。

## UI 状态与原生交互

整体所有权与线程边界见 [ARCHITECTURE.md](ARCHITECTURE.md)，原生 UI 约定见
[UI_ARCHITECTURE.md](UI_ARCHITECTURE.md)。SwiftUI 内容读取
Observation 模型；窗口由 `TerminalWindowState` 保存共享显示状态，终端区域由
`Mistty.SurfaceState` 保存显示状态。AppKit 控制器负责窗口、焦点、关闭与恢复，
原生 SurfaceView 负责输入，由 TerminalSession 持有核心句柄。UI 重建不能重建终端会话。
生命周期区分暂时脱离窗口和最终释放：移动、关闭后的撤销保留会话；脱离时撤销本地事件监听、焦点及可见状态，
附着时刷新显示器与可见状态，最终释放才取消视图任务和释放句柄。旧滚动容器只能操作仍属于自己的原生视图。
核心 userdata 指向句柄持有的 SurfaceCallbackContext，内部弱引用视图，迟到回调必须处理视图已释放的情况。
修改此路径需运行 `SurfaceLifecycleTests`、`MisttySurfaceLifecycleUITests`，并回归 `MisttyObservationUITests`
和 `MisttyTitlebarTabsUITests`。撤销测试需要验证原 shell 状态与输入焦点，不能仅检查分屏或标签数量。
已加载终端窗口的控制器由原生层持有，关闭时释放；不能依赖 SwiftUI 对状态模型的引用延长控制器寿命。

状态观察使用可取消的 Observation 任务；搜索任务在查询替换、关闭和释放时取消。
剪贴板确认是有一次性完成语义的请求，通过原生操作入口递送，不从合并后的显示状态推断。
窗口、标签和分屏命令通过 `Mistty.App.windowRegistry.owner(of:)` 找到当前归属，
再调用有明确参数类型的控制器方法；不广播内部窗口命令，不使用字符串字典传参。
普通窗口列表、最近主窗口和层叠位置也由该注册表按 App 隔离；列表保留 AppKit 标签顺序。
窗口加载时弱注册，关闭时立即注销，不以控制器销毁作为窗口关闭的判据。强引用保活仍独立。
原生业务层、Helpers、AppDelegate 和 SurfaceView 不导入 PlatformSupport，不直接使用 C 句柄或分配/释放 API。
固定菜单命令、分屏、字体、滚动、搜索、输入及显示状态统一经过 `Mistty.Surface`；
只有用户配置驱动的动作保留 `perform(action:)` 字符串入口。键盘与鼠标按钮调用必须保留核心的消费结果。
文本读取返回已复制的 Swift 值，C 文本和字体所有权在桥接内处理。
`Mistty.App` 管理 App 资源，`Mistty.App+Callbacks.swift` 负责反向回调转换，
OSC 52 和 OSC 5522 经 Swift 会话队列提交。`KittyClipboardStream` 独占未完成的写入，
提交后交给 App 处理系统剪贴板。`ClipboardConfirmationRequest` 只允许一次确认或取消，
确认时重新检查当前权限，并使用原预览快照。终端硬重置使旧 Kitty 授权和待确认请求失效。
用户粘贴经 `Surface.pasteClipboard` 生成单条 PTY 写入，模式 5522 下只读取类型列表。
`Scripts/check-bridge.py` 随范围检查执行，防止 UI 再引入 C ABI 依赖。
配置分为 `Mistty.ConfigHandle`（分配/加载/克隆/诊断/释放）和 `Mistty.ConfigSnapshot`
（47 项原生设置、六项窗口字段及加载/诊断状态的不可变副本）。`Mistty.Config` 一次替换一整代
句柄与快照；现有属性只转发快照，不再读取 C。窗口与 Surface 的显示投影显式接收快照。
全局配置先发布到 App，再发送同步通知；Surface 回调保持局部作用域。
只读、渲染健康、按键序列和键表状态通过带类型参数的 SurfaceView 方法传递；
只读保持同步，其他显示状态保留原有主队列更新顺序，不再借助通知字典中转。
快照读取器集中处理普通值和字符串复制，显式区分未加载配置与读取失败时的默认值。
增加原生设置时，把转换放进快照解码并补齐热重载/所有权验证，不在 UI 或 Config facade 追加 C 查询。
原生界面读取 Swift 配置快照。新增字段时更新 NativeOptions 的声明和默认值，核对序列化、设置目录和 `Resources/Config/options.json`。
可选位置和颜色有显式存在标记。命令面板和 App Intents 共用 Swift 固定命令表。
修改字段类型或桥接规则时，运行`ConfigTests`、`ConfigSnapshotTests` 和 `MisttyConfigSnapshotUITests`。
快捷键查询、动作参数解析、菜单反查和配置优先级由 App 模块负责。
设置编辑器使用独立草稿句柄，绝不修改 App/Surface 正在使用的配置。`SettingsStore` 原子保存应用内部 JSON，
以文件锁和 revision 拒绝过期草稿，成功记录同时保留上次有效输入。首次迁移复制主文件及引用内容，
用核心逐项比较迁移前后的设置；旧文件保持原样，此后不参与加载。`SettingsDocumentReader` 统一解析内部输入，
原生应用和 CLI 使用同一份记录。字段默认值、枚举及重复项类型由核心生成，界面只管理编辑状态和显示。
`Mistty.SettingsBridge` 封装设置目录和嵌入字体的 C 接口；`ConfigHandle` 持有草稿解析结果。
固定设置字体通过 CoreText 使用同一份嵌入字体，开启字体平滑加厚、强度固定 255；不查询终端字体设置。
`+edit-config` 仅提示原生设置入口，不再创建或打开文本配置文件。热重载尚未接入，保存后重启生效。
应用内部事件直接调用所属对象的类型化方法；共享状态使用 Observation。
NotificationCenter 只接收 AppKit 系统事件，订阅必须随原生宿主结束。无 Combine 订阅。
分屏移动、关闭和撤销规则集中在 `BaseTerminalController+Splits.swift`；跨窗口操作
使用当前 App 的同一个撤销管理器，并保持 Surface 和核心会话身份不变。

快捷指令授权由 `Features/App Intents/IntentPermission.swift` 集中处理，遵守
`macos-shortcuts` 的 allow/deny/ask 策略。允许结果继续使用原有 UserDefaults 键和
`StoredPermission` 安全归档格式，以保留已有授权；拒绝不持久化。

不再接受 `show_gtk_inspector`、`toggle_tab_overview`、`toggle_window_decorations`
和 `prompt_window_title` 这四个旧动作。旧配置中的这些绑定会报告无效动作；
标题提示应使用 `prompt_surface_title` 或 `prompt_tab_title`。

`--ui-tests` 显式包含桌面测试，`--only-testing` 接受 Xcode 的目标/套件/测试标识。
多个标识用逗号分隔；通过 `Scripts/build.py native` 也可重复传入 `--only-testing`。
Swift Testing 的单个方法标识应保留 `()`。测试入口检查 xcresult 实际执行数量，
零测试、全部跳过或无法读取结果都会失败；进程退出码 0 本身不算通过。
默认单元测试和 CI 仍不启动桌面交互测试。辅助窗口直接创建；设置窗口使用 AppKit 表单，其余辅助窗口托管 SwiftUI 内容；
主菜单、主终端窗口样式和快捷终端均由 Swift 显式构造，保留 AppKit 响应链和动态快捷键。
窗口延迟加载有重入保护；没有窗口的基础控制器不会尝试加载 nib。
桌面测试要求解锁的交互会话及已处理的系统提示。测试命令使用粘贴避免输入法转换，
随后恢复原剪贴板内容；测试期间不要操作键盘鼠标。

## 应用图标

应用固定使用 `Resources/Images/Mistty.icon` 中的 Icon Composer 图标；设计说明和导出图位于
`Resources/Images/Mistty-icon-v4`，应用内静态展示使用 `AppIconImage.imageset`。
不再提供运行时图标切换、自定义图层配色或 Dock 图标插件。
旧配置中的 `macos-icon`、`macos-custom-icon`、`macos-icon-frame`、
`macos-icon-ghost-color`、`macos-icon-screen-color` 已不支持；仍保留这些字段的用户配置
会显示未知选项诊断，应删除相应行。

### IO 启动失败

IO 线程通过 `SurfaceFault` 值报告错误，不直接改写终端画面展示产品提示。
原生回调复制诊断后写入 SurfaceState；未附着窗口时也要接收。Surface 负责未接收时的文本兜底和绘制唤醒。
异常返回后不能重新运行持有旧栈上回调数据的事件循环；部分启动失败必须同时关闭后端和释放 ThreadData。
修改此路径时运行 `SurfaceFaultTests` 与 `MisttySurfaceFaultUITests`，覆盖缺失/超限输入文件、失败后消息清理、关闭和配置修正后新建窗口。

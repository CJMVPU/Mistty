# Mistty

Mistty 是基于 [Ghostty](https://github.com/ghostty-org/ghostty) 独立维护的原生 macOS 终端，**仅支持 Apple Silicon 和 macOS 27 及以上版本**。应用使用 AppKit 与 SwiftUI，终端核心和会话管理由 Swift 实现，图形通过 Metal 4 渲染。

- **工作区**支持多窗口、标签页、分屏、窗口恢复和快速终端。
- **终端**支持历史搜索、命令面板、自定义快捷键、Shell 集成和 AppleScript。
- **显示**支持主题预览、透明背景、平滑光标和平滑滚动。

## 安装与命令行

在 [Releases](https://github.com/CJMVPU/Mistty/releases) 选择对应版本的 macOS arm64 ZIP 和同名 `.sha256` 文件。签名与公证状态以该版本的发布说明为准。如果需要自行构建，参见[本地构建](#本地构建)。

1. 在下载目录运行 `shasum -a 256 -c Mistty-<版本>-macos-arm64.zip.sha256`，将 `<版本>` 换成下载的版本号。
2. 校验通过后解压 ZIP，得到 `Mistty.app`。
3. 保存终端里的工作并退出旧版，再将 `Mistty.app` 移到“应用程序”。
4. 启动 Mistty，按 `⌘,` 打开设置。

在其他终端中也要使用 Mistty 命令行时，可将应用的可执行目录加入 `PATH`。以下示例适用于 zsh 和 Bash。

```sh
export PATH="/Applications/Mistty.app/Contents/MacOS:$PATH"
mistty +version
mistty +list-themes
mistty +show-config
```

## 设置与终端环境

按 `⌘,` 打开设置，保存后退出并重新启动 Mistty。正式版将设置保存在 `~/Library/Application Support/com.cjmvpu.mistty/Settings/settings.json`，调试版使用独立的 `com.cjmvpu.mistty.debug` 目录。没有设置时使用内置默认值。

- 查看当前设置可运行 `mistty +show-config`，检查配置可运行 `mistty +validate-config`。用 `mistty +validate-config --config-file=/绝对路径/文件名` 检查指定的文本配置。
- 本地终端使用 `TERM_PROGRAM=mistty`、`TERM=xterm-mistty` 和 `MISTTY_*` 环境变量。手动加载脚本见 [Shell 集成](Resources/ShellIntegration/README.md)。
- 启用 `ssh-terminfo` 后，内置 SSH 集成按需在远端安装终端能力定义，失败时回退到 `xterm-256color`。使用系统 SSH 直连未安装该定义的主机时，可运行 `TERM=xterm-256color ssh 主机名`。

## AppleScript

启动安装在“应用程序”中的 Mistty，打开一个终端窗口。在允许自动化访问且已启用 `macos-applescript` 的情况下，运行以下命令可读取应用名称、窗口数和终端数。指定完整路径可以避免同时安装调试版时选错应用。

```sh
osascript -e 'tell application "/Applications/Mistty.app" to get {name, count of windows, count of terminals}'
```

## 窗口与外观

默认字体为 LXGW WenKai Mono Medium，字号 16 pt。窗口默认 157 列、43 行，平滑光标和平滑滚动默认开启。

终端光标只保留平滑移动和拖尾效果。可在设置中搜索 `cursor-effect` 关闭动画，平滑滚动由 `smooth-scroll` 单独控制。开启系统“减少动态效果”也会停用光标动画。

在 `Settings…` 中可以搜索字体和主题、预览颜色、逐行编辑快捷键与环境变量。复杂语法可在 `Advanced` 中编辑。非法值会阻止保存，保存失败时会保留草稿。点击 `Save` 后重启应用生效，`Restore Defaults` 可恢复默认值。

设置界面使用内置字体和英文控件。普通窗口尺寸由启动设置决定，屏幕空间不足时会自动收缩。分屏可以调整，外层窗口不支持手动缩放、最大化或全屏。普通终端和快速终端均关闭系统外侧阴影，以避免台前调度恢复时出现透明暗框。

## 架构

四个职责模块位于 [Sources](Sources)，共同编译为一个 macOS 应用。

| 模块 | 职责 |
| --- | --- |
| [App](Sources/App) | 窗口、标签页、设置、快捷键、命令行和系统集成 |
| [Session](Sources/Session) | 伪终端（PTY）、子进程、异步读写、Shell 集成和会话生命周期 |
| [TerminalCore](Sources/TerminalCore) | VT 解析、Unicode、屏幕状态、滚动历史、选择与搜索 |
| [Renderer](Sources/Renderer) | CoreText 排版、字形缓存、图像合成、MisttyGPU 和 MSL 着色器 |

Swift 承担第一方主要逻辑，MSL 负责 GPU 着色。C 和 Objective-C 分别用于子进程启动和 AppKit 异常捕获。终端、键盘、会话和渲染数据使用 [Swift 类型](Sources/TerminalCore/Values)。[MisttyGPU](include/MisttyGPU.h) 管理 Metal 共享布局，[MisttyRegex](include/MisttyRegex.h) 接入 PCRE2，MisttyImage 接入 Wuffs。后两者静态链接到 `libMisttyNative.a`。PlatformSupport 仅适配共享内存系统调用。构建、测试和打包均无需 Zig。

## 本地构建

需要 Xcode 27 或更高版本、Metal 工具链和 Python 3。在仓库根目录执行以下命令。已安装 Metal 工具链时可跳过第一行。

```sh
xcodebuild -downloadComponent MetalToolchain
python3 Scripts/build.py native --configuration ReleaseLocal
python3 Scripts/check-scope.py --app macos/build/ReleaseLocal/Mistty.app
bash macos/package.sh
```

首次构建会下载[锁定的六份依赖](Dependencies/native-dependencies.json)，校验 SHA-256 后缓存到 `.native-cache/`。原生构建输入生成到 `native-out/`。本地签名应用位于 `macos/build/ReleaseLocal/Mistty.app`，ZIP 与校验文件输出到 `artifacts/`。

### 测试

```sh
# 终端核心回归与内存检查
python3 Scripts/build.py test-native
python3 Scripts/build.py test-native --sanitize

# macOS 应用测试，默认跳过需要桌面交互的 UI 测试
python3 Scripts/build.py native --action test
```

[终端回归用例](Tests/TerminalCoreTests)和[应用测试](Tests/Native)分别覆盖核心逻辑与原生集成。安装 Nushell 后也可以使用 `nu macos/build.nu` 和 `nu macos/build.nu --action test`。

## 开发文档

[开发与测试](HACKING.md) · [验证记录](VALIDATION.md) · [打包与签名](PACKAGING.md) · [核心架构](ARCHITECTURE.md) · [界面架构](UI_ARCHITECTURE.md) · [支持范围](SCOPE.md)

## 许可

应用采用 [MIT 许可证](LICENSE)，保留 Ghostty 上游版权声明。[字体](Resources/Fonts/res/README.md)适用 [SIL OFL 1.1](Resources/Fonts/res/OFL.txt)，[第三方依赖](Dependencies/README.md)遵循各自许可。

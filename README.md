# Mistty

Mistty 是基于 [Ghostty](https://github.com/ghostty-org/ghostty) 独立维护的原生 macOS 终端，**仅支持 Apple Silicon 和 macOS 27 及以上版本**。应用使用 AppKit 与 SwiftUI，终端核心和会话管理由 Swift 实现，图形通过 Metal 4 渲染。

- **工作区**支持多窗口、标签页、分屏、窗口恢复和快速终端。
- **终端**支持历史搜索、命令面板、自定义快捷键、Shell 集成和 AppleScript。
- **显示**支持主题预览、透明背景、平滑光标和平滑滚动。

## 安装与命令行

在 [Releases](https://github.com/CJMVPU/cghostty/releases) 选择对应版本的 macOS arm64 ZIP 和同名 `.sha256` 文件。签名与公证状态以该版本的发布说明为准。如果需要自行构建，参见[本地构建](#本地构建)。

1. 在下载目录运行 `shasum -a 256 -c Mistty-<版本>-macos-arm64.zip.sha256`，将 `<版本>` 换成下载的版本号。
2. 校验通过后解压。更新前先保存终端里的工作并退出旧版，再将 `Mistty.app` 移到“应用程序”。
3. 启动 Mistty，按 `⌘,` 打开设置。

在其他终端中也要使用 Mistty 命令行时，可将应用的可执行目录加入 `PATH`。以下示例适用于 zsh 和 Bash。

```sh
export PATH="/Applications/Mistty.app/Contents/MacOS:$PATH"
mistty +version
mistty +list-themes
mistty +show-config
```

## 从 cghostty 升级

Mistty 沿用原有的正式版和调试版 Bundle ID、偏好域和窗口恢复标识。建议先确认字体、主题和快捷键已正确载入，再移除旧应用。**请保留原有配置目录**，升级后 Mistty 可能继续使用它。

| 本机状态 | Mistty 使用的设置 |
| --- | --- |
| 首次安装 | `~/Library/Application Support/com.cjmvpu.mistty/Settings/settings.json` |
| 只有 cghostty 配置 | 继续在 `~/Library/Application Support/com.cjmvpu.cghostty/` 中读写，保留相对路径和备份 |
| 新旧目录都有配置 | 优先使用 Mistty 的配置，保留旧目录内容 |

调试版目录名带 `.debug` 后缀。应用优先读取已保存的 JSON 设置。首次导入文本配置时，依次查找 `config.mistty` 和 `config.ghostty`，原文件会保留。

- **命令与脚本**　应用内保留 `cghostty` 兼容命令。硬编码的旧应用路径、外部符号链接和 AppleScript 中的应用名称需要改为 Mistty。
- **终端环境**　常规会话使用 `TERM_PROGRAM=mistty`。应用提供 `MISTTY_BIN_DIR` 和 `MISTTY_RESOURCES_DIR`，同时保留对应的 `CGHOSTTY_*` 变量。终端类型仍为 `xterm-ghostty`。

## 设置与窗口

默认字体为 LXGW WenKai Mono Medium，字号 16 pt。窗口默认 157 列、43 行，平滑光标和平滑滚动默认开启。

在 `Settings…` 中可以搜索字体和主题、预览颜色、逐行编辑快捷键与环境变量。复杂语法可在 `Advanced` 中编辑。非法值会阻止保存，保存失败时会保留草稿。点击 `Save` 后重启应用生效，`Restore Defaults` 可恢复默认值。

设置界面使用内置字体和英文控件。普通窗口尺寸由启动设置决定，屏幕空间不足时会自动收缩。分屏可以调整，外层窗口不支持手动缩放、最大化或全屏。普通终端和快速终端均关闭系统外侧阴影，以避免台前调度恢复时出现透明暗框。旧配置项 `macos-window-shadow` 仍可读取。

## 架构

四个职责模块位于 [macos/Sources](macos/Sources)，共同编译为一个 macOS 应用。

| 模块 | 职责 |
| --- | --- |
| [App](macos/Sources/App) | 窗口、标签页、设置、快捷键、命令行和系统集成 |
| [Session](macos/Sources/Session) | 伪终端（PTY）、子进程、异步读写、Shell 集成和会话生命周期 |
| [TerminalCore](macos/Sources/TerminalCore) | VT 解析、Unicode、屏幕状态、滚动历史、选择与搜索 |
| [Renderer](macos/Sources/Renderer) | CoreText 排版、字形缓存、图像合成、Metal 命令和 MSL 着色器 |

Swift 承担第一方主要逻辑，MSL 负责 GPU 着色。C 和 Objective-C 分别用于子进程启动和 AppKit 异常捕获。[GhosttyKit](include) 提供内部类型声明。PCRE2 和 Wuffs 作为第三方静态依赖链接到应用。构建、测试和打包均无需 Zig。

## 本地构建

需要 Xcode 27 或更高版本、Metal 工具链和 Python 3。在仓库根目录执行以下命令。已安装 Metal 工具链时可跳过第一行。

```sh
xcodebuild -downloadComponent MetalToolchain
python3 scripts/build.py native --configuration ReleaseLocal
python3 scripts/check-scope.py --app macos/build/ReleaseLocal/Mistty.app
bash macos/package.sh
```

首次构建会下载[锁定的六份依赖](src/build/native-dependencies.json)，校验 SHA-256 后缓存到 `.native-cache/`。原生构建输入生成到 `native-out/`。本地签名应用位于 `macos/build/ReleaseLocal/Mistty.app`，ZIP 与校验文件输出到 `artifacts/`。

### 测试

```sh
# 终端核心回归与内存检查
python3 scripts/build.py test-native
python3 scripts/build.py test-native --sanitize

# macOS 应用测试，默认跳过需要桌面交互的 UI 测试
python3 scripts/build.py native --action test
```

[终端回归用例](src/terminal/tests/native)和[应用测试](macos/Tests)分别覆盖核心逻辑与原生集成。安装 Nushell 后也可以使用 `nu macos/build.nu` 和 `nu macos/build.nu --action test`。

## 开发文档

[开发与测试](HACKING.md) · [验证记录](VALIDATION.md) · [打包与签名](PACKAGING.md) · [核心架构](ARCHITECTURE.md) · [界面架构](UI_ARCHITECTURE.md) · [支持范围](SCOPE.md) · [Claude Code 兼容](docs/claude-code.md)

## 许可

应用采用 [MIT 许可证](LICENSE)，保留 Ghostty 上游版权声明。[字体](src/font/res/README.md)适用 [SIL OFL 1.1](src/font/res/OFL.txt)，[第三方依赖](pkg/README.md)遵循各自许可。

# Mistty 0.7.8 验证记录

2026-12-15 在 Apple Silicon 上验证 ReleaseLocal 构建 64。将 ZIP 解压到独立临时目录后检查 SHA-256、arm64 架构、应用标识（`com.cjmvpu.mistty`）、版本（`0.7.8` / 构建 `64`）和本地 ad-hoc 签名。未安装到 `/Applications/Mistty.app`，未公证。

## 改动与范围检查

- 辅助窗口与弹窗原生化：重构 `ConfigurationErrorsController`/`ConfigurationErrorsView`（自适应浅/深色外观、圆角日志卡片与 `Copy Errors`）、`ClipboardConfirmationController`/`ClipboardConfirmationView`（标准 macOS 层级、圆角代码块预览、右对齐主按钮）与 `AboutView`（修正 `.foregroundStyle(.secondary)` 与 `Copy Info`）。
- 终端高频 UI 与悬浮组件统一：升级 `CommandPalette`（`340pt` `LazyVStack`、搜索图标/清空、键帽快捷键、底部提示栏）、`SurfaceSearchOverlay`（`.regularMaterial`、非重叠计数与 0 匹配态、清空按钮与 tooltip）、`URLHoverBanner`、`SurfaceResizeOverlay` 及异常视图关闭按钮。
- 设置页控件升级：布尔选项改为原生 `NSSwitch`，字号与窗口尺寸增加 `NSStepper`，透明度增加实时 `NSSlider`，每行新增未保存蓝点与单项 `↺` 还原默认按钮，`SettingsThemeEditor` 改为浅/深双色板色条。
- 性能与无障碍：缓存 `TerminalChromeView` 边框纹理（`TerminalFinishCache`），并为 `SecureInputOverlay`、`HighlightOverlay`、`SurfaceProgressBar` 增加 `@Environment(\.accessibilityReduceMotion)` 支持。

## 回归检查

- Xcode 原生测试 889 项通过，0 失败，1 项默认跳过（未启用资源探针），0 AutoLayout 约束警告；新增 `settingsUsesNativeSwitchesSteppersSlidersAndPerRowReset` 覆盖新控件与单项重置。
- 74 项脚本与 `ReleaseLocal` 二进制 CLI 测试通过（跳过 3 项环境依赖用例）。
- `swiftlint lint --strict --no-cache` 检查 749 个文件 0 违规；`check-scope.py --app`、`check-swift6.py`、`check-versions.py` 与 `check-localizations.py` 全部通过。

```sh
python3 Scripts/build.py native --action test
python3 Scripts/build.py native --configuration ReleaseLocal
python3 Scripts/check-scope.py --app macos/build/ReleaseLocal/Mistty.app
MISTTY_TEST_BINARY="$PWD/macos/build/ReleaseLocal/Mistty.app/Contents/MacOS/mistty" python3 -m unittest discover -s Scripts/tests
bash macos/package.sh
```

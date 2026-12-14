# Mistty 0.7.7 验证记录

2026-12-14 在 Apple Silicon 上验证 ReleaseLocal 构建 63。将 ZIP 解压到独立临时目录后检查 SHA-256、arm64 架构、应用标识（`com.cjmvpu.mistty`）、版本（`0.7.7` / 构建 `63`）和本地 ad-hoc 签名。未安装到 `/Applications/Mistty.app`，未公证。

## 改动与范围检查

- 网格级终端实时预览：将 `SettingsLivePreview` 重构为基于 `CoreTextFontMetrics.measure(primary).cellMetrics()` 的 CoreText 等宽网格绘制（`SettingsTerminalGridCanvas`），支持 `font-family` 完整回退链、`font-thicken`、`adjust-cell-width` / `adjust-cell-height`、主题配色与不透明度以及全格光标样式，并在预览底部实时展示实际单元格尺寸（`cell W×H`），确保预览与终端实机完全一致。
- 非等宽主字体温和提示：新增 `SettingsLivePreview.isMonospaceFamily(_:)`（结合 `.traitMonoSpace` 与 `i/l/M/W` 字宽校验），在主字体为非等宽比例字体时于 `Font` 分组顶部展示 `settings.font.non-monospace-notice` 提示横幅，引导选择等宽主字体并将比例字体配置到 `Add Fallback`。
- 保持终端本身标准等宽单元格宽度规则不变（未修改 `CoreTextFontMetrics.swift`）。

## 回归检查

- Xcode 原生测试全部通过（含新增 `livePreviewDetectsProportionalPrimaryFontsAndShowsBanner` 与 `livePreviewRendersGridWithFallbacksAndCellAdjustments`，`SettingsTests` 与 `SurfaceBridgeTests` 均 0 失败，0 AutoLayout 约束警告）。
- 74 项脚本与 `ReleaseLocal` 二进制 CLI 测试通过（跳过 3 项环境依赖用例）。
- `swiftlint lint --strict --no-cache` 检查 749 个文件 0 违规；`check-scope.py --app`、`check-swift6.py`、`check-versions.py` 与 `check-localizations.py` 全部通过。

```sh
python3 Scripts/build.py native --action test
python3 Scripts/build.py native --configuration ReleaseLocal
python3 Scripts/check-scope.py --app macos/build/ReleaseLocal/Mistty.app
MISTTY_TEST_BINARY="$PWD/macos/build/ReleaseLocal/Mistty.app/Contents/MacOS/mistty" python3 -m unittest discover -s Scripts/tests
bash macos/package.sh
```

# Mistty 0.7.7

支持 macOS 27 及以上版本，仅提供 Apple Silicon 版本。

- 将「Appearance」顶部的终端实时预览升级为与真实终端一致的 CoreText 等宽网格绘制：使用与终端相同的 `CoreTextFontMetrics` 单元格度量，完整支持 `font-family` 回退链、`font-thicken`、`adjust-cell-width` / `adjust-cell-height`、主题配色、不透明度与全格光标样式，预览底部同步显示实际单元格尺寸（`cell W×H`），确保预览与终端实机效果一致。
- 当主字体选择非等宽（比例）字体时，在「Font」分组顶部显示温和提示横幅，说明终端单元格间距会偏宽，并建议优先使用等宽主字体、将非等宽字体添加到 `Add Fallback`。
- 请保存工作、退出旧版后手动安装。

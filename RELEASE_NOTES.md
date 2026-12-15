# Mistty 0.7.8

支持 macOS 27 及以上版本，仅提供 Apple Silicon 版本。

- 全面统一 macOS 原生 UI 视觉与交互：
  - **配置错误窗口**：移除硬编码深色背景，改为自适应系统浅/深色外观、圆角可滚动错误日志卡片，新增 `Copy Errors` 按钮与强调色 `Open Settings` 按钮。
  - **终端搜索栏（`⌘F`）与悬浮提示**：搜索栏升级为 `.regularMaterial` 毛玻璃圆角条，新增搜索图标、清空按钮、非重叠匹配计数与 0 匹配高亮/禁用态及按钮工具提示；`URLHoverBanner` 与 `SurfaceResizeOverlay` 同步统一为毛玻璃细描边胶囊；终端渲染/初始化异常视图补充 `Close Terminal` 操作按钮。
  - **命令面板（`⇧⌘P`）**：列表高度扩展至 `340pt` 并改用 `LazyVStack`，新增搜索图标与清空按钮、键帽样式快捷键展示及底部快捷键操作提示栏。
  - **设置窗口细节升级**：布尔项改用 macOS 原生 `NSSwitch`；为 `Font size`、`Window width/height` 增加 `NSStepper`，为透明度项增加实时 `NSSlider`；为每个设置行增加未保存蓝点与单项还原默认按钮；将 `Theme` 行的旧黑底文本预览替换为紧凑的浅/深双色板色条。
  - **剪贴板确认窗与关于窗口**：重排剪贴板确认弹窗为标准 macOS 视觉层级与右对齐主操作按钮，以圆角只读代码块预览替代裸 `TextEditor`；修复 `AboutView` 次要文本样式并新增 `Copy Info` 一键复制版本信息。
- 细节与性能：缓存 `TerminalChromeView` 无标题栏边框纹理以减少窗口缩放时的重绘开销；为 `SecureInputOverlay`、`HighlightOverlay` 与 `SurfaceProgressBar` 补齐系统「减弱动态效果（Reduce Motion）」支持。
- 请保存工作、退出旧版后手动安装。

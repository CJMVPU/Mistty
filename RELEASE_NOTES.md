# Mistty 0.7.0

支持 macOS 27 及以上版本，仅提供 Apple Silicon 版本。

- 本地终端默认使用 `xterm-mistty`，短名称为 `mistty`。内置 SSH 集成按需在远端安装终端能力定义，安装失败时回退到 `xterm-256color`。
- Shell 集成统一使用 `MISTTY_*` 环境变量。移除旧命令行别名，请将脚本中的应用命令改为 `mistty`。
- 所有子进程使用同一终端身份。已移除 Claude 兼容开关和命令包装，保留用户自己的函数与别名。
- AppleScript 字典使用 Mistty 及新的事件代码。请从源码重新编译旧脚本，使用原始 Apple Events 的工具需要按新版字典更新事件代码。
- 窗口主题选项使用 `window-theme = mistty`，内置暗色主题改为 `Mistty Default Dark`。升级时保留其他设置。
- 本地交付 ZIP 和 SHA-256 文件。请先保存工作并退出旧版，再手动安装。

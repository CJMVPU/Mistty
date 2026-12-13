# Claude Code 兼容模式已移除

从 Mistty 0.7.0 起，直接执行 `claude` 即可。Mistty 不再创建同名命令包装，也不再为它改写终端名称或版本号。用户自行定义的别名和函数保持不变。读取旧设置时会忽略 `claude-compatibility`，无需手动清理。

Mistty 仍支持通用的 OSC `9;4` 进度报告。如果某个版本的 Claude Code 依赖旧终端名称才发送进度，窗口可能不再显示它的进度条。

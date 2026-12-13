# Mistty 0.7.1 验证记录

2026-12-13 在 Apple Silicon 上验证 ReleaseLocal 构建 57。将 ZIP 解压到独立目录后检查 SHA-256、arm64 架构、应用标识、版本和本地 ad-hoc 签名。未安装，未公证。

## 设置与启动

- 用正式版当前设置、上一版设置和调试版设置的副本对照验证。转换为结构化字段后，除已废弃的兼容选项外，三份配置的有效值保持一致。
- 验证缺失设置时使用默认值，忽略同目录下的文本模板。指定 `+validate-config --config-file=路径` 时，合法文件通过，非法值给出对应字段的诊断。
- 在隔离目录中加载包含自定义字体和主题的结构化设置。外部 AppleScript 返回 `Mistty, 0.7.1, 1, 1`，实际 PTY 收到输入文本与回车，进程正常退出。
- ZIP 中的 700 个应用条目不含旧产品路径，旧产品名仅保留在 MIT 许可证署名中。

## 回归检查

- Xcode 原生测试 877 项通过，0 失败、0 跳过。删除早期快照读取功能及其四项专用测试。新用例覆盖全新设置、文本文件隔离和结构化设置往返。未运行独立交互式 UI 测试。
- 71 项脚本测试和 11 项 Swift 契约测试通过。SwiftLint 检查 740 个文件，0 违规。Swift 6 配置、本地化、工作流语法及 87 个接口的迁移审计均通过。

```sh
nu macos/build.nu --action test --configuration ReleaseLocal --resource-probe-surfaces 4
MISTTY_TEST_BINARY="$PWD/macos/build/ReleaseLocal/Mistty.app/Contents/MacOS/mistty" python3 -m unittest discover -s Scripts/tests
```

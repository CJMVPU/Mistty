# C/C++ 依赖维护

应用依赖的源码 URL 和 SHA-256 固定在 `Dependencies/native-dependencies.json`。下表从这份清单生成。应用和终端回归共用同一份清单。独立内存检查直接编译其中的 Wuffs 源码并校验生成的 Unicode 二进制表。

<!-- dependency-versions:start -->

| 包 | 锁定源码版本 | 源码记录 |
| --- | --- | --- |
| PCRE2 | 10.48 | [源码归档](https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.48/pcre2-10.48.tar.gz) |
| Wuffs | 提交 `7411f488fe2e2c205c3d3b3d28638b7356522930` | [源码快照](https://deps.files.ghostty.org/wuffs-7411f488fe2e2c205c3d3b3d28638b7356522930.tar.gz) |

<!-- dependency-versions:end -->

修改依赖清单及对应生成文件后，运行 `python3 Scripts/check-versions.py --update-docs` 更新此表；CI 的默认检查会拒绝版本表漂移。版本号继续以构建清单为准，不维护额外的版本数据库。


## 维护状态与生成文件

默认字体作为 Resources 文件随应用分发，为 LXGW WenKai Mono 1.522 Medium，使用 `Dependencies/native-dependencies.json` 锁定的官方归档及内容哈希；OFL 许可随应用分发。Medium 文件 SHA-256 为 `7a674f448b15a1b3df781c3498973d77f71d270788f7f921080c1344e9d739e1`，与用户提供的文件完全一致。粗体与斜体遵循运行时合成设置。Nerd Font 符号保留为图标后备。

版本一致性检查不判断上游维护活跃度，也不替代安全审计。

PCRE2 负责链接与路径识别，由原生构建脚本用 Apple Clang 编译，仅编译 8 位 UTF-8 静态库，关闭 JIT。渲染高亮与点击定位共用匹配预算；封装测试运行方式和升级要点见 [pcre2/README.md](pcre2/README.md)。tmux 控制消息直接按协议字段解析，不依赖正则库。

Wuffs 使用提交快照。超大 PNG 和 JPEG 测试样本保存在 `Tests/Native/Renderer/Fixtures`，由 `TerminalPaneImageTests` 读取。


更新后运行 `python3 Scripts/check-versions.py`。终端字体仅支持 CoreText，运行 `CoreTextFontCollectionTests` 和 `CoreTextFontMetricsTests`验证字体加载、合成样式及整形。Inspector 及 Dear ImGui / Dear Bindings / FreeType / libpng / 独立 zlib 构建依赖已移除。Kitty 图像的 PNG 解码与 zlib 解压均由 Swift 直接调用 Wuffs。头文件与实现使用同一份固定版本的依赖。

## License

**This license only applies to the contents of the `pkg` folder within
the Ghostty project. This license does not apply to the rest of the
Ghostty project.**

Copyright © 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the “Software”), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

# 交付范围

唯一应用目标：macOS 27+、Apple Silicon arm64。构建入口对 Intel macOS、Linux、Windows、iOS、WASM 等目标明确报错。Xcode 工程及内部静态库均只构建 arm64，不生成 Universal / x86_64 产物。

已移除的项目责任：

- Inspector 调试面板、诊断覆盖层、专用事件采集/导出与菜单/动作桥接；Dear ImGui、Dear Bindings、FreeType 以及仅供其使用的 libpng、独立 zlib 依赖。

- GTK / GObject / Wayland / X11 应用运行时，Linux / Windows 系统适配、容器环境处理及相关平台测试。
- GLSL / Shadertoy 文件加载、glslang / SPIRV-Cross 转换依赖及其测试；以原生 MSL 平滑光标替代，暂不提供 CRT。
- OpenGL / WebGL / Canvas 渲染和字体后端，WASM 浏览器入口与分配器，iOS 视图桥接。
- 独立 libghostty-vt 的构建、C API 头文件和导出实现、WASM 库、示例、模糊测试包及独立 CMake / pkg-config SDK 安装入口。
- Flatpak、Snap、Nix 和 Linux 发行版打包；上游 Docker 构建、源代码发行包和网站数据生成流程。
- `+boo` 动画彩蛋、帧数据生成器及原始帧；v2/v3 图标草稿和未引用的图标素材。
- 运行时备用/自定义图标、图层合成与配色配置、Dock 图标插件；应用统一使用固定 Mistty 图标。
- 未接入渲染的 Glyph APC 协议及其专用解析/栅格化代码；未知 APC 被忽略，Kitty 图形协议保留。
- FreeType / HarfBuzz / noshape 终端字体后端，gettext，以及主题/颜色/快捷键的终端交互浏览界面。
- 上游社区 issue/PR 模板、人员/赞助/机器人工作流、上游发布工作流、Sparkle 更新与 Sentry 上传。

保留的内容：

- 窗格渲染线程、唤醒合并和空闲压缩调度由 Swift Renderer 管理。应用的生产构建已移除 libxev。
- 一个原生应用中的四个职责模块为 App、Session、TerminalCore 和 Renderer。Swift 负责窗口、主题选择、PTY 读写、跨 PTY 分片的 UTF-8 和 VT 解析状态、ESC/CSI/DCS 头部及 OSC/APC 流式分段、ANSI/DEC 模式、鼠标协议、主屏与备用屏切换、光标和滚动边距计算、屏幕行移动、擦除、跨页复制、历史页驻留、压缩块与恢复、分配与复用、扩容、紧缩、拆分及选区迁移、样式引用、组合字符和超链接的页内索引、纯文本导出、复制、搜索匹配、结果存储与调度、字形布局、字形图集和平滑滚动、前景和背景的增量上传、每窗格滚动纹理缓存、Metal 命令编码，MSL 4.1 负责 GPU 着色。TerminalCore 也负责批量字符写入、字素边界、换行、区域滚动、插删行、窗口缩放顺序和历史页的 LZ4 编解码。Swift 管理物理页头和映射、屏幕页链的创建与重置、历史淘汰、视口导航、提示符跳转，以及克隆屏幕时的光标和选区。TerminalCore 维护跨页光标及其样式和超链接引用、每屏的光标保存与恢复、DECRQSS 报告，以及选区端点、键盘调选区和提示符点击移动。Swift 负责配置、快捷键、字体和矢量字形。应用构建、原生测试、回放、基准、输入生成和打包独立于 Zig。独立对照使用保存的输入和预期结果，由原生 Swift 测试执行。Swift 负责跨页纯文本、VT 和 HTML 导出、输出字节到原页坐标的映射、终端与屏幕状态序列化（含待换行光标）、点击和拖选手势，以及词、行和命令输出等选区的计算。具体边界见 [ARCHITECTURE.md](ARCHITECTURE.md)。
- Metal 4、CoreText、字体解析、Unicode、图片、主题、Shell 集成，以及覆盖这些路径的应用级与核心测试。
- 纯文本 CLI 列表、配置文件主题加载、常规日志及自动化测试。
- 应用所需的 `include/PlatformSupport.h` 和 MisttyGPU 共享布局 `include/MisttyGPU.h`、正则接口 `include/MisttyRegex.h`，以及包含 PCRE2 和 Wuffs 的第三方静态库。
- 帮助、终端描述、命令补全、主题、命令面板的原生中英日翻译资源以及可选手册/性能工具生成。这些直接用于应用或维护核心，不属于网站流程。
- `TERM=xterm-mistty` 和必要的协议/接口名称；首次导入 `config.mistty` 时保留源文件，旧产品目录由独立迁移工具处理；日常设置保存到应用管理的 `Settings/settings.json`。首次迁移从 Application Support 下的旧配置及其引用文件导入，成功后不再读取旧文件；不扫描 XDG 或其他旧文件名。显式命令行文件引用和主题资源查找仍保留。
- 第三方依赖内的通用实现、协议中描述远端系统的内容、历史问题链接和版权归属。第三方源码能支持其他架构，并不意味着本项目会构建或交付这些目标。

独立发行目前采取 ZIP + SHA-256 + 草稿 Release；Developer ID、公证和公开发布需要使用本项目维护者自己的签名凭据与发布操作。

## 窗口呈现

仅保留每窗口一个 CAMetalLayer/CAMetalDisplayLink 的 Metal 4 合成器。
不提供呈现后端选择或回退；已删除分屏 display link、CVDisplayLink 和 IOSurface 呈现。
缩略图使用独立共享 Metal 纹理读回，应用不再使用 IOSurface API。

# PCRE2

`src/build/native-dependencies.json` 锁定官方发布归档和 SHA-256。`scripts/native_inputs.py` 使用 Apple Clang 构建 8 位 UTF-8 静态库，关闭 JIT。应用、原生回归与回放工具共用 `libpcre2-wuffs.a`。

`macos/Sources/Session/Bridge/Ghostty.PointerPattern.swift` 持有链接规则，开启 UTF-8、Unicode 属性、行锚点与默认非捕获分组。指针命中与渲染高亮各自持有独立的匹配数据和上下文。两者忽略空匹配，并应用相同的工作量、深度和堆内存上限。

- 匹配工作上限为 100,000。
- 匹配深度上限为 1,000。
- 堆内存上限为 8 MiB。

引擎达到预算时停止本次扫描。升级时检查 Unicode 数据、UTF-8 字节偏移、路径标点、宽字符占位格、空匹配和资源限制。PCRE2 10.48 使用 Unicode 17 数据。

从仓库根目录运行以下检查。评估实际视口的缓存收益时，使用 `ghostty-bench +screen-clone` 的 `links` 与 `links-cached` 模式读取同一份输入。

```sh
python3 scripts/build.py test-native --suite links
python3 scripts/check-versions.py
```

来源：[PCRE2](https://github.com/PCRE2Project/pcre2)、[支持周期](https://github.com/PCRE2Project/pcre2/blob/main/SUPPORT-LIFECYCLE.md)、[许可证](https://github.com/PCRE2Project/pcre2/blob/pcre2-10.48/LICENCE.md)。

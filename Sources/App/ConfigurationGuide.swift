import Foundation

/// The editable guide and the Settings window share the packaged schema and defaults.
nonisolated enum ConfigurationGuide {
    private static let groups = [
        "1 常规 / General", "2 外观 / Appearance", "3 窗口与分屏 / Windows and Splits",
        "4 快捷终端 / Quick Terminal", "5 输入与快捷键 / Input and Shortcuts", "6 终端行为 / Terminal Behavior",
        "7 通知与安全 / Notifications and Security", "8 高级 / Advanced"
    ]

    static func render(version: String) throws -> String {
        let fields = try SettingsField.loadGuide()
        let divider = "# " + String(repeating: "=", count: 70)
        var output = """
        # Mistty configuration guide v1
        # Mistty \(version) — 用户配置 / User Configuration
        # 中文说明
        # 日常设置请使用 Settings（⌘,）窗口；保存后退出并重新启动应用。
        # 此文本格式供旧配置迁移和显式命令行覆盖使用，日常设置由应用内部保存。
        # 将 Example: 后的 key = value 复制到单独一行启用；优先修改已有设置，避免重复定义。
        # 默认值不含主题或用户覆盖；完整快捷键默认值见末尾附录。
        # 新模板显式关闭 render-trace；其他示例及附录均为注释。
        # 列表和规则可能追加或合并，请保留顺序。配置无效时回退到上次成功配置或内置默认值。
        # 设置窗口的 Restore Defaults 会先备份内部设置，再恢复内置默认值。详细说明：mistty +show-config --default --docs
        #
        # English guide
        # Use the Settings (⌘,) window for everyday changes; save, quit, and restart to apply.
        # This text format is for legacy migration and explicit CLI overrides; settings are stored internally.
        # Copy key = value after Example: onto a separate line to enable it. Edit existing settings first to avoid duplicates.
        # Defaults exclude theme/user overrides; full key bindings are in the appendix.
        # New templates explicitly disable render-trace; other examples and appendix entries are comments.
        # Lists and rules may append or merge: preserve their order. Invalid settings fall back to the last good config or defaults.
        # Restore Defaults in Settings backs up internal settings before restoring built-in defaults. Details: mistty +show-config --default --docs

        """
        for (index, group) in groups.enumerated() {
            output += "\n\(divider)\n# \(group)\n\(divider)\n"
            for field in fields where field.group == index + 1 {
                guard let title = field.guideTitle else { throw CocoaError(.coderReadCorrupt) }
                output += "\n# [\(field.key)] \(title) / \(field.title)\n# Default: "
                let first = field.defaults.split(separator: "\n").first.map(String.init)
                let value = first.flatMap { line in
                    line.firstIndex(of: "=").map { line[line.index(after: $0)...].trimmingCharacters(in: CharacterSet(charactersIn: " \r\n")) }
                } ?? ""
                if field.key == "keybind" {
                    output += "Full list in appendix [keybind]."
                } else {
                    output += value.isEmpty ? "Unset or empty; automatic/inherited rules apply." : value
                }
                if field.kind == "enum" { output += " / Values: " + field.choices.joined(separator: ", ") }
                let example = field.example.isEmpty ? first : field.key + " = " + field.example
                guard let example else { throw CocoaError(.coderReadCorrupt) }
                output += " / Example: " + example + "\n"
                if field.key == "render-trace" { output += field.defaults }
            }
        }
        output += "\n\(divider)\n# 附录 / Appendix — 完整默认值 / Complete defaults\n"
        output += "# 以下均为注释，仅供参考。 / Commented reference values only.\n\(divider)\n"
        output += "\n# 附录 [keybind] / Appendix [keybind]\n"
        guard let bindings = fields.first(where: { $0.key == "keybind" }) else { throw CocoaError(.coderReadCorrupt) }
        for line in bindings.defaults.split(separator: "\n") { output += "# " + line + "\n" }
        return output
    }
}

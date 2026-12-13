#!/usr/bin/env python3
"""Track the frozen Swift-to-Zig application API baseline across both cutovers."""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
# Keep retired entries here so their return is visible.
GROUPS = (
    (1, "App configuration", "config", "clone finalize format_entry free has_cli_args key_is_binding load_cli_args "
     "load_data load_default_files load_file load_recursive_files new read_diagnostics set_initial_theme source_store trigger view"),
    (1, "App settings", "settings", "catalog equal font_data load_model"),
    (1, "App string ownership", "string", "free"),
    (1, "TerminalCore text and search", "surface", "read_text read_selection has_selection free_text read_accessibility "
     "free_accessibility quicklook_word search end_search navigate_search scroll_to_row"),
    (1, "Renderer presentation", "surface", "compositor_info compositor_trace image_resources quicklook_font render_compositor "
     "render_revision render_snapshot renderer_resources set_compositor"),
    (2, "App startup", "", "init cli_try_action"),
    (2, "App lifecycle", "app", "free has_global_keybinds key keyboard_changed needs_confirm_quit new set_color_scheme "
     "set_focus tick update_config userdata"),
    (2, "Session lifecycle", "surface", "config_new inherited_config inherited_config_free new free userdata "
     "process_exited request_close needs_confirm_quit"),
    (2, "Session input and commands", "surface", "binding_action command complete_clipboard_request deny_clipboard_request "
     "key key_is_binding key_translation_mods mouse_button mouse_captured mouse_pos mouse_pressure composition_geometry "
     "set_preedit text with_wheel"),
    (2, "Surface configuration and geometry", "surface", "change_font_size set_color_scheme set_content_scale set_focus "
     "set_occlusion set_size size update_config"),
)
TOKEN = re.compile(r"\bc?ghostty_[a-z0-9_]+\b")
EXPORT = re.compile(r"\bexport\s+(?:fn|const|var)\s+(c?ghostty_[a-z0-9_]+)\b")
NAMED_EXPORT = re.compile(r'@export\s*\([^;]*?\.name\s*=\s*"(c?ghostty_[a-z0-9_]+)"')
DECLARATION = re.compile(r"\b(ghostty_[a-z0-9_]+)\s*\(")
GLOBAL_DECLARATION = re.compile(r"\bextern\s+[^;{}()]+?\s+(ghostty_[a-z0-9_]+)\s*;")
# A grid visitor or a clipboard callback can restore a dependency without a linked symbol.
RETIRED_CALLBACKS = re.compile(
    r"\b(?:GHOSTTY_GRID_(?:SCREEN|REFLOW|IMAGES|HISTORY|RESIZE|OUTPUT|READ|HIT|ACCESSIBILITY|INPUT|WHEEL|NOTICE)|ghostty_grid_(?:visitor|borrow)_f|ghostty_grid_access_e|with_grid|notice_writer|notice_emit|ghostty_exit_emit_fn|ghostty_exit_terminal_op_e|ghostty_surface_fault_s|cghostty_session_fault_text|cghostty_test_session_render_exit|GHOSTTY_ACTION_SURFACE_FAULT|ghostty_resize_visit_s|ghostty_output_publication_s|yield_lock|render_message_stride|yieldGrid|post_renderer|wake_renderer|ghostty_display_event_e|ghostty_(?:resize_binding|switch_target|image_binding|kitty_restores?)_s"
    r"|ghostty_(?:surface_search_store|live_search|action_search_total|action_search_selected|action_start_search)_s|search_visible|notify_search"
    r"|GHOSTTY_ACTION_(?:START_SEARCH|READONLY|TOGGLE_FULLSCREEN|SELECTION_CHANGED)|ghostty_action_(?:readonly|fullscreen)_e"
    r"|ghostty_(?:clipboard_grants?|page_text_options|export_(?:node_run|map|memory|sink|screen|content|terminal))_s"
    r"|cghostty_(?:clipboard_grant|kitty_clipboard_read_types|terminal_(?:copy_paste|paste_safe))"
    r"|cghostty_export_(?:map_(?:get|append|release)|document|page)"
    r"|ghostty_key_(?:input|output)_s|cghostty_session_(?:launch_config|launch|variable|bytes|prepared)_s"
    r"|cghostty_session_(?:worker|mailbox|writer)_\w+|cghostty_test_(?:pty|writer|input)_\w+"
    r"|cghostty_test_(?:session_output_s|session_launch|prepare_launch|shell_environment|complete_output)"
    r"|cghostty_terminal_(?:encode_key|mouse_encode|mouse_reports|function_key|kitty_report|fixterms_key|control_key)"
    r"|ghostty_(?:builtin_actions|clipboard_content)_s|ghostty_runtime_(?:write_clipboard|paste)_cb"
    r"|ghostty_render_(?:cycle_s|message_s|message_kind_e)|ghostty_pane_updates_s|publish_search|refresh_timers"
    r"|ghostty_pane_input_(?:create|release)|ghostty_(?:session_terminal|grid_resources|display_host|prepared_pane)_s"
    r"|ghostty_pane_config_visit_f|ghostty_runtime_(?:wakeup|close_surface|action)_cb|GHOSTTY_APP_EVENT_SURFACE"
    r"|cghostty_(?:session_layout_padding|app_enqueue)|publish_notices|publish_geometry|publish_metrics|app_message_stride"
    r"|ghostty_session_binding_e|cghostty_session_(?:binding|export_file|zoom)|cghostty_surface_search_apply"
    r"|run_action|key_event|dispatch_binding|layout_uses_alt|has_session|GHOSTTY_ACTION_KEY_(?:SEQUENCE|TABLE)"
    r"|pointer_event|show_mouse|ghostty_selection_input_e|cghostty_session_(?:selection|copy_link)|cghostty_remember_key"
    r"|GHOSTTY_ACTION_(?:MOUSE_SHAPE|MOUSE_VISIBILITY|MOUSE_OVER_LINK|OPEN_URL)"
    r"|commit_gesture|write_clipboard_cb|paste_cb|supports_selection_clipboard"
    r"|GHOSTTY_ACTION_(?:END_SEARCH|SEARCH_TOTAL|SEARCH_SELECTED)"
    r"|ghostty_kitty_(?:storage_action|frame_load|image_resize)_fn|ghostty_kitty_image_extent_s"
    r"|PinAllocate|PinFree|TerminalPoolAllocate|TerminalPoolFree|allocator_offset|test_kitty_memory|ghostty_history_operations_s"
    r"|allow_initial|screenHistory|prepare_screen|preparePrimaryScreen|ghostty_primary_screen_options_s|ghostty_screen_(?:resources|lifetime)_s"
    r"|borrow_edit|borrowCursorPageEdit|ghostty_cursor_page_edit_s|test_cursor_allocator|test_pool_allocator"
    r"|cghostty_grid_reload|cghostty_session_write_bytes|ghostty_payload_release_e|GHOSTTY_IO_SELECTION_SCROLL|send_io|post_io|ghostty_io_grid_status_s|GHOSTTY_GRID_(?:VIEWPORT|IO_STATUS)"
    r"|cghostty_page_pool_(?:new|get|put|release|trim|destroy)"
    r"|GHOSTTY_GRID_PROMPT|cursor_at_prompt|cursor_offset|ghostty_screen_boot_s|ghostty_kitty_(?:image_allocator_s|frame_(?:resize|free)_fn)"
    r"|ghostty_resident_memory_fn|cghostty_screen_images_destroy|make_pixels|free_pixels|make_animation|destroy_animation|resize_frames"
    r"|ghostty_clipboard_(?:reply_s|confirm_s|request_e|read_result_e)|ghostty_runtime_(?:confirm_)?read_clipboard_cb"
    r"|(?:confirm_)?read_clipboard_cb|kitty_clipboard_grant_(?:read|write)|GHOSTTY_IO_KITTY_CLIPBOARD_GRANT_(?:READ|WRITE)"
    r"|cghostty_kitty_image_(?:append|finish|replace)|decode_image|resize_image)\b"
)
SWIFT_C_EXPORT = re.compile(r'@(?:c\(\s*|_cdecl\(\s*")(cghostty_\w+)')


def symbol_names(path, flag):
    output = subprocess.check_output(["nm", flag, str(path)], text=True)
    return {line.removeprefix("_") for line in output.splitlines()}


def links_internal_core():
    project = ROOT / "macos/Ghostty.xcodeproj/project.pbxproj"
    objects = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(project)]))["objects"]
    for target in objects.values():
        if target.get("productType") != "com.apple.product-type.application":
            continue
        for phase_id in target["buildPhases"]:
            phase = objects[phase_id]
            if phase["isa"] != "PBXFrameworksBuildPhase":
                continue
            for file_id in phase["files"]:
                ref = objects.get(objects[file_id].get("fileRef"), {})
                if Path(ref.get("path", "")).name == "libghostty-internal.a":
                    return True
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true", help="show every baseline name and its evidence")
    parser.add_argument("--binary", type=Path, help="freshly built macOS app executable")
    parser.add_argument("--archive", type=Path, help="static archive used for this build")
    parser.add_argument("--gate", type=int, choices=(1, 2), help="fail on remaining names up to this round or new Zig API references")
    parser.add_argument("--check-cutover", action="store_true", help="verify retirement of baseline interfaces, transitional entries and superseded backend operations")
    args = parser.parse_args()
    if args.gate and not args.binary:
        parser.error("--gate requires --binary")
    if args.gate and args.gate == 1 and not args.archive:
        parser.error("supply the core used by the round-one build with --archive")
    if args.check_cutover and not args.binary:
        parser.error("--check-cutover requires the built application with --binary")
    linked_core = links_internal_core()
    if args.check_cutover and not args.archive and linked_core:
        parser.error("supply the archive linked by this application with --archive")

    # The help catalog is generated independently from the command executor.
    # Keep the parity gate active even in a source tree without Zig.
    actions = json.loads((ROOT / "src/input/actions.json").read_text())
    tags = [item["name"] for item in actions]
    swift_file = ROOT / "macos/Sources/App/Bridge/Ghostty.ConfigurationKeyBindings.swift"
    kinds = swift_file.read_text().split("enum Kind: String {", 1)[1].split("\n    }", 1)[0]
    commands = [raw or name for name, raw in re.findall(r'^        case (\w+)(?: = "(\w+)")?$', kinds, re.M)]
    print(f"Binding commands in catalog and native executor: {len(set(tags) & set(commands))}")
    if not tags or tags != commands or len(tags) != len(set(tags)):
        print("Binding command mismatch", sorted(set(tags) ^ set(commands)))
        return 1

    retired_callbacks = {}
    swift = set()
    swift_exports = {}
    swift_references = {}
    native_root = ROOT / "macos/Sources"
    for path in native_root.rglob("*.swift"):
        content = path.read_text()
        for name in RETIRED_CALLBACKS.findall(content):
            retired_callbacks.setdefault(name, set()).add("Swift")
        references = set(TOKEN.findall(content))
        swift.update(references)
        module = path.relative_to(native_root).parts[0]
        swift_references.setdefault(module, set()).update(references)
        swift_exports.setdefault(module, set()).update(SWIFT_C_EXPORT.findall(content))
    for module in ("App", "Renderer", "Session", "TerminalCore"):
        names = swift_exports.get(module, set())
        print(f"Standalone C exports in {module}: {len(names)}")
        for name in names:
            retired_callbacks.setdefault(name, set()).add(module)
    exports = set()
    for path in (ROOT / "src").rglob("*.zig"):
        content = path.read_text()
        for name in RETIRED_CALLBACKS.findall(content):
            retired_callbacks.setdefault(name, set()).add("Zig")
        exports.update(EXPORT.findall(content))
        exports.update(NAMED_EXPORT.findall(content))
    declarations = set()
    for header in [*(ROOT / "include").rglob("*.h"), native_root / "Session/SessionChild.h"]:
        content = header.read_text()
        for name in RETIRED_CALLBACKS.findall(content):
            retired_callbacks.setdefault(name, set()).add("header")
        declarations.update(DECLARATION.findall(content))
        declarations.update(GLOBAL_DECLARATION.findall(content))
    evidence = {"Swift": swift, "Zig": exports, "header": declarations}
    if args.binary:
        evidence["app"] = symbol_names(args.binary, "-jU")
    if args.archive:
        evidence["archive"] = symbol_names(args.archive, "-jU")

    baseline = set()
    counts = {1: 0, 2: 0}
    remaining = {1: 0, 2: 0}
    for stage, group, prefix, suffixes in GROUPS:
        names = ["_".join(filter(None, ("ghostty", prefix, suffix))) for suffix in suffixes.split()]
        print(f"Round {stage} | {group} | {len(names)}")
        for name in names:
            if name in baseline:
                raise ValueError(f"duplicate baseline name {name}")
            baseline.add(name)
            counts[stage] += 1
            found = [source for source, symbols in evidence.items() if name in symbols]
            remaining[stage] += bool(found)
            if args.list or (args.gate and stage <= args.gate and found):
                print(f"  {name}: {', '.join(found) or 'absent in checked inputs'}")
    if counts != {1: 42, 2: 45}:
        raise ValueError(f"unexpected baseline distribution {counts}")
    storage = [source for source, symbols in evidence.items() if "ghostty_core_storage" in symbols]
    print("Retired App/Session storage table: " + (", ".join(storage) if storage else "absent in checked inputs"))
    transitional = set()
    for name in ("ghostty_terminal_prepare", "ghostty_config_compile", "ghostty_font_visit_faces", "ghostty_process_services",
                 "ghostty_config_schema", "ghostty_terminal_engine_open", "ghostty_renderer_attach"):
        found = [source for source, symbols in evidence.items() if name in symbols]
        if found:
            transitional.add(name)
        print(f"Transitional entry {name}: {', '.join(found) or 'absent in checked inputs'}")
    retired_operations = (
        "ghostty_sprite_rasterize", "ghostty_option_catalog", "ghostty_option_layout", "ghostty_render_text_style_compile",
        "ghostty_benchmark_cli", "ghostty_pane_input_create", "ghostty_pane_input_release",
        "ghostty_render_cell_allocation", "ghostty_render_cells_bind", "ghostty_render_cells_clear",
        "ghostty_render_storage_reader", "ghostty_render_scene_configure",
        "ghostty_render_mailbox_drain",
        "ghostty_terminal_io_configure", "ghostty_pty_stream_deinit",
        "ghostty_terminal_grid_control", "ghostty_terminal_payload_release",
        "ghostty_terminal_io_consume", "ghostty_terminal_io_read", "ghostty_terminal_io_event",
        "ghostty_history_try_compress", "ghostty_render_image_delay", "ghostty_terminal_print_ground",
        "ghostty_terminal_apply_vt", "ghostty_terminal_report_state", "ghostty_font_raster_create",
        "ghostty_render_invalidate_cells", "ghostty_render_scene_suspend", "ghostty_process_start_io",
        "ghostty_terminal_string_effect", "ghostty_terminal_tmux_notify", "ghostty_terminal_grid_fields",
        "ghostty_terminal_grid_resize", "ghostty_terminal_control_effect", "ghostty_terminal_csi_effect",
        "ghostty_terminal_storage_layout", "ghostty_terminal_kitty_execute", "ghostty_terminal_osc_effect",
    )
    for name in retired_operations:
        found = [source for source, symbols in evidence.items() if name in symbols]
        if found:
            transitional.add(name)
        print(f"Retired backend operation {name}: {', '.join(found) or 'absent in checked inputs'}")
    print(f"Retired bridge names still present in sources: {len(retired_callbacks)}")
    for name, sources in sorted(retired_callbacks.items()):
        transitional.add(name)
        print(f"Retired bridge {name}: {', '.join(sorted(sources))}")
    print("Application links the first-party Zig archive: " + ("yes" if linked_core else "no"))
    additions = (swift & exports) - baseline
    print(f"Direct Swift references to additional Zig exports: {len(additions)}")
    for module, names in sorted(swift_references.items()):
        print(f"  {module}: {len(additions & names)}")
    for name in sorted(additions):
        print(f"New Swift reference to a Zig export: {name}")
    # A dependency moved between modules must still fail the audit.
    for module in ("TerminalCore", "Session", "App", "Renderer"):
        unexpected = exports & swift_references.get(module, set())
        if unexpected:
            print(f"Unexpected direct Zig references in {module}", *sorted(unexpected))
            transitional.update(unexpected)
    if args.archive and args.binary:
        # A renamed combined archive must not conceal a first-party runtime.
        if args.archive.name == "libpcre2-wuffs.a":
            members = subprocess.check_output(["ar", "-t", str(args.archive)], text=True).splitlines()
            objects = [name for name in members if not name.startswith("__.SYMDEF")]
            foreign = [name for name in objects if not re.fullmatch(r"pcre2_\w+\.o|wuffs-v0\.4\.o", name)]
            print(f"Third-party objects in PCRE2 and Wuffs archive: {len(objects) - len(foreign)}")
            if foreign or "wuffs-v0.4.o" not in objects or "pcre2_compile.o" not in objects:
                print("Unexpected archive membership", *foreign)
                return 1
        # Archive members can import definitions supplied by another member.
        # Count Swift implementations only when the release executable retained them.
        imports = symbol_names(args.archive, "-ju") - evidence["archive"]
        standalone = sorted(name for name in imports if name.startswith(("cghostty_search_", "cghostty_benchmark_")))
        print(f"Standalone search and benchmark imports in application archive: {len(standalone)}")
        if standalone:
            print("Unexpected standalone imports in application archive", *standalone)
            if args.check_cutover or args.gate:
                return 1
        input_only = imports & {
            "cghostty_draw_vector_glyph",
            "cghostty_app_resources_path", "cghostty_binding_actions_append", "cghostty_binding_actions_close",
            "cghostty_binding_child_action", "cghostty_binding_child_append", "cghostty_binding_child_chain",
            "cghostty_binding_child_index", "cghostty_binding_child_remove", "cghostty_binding_children_close",
            "cghostty_binding_children_reserve", "cghostty_binding_default_triggers", "cghostty_binding_shortcuts_copy",
            "cghostty_binding_table_at", "cghostty_binding_tables_count", "cghostty_config_arena_alloc",
            "cghostty_config_arena_resize", "cghostty_config_blur_glass", "cghostty_config_path_get",
            "cghostty_config_strings_count", "cghostty_config_strings_get", "cghostty_edit_binding_sequence",
            "cghostty_content_selection", "cghostty_export_document", "cghostty_export_map_release",
            "cghostty_page_hyperlink_lookup", "cghostty_pinned_link_find", "cghostty_pinned_link_scan",
            "cghostty_remember_key", "cghostty_screen_range_contains", "cghostty_scroll_hit",
            "cghostty_session_selection", "cghostty_session_copy_link",
            "cghostty_session_binding", "cghostty_session_export_file", "cghostty_session_zoom",
            "cghostty_surface_search_apply", "cghostty_terminal_encode_key",
            "cghostty_binding_child_for_event", "cghostty_binding_table_find",
            "cghostty_binding_tables_release", "cghostty_bindings_clone",
            "cghostty_session_layout_padding", "cghostty_app_enqueue",
            "cghostty_render_queue_push", "cghostty_session_worker_notify", "cghostty_session_mailbox_push",
            "cghostty_font_grid_acquire", "cghostty_font_plan_destroy", "cghostty_font_plan_for_grid",
            "cghostty_config_font_plan", "cghostty_render_worker_notify", "cghostty_render_worker_priority",
            "cghostty_render_queue_take", "cghostty_render_queue_drain", "cghostty_font_grid_retire",
            "cghostty_cell_rows_size", "cghostty_cell_rows_resize", "cghostty_cell_rows_begin", "cghostty_cell_rows_finish",
            "cghostty_cell_rows_background", "cghostty_cell_rows_append", "cghostty_cell_rows_emit",
            "cghostty_atlas_grow", "cghostty_atlas_insert", "cghostty_atlas_plane",
            "cghostty_atlas_sprite", "cghostty_cell_rows_set_cursor", "cghostty_coretext_begin_row",
            "cghostty_coretext_cached_run", "cghostty_coretext_face_attributes", "cghostty_coretext_release_end_frame",
            "cghostty_coretext_reset_runs", "cghostty_coretext_row_scalars", "cghostty_coretext_shape_run",
            "cghostty_coretext_shaper_close", "cghostty_coretext_shaper_create", "cghostty_cursor_paint",
            "cghostty_cursor_visibility", "cghostty_glyph_cache_find", "cghostty_glyph_cache_record",
            "cghostty_glyph_cache_reserve", "cghostty_glyph_colors_contains", "cghostty_grid_face_borrow",
            "cghostty_grid_face_supports", "cghostty_grid_match", "cghostty_loaded_face_render",
            "cghostty_paint_terminal_row", "cghostty_plan_shaping_row", "cghostty_row_run_visible",
            "cghostty_row_work_begin", "cghostty_row_work_collect", "cghostty_stage_row_glyphs",
            "cghostty_render_image_replace", "cghostty_render_image_sync", "cghostty_pin_move_rows",
            "cghostty_render_image_adopt", "cghostty_render_image_capture", "cghostty_render_images_release",
            "cghostty_render_images_upload", "cghostty_render_image_prune", "cghostty_render_image_anchors",
            "cghostty_render_placements_finish", "cghostty_render_placements_release", "cghostty_render_placements_copy",
            "cghostty_render_image_project", "cghostty_render_image_placeholder", "cghostty_kitty_placeholder_runs",
            "cghostty_kitty_tick_images",
            "cghostty_grid_scroll", "cghostty_history_resident_page", "cghostty_page_grapheme_lookup",
            "cghostty_pin_absolute_row", "cghostty_pin_locate", "cghostty_pin_row_distance",
            "cghostty_preedit_release", "cghostty_preedit_retain", "cghostty_project_link_matches",
            "cghostty_render_viewport_text", "cghostty_scan_link_matches", "cghostty_screen_next_chunk",
            "cghostty_selection_normalize", "cghostty_selection_project_row", "cghostty_viewport_link_cells",
            "cghostty_grid_acquire", "cghostty_grid_release", "cghostty_grid_search_changed",
            "cghostty_cell_rows_cursor", "cghostty_cell_rows_invalidate", "cghostty_cell_rows_upload",
            "cghostty_cursor_motion_active", "cghostty_cursor_motion_commit", "cghostty_cursor_motion_invalidate",
            "cghostty_cursor_motion_present", "cghostty_frame_trace_event", "cghostty_rebuild_rows",
            "cghostty_render_projection", "cghostty_update_pane_images",
            "cghostty_draw_preedit", "cghostty_preedit_layout", "cghostty_resolve_row_glyphs", "cghostty_row_work_plan",
        }
        print(f"Retired input and renderer imports in application archive: {len(input_only)}")
        if input_only:
            print("Unexpected input imports in application archive", *sorted(input_only))
            if args.check_cutover or args.gate:
                return 1
        retained = imports & evidence["app"]
        native = retained & set().union(*swift_exports.values())
        print(f"Archive imports defined in the application by Swift: {len(native)}")
        transitional.update(native)
        for module, names in sorted(swift_exports.items()):
            print(f"  {module}: {len(native & names)}")
    print(f"Remaining in checked inputs: round 1 {remaining[1]}/42, round 2 {remaining[2]}/45")
    if args.check_cutover and (storage or transitional or any(remaining.values())):
        return 1
    return int(bool(args.gate and (storage or additions or (args.gate == 2 and (linked_core or transitional)) or
                                   any(remaining[i] for i in remaining if i <= args.gate))))


if __name__ == "__main__":
    raise SystemExit(main())

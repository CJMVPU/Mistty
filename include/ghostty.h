// Shared layouts for the macOS Swift target, Metal and standalone tests.
// This private header does not expose a reusable terminal library.
#ifndef GHOSTTY_H
#define GHOSTTY_H

#ifdef __cplusplus
extern "C" {
#endif

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__APPLE__) && defined(__swift__)
#include <sys/mman.h>
#include <fcntl.h>
// Darwin exposes only a variadic shm_open, unavailable to Swift.
static inline int cghostty_shm_open_read(const char *name) { return shm_open(name, O_RDONLY, 0); }
#endif

// Geometry shared by the screen and renderer for Kitty image placements.
typedef struct { uint32_t width, height; } ghostty_kitty_extent_s;
typedef struct { uint32_t cols, rows; } ghostty_kitty_grid_s;
typedef struct { uint32_t x, y; } ghostty_kitty_offset_s;
typedef struct { uint32_t x, y, width, height; } ghostty_kitty_rect_s;
typedef struct {
  ghostty_kitty_rect_s source;
  ghostty_kitty_offset_s offset;
  ghostty_kitty_grid_s grid;
} ghostty_kitty_sizing_s;
typedef struct {
  ghostty_kitty_rect_s source;
  ghostty_kitty_offset_s offset;
  ghostty_kitty_extent_s pixels;
  ghostty_kitty_grid_s grid;
} ghostty_kitty_layout_s;

typedef struct { int64_t x, y, columns, rows; } ghostty_kitty_viewport_s;
typedef struct { uint32_t top, bottom, left, right; } ghostty_kitty_margins_s;
typedef struct { uint32_t indexes, column; } ghostty_kitty_cursor_move_s;

// A null pixel pointer denotes a pending payload, including an empty pending
// payload. Complete empty images use a non-null sentinel owned by the host.
typedef struct { const uint8_t *pixels; uint64_t byte_count; } ghostty_kitty_image_data_s;
struct ghostty_kitty_animation_s;
typedef struct ghostty_kitty_image_s {
  uint32_t id, number, width, height;
  uint8_t format, compression;
  uint32_t metadata; // transient (bit 0), implicit ID (bit 1), placement count (bits 2..31)
  ghostty_kitty_image_data_s data;
  uint64_t generation, transmission;
  struct ghostty_kitty_animation_s *animation;
} ghostty_kitty_image_s;

typedef struct { const ghostty_kitty_image_s *records; size_t count; } ghostty_image_view_s;

// The dense resident records and their ID index share one allocation.
typedef struct {
  struct ghostty_kitty_image_s *records;
  uint64_t *slots, *animated;
  size_t count, capacity;
} ghostty_resident_images_s;

typedef struct { uint64_t reserved, limit; } ghostty_image_budget_s;

// Page-relative offsets survive a byte-for-byte page clone.
typedef struct { uint32_t metadata, keys, values, capacity; } ghostty_page_cell_map_s;
// The placeholder scanner reads the same page words, styles and graphemes as
// the renderer. The column advances through this borrowed row.
typedef struct {
  uint8_t *memory;
  const uint64_t *cells;
  const void *styles;
  ghostty_page_cell_map_s graphemes;
  uint32_t column, end;
} ghostty_placeholder_row_s;
typedef struct {
  uint32_t column, image, placement, row, col, width;
} ghostty_placeholder_run_s;
typedef void (*ghostty_placeholder_warning_fn)(uint32_t mark, uint32_t scalar, uint32_t index);

typedef struct {
  uint32_t bitmap, chunks;
  size_t word_count;
  size_t *search_start;
} ghostty_grapheme_arena_s;

typedef struct {
  uint64_t values, saved, defaults;
  uint8_t mouse_tracking, mouse_format;
} ghostty_terminal_modes_s;

typedef struct {
  void *primary, *alternate, *active;
  size_t alternate_generation;
  uint8_t active_key;
} ghostty_terminal_screens_s;

// Each APC receiver owns its unknown capture. A completed capture transfers
// its exact-length allocation to the command returned to the caller.
enum {
  GHOSTTY_APC_INACTIVE, GHOSTTY_APC_IDENTIFY, GHOSTTY_APC_IGNORE,
  GHOSTTY_APC_KITTY, GHOSTTY_APC_UNKNOWN
};
enum {
  GHOSTTY_KITTY_OK, GHOSTTY_KITTY_INVALID_CHARACTER, GHOSTTY_KITTY_OVERFLOW,
  GHOSTTY_KITTY_INVALID_FORMAT, GHOSTTY_KITTY_INVALID_DATA, GHOSTTY_KITTY_OUT_OF_MEMORY
};
typedef struct {
  uint32_t values[52];
  uint64_t present;
} ghostty_kitty_fields_s;
typedef struct {
  ghostty_kitty_fields_s fields;
  uint8_t token[11], token_count, key, stage, action, quiet;
} ghostty_kitty_command_s;
// Decoded control records. The APC receiver validates the action before it
// transfers ownership of the payload. Only the selected union member is live.
typedef struct {
  uint32_t image_id, image_number, placement_id, x, y, frame;
  int32_t z;
  uint8_t kind;
  bool delete_images;
} ghostty_kitty_delete_s;
typedef struct {
  uint8_t format;
  bool format_unknown;
  uint8_t medium;
  uint32_t width, height, size, offset, image_id, image_number, placement_id;
  uint8_t compression;
  bool more_chunks;
  uint32_t usage;
} ghostty_kitty_transmission_s;
typedef struct {
  uint32_t image_id, image_number, placement_id, x, y, width, height, x_offset, y_offset, columns, rows;
  uint8_t cursor_movement;
  bool virtual_placement;
  uint32_t parent_id, parent_placement_id;
  int32_t horizontal_offset, vertical_offset, z;
} ghostty_kitty_display_s;
typedef struct {
  ghostty_kitty_transmission_s transmission;
  uint32_t x, y, create_frame, edit_frame;
  int32_t gap_ms;
  uint8_t composition_mode;
  uint32_t background;
} ghostty_kitty_frame_loading_s;
typedef struct {
  uint32_t image_id, image_number, placement_id, dest_frame, source_frame, x, y, width, height, left_edge, top_edge;
  uint8_t composition_mode;
} ghostty_kitty_frame_composition_s;
typedef struct {
  uint32_t image_id, image_number, placement_id;
  uint8_t action;
  uint32_t frame;
  int32_t gap_ms;
  uint32_t current_frame, loops;
} ghostty_kitty_frame_control_s;
typedef struct {
  ghostty_kitty_transmission_s transmission;
  ghostty_kitty_display_s display;
} ghostty_kitty_transmit_display_s;
typedef union {
  ghostty_kitty_transmission_s transmission;
  ghostty_kitty_display_s display;
  ghostty_kitty_transmit_display_s transmit_display;
  ghostty_kitty_frame_loading_s frame;
  ghostty_kitty_frame_composition_s composition;
  ghostty_kitty_frame_control_s control;
  ghostty_kitty_delete_s deletion;
} ghostty_kitty_parameters_u;
typedef struct { uint32_t id, image_number, placement_id, frame; } ghostty_kitty_reply_fields_s;
typedef struct { uint8_t *bytes; size_t count; } ghostty_kitty_payload_s;
typedef ptrdiff_t (*ghostty_kitty_decode_fn)(uint8_t *, size_t);
typedef struct {
  uint8_t *bytes;
  size_t count, capacity, limit;
  uint8_t phase;
  bool truncated;
  ghostty_kitty_command_s kitty;
} ghostty_apc_state_s;
typedef struct { uint8_t *bytes; size_t count; bool truncated; } ghostty_apc_unknown_s;
typedef struct { size_t unknown_limit, kitty_limit; bool kitty_enabled; } ghostty_apc_options_s;
typedef bool (*ghostty_apc_resize_fn)(void *, ghostty_apc_state_s *, size_t);

// Per-transmission bytes shared by successive Kitty APC commands. The native
// owner can adopt decoder output or transfer the final allocation to an image.
enum { GHOSTTY_KITTY_IMAGE_LIMIT = 400 * 1024 * 1024, GHOSTTY_KITTY_IMAGE_DIMENSION = 10000 };
typedef struct { uint8_t *bytes; size_t count, capacity; } ghostty_kitty_image_buffer_s;
// Source byte layout for the shared RGBA conversion. Alpha is preserved.
enum {
  GHOSTTY_PIXEL_GRAY = 1, GHOSTTY_PIXEL_GRAY_ALPHA, GHOSTTY_PIXEL_RGB, GHOSTTY_PIXEL_RGBA,
  GHOSTTY_PIXEL_BGR, GHOSTTY_PIXEL_BGRA
};

// Kitty animation rectangles use pixels, with row strides measured in pixels.
typedef struct {
  uint32_t dst_stride, dst_height, dst_x, dst_y;
  uint32_t src_stride, src_x, src_y, width, height;
} ghostty_kitty_pixel_rect_s;

// Placement references order external IDs before internal IDs. The map and
// returned placement pointers are borrowed for a single synchronous query.
enum { GHOSTTY_PLACEMENT_DEPTH = 8 };
enum { GHOSTTY_PLACEMENT_ROOT, GHOSTTY_PLACEMENT_VIRTUAL, GHOSTTY_PLACEMENT_RELATIVE, GHOSTTY_PLACEMENT_MISSING };
enum { GHOSTTY_PARENT_FOUND, GHOSTTY_PARENT_MISSING_PLACEMENT, GHOSTTY_PARENT_SELF,
       GHOSTTY_PARENT_CYCLE, GHOSTTY_PARENT_TOO_DEEP, GHOSTTY_PARENT_MISSING_ANCESTOR, GHOSTTY_PARENT_MISSING_IMAGE };
typedef struct { uint64_t reference; uint32_t image; } ghostty_placement_key_s;
typedef struct {
  ghostty_placement_key_s parent;
  int32_t horizontal_offset, vertical_offset;
} ghostty_placement_relative_s;
typedef union {
  struct ghostty_pin_slot_s *pin;
  ghostty_placement_relative_s relative;
} ghostty_placement_payload_u;
typedef struct {
  uint8_t kind;
  ghostty_placement_payload_u payload;
} ghostty_placement_location_s;
typedef struct ghostty_placement_record_s {
  ghostty_placement_location_s location;
  uint32_t x_offset, y_offset;
  uint32_t source_x, source_y, source_width, source_height;
  uint32_t columns, rows;
  int32_t z;
} ghostty_placement_record_s;

typedef struct {
  uint8_t *slots;
  ghostty_placement_key_s *keys;
  ghostty_placement_record_s *values;
  size_t capacity, count;
} ghostty_placement_table_s;

// One screen lends its placement and image tables and pin registry. Deleting
// a placement leaves the other physical slots valid until a later insertion.
typedef struct {
  ghostty_placement_table_s *table;
  ghostty_resident_images_s *images;
  struct ghostty_pin_store_s *pins;
  struct ghostty_pin_slot_s *const *viewport_slot;
  uint32_t *next_internal;
  uint64_t *generation;
  bool *dirty;
} ghostty_placement_access_s;
typedef struct { int32_t horizontal, vertical; } ghostty_placement_offset_s;
typedef struct { ghostty_placement_key_s parent, child; bool has_child; } ghostty_parent_request_s;

// Only a partial upload survives the current APC. Its bytes belong to the
// screen allocator, never to the parser's input buffer.
typedef struct {
  ghostty_kitty_image_s image;
  ghostty_kitty_image_buffer_s payload;
  ghostty_kitty_display_s display;
  ghostty_kitty_frame_loading_s frame;
  ghostty_kitty_reply_fields_s reply;
  uint64_t generation;
  uint8_t quiet;
  bool has_display, has_frame;
} ghostty_kitty_pending_s;

typedef struct {
  const uint8_t *temporary_directory;
  size_t temporary_length;
  bool file, shared_memory;
} ghostty_kitty_input_policy_s;
typedef struct { const uint8_t *bytes; size_t count; } ghostty_kitty_error_s;
typedef struct {
  uint32_t image, number;
  uint8_t action, quiet;
  bool more;
} ghostty_kitty_execution_s;
typedef struct {
  ghostty_kitty_parameters_u parameters;
  ghostty_kitty_payload_s payload;
  ghostty_kitty_execution_s request;
  ghostty_kitty_reply_fields_s reply;
  ghostty_kitty_error_s error;
  ghostty_kitty_cursor_move_s move;
  bool move_cursor, pin_failed, send;
  uint8_t warning;
} ghostty_image_visit_s;

// Placement borrows the cursor's tracked coordinates until the display transaction ends.
typedef struct {
  const struct ghostty_pin_slot_s *page_pin;
  void *pin_context;
  ghostty_kitty_extent_s cell;
  ghostty_kitty_grid_s screen;
  ghostty_kitty_margins_s margins;
  ghostty_kitty_offset_s cursor;
} ghostty_kitty_display_state_s;
typedef struct {
  ghostty_kitty_reply_fields_s fields;
  const uint8_t *error_bytes;
  size_t error_count;
  ghostty_kitty_cursor_move_s move;
  bool move_cursor, pin_failed;
} ghostty_kitty_display_result_s;

// Per-stream DCS parser. The caller supplies fallible buffer allocation and
// consumes a completed tmux notification before passing the next input span.
typedef struct {
  uint8_t *bytes;
  size_t count, capacity, line_start, limit;
  uint8_t status[2], phase;
  // Native parser grants a literal append until this byte or the capacity limit.
  bool accepts_literal;
  uint16_t literal_stop;
} ghostty_dcs_state_s;
typedef struct {
  const uint8_t *intermediates;
  const uint16_t *params;
  size_t intermediate_count, param_count;
  uint8_t final_byte;
} ghostty_dcs_intro_s;
typedef bool (*ghostty_dcs_resize_fn)(void *, ghostty_dcs_state_s *, size_t);
typedef struct { size_t start, length; } ghostty_dcs_range_s;
typedef struct {
  uintptr_t id, pane;
  ghostty_dcs_range_s first, second, third;
  uint8_t kind;
} ghostty_dcs_event_s;

// Inline, per-stream storage borrowed by the native VT decoder.
typedef struct {
  uint64_t parameters;
  uint16_t slots[24];
  uint8_t intermediates[4], intermediate_count, state;
} ghostty_vt_header_s;
typedef struct {
  size_t start;
  uint64_t command;
  uint32_t rendition[24];
  uint16_t transition;
  uint8_t rendition_count, short_count, string_kind, terminator_length;
  uint8_t control_effect; // VT control execution or diagnostic for this token
  bool string_start;
} ghostty_vt_token_s;
typedef struct {
  uint64_t command;
  uint32_t rendition;
  uint16_t parameter;
  uint8_t prefix, final_byte;
} ghostty_vt_short_command_s;
typedef struct { uint16_t start, end; } ghostty_vt_text_range_s;
typedef union {
  ghostty_vt_short_command_s command;
  ghostty_vt_text_range_s text;
} ghostty_vt_item_value_u;
typedef struct {
  ghostty_vt_item_value_u value;
  bool printable;
} ghostty_vt_item_s;

// RGB words match the terminal palette (R in the low byte); UINT32_MAX is unset.
typedef struct { uint32_t override_rgb, default_rgb; } ghostty_dynamic_color_s;
typedef struct {
  uint32_t *palette;
  const uint32_t *const *original;
  uint64_t *modified;
  ghostty_dynamic_color_s *foreground, *background, *cursor;
  void *context;
  bool (*append)(void *, const uint8_t *, size_t);
  bool (*append_xterm)(void *, const uint8_t *, size_t, const uint8_t *, size_t);
  void (*changed)(void *, uint16_t, uint32_t);
  void (*unsupported)(void *, uint8_t, uint16_t);
  uint16_t *flags;
  uint16_t palette_dirty_mask;
} ghostty_terminal_color_batch_s;

typedef struct { uint16_t x, y, columns, rows; } ghostty_cursor_grid_s;
typedef struct { uint16_t top, bottom, left, right; } ghostty_cursor_region_s;
typedef struct {
  uint16_t cols, rows;
  uint32_t width_px, height_px;
  ghostty_cursor_region_s scrolling_region;
} ghostty_terminal_geometry_s;
typedef struct {
  uint16_t cols, rows;
  uint32_t cell_width, cell_height;
  bool has_pixels;
} ghostty_terminal_resize_s;

typedef struct {
  uint64_t **row;
  uint16_t *column;
  uint8_t *semantic;
  bool *clear_at_eol, *seen;
} ghostty_prompt_cursor_s;

typedef struct {
  uint8_t *bytes;
  size_t length, capacity;
} ghostty_terminal_text_s;

typedef struct { void *context; const void *vtable; } ghostty_history_allocator_s;
typedef struct {
  ghostty_history_allocator_s owner;
} ghostty_terminal_heap_s;
typedef struct {
  size_t cols, heap_length;
  ghostty_history_allocator_s owner;
  uint8_t *heap_bytes;
  uint8_t inline_stops[64];
} ghostty_terminal_tabs_s;
typedef struct {
  ghostty_terminal_heap_s heap;
  ghostty_terminal_tabs_s tabs;
  ghostty_terminal_text_s title, directory;
} ghostty_terminal_buffers_s;

typedef struct {
  ghostty_terminal_buffers_s *buffers;
  bool *explicit_title;
  void *context;
  void (*notify)(void *, uint8_t, const uint8_t *, size_t);
} ghostty_osc_metadata_s;

// Robin Hood table metadata. All bucket and item storage stays inside the page.
typedef struct { uint16_t *table; void *items; } ghostty_ref_storage_s;
typedef struct { uint16_t capacity, mask; } ghostty_ref_bounds_s;
// A rendition saves the old cursor style in undo before changing its value.
// A null undo replaces the page reference after a manual cursor-style update.
typedef struct { uint32_t rendition; uint16_t previous; void *undo; } ghostty_style_change_s;
typedef struct { uint16_t bucket, distance, references; } ghostty_ref_item_s;
typedef struct {
  uint16_t histogram[32];
  uint16_t maximum_distance, next_id;
  size_t living;
} ghostty_ref_ledger_s;
typedef struct {
  uint16_t *table;
  void *items;
  const void *context;
  uint64_t (*hash)(const void *, const void *);
  bool (*equals)(const void *, const void *, const void *);
  void (*deleted)(const void *, const void *);
  uint16_t capacity, mask, stride, metadata_offset, value_offset, value_bytes;
} ghostty_ref_view_s;

typedef struct {
  ghostty_page_cell_map_s map;
  uint16_t *first_reference;
  ghostty_ref_ledger_s *ledger;
  size_t stride;
} ghostty_page_hyperlinks_s;

// Relocatable hyperlink payload. An explicit ID stores a length and an offset;
// an implicit ID uses the first four bytes of id_payload.
typedef struct {
  uint64_t id_payload;
  uint32_t id_offset;
  uint8_t reserved[4], id_tag, reserved_tag[7];
  size_t uri_length;
  uint32_t uri_offset, reserved_uri;
} ghostty_link_entry_s;
typedef struct { ghostty_link_entry_s value; ghostty_ref_item_s metadata; } ghostty_link_item_s;

typedef struct {
  const uint8_t *uri;
  size_t uri_length;
  const uint8_t *explicit_id;
  size_t id_length;
  uint32_t implicit_id;
} ghostty_hyperlink_input_s;

// Borrowed cell extents and scroll plans. The host retains actual page pins.
typedef enum : uint8_t {
  GHOSTTY_KITTY_ANCHOR_RESTORE, GHOSTTY_KITTY_ANCHOR_REMOVE,
  GHOSTTY_KITTY_ANCHOR_CLIPPED
} ghostty_kitty_anchor_action_e;

typedef struct {
  ghostty_kitty_sizing_s sizing;
  ghostty_kitty_extent_s image;
  uint32_t y;
  uint16_t x;
  ghostty_kitty_anchor_action_e action;
} ghostty_kitty_scroll_anchor_s;

typedef struct {
  int64_t delta;
  ghostty_kitty_extent_s cell;
  uint16_t top, bottom, left, right, columns;
} ghostty_kitty_scroll_region_s;

// Animation registers live with the image. Frame gaps borrow the existing
// pixel-frame array for one synchronous command or render tick.
typedef struct {
  uint64_t shown_at;
  uint32_t current_index, current_loop, max_loops, root_gap_ms;
  uint8_t state;
  bool has_time;
} ghostty_kitty_playback_s;

typedef struct {
  uint8_t *pixels;
  size_t byte_count;
  uint32_t gap_ms;
} ghostty_kitty_frame_s;

typedef struct { size_t released_bytes; bool changed; } ghostty_kitty_frame_change_s;

typedef struct {
  ghostty_kitty_frame_s *entries;
  size_t count, capacity, pixel_bytes;
} ghostty_kitty_frames_s;

typedef struct ghostty_kitty_animation_s {
  ghostty_kitty_frames_s frames;
  ghostty_kitty_playback_s playback;
} ghostty_kitty_animation_s;

typedef struct {
  ghostty_resident_images_s *table;
  ghostty_image_budget_s *budget;
  uint64_t *generation;
  bool *dirty;
  ghostty_kitty_pending_s **loading;
  uint32_t *next_image_id;
  size_t *completion_peak;
  ghostty_placement_access_s placements;
} ghostty_image_store_s;
typedef struct { uint64_t pixels, pending; } ghostty_kitty_image_usage_s;

typedef struct {
  ghostty_kitty_frame_s *first;
  uint32_t count;
} ghostty_kitty_frame_gaps_s;

typedef struct {
  ghostty_kitty_reply_fields_s fields;
  const uint8_t *error_bytes;
  size_t error_count;
} ghostty_kitty_frame_reply_s;

typedef struct {
  ghostty_ref_storage_s values;
  ghostty_ref_bounds_s bounds;
  ghostty_ref_ledger_s *ledger;
  ghostty_grapheme_arena_s strings;
} ghostty_hyperlink_interner_s;

// Half-open columns in one or more consecutive packed row headers.
typedef struct {
  uint64_t blank;
  uint16_t columns, rows, left, end;
  bool respect_protected, whole_rows;
  ghostty_page_cell_map_s graphemes;
  ghostty_grapheme_arena_s arena;
  void *style_items;
  ghostty_ref_ledger_s *style_ledger;
  ghostty_page_hyperlinks_s hyperlinks;
} ghostty_row_erase_s;

typedef struct { uint16_t left, end, rows; } ghostty_row_copy_span_s;

typedef struct {
  const void *source_items;
  ghostty_ref_storage_s destination;
  ghostty_ref_ledger_s *ledger;
  ghostty_ref_bounds_s bounds;
} ghostty_style_transfer_s;

// Only the owner slot is borrowed. No page pool stores its address.
typedef struct {
  void **owner;
  size_t item_size, item_alignment;
} ghostty_page_pool_binding_s;
typedef struct {
  ghostty_page_pool_binding_s nodes, buffers;
  uint8_t vm_tag;
  bool vm_advice, clear_fresh;
} ghostty_page_lifetime_s;

// Swift owns the encoded block. Core tests retain the fixture allocator here.
// The typed page header keeps its original mapping throughout compression.
typedef struct {
  void *encoded;
  size_t length;
  ghostty_history_allocator_s allocator;
} ghostty_history_residency_s;
typedef struct { void *memory; size_t length; } ghostty_history_mapping_s;
typedef struct { size_t mapping_offset, residency_offset, ownership_offset, pool_bytes; } ghostty_history_node_layout_s;
typedef struct {
  size_t resident_pages, compressed_pages, raw_bytes, resident_raw_bytes, decommitted_raw_bytes, resident_backing_bytes, encoded_bytes;
} ghostty_history_memory_stats_s;
typedef struct {
  ghostty_page_lifetime_s pools;
  ghostty_history_node_layout_s layout;
  bool advise;
} ghostty_history_node_storage_s;
typedef struct {
  ghostty_page_lifetime_s pools;
  ghostty_history_allocator_s allocator;
  ghostty_history_node_layout_s layout;
  bool simulate_reclaim;
  bool (*allow_discard)(void);
} ghostty_history_compression_s;

typedef struct {
  size_t cap, table_cap, table_start, items_start, total_size;
  uint16_t table_mask;
} ghostty_page_set_layout_s;
typedef struct {
  size_t total_size, bitmap_count, bitmap_start, chunks_start;
} ghostty_page_arena_layout_s;
typedef struct {
  size_t total_size, keys, values;
  uint32_t capacity;
} ghostty_page_map_layout_s;
typedef struct {
  ghostty_page_set_layout_s styles;
  ghostty_page_arena_layout_s grapheme_allocator;
  ghostty_page_map_layout_s grapheme_map;
  ghostty_page_arena_layout_s strings;
  ghostty_page_set_layout_s hyperlinks;
  ghostty_page_map_layout_s hyperlink_map;
} ghostty_page_stores_s;

typedef struct {
  size_t row_bytes, cells, cell_bytes, styles, grapheme_allocator, grapheme_map;
  size_t strings, hyperlinks, hyperlink_map, total;
} ghostty_page_layout_s;

// Intrusive links at the start of a screen page node. The node payload is
// private to the screen. Readers can walk live nodes without a callback.
typedef struct ghostty_screen_node_s {
  struct ghostty_screen_node_s *prev, *next;
  uint64_t serial;
} ghostty_screen_node_s;

typedef struct {
  ghostty_screen_node_s *first, *last;
} ghostty_screen_chain_s;

// A borrowed coordinate can also live on the stack, outside the pin registry.
typedef struct {
  ghostty_screen_node_s *node;
  uint16_t y, x;
  bool garbage;
} ghostty_page_position_s;

typedef struct {
  const ghostty_page_position_s *pins;
  size_t count;
  uint16_t columns;
} ghostty_link_viewport_s;

// Renderer snapshots own detached copies of grapheme tails.
typedef struct { const uint32_t *scalars; size_t count; } ghostty_render_grapheme_s;
typedef struct {
  const uint64_t *cells;
  const ghostty_render_grapheme_s *tails;
  size_t columns;
  bool wraps;
} ghostty_render_text_row_s;
typedef struct {
  void *context;
  void (*row)(void *, size_t, ghostty_render_text_row_s *);
  bool (*write)(void *, const uint8_t *, const uint64_t *, size_t);
} ghostty_render_text_source_s;

// Half-open row bounds within a resident node header.
typedef struct {
  ghostty_screen_node_s *node;
  uint16_t start, end;
} ghostty_page_chunk_s;

typedef struct ghostty_terminal_scroll_images_s {
  ghostty_placement_access_s placements;
  ghostty_screen_node_s *const *tail;
  size_t dimensions;
  ghostty_kitty_extent_s cell;
} ghostty_terminal_scroll_images_s;

typedef struct {
  const ghostty_image_store_s *images;
  ghostty_screen_node_s *tail;
  ghostty_kitty_extent_s cell;
  size_t dimensions;
  uint16_t rows, columns, terminal_columns, cursor_x, cursor_y;
} ghostty_delete_access_s;

// Swift locates the header and encoded block through stable page node offsets.
typedef struct {
  size_t header, residency, dimensions;
  bool advise;
} ghostty_screen_page_reader_s;

typedef struct {
  const ghostty_screen_page_reader_s *reader;
  ghostty_history_allocator_s allocator;
} ghostty_export_pages_s;
typedef struct {
  ghostty_screen_chain_s chain;
  ghostty_page_position_s *anchor;
  const ghostty_screen_page_reader_s *reader;
  size_t dimensions, total, height, offset;
  uint8_t mode;
  bool cached;
} ghostty_screen_viewport_s;

typedef struct {
  ghostty_screen_chain_s chain;
  const ghostty_screen_page_reader_s *reader;
  const uint32_t *scalars;
  size_t count;
  uint8_t kind;
  bool trim, semantic;
} ghostty_content_query_s;

typedef struct {
  uint32_t first, last, row;
  uint16_t left, right, width;
} ghostty_selection_rows_s;

typedef struct { ghostty_page_position_s start, end; bool rectangle; } ghostty_selection_span_s;
// Tracked coordinates borrow their page node. The registry owns each slot
// until teardown and publishes the current dense array for row operations.
typedef struct ghostty_pin_slot_s {
  void *node;
  uint16_t y, x;
  bool garbage;
  intptr_t index;
} ghostty_pin_slot_s;

typedef struct ghostty_pin_store_s {
  void *slabs;
  ghostty_pin_slot_s *available;
  ghostty_pin_slot_s **items;
  size_t count, capacity;
} ghostty_pin_store_s;

typedef struct {
  ghostty_pin_slot_s *start, *end;
  bool rectangle;
} ghostty_tracked_selection_s;

// A cloned page list already owns the remapped pins. Only clipped endpoints
// and a cursor outside the cloned active area need additional stable slots.
typedef struct {
  ghostty_pin_store_s *store;
  const void *allocator;
  ghostty_screen_node_s *first, *last;
  const ghostty_page_position_s *active, *source_start, *source_end, *source_top;
  size_t dimensions;
  bool rectangle;
} ghostty_screen_clone_s;
typedef struct {
  ghostty_pin_slot_s *cursor, *start, *end;
  uint16_t x, y;
} ghostty_screen_clone_pins_s;

typedef struct ghostty_page_grid_resize_s ghostty_page_grid_resize_s;

// Borrowed, synchronous access to page storage during a history edit.
typedef struct {
  uint16_t cols, rows, styles, hyperlink_bytes;
  uint32_t grapheme_bytes, string_bytes;
} ghostty_page_capacity_s;

// TerminalCore writes the resident header. Rows, cells, and their metadata
// live in a separately mapped relocatable image.
typedef struct {
  size_t bitmap_count, search_start;
  uint32_t bitmap, chunks;
} ghostty_physical_arena_s;
typedef struct {
  ghostty_ref_ledger_s ledger;
  ghostty_page_set_layout_s layout;
  uint32_t table, items;
} ghostty_physical_styles_s;
typedef struct {
  ghostty_ref_ledger_s ledger;
  ghostty_page_set_layout_s layout;
  struct { void *page; const void *src_page; } context;
  uint32_t table, items;
} ghostty_physical_links_s;
typedef struct { uint16_t cols, rows; } ghostty_physical_size_s;
typedef struct {
  ghostty_history_mapping_s memory;
  ghostty_physical_arena_s string_alloc, grapheme_alloc;
  ghostty_physical_styles_s styles;
  ghostty_physical_links_s hyperlink_set;
  size_t pause_integrity_checks;
  uint32_t rows, cells;
  ghostty_page_cell_map_s grapheme_map, hyperlink_map;
  ghostty_page_capacity_s capacity;
  ghostty_physical_size_s size;
  bool dirty;
} ghostty_physical_page_s;
typedef struct {
  ghostty_screen_node_s links;
  ghostty_history_residency_s cold;
  ghostty_physical_page_s header;
  uint8_t owned;
} ghostty_page_node_s;
typedef struct {
  uint32_t style[7];
  uint16_t x, y, charset;
  bool protected_cell, pending_wrap, origin;
} ghostty_saved_cursor_s;

typedef struct {
  bool is_default;
  uint8_t default_style, default_blink;
} ghostty_cursor_preferences_s;

// Active cursor storage is borrowed directly by TerminalCore. Its pin remains
// registered with the history chain if a capacity adjustment replaces a page.
typedef struct {
  void *hyperlink;
  ghostty_page_position_s *page_pin;
  uint64_t *page_row, *page_cell;
  uint32_t style[7], hyperlink_implicit_id;
  uint16_t x, y, style_id, hyperlink_id;
  uint8_t cursor_style, pending_wrap, protected_cell, semantic_content, semantic_content_clear_eol;
} ghostty_active_cursor_s;
typedef struct {
  const uint16_t *features;
  size_t count;
  uint32_t unit;
  uint16_t level, device, firmware, cartridge;
} ghostty_query_attributes_s;
typedef struct {
  const ghostty_active_cursor_s *cursor;
  const ghostty_terminal_modes_s *modes;
  const ghostty_terminal_geometry_s *geometry;
  const uint8_t *text;
  size_t length;
  ghostty_query_attributes_s attributes;
  ghostty_terminal_resize_s size;
  uint8_t keyboard, scheme;
  bool gui, clipboard, visible;
} ghostty_query_state_s;
typedef struct { const uint8_t *stable; size_t length; uint8_t effect; } ghostty_query_result_s;

typedef struct ghostty_active_cursor_access_s ghostty_active_cursor_access_s;

typedef struct ghostty_terminal_edit_s {
  ghostty_active_cursor_s *cursor;
  const ghostty_active_cursor_access_s *access;
  ghostty_terminal_geometry_s *geometry;
  uint64_t *terminal_revision, *screen_revision;
  uint8_t *protection, *stops;
  size_t stop_bytes;
  uint64_t modes;
  uint8_t interval;
} ghostty_terminal_edit_s;

typedef struct {
  uint8_t effect;
  bool enabled;
  int8_t screen_status;
} ghostty_mode_result_s;

typedef struct { size_t value; bool valid; } ghostty_history_optional_word_s;
typedef struct {
  uint8_t flags;
  uint64_t activity_serial;
  ghostty_history_optional_word_s last_serial;
  uint64_t next_serial;
} ghostty_history_scan_s;
typedef struct { size_t explicit_limit, min; } ghostty_history_bound_s;
typedef struct { ghostty_history_bound_s bytes, lines; } ghostty_history_limits_s;

typedef struct {
  ghostty_screen_chain_s pages;
  uint64_t page_serial, page_serial_epoch;
  size_t page_size;
  ghostty_history_scan_s page_compression;
  ghostty_history_limits_s limits;
  size_t total_rows;
  ghostty_pin_store_s tracked_pins;
  uint8_t viewport;
  ghostty_pin_slot_s *viewport_pin;
  ghostty_history_optional_word_s viewport_pin_row_offset;
  uint16_t cols, rows;
} ghostty_grid_storage_s;

typedef struct {
  uint16_t cols, rows;
  size_t max_bytes, max_lines;
} ghostty_grid_options_s;
typedef struct ghostty_grid_lifetime_s {
  ghostty_history_node_storage_s storage;
  ghostty_grid_storage_s *grid;
  const void *allocator;
} ghostty_grid_lifetime_s;

typedef struct {
  const ghostty_grid_storage_s *source;
  void *remap;
  bool (*record)(void *, ghostty_pin_slot_s *, ghostty_pin_slot_s *);
} ghostty_history_clone_s;

typedef struct { uint8_t flags[8], index; } ghostty_keyboard_stack_s;

typedef struct ghostty_history_row_edit_s {
  ghostty_grid_storage_s *grid;
  ghostty_history_node_storage_s storage;
  size_t maximum_page_bytes;
} ghostty_history_row_edit_s;

// All history links refer to fixed slots in the registered screen.
typedef struct {
  ghostty_history_row_edit_s history;
  ghostty_active_cursor_s *cursor;
  const ghostty_active_cursor_access_s *access;
  uint64_t *revision;
  bool *images_dirty;
  bool no_history;
} ghostty_screen_scroll_s;

// TerminalCore initializes the complete record.
typedef struct { void *userdata; const void *vtable; } ghostty_io_context_s;
typedef struct {
  void *owner;
} ghostty_screen_pool_s;
typedef struct {
  ghostty_history_allocator_s alloc;
  ghostty_screen_pool_s nodes, pages;
  uint8_t vm_tag;
} ghostty_screen_pools_s;
typedef struct {
  ghostty_screen_pools_s pool;
  ghostty_grid_storage_s grid;
  size_t pause_integrity_checks;
} ghostty_screen_pages_s;
typedef struct {
  uint64_t generation;
  ghostty_resident_images_s images;
  ghostty_placement_table_s placements;
  ghostty_kitty_pending_s *loading;
  ghostty_kitty_input_policy_s image_limits;
  ghostty_image_budget_s budget;
  size_t completion_peak_bytes;
  uint32_t next_image_id, next_internal_placement_id;
  bool dirty;
} ghostty_screen_images_s;
typedef struct { bool seen; uint8_t click; } ghostty_semantic_prompt_s;
typedef struct {
  ghostty_io_context_s io;
  ghostty_history_allocator_s alloc;
  ghostty_screen_pages_s pages;
  ghostty_active_cursor_s cursor;
  ghostty_tracked_selection_s tracked_selection;
  ghostty_screen_images_s kitty_images;
  uint64_t accessibility_revision;
  ghostty_saved_cursor_s saved_cursor;
  uint16_t charset;
  bool no_scrollback, has_saved_cursor;
  uint8_t protected_mode;
  ghostty_keyboard_stack_s kitty_keyboard;
  ghostty_semantic_prompt_s semantic_prompt;
  uint8_t dirty;
} ghostty_screen_record_s;

struct ghostty_active_cursor_access_s {
  ghostty_screen_page_reader_s reader;
  const ghostty_history_allocator_s *test_pages;
};
typedef struct {
  const ghostty_active_cursor_access_s *lifetime;
  ghostty_io_context_s io;
  ghostty_history_allocator_s allocator;
  ghostty_grid_options_s options;
  ghostty_kitty_input_policy_s image_policy;
  size_t image_budget;
} ghostty_screen_factory_s;

// Selecting a screen can allocate its storage. The selected screen then lends
// its cursor and DECSC register for the remainder of the mode change.
typedef struct {
  ghostty_active_cursor_s *cursor;
  ghostty_saved_cursor_s *saved;
  bool *has_saved;
  uint16_t *charset;
  uint64_t *revision;
} ghostty_switch_cursor_s;
typedef struct {
  void *context;
  ghostty_switch_cursor_s current;
  const ghostty_active_cursor_access_s *access;
  ghostty_terminal_modes_s *modes;
  ghostty_terminal_geometry_s *geometry;
  uint64_t *revision;
  ghostty_terminal_screens_s *screens;
  ghostty_screen_factory_s factory;
  uint64_t *scroll_epoch;
  double *viewport_fraction;
  uint8_t *dirty_byte;
  void (*clear_screen)(void *);
  uint8_t clear_mask;
} ghostty_screen_switch_s;
typedef struct {
  ghostty_terminal_screens_s *screens;
  ghostty_screen_factory_s primary;
  ghostty_terminal_heap_s heap;
  ghostty_cursor_preferences_s *preferences;
  uint64_t default_modes;
  uint16_t cols, rows;
  uint8_t cursor_style, cursor_blink;
} ghostty_terminal_start_s;

// Borrowed for one transaction. The live tail and dimensions can change during reflow.
typedef struct {
  ghostty_page_grid_resize_s *grid;
  bool (*allow)(bool);
  ghostty_pin_store_s *pins;
  ghostty_active_cursor_s *cursor;
  const ghostty_active_cursor_access_s *access;
  ghostty_saved_cursor_s *saved;
  ghostty_screen_node_s *const *tail;
  const uint16_t *rows, *cols;
  uint64_t *revision;
  bool *images_dirty;
  bool no_history;
  uint8_t redraw;
} ghostty_screen_resize_s;

// Screen bindings borrow the same live grids used by standalone Screen.resize.
typedef struct { uint8_t status; bool report; } ghostty_grid_resize_result_s;
typedef struct {
  ghostty_screen_factory_s replacement;
  ghostty_screen_resize_s *primary, *alternate;
  uint64_t *revision, *scroll_epoch;
  double *viewport_fraction;
  ghostty_terminal_buffers_s *buffers;
  void (*report_replacement)(bool);
  bool (*allow)(uint8_t);
  uint8_t redraw;
  bool pull_scrollback;
} ghostty_terminal_resize_ops_s;

typedef struct { uint16_t left, top, right, bottom; } ghostty_scroll_rect_s;
typedef struct { ghostty_scroll_rect_s rect; int32_t rows; } ghostty_scroll_event_s;
typedef struct {
  ghostty_scroll_event_s *events;
  uint64_t *serial;
  size_t mask;
} ghostty_scroll_journal_s;
struct ghostty_terminal_scroll_images_s;
typedef struct {
  ghostty_screen_scroll_s screen;
  ghostty_cursor_grid_s grid;
  ghostty_cursor_region_s region;
  ghostty_scroll_journal_s journal;
  uint64_t *revision;
  const struct ghostty_terminal_scroll_images_s *images;
} ghostty_terminal_scroll_s;

typedef struct {
  void *context;
  ghostty_active_cursor_s *cursor;
  ghostty_terminal_scroll_s *scroll;
  uint16_t *charset;
  uint64_t *terminal_revision, *screen_revision;
  uint8_t *failure;
  uint32_t last_scalar;
  uint16_t columns, left, right;
  bool wrap, insert, cluster, main_display;
} ghostty_scalar_screen_s;
typedef struct {
  ghostty_terminal_edit_s edit;
  ghostty_terminal_modes_s *modes;
  ghostty_cursor_preferences_s *preferences;
  ghostty_saved_cursor_s *saved;
  bool *has_saved;
  ghostty_keyboard_stack_s *keyboard;
  uint32_t previous;
  bool visible, clipboard, linefeed_cr;
} ghostty_ground_controls_s;
typedef struct {
  void *stream;
  ghostty_ground_controls_s *native;
  uint32_t *scalars;
  void (*controls)(void *, ghostty_scalar_screen_s *, const uint32_t *, size_t, uint8_t);
} ghostty_ground_text_s;
typedef struct {
  const ghostty_active_cursor_access_s *access;
  void (*link_error)(void *, uint8_t);
  void (*invalid_combining)(void);
} ghostty_scalar_ops_s;

typedef struct {
  size_t total_size;
  ghostty_physical_page_s initial;
} ghostty_physical_page_layout_s;

typedef struct {
  void *memory;
  uint64_t *headers;
  uint16_t *columns, *rows;
  bool *dirty;
  ghostty_row_erase_s range;
  ghostty_style_transfer_s styles;
  ghostty_hyperlink_interner_s links;
} ghostty_page_view_s;

typedef struct {
  size_t rollback_compressions, grapheme_preflight_allocations, grapheme_set_attempts, grapheme_allocation_retries, hyperlink_intern_attempts;
} ghostty_reflow_metrics_s;
struct ghostty_page_grid_resize_s {
  ghostty_history_row_edit_s history;
  const void *allocator;
  ghostty_pin_slot_s *cursor_pin;
  uint16_t width, rows, cursor_x, cursor_y;
  bool reflow, has_cursor, pull_scrollback;
  const ghostty_screen_page_reader_s *reader;
  ghostty_reflow_metrics_s *metrics;
  void (*report_reflow)(uint8_t);
  bool (*allow_discard)(void);
};

typedef struct {
  ghostty_grid_storage_s *grid;
  ghostty_screen_node_s *source;
  ghostty_history_node_storage_s storage;
  ghostty_screen_node_s *result;
  size_t maximum_page_bytes;
} ghostty_page_edit_s;

// Internal Core Text font registry requests. Strings and axes are borrowed.
typedef struct {
  uint32_t id;
  double value;
} ghostty_font_axis_s;

typedef struct { uint32_t first, last; } ghostty_font_range_s;
typedef struct {
  const uint8_t *bundled, *symbols;
  size_t bundled_len, symbols_len;
  const ghostty_font_range_s *sprites;
  size_t sprite_count;
} ghostty_font_resources_s;

typedef struct {
  uint64_t *slots;
  size_t used, capacity;
} ghostty_font_match_cache_s;
typedef struct { uint32_t scalar; uint8_t style, presentation; } ghostty_font_match_s;

// The keys and glyphs in a shared font grid are allocated together. All reads
// borrow the grid lock; a writer grows the table before rasterizing a miss.
typedef struct {
  uint32_t glyph;
  uint16_t face;
  uint8_t cell_width, strength, constraint;
  bool thicken;
} ghostty_render_glyph_key_s;
typedef struct {
  uint32_t width, height;
  int32_t offset_x, offset_y;
  uint32_t atlas_x, atlas_y;
  bool color;
} ghostty_render_glyph_s;
// Missing measurements in optional face fields use NaN.
typedef struct {
  double px_per_em, cell_width, ascent, descent, line_gap;
  double underline_position, underline_thickness, strikethrough_position, strikethrough_thickness;
  double cap_height, ex_height, ascii_height, ic_width;
} ghostty_font_face_metrics_s;

typedef struct {
  uint32_t cell_width, cell_height, cell_baseline, underline_position, underline_thickness;
  uint32_t strikethrough_position, strikethrough_thickness;
  int32_t overline_position;
  uint32_t overline_thickness, box_thickness, cursor_thickness, cursor_height;
  double icon_height, icon_height_single, face_width, face_height, face_y;
} ghostty_font_cell_metrics_s;

typedef struct {
  uint8_t field;
  bool percent;
  double value;
} ghostty_font_metric_modifier_s;

// Internal, borrowed storage for a single terminal font shaping run.
typedef struct {
  uint32_t codepoint;
  uint32_t cluster;
} ghostty_shaping_unit_s;

// Font resolution stays with the grid. Renderer owns run boundaries and relative clusters.
typedef struct {
  const uint32_t *marks;
  size_t mark_count;
  uint32_t scalar, replacement, foreground, underline;
  uint16_t style_id, style_flags, face;
  bool spacer, plain, grapheme;
} ghostty_run_column_s;
typedef struct {
  size_t first_scalar, scalar_count;
  uint16_t offset, columns, face;
} ghostty_run_span_s;
typedef struct { ghostty_run_column_s *columns; ghostty_run_span_s *spans; } ghostty_shaping_row_buffers_s;
// The cache is read under the grid read lock. A miss may release the lock
// while loading a face; no pointer into its slots survives that callback.
typedef struct {
  void *context;
  const ghostty_font_match_cache_s *cache;
  int32_t (*load)(void *, ghostty_font_match_s);
  bool (*supports)(void *, uint16_t, uint32_t, uint8_t);
} ghostty_run_fonts_s;

typedef struct {
  uint16_t x;
  int16_t x_offset;
  int16_t y_offset;
  uint32_t glyph_index;
} ghostty_shaped_cell_s;

// A shaper owns the returned cells through its next lookup or reset.
typedef struct {
  uint64_t hash;
  const void *attributes; // null for sprite runs
  const ghostty_shaping_unit_s *units;
  size_t count;
} ghostty_shaping_run_s;
typedef struct {
  const ghostty_shaped_cell_s *cells;
  size_t count;
  bool hit;
} ghostty_shaping_result_s;

#ifdef _MSC_VER
#include <BaseTsd.h>
typedef SSIZE_T ssize_t;
#else
#include <sys/types.h>
#endif

//-------------------------------------------------------------------
// Macros

#define GHOSTTY_SUCCESS 0

// Symbol visibility for shared library builds. On Windows, functions
// are exported from the DLL when building and imported when consuming.
// On other platforms with GCC/Clang, functions are marked with default
// visibility so they remain accessible when the library is built with
// -fvisibility=hidden. For static library builds, define GHOSTTY_STATIC
// before including this header to make this a no-op.
#ifndef GHOSTTY_API
#if defined(GHOSTTY_STATIC)
  #define GHOSTTY_API
#elif defined(_WIN32) || defined(_WIN64)
  #ifdef GHOSTTY_BUILD_SHARED
    #define GHOSTTY_API __declspec(dllexport)
  #else
    #define GHOSTTY_API __declspec(dllimport)
  #endif
#elif defined(__GNUC__) && __GNUC__ >= 4
  #define GHOSTTY_API __attribute__((visibility("default")))
#else
  #define GHOSTTY_API
#endif
#endif

//-------------------------------------------------------------------
// Types

// Opaque types
typedef void* ghostty_config_t;
typedef void* ghostty_surface_t;

// Internal layouts shared by the native application and the terminal replay tools.
typedef enum {
  GHOSTTY_CLIPBOARD_STANDARD,
  GHOSTTY_CLIPBOARD_SELECTION,
  GHOSTTY_CLIPBOARD_PRIMARY,
} ghostty_clipboard_e;

typedef enum {
  GHOSTTY_MOUSE_RELEASE,
  GHOSTTY_MOUSE_PRESS,
} ghostty_input_mouse_state_e;

typedef enum {
  GHOSTTY_MOUSE_UNKNOWN,
  GHOSTTY_MOUSE_LEFT,
  GHOSTTY_MOUSE_RIGHT,
  GHOSTTY_MOUSE_MIDDLE,
  GHOSTTY_MOUSE_FOUR,
  GHOSTTY_MOUSE_FIVE,
  GHOSTTY_MOUSE_SIX,
  GHOSTTY_MOUSE_SEVEN,
  GHOSTTY_MOUSE_EIGHT,
  GHOSTTY_MOUSE_NINE,
  GHOSTTY_MOUSE_TEN,
  GHOSTTY_MOUSE_ELEVEN,
} ghostty_input_mouse_button_e;

typedef enum {
  GHOSTTY_COLOR_SCHEME_LIGHT = 0,
  GHOSTTY_COLOR_SCHEME_DARK = 1,
} ghostty_color_scheme_e;

typedef enum {
  GHOSTTY_MODS_NONE = 0,
  GHOSTTY_MODS_SHIFT = 1 << 0,
  GHOSTTY_MODS_CTRL = 1 << 1,
  GHOSTTY_MODS_ALT = 1 << 2,
  GHOSTTY_MODS_SUPER = 1 << 3,
  GHOSTTY_MODS_CAPS = 1 << 4,
  GHOSTTY_MODS_NUM = 1 << 5,
  GHOSTTY_MODS_SHIFT_RIGHT = 1 << 6,
  GHOSTTY_MODS_CTRL_RIGHT = 1 << 7,
  GHOSTTY_MODS_ALT_RIGHT = 1 << 8,
  GHOSTTY_MODS_SUPER_RIGHT = 1 << 9,
} ghostty_input_mods_e;

typedef enum {
  GHOSTTY_BINDING_FLAGS_CONSUMED = 1 << 0,
  GHOSTTY_BINDING_FLAGS_ALL = 1 << 1,
  GHOSTTY_BINDING_FLAGS_GLOBAL = 1 << 2,
  GHOSTTY_BINDING_FLAGS_PERFORMABLE = 1 << 3,
} ghostty_binding_flags_e;

typedef enum {
  GHOSTTY_ACTION_RELEASE,
  GHOSTTY_ACTION_PRESS,
  GHOSTTY_ACTION_REPEAT,
} ghostty_input_action_e;

// Based on: https://www.w3.org/TR/uievents-code/
typedef enum {
  GHOSTTY_KEY_UNIDENTIFIED,

  // "Writing System Keys" § 3.1.1
  GHOSTTY_KEY_BACKQUOTE,
  GHOSTTY_KEY_BACKSLASH,
  GHOSTTY_KEY_BRACKET_LEFT,
  GHOSTTY_KEY_BRACKET_RIGHT,
  GHOSTTY_KEY_COMMA,
  GHOSTTY_KEY_DIGIT_0,
  GHOSTTY_KEY_DIGIT_1,
  GHOSTTY_KEY_DIGIT_2,
  GHOSTTY_KEY_DIGIT_3,
  GHOSTTY_KEY_DIGIT_4,
  GHOSTTY_KEY_DIGIT_5,
  GHOSTTY_KEY_DIGIT_6,
  GHOSTTY_KEY_DIGIT_7,
  GHOSTTY_KEY_DIGIT_8,
  GHOSTTY_KEY_DIGIT_9,
  GHOSTTY_KEY_EQUAL,
  GHOSTTY_KEY_INTL_BACKSLASH,
  GHOSTTY_KEY_INTL_RO,
  GHOSTTY_KEY_INTL_YEN,
  GHOSTTY_KEY_A,
  GHOSTTY_KEY_B,
  GHOSTTY_KEY_C,
  GHOSTTY_KEY_D,
  GHOSTTY_KEY_E,
  GHOSTTY_KEY_F,
  GHOSTTY_KEY_G,
  GHOSTTY_KEY_H,
  GHOSTTY_KEY_I,
  GHOSTTY_KEY_J,
  GHOSTTY_KEY_K,
  GHOSTTY_KEY_L,
  GHOSTTY_KEY_M,
  GHOSTTY_KEY_N,
  GHOSTTY_KEY_O,
  GHOSTTY_KEY_P,
  GHOSTTY_KEY_Q,
  GHOSTTY_KEY_R,
  GHOSTTY_KEY_S,
  GHOSTTY_KEY_T,
  GHOSTTY_KEY_U,
  GHOSTTY_KEY_V,
  GHOSTTY_KEY_W,
  GHOSTTY_KEY_X,
  GHOSTTY_KEY_Y,
  GHOSTTY_KEY_Z,
  GHOSTTY_KEY_MINUS,
  GHOSTTY_KEY_PERIOD,
  GHOSTTY_KEY_QUOTE,
  GHOSTTY_KEY_SEMICOLON,
  GHOSTTY_KEY_SLASH,

  // "Functional Keys" § 3.1.2
  GHOSTTY_KEY_ALT_LEFT,
  GHOSTTY_KEY_ALT_RIGHT,
  GHOSTTY_KEY_BACKSPACE,
  GHOSTTY_KEY_CAPS_LOCK,
  GHOSTTY_KEY_CONTEXT_MENU,
  GHOSTTY_KEY_CONTROL_LEFT,
  GHOSTTY_KEY_CONTROL_RIGHT,
  GHOSTTY_KEY_ENTER,
  GHOSTTY_KEY_META_LEFT,
  GHOSTTY_KEY_META_RIGHT,
  GHOSTTY_KEY_SHIFT_LEFT,
  GHOSTTY_KEY_SHIFT_RIGHT,
  GHOSTTY_KEY_SPACE,
  GHOSTTY_KEY_TAB,
  GHOSTTY_KEY_CONVERT,
  GHOSTTY_KEY_KANA_MODE,
  GHOSTTY_KEY_NON_CONVERT,

  // "Control Pad Section" § 3.2
  GHOSTTY_KEY_DELETE,
  GHOSTTY_KEY_END,
  GHOSTTY_KEY_HELP,
  GHOSTTY_KEY_HOME,
  GHOSTTY_KEY_INSERT,
  GHOSTTY_KEY_PAGE_DOWN,
  GHOSTTY_KEY_PAGE_UP,

  // "Arrow Pad Section" § 3.3
  GHOSTTY_KEY_ARROW_DOWN,
  GHOSTTY_KEY_ARROW_LEFT,
  GHOSTTY_KEY_ARROW_RIGHT,
  GHOSTTY_KEY_ARROW_UP,

  // "Numpad Section" § 3.4
  GHOSTTY_KEY_NUM_LOCK,
  GHOSTTY_KEY_NUMPAD_0,
  GHOSTTY_KEY_NUMPAD_1,
  GHOSTTY_KEY_NUMPAD_2,
  GHOSTTY_KEY_NUMPAD_3,
  GHOSTTY_KEY_NUMPAD_4,
  GHOSTTY_KEY_NUMPAD_5,
  GHOSTTY_KEY_NUMPAD_6,
  GHOSTTY_KEY_NUMPAD_7,
  GHOSTTY_KEY_NUMPAD_8,
  GHOSTTY_KEY_NUMPAD_9,
  GHOSTTY_KEY_NUMPAD_ADD,
  GHOSTTY_KEY_NUMPAD_BACKSPACE,
  GHOSTTY_KEY_NUMPAD_CLEAR,
  GHOSTTY_KEY_NUMPAD_CLEAR_ENTRY,
  GHOSTTY_KEY_NUMPAD_COMMA,
  GHOSTTY_KEY_NUMPAD_DECIMAL,
  GHOSTTY_KEY_NUMPAD_DIVIDE,
  GHOSTTY_KEY_NUMPAD_ENTER,
  GHOSTTY_KEY_NUMPAD_EQUAL,
  GHOSTTY_KEY_NUMPAD_MEMORY_ADD,
  GHOSTTY_KEY_NUMPAD_MEMORY_CLEAR,
  GHOSTTY_KEY_NUMPAD_MEMORY_RECALL,
  GHOSTTY_KEY_NUMPAD_MEMORY_STORE,
  GHOSTTY_KEY_NUMPAD_MEMORY_SUBTRACT,
  GHOSTTY_KEY_NUMPAD_MULTIPLY,
  GHOSTTY_KEY_NUMPAD_PAREN_LEFT,
  GHOSTTY_KEY_NUMPAD_PAREN_RIGHT,
  GHOSTTY_KEY_NUMPAD_SUBTRACT,
  GHOSTTY_KEY_NUMPAD_SEPARATOR,
  GHOSTTY_KEY_NUMPAD_UP,
  GHOSTTY_KEY_NUMPAD_DOWN,
  GHOSTTY_KEY_NUMPAD_RIGHT,
  GHOSTTY_KEY_NUMPAD_LEFT,
  GHOSTTY_KEY_NUMPAD_BEGIN,
  GHOSTTY_KEY_NUMPAD_HOME,
  GHOSTTY_KEY_NUMPAD_END,
  GHOSTTY_KEY_NUMPAD_INSERT,
  GHOSTTY_KEY_NUMPAD_DELETE,
  GHOSTTY_KEY_NUMPAD_PAGE_UP,
  GHOSTTY_KEY_NUMPAD_PAGE_DOWN,

  // "Function Section" § 3.5
  GHOSTTY_KEY_ESCAPE,
  GHOSTTY_KEY_F1,
  GHOSTTY_KEY_F2,
  GHOSTTY_KEY_F3,
  GHOSTTY_KEY_F4,
  GHOSTTY_KEY_F5,
  GHOSTTY_KEY_F6,
  GHOSTTY_KEY_F7,
  GHOSTTY_KEY_F8,
  GHOSTTY_KEY_F9,
  GHOSTTY_KEY_F10,
  GHOSTTY_KEY_F11,
  GHOSTTY_KEY_F12,
  GHOSTTY_KEY_F13,
  GHOSTTY_KEY_F14,
  GHOSTTY_KEY_F15,
  GHOSTTY_KEY_F16,
  GHOSTTY_KEY_F17,
  GHOSTTY_KEY_F18,
  GHOSTTY_KEY_F19,
  GHOSTTY_KEY_F20,
  GHOSTTY_KEY_F21,
  GHOSTTY_KEY_F22,
  GHOSTTY_KEY_F23,
  GHOSTTY_KEY_F24,
  GHOSTTY_KEY_F25,
  GHOSTTY_KEY_FN,
  GHOSTTY_KEY_FN_LOCK,
  GHOSTTY_KEY_PRINT_SCREEN,
  GHOSTTY_KEY_SCROLL_LOCK,
  GHOSTTY_KEY_PAUSE,

  // "Media Keys" § 3.6
  GHOSTTY_KEY_BROWSER_BACK,
  GHOSTTY_KEY_BROWSER_FAVORITES,
  GHOSTTY_KEY_BROWSER_FORWARD,
  GHOSTTY_KEY_BROWSER_HOME,
  GHOSTTY_KEY_BROWSER_REFRESH,
  GHOSTTY_KEY_BROWSER_SEARCH,
  GHOSTTY_KEY_BROWSER_STOP,
  GHOSTTY_KEY_EJECT,
  GHOSTTY_KEY_LAUNCH_APP_1,
  GHOSTTY_KEY_LAUNCH_APP_2,
  GHOSTTY_KEY_LAUNCH_MAIL,
  GHOSTTY_KEY_MEDIA_PLAY_PAUSE,
  GHOSTTY_KEY_MEDIA_SELECT,
  GHOSTTY_KEY_MEDIA_STOP,
  GHOSTTY_KEY_MEDIA_TRACK_NEXT,
  GHOSTTY_KEY_MEDIA_TRACK_PREVIOUS,
  GHOSTTY_KEY_POWER,
  GHOSTTY_KEY_SLEEP,
  GHOSTTY_KEY_AUDIO_VOLUME_DOWN,
  GHOSTTY_KEY_AUDIO_VOLUME_MUTE,
  GHOSTTY_KEY_AUDIO_VOLUME_UP,
  GHOSTTY_KEY_WAKE_UP,

  // "Legacy, Non-standard, and Special Keys" § 3.7
  GHOSTTY_KEY_COPY,
  GHOSTTY_KEY_CUT,
  GHOSTTY_KEY_PASTE,
} ghostty_input_key_e;

typedef struct {
  ghostty_input_action_e action;
  ghostty_input_mods_e mods;
  ghostty_input_mods_e consumed_mods;
  ghostty_input_key_e physical_key;
  const char* text;
  uint32_t unshifted_codepoint;
  bool composing;
} ghostty_input_key_s;

typedef enum {
  GHOSTTY_TRIGGER_PHYSICAL,
  GHOSTTY_TRIGGER_UNICODE,
  GHOSTTY_TRIGGER_CATCH_ALL,
} ghostty_input_trigger_tag_e;

typedef union {
  ghostty_input_key_e physical;
  uint32_t unicode;
  // catch_all has no payload
} ghostty_input_trigger_key_u;

typedef struct {
  ghostty_input_trigger_tag_e tag;
  ghostty_input_trigger_key_u key;
  ghostty_input_mods_e mods;
} ghostty_input_trigger_s;

typedef struct {
  // Generation-owned diagnostic bytes. The parser and native snapshot share this layout.
  const char *key, *detail, *source;
  size_t key_len, detail_len, source_len, line;
  uint8_t location;
} ghostty_diagnostic_s;

typedef struct { ghostty_diagnostic_s *entries; size_t count, capacity; } ghostty_config_diagnostics_s;

// Parsed actions and the few schema operations needed during native journal replay.
typedef enum : uint8_t {
  GHOSTTY_REPLAY_ARGUMENT, GHOSTTY_REPLAY_COMMAND, GHOSTTY_REPLAY_DIRECTORY,
  GHOSTTY_REPLAY_WARNING, GHOSTTY_REPLAY_PALETTE
} ghostty_replay_kind_e;
typedef struct {
  float rects[4][4], offsets[4][2];
  uint32_t count;
  size_t viewport;
  bool alternate;
  uint64_t epoch, serial;
  uint32_t width, height;
} ghostty_scroll_hit_s;
typedef struct { uint16_t mods, x, y; bool present; } ghostty_render_pointer_s;

// The native session and renderer use the same bounded PCRE2-8 library.
#ifdef __swift__
void *pcre2_compile_8(const uint8_t *, size_t, uint32_t, int *, size_t *, void *);
void pcre2_code_free_8(void *);
void *pcre2_match_context_create_8(void *);
void pcre2_match_context_free_8(void *);
int pcre2_set_match_limit_8(void *, uint32_t);
int pcre2_set_depth_limit_8(void *, uint32_t);
int pcre2_set_heap_limit_8(void *, uint32_t);
void *pcre2_match_data_create_from_pattern_8(const void *, void *);
void pcre2_match_data_free_8(void *);
int pcre2_match_8(const void *, const uint8_t *, size_t, size_t, uint32_t, void *, void *);
size_t *pcre2_get_ovector_pointer_8(void *);
#endif

// Mapping is captured while the pointer handler holds the grid lock.
// A disabled tracking mode means that no report was requested.
typedef struct {
  float y;
  int32_t button;
  uint8_t action, tracking, format;
} ghostty_pointer_report_s;

// Additional state borrowed only while handling native input under the grid lock.
typedef struct {
  ghostty_render_pointer_s *pointer;
  void **preedit;
  const uint32_t *word_chars;
  size_t word_count;
  uint32_t baseline;
} ghostty_surface_input_s;

#include "ghostty_terminal_workers.h"
typedef struct { const uint8_t *bytes; size_t count; } ghostty_launch_arg_s;

// The grid and its page mappings remain borrowed until the synchronous visit returns.
typedef struct {
  ghostty_grid_storage_s *grid;
  bool *images_dirty;
  uint64_t *scroll_serial;
  double *scroll_fraction;
  bool *scroll_precision, *scroll_animate;
  ghostty_export_pages_s pages;
  ghostty_tracked_selection_s selection;
  const uint32_t *word_chars;
  size_t word_count;
  uint64_t terminal_epoch, screen_epoch, screen_generation;
  bool alternate;
  uint32_t cell_width, cell_height, baseline, left, top;
  float scale_x, scale_y;
  uint16_t mouse_x, mouse_y;
} ghostty_surface_grid_view_s;

typedef struct { uintptr_t location; uintptr_t length; } ghostty_text_range_s;

typedef enum {
  GHOSTTY_SURFACE_CONTEXT_WINDOW = 0,
  GHOSTTY_SURFACE_CONTEXT_TAB = 1,
  GHOSTTY_SURFACE_CONTEXT_SPLIT = 2,
} ghostty_surface_context_e;

typedef struct { float points; uint16_t xdpi, ydpi; } ghostty_pane_font_s;
typedef struct {
  ghostty_pane_geometry_s geometry;
  ghostty_pane_padding_s explicit_padding;
  ghostty_pane_font_s font;
  float scale_x, scale_y, default_points;
  uint32_t window_columns, window_rows;
  uint8_t balance;
  bool adjusted;
} ghostty_pane_layout_s;
typedef struct {
  const uint16_t *sources, *targets;
  size_t count;
} ghostty_key_remaps_s;
// Session allocates and initializes the terminal. Legacy consumers can
// borrow this value while the grid is locked. No field offsets are supplied
// by the core at runtime.
typedef struct {
  uint64_t serial, epoch, viewport_serial;
  double viewport_fraction;
  ghostty_scroll_event_s events[16];
  bool viewport_precision, viewport_animate;
} ghostty_grid_scroll_s;
typedef struct {
  const uint32_t *original;
  uint64_t mask[4];
  uint32_t current[256];
} ghostty_grid_palette_s;
typedef struct {
  ghostty_grid_palette_s palette;
  ghostty_dynamic_color_s background, foreground, cursor;
} ghostty_grid_colors_s;
typedef struct {
  uint64_t accessibility_revision;
  ghostty_grid_scroll_s scroll_state;
  ghostty_terminal_screens_s screens;
  ghostty_terminal_buffers_s buffers;
  ghostty_grid_colors_s colors;
  ghostty_terminal_modes_s modes;
  ghostty_terminal_geometry_s geometry;
  uint32_t previous_scalar;
  int32_t mouse_shape;
  uint16_t flags;
  uint8_t status_display;
  ghostty_cursor_preferences_s cursor;
  bool password_input;
} ghostty_terminal_grid_s;
typedef struct { size_t bytes, alignment; } ghostty_terminal_allocation_s;
typedef struct { uint16_t sources[8], targets[8]; size_t count; } ghostty_config_key_remaps_s;
typedef struct {
  ghostty_config_key_remaps_s remaps;
  uint8_t option_as_alt; // 0 off, 1 both, 2 left, 3 right, 4 keyboard layout
  bool confirm_always, confirm_away_from_prompt, title_report, protect_paste, trust_bracketed_paste;
  uint8_t clipboard_read, clipboard_write; // Native clipboard policy, zero denies access.
} ghostty_session_policy_s;

// Main-thread session state. The Swift callback context owns it until all
// workers have joined and the surface has been destroyed.
typedef struct {
  ghostty_pane_layout_s layout;
  uint64_t session_id;
  bool initial_session, core_started;
  bool focused, visible, dark;
  bool child_exited, faulted, read_only;
  ghostty_session_policy_s policy;
  bool selection_scroll_active;
  ghostty_input_key_s pressed_key;
  bool has_pressed_key;
  uint16_t pressed_buttons;
  float pointer_x, pointer_y;
} ghostty_session_status_s;

// Parser-owned operands and bytes borrow the immutable configuration generation.
typedef struct {
  const char *shell;
  size_t shell_len;
  const ghostty_launch_arg_s *arguments;
  size_t count;
} ghostty_launch_command_s;
typedef struct {
  const uint8_t *bytes;
  size_t count;
  bool path;
  const char *spelling;
  size_t spelling_len;
} ghostty_config_input_s;
typedef struct { ghostty_launch_arg_s key, value; } ghostty_launch_variable_s;
typedef struct {
  ghostty_pane_padding_s padding;
  float points;
  uint32_t columns, rows;
  uint8_t balance;
} ghostty_pane_defaults_s;
// config.Color
typedef struct {
  uint8_t r;
  uint8_t g;
  uint8_t b;
} ghostty_config_color_s;
typedef struct {
  ghostty_config_color_s foreground, background, cursor;
  const ghostty_config_color_s *palette;
  size_t image_budget, scrollback_bytes, scrollback_lines;
  uint8_t cursor_style;
  int8_t cursor_blink;
  bool has_cursor, has_scrollback_bytes, has_scrollback_lines, grapheme_clusters, scrollback_compression;
} ghostty_terminal_grid_defaults_s;
typedef struct {
  ghostty_launch_command_s command, initial_command;
  ghostty_pane_defaults_s layout;
  ghostty_terminal_grid_defaults_s grid;
  ghostty_launch_arg_s term, trace_directory, enquiry;
  size_t clipboard_write_limit;
  uint8_t color_depth;
  bool scroll_on_output;
  const ghostty_launch_variable_s *environment;
  size_t environment_count;
  int32_t shell_integration;
  uint8_t shell_features;
  bool cursor_blink, claude_compatibility;
  const ghostty_config_input_s *inputs;
  size_t input_count;
  const uint8_t *directory;
  size_t directory_len;
  bool wait_after_command;
  ghostty_session_policy_s policy;
} ghostty_session_defaults_s;

// Config types

// config.Path
typedef struct {
  const char* path;
  bool optional;
} ghostty_config_path_s;

// config.QuickTerminalSize
typedef enum {
  GHOSTTY_QUICK_TERMINAL_SIZE_NONE,
  GHOSTTY_QUICK_TERMINAL_SIZE_PERCENTAGE,
  GHOSTTY_QUICK_TERMINAL_SIZE_PIXELS,
} ghostty_quick_terminal_size_tag_e;

typedef union {
  float percentage;
  uint32_t pixels;
} ghostty_quick_terminal_size_value_u;

typedef struct {
  ghostty_quick_terminal_size_tag_e tag;
  ghostty_quick_terminal_size_value_u value;
} ghostty_quick_terminal_size_s;

typedef struct {
  ghostty_quick_terminal_size_s primary;
  ghostty_quick_terminal_size_s secondary;
} ghostty_config_quick_terminal_size_s;

// Nonnegative blur values are explicit pixel radii, including 0 and 20.
// Keep those distinct from boolean spellings when serializing a configuration.
enum {
  GHOSTTY_BLUR_GLASS_REGULAR = -1,
  GHOSTTY_BLUR_GLASS_CLEAR = -2,
  GHOSTTY_BLUR_DISABLED = -3,
  GHOSTTY_BLUR_DEFAULT_RADIUS = -4,
};
typedef enum {
  GHOSTTY_WINDOW_DECORATION_AUTO,
  GHOSTTY_WINDOW_DECORATION_CLIENT,
  GHOSTTY_WINDOW_DECORATION_SERVER,
  GHOSTTY_WINDOW_DECORATION_NONE,
} ghostty_window_decoration_e;

// Borrowed for the duration of a native configuration projection.
typedef struct { int16_t value; bool present; } ghostty_optional_position_s;
typedef struct { ghostty_config_color_s value; bool present; } ghostty_optional_color_s;
typedef struct {
  uint32_t abnormal_command_exit_runtime;
  ghostty_config_color_s background;
  int16_t background_blur;
  double background_opacity;
  ghostty_config_path_s bell_audio_path;
  double bell_audio_volume;
  uint32_t bell_features;
  const char *drag_handle;
  bool focus_follows_mouse;
  bool initial_window;
  bool macos_applescript;
  bool macos_auto_secure_input;
  const char *macos_dock_drop_behavior;
  const char *macos_hidden;
  bool macos_secure_input_indication;
  const char *macos_shortcuts;
  const char *macos_titlebar_proxy_icon;
  const char *macos_titlebar_style;
  const char *macos_window_buttons;
  bool macos_window_shadow;
  bool maximize;
  const char *notify_on_command_finish;
  uint32_t notify_on_command_finish_action;
  uintptr_t notify_on_command_finish_after;
  bool progress_style;
  double quick_terminal_animation_duration;
  bool quick_terminal_autohide;
  const char *quick_terminal_position;
  const char *quick_terminal_screen;
  ghostty_config_quick_terminal_size_s quick_terminal_size;
  const char *quick_terminal_space_behavior;
  bool quit_after_last_window_closed;
  const char *resize_overlay;
  uintptr_t resize_overlay_duration;
  const char *resize_overlay_position;
  const char *scrollbar;
  ghostty_optional_color_s split_divider_color;
  uint32_t split_preserve_zoom;
  const char *title;
  uintptr_t undo_timeout;
  ghostty_optional_color_s unfocused_split_fill;
  double unfocused_split_opacity;
  ghostty_window_decoration_e window_decoration;
  const char *window_new_tab_position;
  ghostty_optional_position_s window_position_x;
  ghostty_optional_position_s window_position_y;
  const char *window_save_state;
  bool window_step_resize;
  bool inherit_font_size, inherit_window_directory, inherit_tab_directory, inherit_split_directory;
  const char *window_theme;
  const char *window_title_font_family;
} ghostty_config_view_s;

// config.Fullscreen
typedef enum {
  GHOSTTY_CONFIG_FULLSCREEN_FALSE,
  GHOSTTY_CONFIG_FULLSCREEN_TRUE,
  GHOSTTY_CONFIG_FULLSCREEN_NON_NATIVE,
  GHOSTTY_CONFIG_FULLSCREEN_NON_NATIVE_VISIBLE_MENU,
  GHOSTTY_CONFIG_FULLSCREEN_NON_NATIVE_PADDED_NOTCH,
} ghostty_config_fullscreen_e;

// apprt.Target.Key
typedef enum {
  GHOSTTY_TARGET_APP,
  GHOSTTY_TARGET_SURFACE,
} ghostty_target_tag_e;

typedef union {
  ghostty_surface_t surface;
} ghostty_target_u;

typedef struct {
  ghostty_target_tag_e tag;
  ghostty_target_u target;
  void *surface_userdata;
} ghostty_target_s;

// apprt.action.SplitDirection
typedef enum {
  GHOSTTY_SPLIT_DIRECTION_RIGHT,
  GHOSTTY_SPLIT_DIRECTION_DOWN,
  GHOSTTY_SPLIT_DIRECTION_LEFT,
  GHOSTTY_SPLIT_DIRECTION_UP,
} ghostty_action_split_direction_e;

// apprt.action.GotoSplit
typedef enum {
  GHOSTTY_GOTO_SPLIT_PREVIOUS,
  GHOSTTY_GOTO_SPLIT_NEXT,
  GHOSTTY_GOTO_SPLIT_UP,
  GHOSTTY_GOTO_SPLIT_LEFT,
  GHOSTTY_GOTO_SPLIT_DOWN,
  GHOSTTY_GOTO_SPLIT_RIGHT,
} ghostty_action_goto_split_e;

// apprt.action.GotoWindow
typedef enum {
  GHOSTTY_GOTO_WINDOW_PREVIOUS,
  GHOSTTY_GOTO_WINDOW_NEXT,
} ghostty_action_goto_window_e;

// apprt.action.ResizeSplit.Direction
typedef enum {
  GHOSTTY_RESIZE_SPLIT_UP,
  GHOSTTY_RESIZE_SPLIT_DOWN,
  GHOSTTY_RESIZE_SPLIT_LEFT,
  GHOSTTY_RESIZE_SPLIT_RIGHT,
} ghostty_action_resize_split_direction_e;

// apprt.action.ResizeSplit
typedef struct {
  uint16_t amount;
  ghostty_action_resize_split_direction_e direction;
} ghostty_action_resize_split_s;

// apprt.action.MoveTab
typedef struct {
  ssize_t amount;
} ghostty_action_move_tab_s;

// apprt.action.GotoTab
typedef enum {
  GHOSTTY_GOTO_TAB_PREVIOUS = -1,
  GHOSTTY_GOTO_TAB_NEXT = -2,
  GHOSTTY_GOTO_TAB_LAST = -3,
} ghostty_action_goto_tab_e;

// apprt.action.FloatWindow
typedef enum {
  GHOSTTY_FLOAT_WINDOW_ON,
  GHOSTTY_FLOAT_WINDOW_OFF,
  GHOSTTY_FLOAT_WINDOW_TOGGLE,
} ghostty_action_float_window_e;

// apprt.action.SecureInput
typedef enum {
  GHOSTTY_SECURE_INPUT_ON,
  GHOSTTY_SECURE_INPUT_OFF,
  GHOSTTY_SECURE_INPUT_TOGGLE,
} ghostty_action_secure_input_e;

// apprt.action.DesktopNotification.C
typedef struct {
  const char* title;
  const char* body;
} ghostty_action_desktop_notification_s;

// apprt.action.SetTitle.C
typedef struct {
  const char* title;
} ghostty_action_set_title_s;

// apprt.action.PromptTitle
typedef enum {
  GHOSTTY_PROMPT_TITLE_SURFACE,
  GHOSTTY_PROMPT_TITLE_TAB,
} ghostty_action_prompt_title_e;

// apprt.action.Pwd.C
typedef struct {
  const char* pwd;
} ghostty_action_pwd_s;

// apprt.action.OpenConfig
typedef enum {
  // Open the config in the OS default editor.
  GHOSTTY_ACTION_OPEN_CONFIG_OS_OPEN,
  // Open the config in a new window using $EDITOR or $VISUAL
  GHOSTTY_ACTION_OPEN_CONFIG_NEW_WINDOW,
} ghostty_action_open_config_e;

// terminal.MouseShape
typedef enum {
  GHOSTTY_MOUSE_SHAPE_DEFAULT,
  GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU,
  GHOSTTY_MOUSE_SHAPE_HELP,
  GHOSTTY_MOUSE_SHAPE_POINTER,
  GHOSTTY_MOUSE_SHAPE_PROGRESS,
  GHOSTTY_MOUSE_SHAPE_WAIT,
  GHOSTTY_MOUSE_SHAPE_CELL,
  GHOSTTY_MOUSE_SHAPE_CROSSHAIR,
  GHOSTTY_MOUSE_SHAPE_TEXT,
  GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT,
  GHOSTTY_MOUSE_SHAPE_ALIAS,
  GHOSTTY_MOUSE_SHAPE_COPY,
  GHOSTTY_MOUSE_SHAPE_MOVE,
  GHOSTTY_MOUSE_SHAPE_NO_DROP,
  GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED,
  GHOSTTY_MOUSE_SHAPE_GRAB,
  GHOSTTY_MOUSE_SHAPE_GRABBING,
  GHOSTTY_MOUSE_SHAPE_ALL_SCROLL,
  GHOSTTY_MOUSE_SHAPE_COL_RESIZE,
  GHOSTTY_MOUSE_SHAPE_ROW_RESIZE,
  GHOSTTY_MOUSE_SHAPE_N_RESIZE,
  GHOSTTY_MOUSE_SHAPE_E_RESIZE,
  GHOSTTY_MOUSE_SHAPE_S_RESIZE,
  GHOSTTY_MOUSE_SHAPE_W_RESIZE,
  GHOSTTY_MOUSE_SHAPE_NE_RESIZE,
  GHOSTTY_MOUSE_SHAPE_NW_RESIZE,
  GHOSTTY_MOUSE_SHAPE_SE_RESIZE,
  GHOSTTY_MOUSE_SHAPE_SW_RESIZE,
  GHOSTTY_MOUSE_SHAPE_EW_RESIZE,
  GHOSTTY_MOUSE_SHAPE_NS_RESIZE,
  GHOSTTY_MOUSE_SHAPE_NESW_RESIZE,
  GHOSTTY_MOUSE_SHAPE_NWSE_RESIZE,
  GHOSTTY_MOUSE_SHAPE_ZOOM_IN,
  GHOSTTY_MOUSE_SHAPE_ZOOM_OUT,
} ghostty_action_mouse_shape_e;

// renderer.Health
typedef enum {
  GHOSTTY_RENDERER_HEALTH_HEALTHY,
  GHOSTTY_RENDERER_HEALTH_UNHEALTHY,
} ghostty_action_renderer_health_e;

// apprt.action.ColorKind
typedef enum {
  GHOSTTY_ACTION_COLOR_KIND_FOREGROUND = -1,
  GHOSTTY_ACTION_COLOR_KIND_BACKGROUND = -2,
  GHOSTTY_ACTION_COLOR_KIND_CURSOR = -3,
} ghostty_action_color_kind_e;

// apprt.action.ColorChange
typedef struct {
  ghostty_action_color_kind_e kind;
  uint8_t r;
  uint8_t g;
  uint8_t b;
} ghostty_action_color_change_s;

// apprt.action.CloseTabMode
typedef enum {
  GHOSTTY_ACTION_CLOSE_TAB_MODE_THIS,
  GHOSTTY_ACTION_CLOSE_TAB_MODE_OTHER,
  GHOSTTY_ACTION_CLOSE_TAB_MODE_RIGHT,
} ghostty_action_close_tab_mode_e;

// terminal.osc.Command.ProgressReport.State
typedef enum {
  GHOSTTY_PROGRESS_STATE_REMOVE,
  GHOSTTY_PROGRESS_STATE_SET,
  GHOSTTY_PROGRESS_STATE_ERROR,
  GHOSTTY_PROGRESS_STATE_INDETERMINATE,
  GHOSTTY_PROGRESS_STATE_PAUSE,
} ghostty_action_progress_report_state_e;

// terminal.osc.Command.ProgressReport.C
typedef struct {
  ghostty_action_progress_report_state_e state;
  // -1 if no progress was reported, otherwise 0-100 indicating percent
  // completeness.
  int8_t progress;
} ghostty_action_progress_report_s;

// apprt.action.CommandFinished.C
typedef struct {
  // -1 if no exit code was reported, otherwise 0-255
  int16_t exit_code;
  // number of nanoseconds that command was running for
  uint64_t duration;
} ghostty_action_command_finished_s;

// terminal.Scrollbar
typedef struct {
  uint64_t total;
  uint64_t offset;
  uint64_t len;
} ghostty_action_scrollbar_s;

// apprt.Action.Key
typedef enum {
  GHOSTTY_ACTION_QUIT,
  GHOSTTY_ACTION_NEW_WINDOW,
  GHOSTTY_ACTION_NEW_TAB,
  GHOSTTY_ACTION_CLOSE_TAB,
  GHOSTTY_ACTION_NEW_SPLIT,
  GHOSTTY_ACTION_CLOSE_ALL_WINDOWS,
  GHOSTTY_ACTION_TOGGLE_MAXIMIZE,
  GHOSTTY_ACTION_TOGGLE_QUICK_TERMINAL,
  GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE,
  GHOSTTY_ACTION_TOGGLE_VISIBILITY,
  GHOSTTY_ACTION_TOGGLE_BACKGROUND_OPACITY,
  GHOSTTY_ACTION_MOVE_TAB,
  GHOSTTY_ACTION_GOTO_TAB,
  GHOSTTY_ACTION_GOTO_SPLIT,
  GHOSTTY_ACTION_GOTO_WINDOW,
  GHOSTTY_ACTION_RESIZE_SPLIT,
  GHOSTTY_ACTION_EQUALIZE_SPLITS,
  GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM,
  GHOSTTY_ACTION_PRESENT_TERMINAL,
  GHOSTTY_ACTION_RESET_WINDOW_SIZE,
  GHOSTTY_ACTION_SCROLLBAR,
  GHOSTTY_ACTION_RENDER,
  GHOSTTY_ACTION_DESKTOP_NOTIFICATION,
  GHOSTTY_ACTION_SET_TITLE,
  GHOSTTY_ACTION_SET_TAB_TITLE,
  GHOSTTY_ACTION_SET_WINDOW_TITLE,
  GHOSTTY_ACTION_PROMPT_TITLE,
  GHOSTTY_ACTION_PWD,
  GHOSTTY_ACTION_RENDERER_HEALTH,
  GHOSTTY_ACTION_OPEN_CONFIG,
  GHOSTTY_ACTION_FLOAT_WINDOW,
  GHOSTTY_ACTION_SECURE_INPUT,
  GHOSTTY_ACTION_COLOR_CHANGE,
  GHOSTTY_ACTION_CLOSE_WINDOW,
  GHOSTTY_ACTION_RING_BELL,
  GHOSTTY_ACTION_UNDO,
  GHOSTTY_ACTION_REDO,
  GHOSTTY_ACTION_CHECK_FOR_UPDATES,
  GHOSTTY_ACTION_PROGRESS_REPORT,
  GHOSTTY_ACTION_SHOW_ON_SCREEN_KEYBOARD,
  GHOSTTY_ACTION_COMMAND_FINISHED,
  GHOSTTY_ACTION_COPY_TITLE_TO_CLIPBOARD,
  GHOSTTY_ACTION_MOVE_TAB_TO_NEW_WINDOW,
} ghostty_action_tag_e;

typedef union {
  ghostty_action_split_direction_e new_split;
  ghostty_action_move_tab_s move_tab;
  ghostty_action_goto_tab_e goto_tab;
  ghostty_action_goto_split_e goto_split;
  ghostty_action_goto_window_e goto_window;
  ghostty_action_resize_split_s resize_split;
  ghostty_action_scrollbar_s scrollbar;
  ghostty_action_desktop_notification_s desktop_notification;
  ghostty_action_set_title_s set_title;
  ghostty_action_set_title_s set_tab_title;
  ghostty_action_prompt_title_e prompt_title;
  ghostty_action_pwd_s pwd;
  ghostty_action_renderer_health_e renderer_health;
  ghostty_action_float_window_e float_window;
  ghostty_action_secure_input_e secure_input;
  ghostty_action_color_change_s color_change;
  ghostty_action_close_tab_mode_e close_tab_mode;
  ghostty_action_progress_report_s progress_report;
  ghostty_action_command_finished_s command_finished;
  ghostty_action_open_config_e open_config;
} ghostty_action_u;

typedef struct {
  ghostty_action_tag_e tag;
  ghostty_action_u action;
} ghostty_action_s;

// Swift retains one pipeline set for this pane and pixel format.

typedef struct { double x, y, width, height; uintptr_t clip_x, clip_y, clip_width, clip_height; uint64_t generation; } ghostty_compositor_region_s;
// Colors use RGBA byte order (red in the low byte). Style colors arrive
// without alpha; foreground/background return with their compositing alpha.
enum { GHOSTTY_ROW_CELL_FOREGROUND = 0x01000000, GHOSTTY_ROW_CELL_BACKGROUND = 0x02000000, GHOSTTY_ROW_DEFAULT = 0x03000000 };
typedef struct {
  uint32_t foreground, background, codepoint;
  bool explicit_background, inverse, faint, spacer_tail;
  uint32_t underline_color;
  uint8_t underline;
  bool link, overline, strike, invisible, preedit;
  uint8_t grid_width, constraint_width;
  bool symbol, no_min_contrast;
} ghostty_row_paint_cell_s;

// Borrowed shaper output for one font run in the row.
typedef struct {
  const ghostty_shaped_cell_s *cells;
  size_t count;
  uint16_t offset, face;
} ghostty_row_shaped_run_s;

// Shaping supplies face, glyph, column and cluster offsets. Row planning
// inserts ordered decoration requests; the font grid fills the atlas metrics.
typedef struct {
  uint32_t glyph, color;
  uint32_t atlas_x, atlas_y, width, height;
  int32_t bearing_x, bearing_y;
  uint16_t column, face;
  int16_t dx, dy;
  uint8_t decoration, atlas, flags;
  bool present;
} ghostty_row_glyph_s;
// The grid read lock protects the table until load releases it. A successful
// load publishes the key and reacquires the lock before returning.
typedef struct {
  void *context;
  const void *cache;
  bool (*load)(void *, ghostty_render_glyph_key_s, uint16_t column, bool decoration);
  uint16_t sprite_face;
  uint8_t strength;
  bool thicken;
} ghostty_row_glyph_lookup_s;
typedef struct { uint16_t first, last; bool current; } ghostty_row_paint_match_s;
typedef struct { uint32_t foreground, background; } ghostty_row_paint_pair_s;
typedef struct {
  ghostty_row_paint_pair_s defaults, selection, search, current_search;
  double background_opacity;
  uint32_t visible_columns;
  uint8_t faint_alpha;
  bool background_opacity_cells;
} ghostty_row_paint_config_s;
typedef struct { size_t decorations; bool extend; } ghostty_row_paint_result_s;
typedef struct {
  ghostty_row_paint_cell_s *cells;
  ghostty_row_paint_match_s *matches;
  ghostty_row_glyph_s *glyphs;
  size_t cell_count, match_count, glyph_count;
} ghostty_row_work_s;

enum {
  GHOSTTY_RENDER_CURSOR_BLOCK, GHOSTTY_RENDER_CURSOR_HOLLOW, GHOSTTY_RENDER_CURSOR_BAR,
  GHOSTTY_RENDER_CURSOR_UNDERLINE, GHOSTTY_RENDER_CURSOR_LOCK, GHOSTTY_RENDER_CURSOR_HIDDEN = 255
};
typedef struct {
  uint8_t style;
  bool in_viewport, preedit, password, visible, focused, blinking, blink_phase;
} ghostty_cursor_visibility_s;
typedef struct { uint8_t style; bool needs_blink; } ghostty_cursor_decision_s;
typedef struct {
  ghostty_row_paint_pair_s defaults, cell;
  uint32_t color, text, override_color;
  double opacity;
  uint16_t column;
  bool focused, inverse, wide_cell, spacer_tail, viewport_tail;
} ghostty_cursor_paint_s;
typedef struct {
  uint32_t glyph_color, text_color;
  uint16_t glyph_column, text_column;
  uint8_t glyph_width;
  bool wide_text;
} ghostty_cursor_overlay_s;

typedef struct { const void *glyphs; size_t len; } ghostty_metal_glyph_row_s;
typedef struct {
  const ghostty_metal_glyph_row_s *rows;
  const uint64_t *versions;
  const void *backgrounds, *cursor_before, *cursor_after;
  size_t row_count, columns, glyph_count;
  uint64_t revision, row_generation, background_revision;
  bool invalidate;
} ghostty_metal_cells_s;
// Fixed-size scroll presentation state is copied with a renderer scene. Keeping
// the event ring borrowed lets the window consume a frame without allocating.

typedef struct {
  ghostty_scroll_rect_s rect;
  float shown, start, target, origin, velocity;
  double began;
} ghostty_scroll_region_s;
typedef struct {
  ghostty_scroll_region_s regions[4];
  size_t len;
  uint64_t serial, epoch, viewport_serial;
  size_t viewport;
  double sampled_at;
  uint16_t rows, cols;
  bool alternate, initialized, sampled, animating;
} ghostty_scroll_motion_s;
typedef struct {
  const ghostty_scroll_event_s *events;
  size_t capacity;
  uint64_t serial, epoch, viewport_serial;
  size_t viewport;
  double now, fraction;
  float cell_height;
  uint16_t rows, cols;
  bool alternate, enabled, animate, precision;
} ghostty_scroll_input_s;
typedef struct {
  const ghostty_scroll_event_s *events;
  size_t capacity;
  uint64_t serial, epoch;
  double cell_width, cell_height, left, top;
} ghostty_scroll_hit_journal_s;
typedef struct { size_t instances, pixels, glyphs, copied; } ghostty_metal_overlay_stats_s;
#include "ghostty_metal_uniforms.h"

// The cursor target is the opaque native glyph selected for this pane.
typedef struct {
  uint32_t cell_width, cell_height, padding_left, padding_top, width, height;
  uint16_t grid_x, grid_y;
  int16_t bearing_x, bearing_y;
  ghostty_uchar4 color;
  uint8_t style, mode;
} ghostty_cursor_motion_target_s;

typedef struct {
  uint32_t image_id;
  int32_t x, y, z;
  uint32_t width, height, cell_offset_x, cell_offset_y, source_x, source_y, source_width, source_height;
} ghostty_metal_placement_s;
// The core lends prepared CPU data and scene textures for one synchronous encode.
typedef struct { size_t allocated_bytes, texture_count; bool active, repaint, freeze; } ghostty_metal_scene_status_s;
typedef struct ghostty_renderer_image_slots_s ghostty_renderer_image_slots_s;
typedef struct {
  void *target;
  void *readback;
  ghostty_metal_uniforms_s *uniforms;
  const ghostty_compositor_region_s *region;
  ghostty_metal_cells_s cells;
  ghostty_metal_overlay_stats_s *stats;
  ghostty_scroll_input_s scroll;
  double presentation;
  ghostty_metal_scene_status_s *scene_status;
  bool clear_target;
} ghostty_metal_frame_plan_s;

typedef enum {
  GHOSTTY_METAL_GLYPH_MASK, GHOSTTY_METAL_COLOR_GLYPH, GHOSTTY_METAL_IMAGE
} ghostty_metal_texture_kind_e;
typedef struct { void *texture; size_t allocated_bytes, bytes_per_pixel; } ghostty_metal_texture_s;
typedef struct { uint32_t x, y, width, height; } ghostty_metal_region_s;
typedef struct {
  ghostty_metal_region_s region;
  int32_t offset_x, offset_y;
} ghostty_atlas_glyph_s;
// Retained rasterizer's borrowed path format. Coordinates are in cell pixels.
typedef enum {
  GHOSTTY_SPRITE_MOVE, GHOSTTY_SPRITE_LINE, GHOSTTY_SPRITE_CUBIC,
  GHOSTTY_SPRITE_ARC, GHOSTTY_SPRITE_CLOSE
} ghostty_sprite_path_verb_e;
typedef struct {
  ghostty_sprite_path_verb_e verb;
  double x, y, a, b, c, d;
} ghostty_sprite_path_element_s;
typedef struct {
  uint32_t bgra, bgra_srgb;
  void (*release)(void*);
  bool (*texture)(void *device, ghostty_metal_texture_kind_e, size_t width, size_t height,
                  const void *pixels, size_t length, ghostty_metal_texture_s*);
} ghostty_metal_resources_s;

// Inline image ownership used for both wallpaper and Kitty generations.
// A pending buffer can coexist with its previous retained texture until upload succeeds.
typedef struct {
  uint8_t *data;
  void *owner;
  uint32_t width, height;
  uint8_t pixel_format;
} ghostty_renderer_pixels_s;
typedef struct {
  ghostty_renderer_pixels_s pending;
  void *texture;
  void (*release)(void *);
  size_t texel_bytes, allocated_bytes;
  bool unloading, capture_selected;
} ghostty_renderer_image_s;
enum { GHOSTTY_RENDER_IMAGE_KEEP, GHOSTTY_RENDER_IMAGE_REMOVE, GHOSTTY_RENDER_IMAGE_NO_MEMORY, GHOSTTY_RENDER_IMAGE_UPLOAD_FAILED };
typedef struct { ghostty_renderer_image_s image; uint64_t generation; } ghostty_renderer_image_entry_s;
struct ghostty_renderer_image_slots_s {
  uint8_t *occupied;
  uint32_t *keys;
  ghostty_renderer_image_entry_s *entries;
  size_t capacity, count, removed;
};
// Borrowed from the terminal for one placement rebuild, including the placeholder pass.
// A null pin identifies a child whose root must be positioned from visible placeholders.
typedef struct {
  const ghostty_kitty_image_s *image;
  const ghostty_placement_record_s *placement;
  const struct ghostty_pin_slot_s *pin;
  ghostty_placement_key_s root;
  int64_t x, y;
} ghostty_render_anchor_s;
// Per-batch destinations are borrowed during one synchronous viewport projection.
typedef struct {
  ghostty_metal_placement_s *items;
  size_t count, capacity;
  uint32_t below_background, below_text;
} ghostty_render_placements_s;
typedef struct {
  ghostty_placement_key_s key;
  ghostty_kitty_rect_s fragment;
  ghostty_kitty_extent_s cell;
  int32_t x, y;
} ghostty_render_placeholder_s;
typedef struct { uint32_t background, text; } ghostty_render_layer_ends_s;

typedef struct { void *key, *grid; ghostty_pixel_size_s cell; } ghostty_font_grid_ref_s;
typedef struct {
  void *owner, *font, *colors;
  double bold_width;
} ghostty_loaded_face_s;
// Stable grid storage owned by the native registry and borrowed by frame preparation.
typedef struct {
  uint64_t resource_id;
  void *release_service;
  ghostty_font_match_cache_s *codepoints;
  void *glyphs, *atlas_grayscale, *atlas_color, *faces, *lock;
  ghostty_font_cell_metrics_s metrics;
} ghostty_font_grid_s;
typedef struct { void *owner; } ghostty_font_registry_s;
typedef struct {
  void *mailbox;
  ghostty_font_registry_s fonts;
} ghostty_runtime_config_s;

//-------------------------------------------------------------------
// Published API

// The descriptor table is immutable. Its readers borrow one live parser instance.
typedef struct {
  const uint8_t *data;
  uint64_t bits;
  uint8_t kind;
} ghostty_config_atom_s;
typedef enum : uint8_t {
  GHOSTTY_CONFIG_INPUT_BOOL = 1, GHOSTTY_CONFIG_INPUT_SIGNED,
  GHOSTTY_CONFIG_INPUT_UNSIGNED, GHOSTTY_CONFIG_INPUT_FLOAT32, GHOSTTY_CONFIG_INPUT_FLOAT64,
  GHOSTTY_CONFIG_INPUT_ENUM, GHOSTTY_CONFIG_INPUT_TEXT, GHOSTTY_CONFIG_INPUT_STRINGS, GHOSTTY_CONFIG_INPUT_FLAGS,
  GHOSTTY_CONFIG_INPUT_RGB, GHOSTTY_CONFIG_INPUT_CELL_COLOR, GHOSTTY_CONFIG_INPUT_BOLD_COLOR,
  GHOSTTY_CONFIG_INPUT_DURATION, GHOSTTY_CONFIG_INPUT_PADDING, GHOSTTY_CONFIG_INPUT_FONT_METRIC,
  GHOSTTY_CONFIG_INPUT_LIMIT, GHOSTTY_CONFIG_INPUT_BLUR, GHOSTTY_CONFIG_INPUT_DECORATION, GHOSTTY_CONFIG_INPUT_QUICK_SIZE, GHOSTTY_CONFIG_INPUT_FONT_AXES, GHOSTTY_CONFIG_INPUT_SCROLL_MULTIPLIER, GHOSTTY_CONFIG_INPUT_COMMAND,
  GHOSTTY_CONFIG_INPUT_PATH, GHOSTTY_CONFIG_INPUT_PATHS, GHOSTTY_CONFIG_INPUT_FONT_MAP, GHOSTTY_CONFIG_INPUT_CLIPBOARD_MAP, GHOSTTY_CONFIG_INPUT_ENV, GHOSTTY_CONFIG_INPUT_SOURCES, GHOSTTY_CONFIG_INPUT_BOUNDARIES, GHOSTTY_CONFIG_INPUT_KEY_REMAPS, GHOSTTY_CONFIG_INPUT_DIRECTORY, GHOSTTY_CONFIG_INPUT_THEME, GHOSTTY_CONFIG_INPUT_LINK, GHOSTTY_CONFIG_INPUT_BINDINGS
} ghostty_config_field_kind_e;
typedef enum : uint8_t {
  GHOSTTY_METRIC_UNSET, GHOSTTY_METRIC_PIXELS, GHOSTTY_METRIC_SCALE
} ghostty_config_metric_kind_e;
typedef struct { double precision, discrete; } ghostty_scroll_multiplier_s;
typedef struct { double value; ghostty_config_metric_kind_e kind; } ghostty_config_metric_s;
typedef struct { ghostty_font_axis_s *axes; size_t count, capacity; } ghostty_config_axes_s;
typedef struct { void *owner; } ghostty_config_paths_s;
typedef struct { ghostty_launch_arg_s path; int32_t tag; } ghostty_config_directory_s;
typedef struct { ghostty_launch_arg_s light, dark; } ghostty_config_theme_s;
typedef struct { void *owner; size_t count; } ghostty_config_mappings_s;
typedef struct { void *owner; size_t count; } ghostty_config_sources_field_s;
typedef struct { uint32_t *points; size_t count; const uint32_t *defaults; size_t default_count; } ghostty_config_boundaries_s;
typedef struct { const uint8_t *bytes; size_t count; bool optional; } ghostty_config_path_entry_s;
typedef struct { void *owner; bool overwrite_next; } ghostty_config_strings_s;
typedef struct {
  size_t offset;
  const char *choices; // Null-terminated names in declaration order.
  size_t choices_len;
  ghostty_config_field_kind_e kind;
  int32_t enum_first; // Integer value of the first enum choice.
  uint8_t width, scalar_bytes;
  bool suggest_choices, tagged_scalar; // Tagged words use UINT32_MAX for an absent value.
  uint64_t flag_defaults; // Starting mask for a comma-separated list of flags.
  ghostty_launch_arg_s default_text; // UTF-8 or arbitrary bytes, borrowed from the compiled defaults.
  uint64_t default_bits; // Native scalar reset value. Other representations use their typed adapter.
} ghostty_config_field_input_s;
typedef struct ghostty_config_field_s {
  ghostty_config_field_input_s input;
  size_t order; // Declaration order for serialized configuration files.
  const char *key;
} ghostty_config_field_s;
typedef struct { uint32_t *colors; const uint32_t *defaults; uint64_t *mask; } ghostty_config_palette_target_s;
typedef struct {
  const ghostty_diagnostic_s *diagnostics;
  size_t count;
  void *sources;
  int8_t theme; // -1 if independent of appearance, 0 for light, 1 for dark.
  const struct ghostty_config_field_s *fields;
  size_t field_count;
} ghostty_config_metadata_s;
typedef struct {
  ghostty_config_metadata_s metadata;
  ghostty_session_defaults_s session;
  ghostty_config_view_s display;
  void *font_plan;
  float font_points;
} ghostty_config_storage_s;
// Failing typed resource operations return a static error name.
typedef struct { ghostty_config_t config; const void *arena; uint16_t failure; const char *error_name; uint8_t *(*allocate_text)(void *, size_t); } ghostty_option_write_s;
typedef struct { const ghostty_config_field_s *fields; size_t count; const ghostty_font_resources_s *fonts;
  const uint32_t *default_palette;
} ghostty_option_catalog_s;
typedef struct { void **sources, **replay; uint8_t *palette; size_t palette_len; } ghostty_option_journals_s;
// The compiler edits one private generation. These slots point into its stable
// allocation and are never retained beyond the argument pass.
typedef struct {
  const void *defaults;
  size_t size, alignment, native_arena, diagnostics, sources, replay, palette, palette_len, appearance, font_plan, theme_dependent, palette_value, palette_mask;
} ghostty_option_layout_s;
typedef struct {
  ghostty_config_strings_s *families[4];
  double *scroll_precision, *scroll_discrete, *split_opacity, *contrast, *faint_opacity;
  uint32_t *window_width, *window_height, *click_interval;
} ghostty_option_effective_values_s;

typedef enum {
  GHOSTTY_APP_EVENT_OPEN_CONFIG,
  GHOSTTY_APP_EVENT_NEW_WINDOW,
  GHOSTTY_APP_EVENT_CLOSE,
  GHOSTTY_APP_EVENT_QUIT,
  GHOSTTY_APP_EVENT_BELL,
  GHOSTTY_APP_EVENT_TITLE_REPORT,
  GHOSTTY_APP_EVENT_MOUSE_SHAPE,
  GHOSTTY_APP_EVENT_PROGRESS,
  GHOSTTY_APP_EVENT_NOTICE,
  GHOSTTY_APP_EVENT_COLOR,
} ghostty_app_event_kind_e;
typedef struct {
  uint64_t session_id;
  ghostty_app_event_kind_e kind;
  union {
    ghostty_action_mouse_shape_e shape;
    ghostty_action_progress_report_s progress;
    void *notice;
    ghostty_action_color_change_s color;
  } detail;
} ghostty_app_event_s;

// Swift owns the grid, synchronization and queue for the session lifetime.
// Scene fields are borrowed only between attachment and the last worker join.
typedef struct {
  ghostty_terminal_grid_s *grid;
  void *lock;
  ghostty_pane_geometry_s geometry;
  uint64_t revision;
  ghostty_surface_input_s input;
} ghostty_session_io_s;

// Stable storage for host identity, owned by the native session. The engine only borrows it.
typedef struct {
  ghostty_runtime_config_s *app;
  void *userdata;
  ghostty_font_grid_ref_s pane_font;
  ghostty_session_io_s *io;
  ghostty_session_status_s *status;
  bool mailbox_cancel;
} ghostty_session_host_s;

typedef struct {
  void (*warn)(uint8_t, const uint8_t *, size_t, size_t);
  bool debug_iterm;
} ghostty_osc_callbacks_s;

typedef struct {
  size_t utf16_offset, column;
  uint32_t codepoint;
  bool wide;
} ghostty_preedit_cell_s;
typedef struct {
  const ghostty_preedit_cell_s *cells;
  size_t count;
  uint16_t start, end;
} ghostty_preedit_layout_s;
typedef struct {
  void *context;
  bool (*text)(void *, uint32_t, ghostty_row_glyph_s *);
  bool (*underline)(void *, ghostty_row_glyph_s *);
  void *(*append)(void *, uint16_t row, size_t count);
} ghostty_preedit_draw_s;

// Read-only snapshot. No row memory escapes the synchronous rebuild.
// Style and grapheme slots are valid only for styled and grapheme cells.
typedef ghostty_render_grapheme_s ghostty_row_marks_s;
typedef struct { uint16_t first, last; uint8_t tag; } ghostty_row_highlight_s;
typedef struct { uint16_t x; uint32_t y; } ghostty_row_link_s;
typedef struct {
  const uint64_t *words;
  const void *styles;
  const ghostty_row_marks_s *marks;
  const ghostty_row_highlight_s *highlights;
  size_t count, match_count;
  int32_t first, last;
  bool prompt;
} ghostty_row_source_s;
typedef struct {
  void *preedit, *trace;
  const ghostty_font_grid_s *grid;
  ghostty_metal_uniforms_s *uniforms;
  bool *dirty;
  uint16_t rows, columns, cursor_x, cursor_y;
  bool full, extend, inspect_edges, break_cursor, thicken;
  uint8_t strength;
  const ghostty_row_source_s *source;
  const ghostty_row_link_s *links;
  size_t link_count;
  const uint32_t *palette;
  uint32_t bold;
  ghostty_row_paint_config_s paint;
  ghostty_cursor_visibility_s visibility;
  ghostty_cursor_paint_s cursor;
  uint64_t cursor_word;
  bool *blink_needed;
} ghostty_cell_batch_s;
typedef struct {
  uint32_t cell_width, cell_height, terminal_width, left, top;
  float scale_x, scale_y;
  uint16_t cursor_x, cursor_y, columns;
} ghostty_composition_geometry_s;

// Borrowed under the renderer draw and font grid locks. Slot textures stay alive
// for the visit. A grid may be shared by multiple rendering surfaces.
typedef struct {
  uint64_t grid_id, scroll_bytes, scroll_count;
  const void *grayscale_atlas, *color_atlas;
  ghostty_font_match_cache_s matches;
  const void *glyphs;
  const void *const *textures;
  size_t texture_count;
} ghostty_render_storage_s;

// Only the CPU scene borrows the current settings. No worker or queue handle crosses here.
typedef struct {
  void *grid;
  ghostty_pane_geometry_s geometry;
  bool visible, focused;
} ghostty_render_scene_settings_s;
typedef struct {
  uint64_t origin_ns, deadline_ms;
  bool started, pending;
} ghostty_pane_playback_s;
// Value-only render options. The pane owns the parsed features and wallpaper.
typedef struct {
  ghostty_uchar4 background;
  float min_contrast;
  bool display_p3, linear_blending, linear_correction;
  bool compress;
  ghostty_cell_batch_s defaults;
  float frame_latency;
  uint8_t effect_mode;
  bool link_url, scroll_output, smooth_scroll, cursor_effect, glass;
} ghostty_render_text_style_s;
#ifdef __APPLE__
#endif

// APIs I'd like to get rid of eventually but are still needed for now.
// Don't use these unless you know what you're doing.

// Parsed colors borrow this batch until the next OSC. Four requests fit inline.
typedef struct {
  uint64_t *heap;
  size_t count;
  size_t capacity;
  uint64_t local[4];
} ghostty_osc_color_batch_s;

typedef struct {
  void *context;
  bool (*append)(void *, uint64_t);
} ghostty_osc_color_raw_sink_s;

// Internal storage shared by the OSC receiver and its borrowing command adapter.
// Swift owns heap storage. All offsets refer to the active buffer.
typedef struct {
  uint8_t *heap;
  size_t count;
  size_t capacity;
  uintptr_t limit;
  uintptr_t max_allocating_bytes;
  uint16_t selector;
  bool capturing;
  uint8_t fixed[2048];
  bool native_colors;
  ghostty_osc_color_batch_s colors;
} ghostty_osc_capture_s;
enum { GHOSTTY_OSC_MAX_ALLOCATING_BYTES = 8 * 1024 * 1024 };
#ifdef __cplusplus
}
#endif

#endif /* GHOSTTY_H */

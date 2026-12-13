# Mistty architecture

This document describes the internal macOS/arm64 application, not an SDK.
Native presentation details are in [UI_ARCHITECTURE.md](UI_ARCHITECTURE.md).
Product and build boundaries are in [SCOPE.md](SCOPE.md).

## Native module responsibilities

The Xcode application compiles four source groups under `Sources` into the same executable.

| Group | Current production responsibilities |
| --- | --- |
| App | AppKit and SwiftUI presentation, window and split ownership, menu routing, settings UI, configuration-file reading and tokenization, startup command and working-directory selection, theme selection and loading, and system integrations |
| Session | Session identity across window moves, PTY creation, shell integration and launch, bounded asynchronous reads, queued nonblocking writes, bounded mailbox delivery, worker scheduling, process exit and cleanup. Swift builds the final argv, envp, working directory and exit diagnostics. The short C child routine runs between fork and exec. |
| TerminalCore | Physical keys, xterm and Kitty keyboard encoding, UTF-8 decoding, VT transition rules, control and escape commands, CSI command decoding, CSI and DCS parameters, OSC command decoding, SGR parsing, cursor movement and scroll margins, tab stops, paste and mouse encoding, terminal size replies, search windows, result storage and navigation, the search worker, stable tracked pins, the intrusive page chain, page mapping and layout, screen page and node buffer pools, history page growth, compaction and splitting, bulk writes and selective erasure of screen rows, and selection of cold scrollback pages for compression. |
| Renderer | Window composition, MSL shaders compiled by Xcode, CoreText font discovery, fallback, metrics, synthetic styles, run shaping, icon placement, glyph rasterization and atlas packing, smooth scroll trajectories and hit projection, Metal device and pipelines, GPU buffer and texture allocation, pass and layer ordering, frame slots, submission and snapshots. |

App resolves the build-specific Application Support paths for settings and
user themes. It also caches the resource path as immutable
filesystem bytes. Theme loading, the picker, the command line and shell
integration use the same resolved location. Release builds honor an inherited
resource directory first. Debug builds prefer the current executable's resources. The settings editor and recovery of saved
settings use the same Swift numeric bounds. App parses and formats duration
values for configuration and CLI options. The settings editor uses its unit
table. The SSH cache command pairs a UTC timestamp with elapsed time formatted
using the largest unit.
App also parses the quick terminal's two dimensions and resolves them against the
screen and the window position. The window appearance decoder in App owns blur,
decorations and padding parsing. The snapshot reads the typed decoration value.
Renderer retains the CoreText objects produced by shaping and releases them on
one serial utility queue per font set. At most 64 batches of 256 references
are outstanding. Each shaper waits for its own batches. A full or closed queue
releases synchronously, so the producer cannot build an unbounded backlog.
Renderer borrows the row's cell and combining-character data. It holds the
shared font grid's read lock while resolving cached faces. A miss releases the
read lock so a writer can discover and load the face, then the row resumes
with the current cache. Swift checks coverage for the full grapheme, including
the requested text or emoji presentation. It splits runs at face, style,
selection and cursor boundaries and maps both UTF-16 code units of a
supplementary scalar back to the same terminal column.

TerminalCore computes Kitty image source rectangles, pixel offsets, scaled
sizes and cell coverage. The renderer uses the same layout for placement and
viewport culling. Unicode placeholders carry image identifiers through cell
colors and combining marks. TerminalCore joins adjacent fragments on each
row and fits their texels to the requested cell grid. For a scroll restricted
by margins, TerminalCore clips or removes placements, saves each surviving
anchor's target cell and restores it after the screen moves the rows. It also
prunes anchors when history is erased. Each screen holds a placement table
managed by TerminalCore. Its physical slot order determines how existing
placements are enumerated after a replacement, removal or resize. TerminalCore
resolves parent chains, checks for cycles and excessive depth, releases stale
pins and orphaned children, and maintains each resident image's reference count.

The APC reader decodes the selected Kitty action before transferring its
payload. TerminalCore uses the same typed deletion request from decoding
through storage mutation. It orders placement, orphan and image removal and
shares this transaction with terminal clear. The command dispatcher applies
identifier conflicts and quiet-mode inheritance before choosing the active
image or animation-frame transfer. Queries validate a temporary load and
release it without publishing it. Ordinary transmissions retain an incomplete
load across chunks, assign its ID once, then commit the decoded image before
displaying it. A failed append leaves the pending bytes available for a retry.
Display resolves the image and any parent directly in these tables. A pinned
placement acquires its tracked anchor before insertion and releases it if the
table cannot grow. The terminal applies the requested cursor movement after
successful insertion. GUI and headless streams use a common Swift
reply writer for Kitty identifiers, status text and the APC terminator.
TerminalCore owns the dense image table, its ID index, and the budget for
resident pixels and incomplete payloads. Image replacement reserves space before
eviction, releases old placements and frames, then publishes a fresh generation.
Pending completion verifies the expected generation and byte count. Frame
transmission, editing, deletion and composition operate on these same records.
The playback clock visits animated records using one bit per image and returns
the earliest wakeup across the screen. Removing the root promotes its next
frame. Swift allocates and releases the image records, placement index, frames,
pixels and incomplete uploads. The host publishes each screen's storage limit.
Disabling storage cancels any upload and tears down resident data and pins.
Snapshot adoption reuses same-generation textures, and a failed texture
upload leaves the previous texture available for drawing.
TerminalCore also converts Kitty frame pixels to RGBA, fills frame backgrounds
and composites clipped rectangles in straight-alpha color. Renderer uploads
use the same converter for grayscale, grayscale with alpha, RGB, BGR, RGBA
and BGRA textures. Wuffs continues to decode PNG and JPEG.

Session checks the prompt and clears the primary screen under the output
lock. TerminalCore keeps the current line of running output and removes
visible placements. At a prompt, Session queues a form feed for the shell
after releasing the lock. The alternate screen ignores this command.

TerminalCore resolves X11 color names for the editor, configuration and terminal
color commands. Its single case-insensitively sorted table also supplies the
plain text printed by the color-listing CLI. TerminalCore generates the extended
256-color theme in CIELAB and preserves explicitly assigned colors. It also
owns the G0–G3 registers and single-shift consumption for both scalar and
batched printing. Renderer writes block elements, braille, sextants, octants
and segmented terminal glyphs into the grayscale atlas on a cache miss. Swift also
draws the straight, dashed, double and diagonal box-drawing strokes. Powerline
diagonal aliases and the inverted legacy diagonal use the same grayscale sampling.
Swift draws Powerline separators, rounded corners, branches, geometric shapes
and legacy computing symbols. Core Graphics rasterizes curves into a padded
grayscale plane. Swift trims the mask and records bearings before atlas insertion.

TerminalCore owns page-local style and hyperlink reference counts, combining
character storage, the sparse indexes that attach combining characters and
links to cells, and row erase, move, shift and copy operations. ICH, DCH, ECH and EL execute
in Swift against the borrowed cursor row. They preserve protected cells and
wide-character boundaries, fetch a neighboring row only at a soft wrap, and
publish the affected rows and accessibility changes. ED and DECSED apply the
active-screen row ranges, prompt scrollback policy and allocation-failure
fallback in the same native command path. Swift tracks ISO and DEC protection and
borrows additional screen pages only when an erase crosses a page boundary. The Swift stores use
page-relative offsets so copied pages can be read at a new address.
Each pool slot holds a typed `HistoryNodeRecord` with links, a serial number,
the compressed block, the physical header and the allocation policy. Navigation
reads the dimensions from the header while the cell mapping remains cold.
`ScreenPageReader` selects a resident mapping or a temporary snapshot.
`HistoryRawMapping` resolves typed row, cell and table addresses against that
mapping and checks bounds and alignment in debug builds. Swift sizes
the grid and its six metadata stores, acquires a destination from the page
pools or a dedicated mapping, and copies the requested rows before publishing
a replacement or split. Tracked positions move by node identity, so splitting a
page leaves unrelated compressed history cold. A failed allocation leaves the
original page and tracked positions usable. Swift owns the cold page's encoded
block, retained mapping and restore/discard decisions. Cold pages use Apple's
raw LZ4 encoder and a Swift decoder that distinguishes truncated input, invalid
offsets, short destinations and output-size mismatches. Swift streams plain
text, VT and HTML across a page range, including rectangular selections,
soft wraps, SGR, CSS and hyperlinks. Each mapped batch reserves space before
writing, then publishes its byte coordinates only after the writer accepts it.
The map records page identity once per run. TerminalCore formats the physical
page header directly. Export, search and grid resize share a scoped read of a
resident page or an aligned temporary copy of a compressed page. If that copy
cannot be allocated, export can restore the original mapping in place. Search
and grid resize report the failure and leave the compressed page available for retry.
TerminalCore captures each page in text order, including enough following
bytes to resolve soft wraps and multiline matches starting on that page.
The search index reuses positions in the page chain only under the grid lock
after checking the screen generation, dimensions and chain revision. A changed
chain requires a fresh traversal. Both paths verify the page key. Matching
runs after the session releases the lock. Navigation uses binary search over
cumulative hit counts to locate the matching page.

TerminalDocumentExport
reads the active Swift grid while the caller holds its lock. The output sink,
section selection and byte-to-page map are native Swift values. Page batches
and complete metadata sections publish coordinates only after a successful
write. The terminal document exporter emits
terminal modes, palette, tab stops, margins, keyboard mode and working directory.
Screen state export restores the cursor (including a pending wrap), its style,
hyperlink and protection, the active keyboard flags and character sets. A replay
can therefore restore both page contents and active screen state.
TerminalCore owns the physical page header and its mapped stores, standalone
page creation and cloning, and the node chain behind each screen. Reset reuses
compatible viewport mappings. Changing their layout first reserves a replacement
chain. If that reservation fails, reset clears the existing active rows in place.
Growing across a full tail secures a successor before pruning history or moving
the viewport and tracked pins. A recycled, resident pool buffer stays backed for
immediate writes. Reset discards the physical backing of complete owned mappings.
Swift allocates and releases screen records, pin slabs, page pool entries,
terminal text, tab bitmaps, compressed history and aligned search snapshots.
The production pools retain a single owner slot per pool. Moving a screen
keeps the live entries valid.
TerminalCore initializes the shared screen record and derives the page
layout, pool sizes and preheat counts. A single Swift view locates the
live grid, cursor, selection, image tables and prompt state. A cursor edit
recovers the enclosing record from the embedded cursor before a page grows.
TerminalCore owns page allocation and recycling. A tracked pin stores its
coordinates separately from its free-list link. The application and native
tests use the same Swift screen records and page reader.
Viewport scrolling and scrollbar offsets use resident node dimensions. Prompt
navigation and command-output selection share a Swift iterator over the visited
pages' shell-integration row markers. Cursor movement, selection adjustment and
column reflow use the same native reader to resolve row headers. Ordinary row scrolling leaves
compressed history cold.
TerminalCore owns the 43 ANSI and DEC modes, saved and configured defaults,
DECRQM replies, and the last selected mouse tracking protocol and wire format.
The interpreter and window share a single screen-effect adapter. Synchronized
output captures a window's pre-transition frame before publishing its new bit.
Swift owns the primary/alternate registry, its active handle and generation,
and the ordering of cursor save, erase, switch, copy and restore for modes
47, 1047 and 1049. TerminalCore derives the primary screen options from the
session configuration. The alternate screen inherits the primary image
policy and limit, with history disabled. Replacing it invalidates cached
views even if allocation reuses its address. Placements read the viewport
pin through its slot only after grid creation succeeds.
Screen cloning maps selection and cursor positions into
the destination chain, releasing provisional pins if a later allocation fails.
Swift coordinates screen effects on the shared storage. Reads borrow the live
registry in place. TerminalCore moves the live cursor and its tracked pin, rebinds
its page-local style and hyperlink, and resolves its row and cell after page
replacement. Cursor movement, carriage return and margin changes apply to that
pin in one Swift call. Previous-line and next-line commands perform both the
vertical motion and carriage return before returning to the stream. DECSC and
DECRC store and restore cursor attributes per screen. Copying a cursor borrows the source
pen while keeping the destination's own tracked position. OSC 8 takes an
owned copy of the incoming URI and ID before releasing the old link. This
copy survives page replacement and is released with the cursor. Hover lookup
resolves the selected link once per
visible page and returns contiguous runs of matching cells to the renderer. Combining-character appends save the
target column so they can reacquire the cell after a page replacement.
Cursor appearance, blinking defaults and DECRQSS replies use the same live state.
On reload, TerminalCore updates the active cursor, color defaults and both
screens' image limits under the host lock. OSC palette overrides survive a
reload until reset. Custom palettes reuse their storage and release it on
return to the shared built-in palette or when the terminal closes.
The screen selection owns two stable pin slots. Swift acquires both before
publishing a replacement and retains slots shared with the previous selection.
Keyboard adjustments and shell prompt clicks scan borrowed page rows.
TerminalCore owns the live cell and pixel dimensions, margins and resize ordering
for both screens. Screen resize preserves tracked cursor and selection positions
while TerminalCore reflows each page directly into a separate destination chain.
It retains the original pages and tracked pin slots until all writes and viewport
padding succeed. Failure restores the original chain, dimensions, serials,
compression state and pin coordinates. For large histories a bounded serial queue
compresses finished warm pages and replaces their physical backing with copies
of a zero mapping. The writer joins the queue before releasing either chain;
rollback restores the original bytes at the same virtual addresses. When
narrowing and changing height
together, the transaction also retains any history prefix or blank suffix
detached during the height change. TerminalCore captures and rebinds temporary
cursor anchors, transfers tracked positions across row splits, and releases the
anchors on commit or failure. History byte and row limits remove complete pages
in one pass and retain the page containing the active top. Fixed-grid width growth uses a staged chain
and reserves any additional height before committing. Growing a resident tail within its line limit uses the reserved row directly.
Slow growth secures a successor and handles trimming, viewport recovery and
allocation rollback. Grid creation acquires page pools, the page chain, and the viewport and cursor pins together. A failure
releases earlier acquisitions in reverse order. RIS reuses the tracked slots and
points the cursor into the reset page. Swift handles IND, RI, automatic line wraps, SU/SD region
scrolls and IL/DL row movement in one cursor and history transaction. It
borrows physical rows directly, reacquires the destination after a managed
cross-page copy grows it, restores Kitty placement anchors on exit, and records
the scrolled rectangle for the renderer. Counted forward and backward tabs scan
the stop bitmap and update the pen and its tracked column together. DECALN
clears managed entries across the active pages, fills the alignment pattern
with the current colors, and returns the cursor to its home position. Swift also owns OSC 133 prompt boundaries and the title and
working-directory buffers. RIS resets the screen registry, modes, tab stops,
margins and text lengths. SGR writes and DECRQSS attribute reports use the
Swift rendition implementation. TerminalCore generates the fixed focus, device,
visibility, color-scheme and Kitty keyboard replies at build time. It encodes
cursor position from the active screen. The GUI and headless streams use one
Swift dispatcher for device attributes and status, mode and keyboard replies,
terminal version, dimensions, titles and DECRQSS. Queries for live GUI state
request the value from its owning thread. Swift also applies OSC 0/2 title
updates and OSC 7 directory changes, including local host validation for the GUI
and the original URL for headless callbacks. The PTY mailbox preserves reply order.
Session dispatches OSC 52 and Kitty OSC 5522 to the Swift clipboard state machine.
A targets listing can follow the last accepted MIME type. The reader copies
the selected bytes before queueing its request. The bounded Swift grant table
holds up to 32 passwords of at most 128 bytes. It consumes a one-time grant
even on a wrong-direction request and preserves it for a targets-only query.
OSC 72 drag-and-drop packets are ignored by the macOS session. The native test
runner captures notifications and replies before queue delivery. It never
opens the system pasteboard or writes to a PTY.
The Swift PTY reader supplies byte batches to TerminalCore. Swift maintains
the UTF-8 continuation and VT header across reads, groups printable text,
parses CSI and DCS parameters and delivers ordered control events. When the
parser is at ground, Swift borrows the screen for printable runs, carriage
return, backspace, tab, line feed and character-set shifts. Text and controls
between short CSI commands use the same path. An external effect or error
publishes the cursor and refreshes the borrow before processing continues.
Raw event observers retain the individual VT actions. TerminalCore
owns the DCS payload and tmux control-line state across reads. It consumes
contiguous input up to a notification or reply and lends the payload to the
consumer for that event. Swift parses tmux layouts, serializes capture requests
and holds bounded output for replay. The app does not display tmux windows.
TerminalCore decodes UTF-8 and Base64 without the former C++ codecs. Short
commands can travel together with the ASCII text between them. Normal
OSC/APC payloads borrow the input through their handler call. Swift selects the OSC
command and captures its payload across reads, using inline storage or a bounded
allocation. A complete OSC token consumes its final bytes and terminator in one
call. Swift selects the stream action and validates title and mouse shape payloads.
The production color handler borrows the complete list of decoded requests.
Four requests fit inline. The parser can reuse up to 512 bytes of overflow
storage between commands. It releases larger buffers on reset and all remaining
storage on destruction.
Xterm and Kitty queries, resets and mutations operate on the same live color
state in order. The window forwards color notifications and queues the completed
PTY reply.
The PTY session applies DEC cursor registers, character sets, margins, tabs,
line insertion and deletion, scrolling, repeat and Kitty keyboard state through
TerminalCore. A query copies the completed response into the I/O command before
yielding the grid lock to a full mailbox. A size request is completed by the
worker that owns the PTY geometry. Wheel and queued navigation use the same
viewport operations. The live grid owns mode registers and resets both screen
state and cursor preferences on RIS. Session also revokes the bounded Kitty
clipboard grants on reset. TerminalCore performs display erasure, removes
anchored placements before their history pins and reclaims unused image data.
Session answers ENQ and queues bell, mouse shape, progress and title events
on the same App mailbox as incoming title changes. The main actor checks
both title-report permission and read-only state before publishing a reply.
Session owns the grid lock, render mailbox, command queue and configuration.
The render worker consumes typed scene messages. Native replay uses the same Swift screen transactions as the application.
The Swift writer queues input and resumes partial writes when the
PTY becomes writable. The renderer transfers pane and image data once per frame.
Each pane hands its frame to Swift in one draw call. Swift owns the Metal
buffers, encodes the passes and submits the command buffer. GPU retirement
releases the frame slot asynchronously.
The application test streams a fixed VT fixture through a real PTY and
checks the resulting history after leaving the alternate screen. The CLI
width comparison and standalone parser benchmarks stay in mistty-bench.
The app archive has no benchmark entry point.
Terminal drawing reads the generated Unicode width table.
`Scripts/Build/GenerateTerminalUnicode.swift` consumes the pinned Unicode
Character Database and emits immutable widths, grapheme transitions and
emoji presentation ranges. Native regressions check every scalar against recorded property fingerprints. The independent core probe compiles the production
Swift files with this data and Wuffs using only Xcode tools. It exercises
grid creation, page growth, hyperlink ownership, screen switching, resize,
reset and teardown without starting an application.
The native test runner and the benchmark compile the same Swift sources.
The runner compares 925 captured streams at three input chunk sizes.
It checks cursor position, pending wrap, retained rows, and the exact byte
fingerprints of both complete scrollback and the visible viewport.
AppKit tab creation and window presentation
use a small Objective-C exception catcher so an NSException can be returned to Swift.

## Ownership and lifetime

```mermaid
flowchart TD
    Delegate[AppDelegate] --> App[TerminalRuntime.App]
    Delegate --> Quick[Reusable quick-terminal controller]
    Open[TerminalController.openControllers] --> Controller[Loaded terminal controller]
    Controller --> App
    Quick --> App
    Controller --> Tree[Split tree / SurfaceView]
    Quick --> Tree
    Tree --> Lifecycle[TerminalSession]
    Lifecycle --> Handle[TerminalRuntime.Surface]
    Handle --> Context[SurfaceCallbackContext]
    Handle --> App
    App --> Mail[App event mailbox and session registry]
    App --> Fonts[Shared font grid registry]
    Context --> Host[Typed session host and status]
    Context --> PTY[SessionPTY]
    Context --> Plan[Font plan and active grid]
    Context --> IO[Swift session worker and PTY reader]
    Context --> Channel[SessionGrid, mutex and render mailbox]
    Channel --> Grid[TerminalGrid]
    Context --> Render[PaneDrawing and Swift render worker]
    Render --> Shared[Scene, render state and held snapshots]
    Context --> Search[SessionSearch and TerminalSearchIndex]
```

Solid arrows represent ownership, not callback direction. Surface handles keep
their App alive until the main actor finishes session teardown. Native views and split
trees keep stable session identity across SwiftUI updates and window moves.
Observable presentation values never own the core handle.

`TerminalSession` owns the terminal handle and PTY across temporary AppKit window
attachments. The surface view installs its event monitor while attached to a
window, filters events by that window and removes the monitor on detachment.
Moves and undo retain the same SurfaceView and shell session. Detachment clears
focus and visibility; reattachment updates visibility, display and backing scale.
Final view teardown cancels search, clipboard, observation and timers before
releasing the lifecycle. Closing a split records the old focused view so undo
restores both its session and input focus.

Each scroll wrapper may lay out, scroll or detach only the surface that is still
its document child. A stale SwiftUI wrapper cannot resize or remove a surface
already adopted by another wrapper. Dismantling a wrapper removes observations
and attachment without ending the session retained by the split tree or undo.

Window lookup and window retention are separate responsibilities. Loaded normal
controllers are strongly retained by `openControllers` until window close;
the app delegate separately retains the reusable quick terminal. A weak
surface-owner index must not replace either lifetime mechanism. Moving strong
controller retention under `TerminalRuntime.App` would create a cycle through the
controller and through its surface handles unless explicitly broken.

Each `TerminalRuntime.App` now owns a `WindowRegistry` with weak keys and values. Views
retain only their creating app's index for lookup, including error views whose
core handle could not be created. This does not retain App. No window scan or
native attachment fallback participates in surface-owner lookup. The registry
also keeps a weak set of loaded normal controllers, a weak last-main reference
and app-local cascade state. Normal-window enumeration preserves AppKit ordering
(including inactive tabs), filtered by registered membership. Close removes that
membership immediately, even when undo or queued work still retains a controller;
late focus/cascade callbacks cannot reintroduce a closed window. Closing the last
window clears the placement state. A foreign app's key window or a panel cannot
change it. Normal-window commands, services, intents and palette jumps use this
same app-local registry. The core close-all callback resolves its originating App.

The split tree is authoritative for surface membership. AppKit view/window
attachment can temporarily be absent or stale during moves. Ownership changes
must follow tree edits, and removal by an old owner must not erase a new owner's
registration. An app's index must not resolve another app's surfaces.

Swift dispatches all 14 packaged CLI commands using an exhaustive enum.
The native executable embeds their names, help text and build metadata. The dispatcher reads structured configuration values,
renders templates, lists terminal resources, runs the local SSH client and
manages its per-host terminfo cache. The SSH command passes the embedded
terminfo source to the client. Theme filtering parses each file independently.
Font queries use the same fallback rules as a rendered terminal. The packaged
backend initializes its private I/O on the first configuration request. The
application retains it while session workers can run. Standalone commands
release it at exit. Native PTY children restore the file limit captured at
process startup. The archive no longer stores or forwards that limit.

The command catalog in `Resources/CLI/commands.json` supplies help, command order
and option types to the Swift build tool and manual generator. The Swift tool
combines it with the reflected configuration schema to render shell
completions and editor syntax. Vim file detection, compiler and plugin resources are
installed directly from source.

## Execution and release boundaries

Swift components exchange typed values, references and closures. `Unmanaged` conversions to and from
opaque pointers are confined to the pthread entry point and Core Foundation array
access in the Core Text adapter. `Scripts/check-bridge.py` checks these sites.
Packed page layouts, mapped memory and GPU buffers have their own byte storage.
The renderer borrows typed glyph and background pointers for synchronous upload.
In-flight frames retain the Metal resources needed until completion.

| Boundary | Owner / rule |
| --- | --- |
| Swift UI, window controllers, configuration consumers | MainActor; native actions and most core calls execute here. |
| App wakeup | Producers request a coalesced tick on the main queue. |
| Swift Session | The main actor coordinates pane input, configuration, font changes and worker lifetime. |
| Session worker | A serial Swift queue owns session controls, timers and child exit. PTY output reaches the parser under the SessionGrid lock. |
| Render thread | Consumes mailbox changes and prepares frames; terminal snapshots use the SessionGrid lock. |
| Draw path | May also be entered by the native layer; draw state uses `draw_mutex`. |
| DisplayLink | Signals render work. Stop/join must occur outside `draw_mutex`. |
| GPU | Each in-flight frame owns resources until completion permits reuse. |

The Swift session host owns the workers, child launch plan and initial layout.
The main actor owns the input policy, font lease and `SessionStatus`.
The renderer receives a font grid and initial geometry before its worker
starts. The terminal grid and VT parser retain stable backing storage.
The session initializes the
grid from the effective terminal settings before binding the PTY stream.
Session resizes the PTY before reflow. The parser, reflow, UI reads, search
and rendering share a single SessionGrid lock. A full mailbox releases the
lock while waiting and reacquires it before returning. Accessibility reads and
renderer snapshots register demand so a busy parser can yield. Idle history
compression tries the lock and reschedules if another operation holds it.
Session publishes the new
geometry and optional mode 2048 report only on commit, then queues the
renderer update after unlocking. Allocation failure rolls the PTY back
before a retry. A partial grid mutation or a failed rollback stops the session.
The renderer acquires the Metal device and CPU scene and publishes
the pane reader before the workers start. Partial startup unwinds only the
resources it acquired.
Swift owns the title bytes. A
title query writes the OSC reply directly into its outbound message, including
when the native view has detached. A failed start
and a normal close use the same main-actor cleanup. Cleanup takes the recorded
resources once, cancels queued delivery and closes the render queue to unblock
a pending resize. It stops search, joins both workers and detaches the scene.
Swift discards queued font and style transfers and releases search snapshots.
The grid releases its marked text and held frames. The session releases input gestures while their grid pins are valid
and closes the grid last.

Closing a native presentation cancels pending clipboard requests. Final view
release clears observation and the context’s weak view reference. If the last
surface handle is released off-main, its App and callback context survive
until the main actor finishes teardown. A late clipboard request sees the
missing view and is denied. The native Metal setup receives the NSView separately.

## Configuration and events

Bindings use `ApplicationAction` in the App module. Its associated values
carry window arguments and title strings. A native tab owns one window
controller, so setting either title override updates that controller.
An empty override restores its normal title. OSC titles, directories and
notifications travel in length-delimited byte arrays. The app validates
UTF-8 for display and retains the original title bytes for replies.

Physical keys use the stable protocol order in `PhysicalKey.swift`.
The event retains its Swift string until binding lookup or encoding
borrows UTF-8. A release record deliberately omits text. Hardware code
zero, unknown codes and the App Intents key subset have distinct rules.

`SessionNotices.swift` routes typed events to the main actor. A producer
holds a cancellation token. Cancellation marks the token and wakes
blocked producers under the same mailbox mutex used during enqueue.
`SessionIOCommands.swift` carries navigation, reports, configuration and
writes as associated values. The first 38 bytes fit inline for short
writes. Larger writes share a single immutable allocation. A VT query
creates an owned reply before enqueue can yield the grid lock.

Swift initializes process limits and locale. The App tracks launch readiness
on the main actor. Each Session starts and joins its own I/O and render workers.
Each session copies its key remaps, Option-key setting and close policy when
adopting a configuration. Modifier translation reads the two fixed Swift arrays directly.

App-wide and surface-specific effective configurations are distinct. Conditional
configuration and inherited surface overrides must survive native refactors.
Session copies ENQ bytes, clipboard policy, color reporting, theme, cursor and
palette values into one immutable Swift snapshot before the source generation
can be released. Queued commands retain that snapshot until adoption or discard.
The worker replaces the current snapshot under the grid lock and
writes mode 2031 directly to the writer to avoid waiting on its own queue.
Session copies word boundaries, title and notification policy into Swift values.
App prepares immutable style values from the active Swift configuration. Swift parses the
ordered feature list before queuing a style. A rejected update releases its
storage. On adoption the pane keeps its shaping session if the features still
match. Grid identity independently invalidates cached runs and face attributes.

Swift copies presentation values from the immutable configuration generation.
The application publishes its new generation, then updates each live session
with the effective appearance and inherited overrides for that surface.

`ConfigurationRequest.Input` distinguishes files, stored settings, in-memory
text, built-in defaults and appearance replay. Each case owns its operands.
`ConfigurationStorage` validates both appearances, orders includes, applies
CLI overrides and publishes the resulting generation. Diagnostics retain the
original bytes and their source location. The CLI writes these bytes directly.
The settings editor converts them to text at the display boundary.

`NativeOptions` builds an immutable name index and default scalar words once.
Declaration order determines both storage indices and serialization order.
The schema masks each scalar write to its declared width before decoding
signed integers, IEEE bit patterns, enum origins or optional tags.
Commands, paths, metrics, remaps and quick-terminal sizes use their own
Swift types. The replay journal shares palette colors and masks through
copy-on-write. Inherited font families also share their arrays until mutation.
A failed candidate is released through ARC before publication.

The main actor prepares one immutable render style on demand per handle.
Each pane receives this style and its own mutable scene. A new handle builds
its own style. Session defaults carry palette words, environment variables,
enquiry bytes, directory paths and startup inputs as Swift arrays.
`LaunchCommand` distinguishes an unset command, a shell expression and direct
arguments. Empty arguments and non-UTF-8 bytes survive through preparation.
The process launcher creates the terminated argv and environment blocks.

App builds the root, named tables and sequence children while applying
declarations. The Swift parser owns byte strings and numeric operands. It
stores a canonical spelling alongside each decoded action for menu lookup
and configuration export. Shortcut matching reads the embedded full Unicode
folds. The audit compares the ordered action catalog with the Swift executor.

Each action in a broadcast takes a fresh snapshot of the session registry.
Later actions see new sessions and skip removed ones, even when an earlier
action changed the configuration. The commands belong to the original chain.

`TerminalRuntime.ConfigSnapshot` is an immutable, Sendable copy of native display and window
settings, loaded state and diagnostics. Strings, command-palette entries and colors are owned Swift
values. The snapshot remains usable after the original parser is released.

`TerminalRuntime.Config` remains the observable facade. One stored generation pairs the
handle and snapshot, so replacement publishes both with one state assignment.
Existing property accessors project this snapshot and do not query C. Native App,
window, Surface and glass appearance projections consume an explicit snapshot.
Retaining an old snapshot does not retain the old handle. Unloaded and unfinalized
configurations preserve their existing defaults; system-color fallbacks are
converted to RGB before deriving divider colors.

The configuration update is scoped to the app or an individual surface.
Global callbacks publish the new App configuration before posting the synchronous
notification; listeners reading App and notification payload therefore see the same
generation. Surface callbacks publish only to their owning surface. A local theme,
opacity or title-font override must not overwrite the App snapshot.

The app creates a snapshot from one typed view of the 50 display and window
fields. App projects these values from the effective Swift configuration.
The typed view owns its strings. The snapshot resolves appearance and unloaded defaults.
Optional positions and colors carry presence flags. Native diagnostics read
structured records in batches and format the text in Swift. The command
palette and App Intents share a process-wide Swift catalog of 84 actions.
Creating or cloning a configuration does not copy the catalog.

App owns the configuration replay journal. It retains original argument bytes,
directory expansions, recovery warnings, the initial command boundary and
appearance-specific palettes. Cloning a configuration shares the journal
storage until either copy changes. Recursive includes precede the initial
command even if a later include fails. Reapplying captured settings borrows
the journal for one synchronous parse.

The 91 macOS default shortcut declarations use the regular binding syntax in
`Resources/Config/default-keybindings.conf`. They are decoded at compile time.
Declaration order determines menu shortcuts when actions have multiple bindings.

The standard entry in `Resources/Terminfo/mistty.terminfo` supplies system tic,
SSH installation and the terminal capability replies. SSH sends the source
bytes and uses their hash for its installation cache.

Commands such as clipboard completion require explicit, cancellable delivery.
Observation may coalesce state changes and is not a command queue.

Native features, helpers, AppDelegate and SurfaceView do not import PlatformSupport,
construct C payloads, retain borrowed C pointers or free core allocations. The
files in the four source groups’ `Bridge/` directories adapt system APIs and manage borrowed values. `Scripts/check-bridge.py`, also
run by the scope check, enforces this source boundary.

- `TerminalRuntime.Surface` owns its terminal handle and exposes typed fixed commands,
  font-size changes, scrolling, search, input and display
  updates. Swift executes the fixed commands. The dynamic
  `perform(action:)` entry remains for user-authored keybindings, AppleScript,
  App Intents and the command palette.
- Session owns the gesture anchor and validates its screen generation before use.
  TerminalCore updates tracked endpoints, scrolls during drags and formats
  screen, history and selection data from a single locked view. App publishes
  completed clipboard snapshots after the lock is released. A private file
  export streams each page to a descriptor and keeps the directory only after
  the consumer accepts its path.
- Session maps each pointer event through one published scroll frame and
  replays newer scroll events while holding the grid lock. It resolves Shift
  capture, button actions and hover, then publishes the cell and effective
  modifiers to Renderer. AppKit cursor updates, URL opening, clipboard
  publication and PTY writes run after unlocking.
- Key-table lookup gets first refusal. Session handles unbound keys directly,
  samples keyboard lock, active screen flags and terminal modes together, then
  encodes and sends the packet. Keys preserve unknown hardware codes, repeats,
  consumed modifiers and IME synthetic keycode zero. Key text is borrowed only
  during dispatch. The PTY queue takes ownership of the encoded bytes.
- TerminalCore reads selection, Quick Look words and terminal contents while the
  surface lends its locked grid. Swift snapshots own their text and viewport cell
  ranges. Accessibility snapshots index document-relative UTF-16 ranges and
  reuse immutable text after selection or viewport changes. TerminalCore also
  prepares immutable marked text, clips it
  to the grid and calculates the AppKit candidate rectangle. The renderer retains
  the snapshot while producing a frame.
- `TerminalRuntime.App` owns ticking, focus, configuration and session registration.
  Session copies variable-length notices before enqueueing. App checks the live
  session identity and policy on delivery. Queued wakeups weakly capture App.
  Renderer publishes health and scrollbar updates under a separate lock. A tick
  drains the latest values and leaves the last submitted hit frame available.
- The Swift session reader owns pending OSC 5522 writes. It checks the total
  decoded size, resolves aliases on commit and publishes an owned snapshot
  through the same queue as OSC 52. App checks the session policy on delivery
  and again on approval. A hard reset abandons the upload and invalidates
  outstanding Kitty grants and requests. In mode 5522, a user paste advertises
  types with a one-time password and does not load clipboard contents.
  A confirmation resolves once and uses the approved snapshot of the
  clipboard. No raw request pointer reaches UI code.
- `TerminalRuntime.SurfaceConfiguration` owns the native creation values and confines
  temporary C strings to filesystem and process APIs. SurfaceView receives a typed App.

Swift copies each query directly into the search request queue. Consecutive
pending queries share the last slot. Navigation preserves the order of queries.
A serial utility queue advances the search in bounded steps and batches visible
output changes with a 24 ms one-shot timer. It sleeps when the search is caught up.
Ending a search detaches change producers and synchronously stops callbacks before
the surface releases terminal or renderer state.

TerminalSearchIndex owns each query and a separate history cache for each
screen. It prioritizes visible pages, matches overlapping UTF-8 sequences
with ASCII case folding and stores the first and last cell of every hit.
The search queue reuses only completed history pages, validating address,
serial, dimensions and lookahead against the live chain. Active pages are
recaptured. Navigation uses two tracked pins so selection can follow reflow.
A replacement alternate screen starts with an empty cache and no borrowed pins.

SessionSearch publishes counts directly to the current view on the main actor.
Clearing the query preserves the overlay. Dismissing the overlay also returns
focus to the terminal. The app and the headless Swift runner share the same
worker, request queue, page matcher and snapshot publication. Session supplies
the renderer wakeup. Capture copies UTF-8 and one packed position per byte
into reusable storage under the grid lock. Matching and display updates use
those copies after the lock is released.

Session publishes visible matches and selection together through
`PaneSearchResults`. The next worker or compositor update takes both arrays.
The renderer retains the current Swift snapshot across frames. CPU preparation
borrows its chunks synchronously. Node addresses and serials are identity
tokens. A skipped page still advances the first and last column boundaries.

`PaneMailbox` accepts up to 64 typed commands. The pane worker drains at
most 32 of the commands present at the beginning of a batch. It reschedules
remaining commands after a rejected style change. The registry caches grids through
weak references. The session, queued font changes and live scene each retain
the grid they use. The last reference releases its resources.
Only the Swift worker changes priority, visibility, focus and compression policy.

`PaneUpdateCycle` owns playback deadlines, frame demand and the retry budget.
`SessionGrid` captures the last completed rows before synchronized output.
Each changed row owns its words, resolved style records and grapheme tails.
A screen text revision can advance when a single wide cell is replaced.
On a revision change, the renderer checks otherwise clean rows against those
owned values before reusing them. A changed page position, dirty page or
dirty row always forces a fresh copy.
Snapshots share immutable unchanged rows and retain selection bounds, colors,
cursor state and scroll history by value. Live page access and OSC 8 discovery
end at the grid lock. A held frame can outlive page recycling and screen changes.
Search ranges use page serials and addresses as keys. URL matching uses the
owned text. Rendering compares with the last displayed frame, even when the
parser captured several boundaries between draws.

`TerminalPaneScene` adopts image planes under the grid and draw locks in that
order. It performs shaping and row transactions after releasing the grid lock.
Failed rows retain their old pixels and request a retry. Font cache misses
are checked again under the grid write lock. The scene claims a Metal slot,
synchronizes stale atlases, encodes the passes and publishes scroll hit data.
GPU feedback retires asynchronous slots without taking the draw lock.
Synchronous snapshots return their slots after feedback. The pane closes its
update gate and waits for outstanding work before releasing the pool.

The Swift `TerminalRenderWorker`
owns the joinable pane thread. It coalesces mailbox and timer signals, schedules
idle compression and joins the thread before the surface releases its state.
The window compositor continues to draw on its own thread.

Session cancels event delivery and closes the render mailbox to release
blocked producers. It stops search, joins I/O and rendering, then detaches
the renderer. Session discards pending font changes and clears its active
font reference before closing the terminal grid. Pane teardown
waits for outstanding slots before releasing the frame pool and pipelines. This also covers
startup failure before the render worker starts.

Failed startup uses the same session cleanup as a normal close.
`SessionGrid` protects the terminal, window geometry, output revision and
frame input with one lock. The main actor owns the session status and
takes selection delimiters from the current Swift input policy. Word
queries borrow their contiguous scalar buffer only during the scan.
`SessionWorker` serializes start and stop. `SessionRuntime` owns the PTY,
reader and writer. Configured literal bytes and path names are Swift
arrays. Explicit startup input replaces the configured sources and retains
embedded zero bytes. Preparation rejects zero bytes in paths before
calling open. The writer retains literals across partial writes and reads files
in bounded chunks. Swift removes up to 32 messages from the mailbox per
delivery and yields after 256 KiB of input. One oversized paste stays intact.
Focus, visibility, appearance, geometry reports and queued viewport moves
use the Swift command queue. Selection autoscroll runs on the main actor
every 15 ms while a drag requests it. Release and teardown cancel the task.
The single consumer moves a batch of typed messages out of the ring under
the mutex, then processes and releases the batch outside the critical section.
An `OwnedIOBuffer` retains large immutable payloads. Long unchanged writes
share this owner with the writer until completion or cancellation.
The native PTY probe tracks pending requests and heap bytes in the writer.
Keyboard encoding borrows the committed UTF-8 through a Swift buffer. Short
packets stay inline and longer input grows in owned storage before enqueue.

Session passes argument slices, configuration overrides and the surface
environment directly to Swift. Only the fork helper needs a C declaration.
Swift prepares
shell integration and emits the ordered, null-terminated environment and argument
vectors. The environment is released after fork. Argument and directory storage
remain available for an exit diagnostic.
The worker keeps a child exit available until the app
takes it, including when the app mailbox is full.

Each pane's Swift surface retains its wheel gesture state. TerminalCore routes
wheel input to mouse reports, alternate-screen cursor keys or the history
viewport. A synchronous borrow holds the terminal mutex while reading modes and
applying the corresponding viewport or I/O changes.

SessionKeys holds up to eight active tables, the current sequence, buffered
packets and the last consumed trigger per pane. Probes never pop a one-shot
table. A matched prefix stores the encoding for the modes at key-down. A
failed sequence replays these bytes in order unless an ignore rule applies.
Reload discards pending packets and active tables. Session updates the view
directly and sends ordinary and replayed packets through the same PTY queue.

Renderer highlights links in a frozen viewport. TerminalCore builds a logical
line and byte-to-cell map from live pages for pointer hits. Both paths use the
same URL expression and bounded PCRE2 matching policy in `PointerPattern`.
A soft wrap has no separator. Wide-cell continuations and wrap spacers
contribute no bytes to a link subject. All bytes in a grapheme map to its original cell. ScreenLinkIndex
retains up to 1024 matches, checks document and viewport identity before
reusing their page spans, and invalidates on configuration changes. OSC 8
takes priority while Command is held. App applies UntrustedURL policy to
every OSC 8 target. No secondary opener runs if a target is denied.

## Terminal implementation and regression boundaries

`TerminalGrid` owns the live screens. Native regression suites under
`Tests/TerminalCoreTests` drive the production parser and inspect the
active grid. They share the app's screen layout and allocator. The independent
memory probe builds all of TerminalCore with AddressSanitizer.

TerminalCore computes word, line, full-screen, command-output and semantic
prompt ranges. Tracked pins keep selections attached to page coordinates.
Swift locates positions relative to the viewport, moves or wraps them
across page headers without reading cell mappings, and orders and clips
selection endpoints. Cell dragging uses the same native navigation to wrap
linear selections and clamp rectangular ones at the drag threshold. TerminalCore
also owns the gesture's click count, tracked-anchor validity, drag and
autoscroll state across screen switches. The renderer
projects visible rows from one viewport
coordinate, including when the viewport crosses a page boundary.

TerminalCore clones a range of history into a private page chain, copies the
tracked coordinates that fall within each source slice, and pads a short copy
to the active height. Cloning, splitting, compaction, and growth borrow the
same physical page header and row stores. A failed copy releases its private
pages and drops only the tracked-coordinate mappings published by that attempt.

Swift TerminalCore computes the space occupied by a range of rows, copies
their cells, and transfers styles, combining characters and OSC 8 links into
the destination page. Copying across pages interns a link once and gives
each copied cell a reference. An unsuccessful insertion releases any
provisional string storage. During resize, ScreenReflow writes whole source
pages, including wide-cell boundaries, wrapped lines, managed references and
pin positions. It writes consecutive styled cells as a single span and returns
to the raw page allocator when additional storage is required.
TerminalCore handles both individual scalars and printing runs through one Swift
entry point. The scalar and bulk printers borrow the same Unicode property and boundary
tables. When DEC 2027 is enabled, Swift replays the previous cell's stored
scalars before deciding whether a new scalar joins the cluster or changes
its width. Swift moves the combined cell and its suffix across the margin when
its width changes, including across page boundaries.

## Rendering and change boundaries

The scene lends one array of row descriptors to TerminalRowComposer per
rebuild. The descriptors borrow packed cell words, active styles, graphemes
and highlight ranges for the duration of the call. Swift publishes the primary
font on grid changes and owns the pane's CoreText shaping session.
Renderer resolves row colors, selection, search highlights, symbol widths and
minimum-contrast exceptions in a single Swift pass. It filters each borrowed
shaping run against the visible columns and IME span, preserving multiple glyphs
at one column. It orders underlines, overlines, text and strikes before the
Swift font cache resolves their atlas entries. Swift writes the final Metal
instances into the row and draws marked text using TerminalCore's clipped
column range. The shared grid's Swift glyph table retains atlas coordinates
and bearings for each combination of font, glyph and rendering options.
Swift resolves a painted row in order under one shared read lock. On a miss it
releases the lock for rasterization and reacquires it before consulting the
table again. This preserves cold atlas placement order even when the table
grows. A failed rasterization publishes no entry, so the next request can retry.

Each pane stages changes in one reusable foreground and background row.
A successful commit publishes the new row descriptor and increments its
version. On failure the previous row and its borrowed glyph pointers remain
available. Marked text is part of the same row transaction. A resize allocates
both new planes before replacing the old grid. Swift owns atlas growth and
retry. The remaining vector backend receives a temporary alpha plane and
returns ink bounds and bearings. It has no access to the grid or its atlas.

Terminal semantics, frame preparation, motion geometry and Metal resource
submission remain separate. Animation wakes distinguish draw-only work from
terminal/frame updates and retain deadlines; a Boolean 'animate' flag is not
enough for Kitty animations and cursor movement to coexist. Native window/tab
animations stay in AppKit/SwiftUI.

Each Swift frame slot owns its glyph and background Metal buffers through
TerminalCellUpload. It records the foreground revision, per-row versions,
packed offsets and draw count. The upload copies a row when its content or
packed offset changes. Two fixed,
degenerate cursor slots preserve text offsets while blinking or switching cursor
shape. The same frame slot tracks background rows independently. Versions publish only
after a successful upload; allocation/buffer failures force a complete retry.
Resizing/recreating a frame invalidates its cache, and revision wrap invalidates
all slots. Draw-only frames reuse buffers. Each slot also owns its final,
content and history uniform buffers and its wallpaper and Kitty image instance
buffers. Swift and MSL share the uniform field layout.

TerminalPaneImages holds a CPU capture cache, a completed image snapshot and
the live Metal plane for each session. The parser starts a synchronized-output
interval by capturing the last completed rows and their visible image pixels
under the grid lock. The renderer adopts the corresponding plane under the
draw lock, reusing textures only for matching generations. An allocation failure
while cloning transfers the CPU cache itself. The next synchronized boundary rebuilds the cache
from terminal state. Native replay captures the same CPU image plane.

TerminalImagePlane projects pinned images against the viewport. Virtual images
also depend on screen content. The leftmost column and topmost row of a visible
placeholder give its children an origin, even across placement batches.
TerminalWallpaper loads the configured PNG or JPEG through Wuffs, with limits
of 64 MiB for encoded files and 256 MiB for decoded pixels. A failed decode
keeps the previous image. An explicit reload retries the same path. The frame
slot uploads pending pixels before encoding and holds the texture through
submission.

The frame slot's Swift glyph geometry cache uses row versions, instance ranges
and cell size to refresh the bounds of changed rows. The frame plan selects a
contiguous range of glyph instances for an animated block cursor and clips the
original buffer to the cursor and its trail. Bounds include overhanging glyphs,
padding and scroll offsets. Animated bars and underlines skip the text overlay.
The render pass restores the full scissor before the next unclipped draw.

`TerminalScrollScene.swift` owns the current, history and composition textures
for each pane, scroll sampling and the uniforms from its last presented frame.
Its cache key includes content row revision, image placement revision and
background color. A reversal can freeze the last displayed composite before
drawing the next scroll. Resizing, resource release and GPU failure invalidate
the cache through the native frame path.

GPU and presentation failures share one health result (`Presentation`), with
the frame-slot semaphore released exactly once by the existing completion path.
Opt-in `render-trace = true` writes per-surface timing/count CSVs without terminal
text. Normal launches do not collect timings or write trace files.

`TerminalCursorMotion.swift` owns animation for each pane. Its atomic status
combines the invalidation generation and the request for another frame.
Sampling under the draw mutex produces a submission token. A successful Metal
submission records the sampled center only if the token and generation still
match. Focus, visibility, configuration, size changes and GPU failure invalidate
the next sample. Hiding a blinking cursor preserves the motion timeline.

The cursor solver retargets from the displayed position, bounds
velocity independently on both axes, and varies travel time from 24 to 160 ms.
Repeated input can accelerate the next segment. A glyph shape change interpolates
size and text coverage across 100 ms. The burst envelope can expand the body by
12%, holds over input gaps of up to 120 ms, then releases over 80 ms.
`TerminalCursorTrail.swift` retains up to 32 submitted positions over a 40 ms
window. The last submitted position also bridges a delayed frame. The
trail preserves turns and tapers by arc length. The Metal shader blends these
segments with the cursor body and applies the same coverage when recoloring text.

Swift Renderer also chooses cursor visibility, blink scheduling, colors and
wide-cell coverage. Full-height block, hollow and bar sprites use the adjusted
cursor height and are centered within the terminal cell. Swift draws these
shapes and rectangular text decorations directly into the grayscale atlas.
Dotted and curly underlines share the vector symbols' path rasterizer.

`TerminalFrameScheduler.swift` owns each surface's Kitty animation and blink
deadlines, visibility state, and its Dispatch timer. A window-compositor update
refreshes the deadline directly. The renderer worker applies due events and
submits frames, and display links continue to drive visible motion.

The terminal parser must not depend on native window controllers or Swift
presentation concepts. New product policy belongs in the native app or Surface
coordination layer.

The Swift session worker retains its first failure and wakes the application.
The app delivers that value before any exit notification. SurfaceState can
retain it before AppKit window attachment. SurfaceFaultView explains the
failure and offers a close action. If the view has detached, Swift writes the
failure to the terminal and schedules a frame after releasing the grid lock.
Process exit notices use the scalar writer directly. Command bytes are
validated as UTF-8 and never enter the escape sequence parser.

Shutdown closes the input queue, synchronously stops the session worker and
joins pending PTY operations before the surface releases shared terminal state.

Upstream-derived terminal, font and protocol code retains its attribution.
Import upstream changes by behavior and dependency impact, preserving protocol
tests and the macOS-only build contract. Avoid bulk renames or directory moves
solely to distinguish upstream history from locally maintained code.

Native restoration stores value-only layouts and terminal snapshots; creating a
restored session requires an explicit owning app. The app and standalone tests share Swift declarations in
`Sources/TerminalCore/Values`. `PlatformSupport` exposes shared memory, and
`MisttyGPU` shares Metal shader layouts between Swift and the GPU.
`MisttyRegex` exposes PCRE2 and `MisttyImage` exposes Wuffs. Xcode links
their C objects from `libMisttyNative.a`. It embeds
the two pinned font files and a read-only section containing Unicode properties,
grapheme transitions, emoji ranges and case folds. The Swift generator produces
this section from the pinned Unicode database for both app and tests.

## Historical cutover and checks for the 87 application interfaces

The baseline is the 87 distinct application API names used by Swift in
`Sources` and defined as Zig exports. The two deliveries cover all 87.
Three names in this baseline were present in the source and static archive but
did not appear separately in the ReleaseLocal executable's symbol table.
The permanent inventory in `Scripts/audit-native-migration.py` identifies each
name, its delivery round and its owner. Run it with `--list` to see the evidence
for each entry. The audit also reports new Zig functions and exported data
referenced by Swift. A descriptor that exposes a Zig function pointer still
depends on its implementation. Inspect descriptor fields and their call sites
when signing off each owner. Each capability moves with the state and allocation responsible
for its behavior. Both deliveries build and run an application.

| Delivery | Swift owner and work | Interfaces | Behavioral acceptance |
| --- | --- | ---: | --- |
| 1 | App owns config construction, copying, source precedence, parsing, formatting and diagnostics | 17 | Structured settings, recursive files, CLI overrides, key bindings and effective snapshots agree with the baseline |
| 1 | App owns settings catalog, equality, font access, model loading and returned strings | 5 | Open, edit, save and reload settings, check default font and verify returned values survive destruction of the producer |
| 1 | TerminalCore owns text, selection, accessibility, quick-look word lookup, search and scroll-to-result | 11 | Live PTY search, UTF-16 ranges, wrapped text, compressed history and concurrent snapshot lifetime |
| 1 | Renderer owns compositor state, frame submission, snapshots, tracing, font and resource queries | 9 | Offscreen pixels, multi-pane resize, frame pacing and GPU resource release |
| 2 | App owns CLI dispatch, process startup and application lifecycle, keyboard routing, focus and config updates | 13 | Launch Finder/CLI paths, exit status, global shortcuts, config reload and quit confirmation |
| 2 | Session owns surface creation, inherited configuration, identity and teardown | 9 | Open, split, move and close, including child exit, allocation failure and callbacks during teardown |
| 2 | Session routes keyboard, IME, mouse, wheel, clipboard and commands to TerminalCore and App | 15 | Real PTY input and ordering, IME range/placement, binding precedence and clipboard allow/deny |
| 2 | App and Session apply size, content scale, zoom, appearance, focus, visibility and config to Renderer and TerminalCore | 8 | Resize under load, scale changes, alternate-screen reporting, focus changes and hidden-window redraw |

**Round 1, 87 to 45.** Develop the configuration, terminal and renderer paths
in parallel. Establish one owner for each value, snapshot or buffer passed
between them. Retain the existing App/Session host for this delivery. Bind the
native paths to the real settings, terminal and compositor entry points,
retire the matching Zig definitions and declarations, then build ReleaseLocal.

For Renderer, publish the primary font, scale, compositor format and last
presented frame revision from the owner that changes them. Move tracing and
resource accounting to the font grid, image storage and GPU frame slots. Move
compositor attachment, drawing and snapshot capture together. Attachment must
wait for the previous chain to drain. Snapshot capture waits for its GPU work
and preserves the live presentation revision. Keep frame-slot backpressure,
search-result consumption and update locking in the draw transaction.

**Round 2, 45 to zero.** Build the native Session lifetime first so input,
rendering, process exit and clipboard completions can address the same live
instance. Port the application lifecycle and event routing in parallel against
that contract. Switch startup to the new owners, then remove the retired
entry points. Recheck for new Swift-to-Zig exports and indirect forwarding.
With both artifacts supplied, the audit also counts Swift C entry points
imported by the archive and retained by the executable, grouped by their
native owner. This count describes the reverse boundary. Inspect callbacks
passed through descriptors and code still implemented inside the archive
before removing the link.

The configuration service table, terminal engine constructor and renderer
attachment entry point have been retired alongside the previous four entries.
The app builds, tests and packages without a Zig compiler, Zig source files
or a prebuilt core. `Scripts/build.py native` serializes input preparation and
Xcode. `Scripts/native_inputs.py` verifies the six archives pinned in
`Dependencies/native-dependencies.json` and uses Apple Clang to compile PCRE2
and Wuffs. The Swift generators build Unicode data, settings, help, command
metadata and completions from the pinned data and the three JSON catalogs
in `Resources/Config`, `Resources/Input` and `Resources/CLI`. The installed app reads only
bundled resources. Xcode consumes `native-out` and never reads `zig-out`.

The Swift benchmark executable shares SessionVTStream, TerminalCore,
viewport rows, link scanning and CPU image snapshots with the app. The replay
grid disables file, temporary file and shared memory image sources. It runs
without a child or an application event consumer. The separate Swift corpus
generator shares its CLI parser and seeded random stream with the replay tool.
Neither executable is shipped in the bundle. The native job checks the saved
formatter and generator outputs before packaging.

The native terminal test executable shares the replay grid and production
decoders. It checks UTF-8 and Base64, OSC captures, tmux control messages,
history compression and selection gestures. Session supplies pointer events
to TerminalCore through Swift values. GestureState owns the tracked anchor,
and ScreenGesture resolves the screen and its generation on each event.
The test target also exercises allocation failure and alternate-screen
invalidation without exporting callbacks or gesture state through C.

The terminal job runs the Swift suites with AddressSanitizer, then with
optimization and the exhaustive history codec corpus. The application job
builds the UI, checks session and renderer integration, exercises replay
tools and audits the signed app. Neither job requires a separate core compiler.
Tagged releases require both jobs to pass.

**Product identity.** Mistty.app ships one executable, `mistty`. Production and debug
use `com.cjmvpu.mistty` and `com.cjmvpu.mistty.debug`. Both app and CLI read
`Settings/settings.json` in the respective Application Support directory.
Missing settings select built-in defaults. Explicit command-line files
and user themes are resolved separately.
Shell integration uses `MISTTY_*`, `TERM_PROGRAM=mistty` and `TERM=xterm-mistty`.
The AppleScript suite is Mistty (`Msty`). Compiled scripts require recompilation.

| Owner | Swift production responsibility | Remaining shared inputs and independent checks |
| --- | --- | --- |
| App | Owns configuration generations, themes and launch arguments, shortcut lookup in both directions, and the storage and ordering of chained actions | Swift owns the 174 field definitions, defaults, 91 preset bindings and dynamic action parser. ConfigTests checks defaults, replay and binding ownership against the native catalogs |
| Session | Owns the PTY, grid lock, render mailbox, reporting modes, committed geometry, child exit, fault handling and worker joins | The Swift mailbox stores typed payloads, including inline bytes and owned buffers |
| TerminalCore | Owns grid and parser lifetimes, UTF-8 carry, printable cell writes, CSI edits, mode reports, OSC capture, screen switching and cold-history scanning | Swift replay and the app use the same layouts and Unicode binary |
| Renderer | Owns Metal submission, configured CoreText font faces, glyph atlases and caches, pane row transactions, shared font grids, search snapshots, Kitty image planes, wallpaper and update scheduling | Swift owns the URL grammar, font resources, style compilation and vector masks. Offscreen Metal tests validate glyphs and wallpaper decoding |

To verify the original 87 names, storage table, seven transitional entries and
retired backend operations together, run the audit with `--check-cutover --binary … --archive …`.
Run `python3 Scripts/audit-native-migration.py` with the fresh
executable supplied via `--binary` and select `--gate 1` or `--gate 2`. Supply the linked vendor archive with
`--archive` while used. Inspect the link map and the normal call paths as well
as the name checks. The second gate also checks the application target’s linked
frameworks and archives. The release check validates the PCRE2 and Wuffs object list and rejects reverse imports from native modules.
Compare the release candidate with the frozen baseline
using the terminal replay suite and the behavioral checks for that round.
Run the full core suite, native application tests, and arm64 bundle/signature
checks. Feature work and defect corrections stay within the two deliveries.

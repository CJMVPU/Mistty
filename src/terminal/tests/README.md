# Terminal regression suites

## Native Swift suites

Run `python3 scripts/build.py test-native` from the repository root. Add
`--sanitize` for AddressSanitizer or repeat `--suite NAME` to select suites.
The runner uses the same TerminalCore sources as the app.

- `grid` replays 925 streams from `fixtures/grid.json` at 1, 7 and 4096 bytes
  per read. Every record gives initial and final dimensions and base64 input.
  A null input selects the reproducible 530-line history. Each state stores
  cursor column, row, pending wrap, retained rows, then FNV-1a fingerprints
  of the full and visible unwrapped UTF-8 text. These 1,194 checkpoints were
  captured from the previous interpreter. The suite also checks every Unicode
  code point against the original nine property bits and the native table.
- `images` splits a Kitty upload and placement at every byte boundary, checks
  replies and pixels, and stresses index deletion, animation growth, eviction,
  memory accounting and reset with a pending upload.
- `editing` sends whole and fragmented CJK editing sequences through Session.
  It checks dirty rows, wide cells, protected combining marks, charset shifts,
  cursor locations and pinned history under different scrolling margins.
- `effects` tests every split in a stream containing device queries, a bell,
  metadata, clipboard writes, CJK, emoji and incomplete UTF-8. It checks
  atomic device, keyboard, mode, color and DECRQSS replies.
- `clipboard` checks OSC 52 and OSC 5522 transactions and replies, stream
  errors, aliases, grants, reset and paste framing. OSC 72 is ignored as
  in the macOS app. The previous standalone tool's private drag-and-drop
  server and synchronous clipboard providers are outside the app's scope.
  Only test-native defines CGHOSTTY_TEST_NATIVE to observe queue delivery.
- `export` replays 171 writes from 108 former formatter cases with one-byte
  and 4096-byte reads. The UTF-8 fixtures store small results literally,
  longer results as byte counts and SHA-256 digests, and point maps as
  SHA-256 over little-endian UInt32 column/row pairs. Five cross-page cases
  select from the last row of the first allocation to the first row of the
  next. They compare absolute positions relative to that selection because
  page capacities differ. Explicit splits use page-local positions. A round
  trip feeds the previous export back into a fresh grid before the supplied
  input. Short writes compare the accepted prefix and the committed map.
- `search` runs the session worker, message queue and page index against
  real grids. Cases cover allocation failure, overlapping page boundaries,
  immutable highlight snapshots, compressed scrollback, reflow and shutdown.
- `links` runs the production PCRE2 expression on 85 positive and 11 negative
  inputs. It also checks invalid UTF-8, budgets, OSC 8 precedence, cache limits
  and the viewport byte map across wrapped wide characters.
- `accessibility` compares 1,152 UTF-16 range sets with stored full captures
  from the former reference implementation. Each 4-column, 3-row grid uses
  linear then rectangular selections, first/middle/last starting rows, all
  pairs of columns and both active and top viewport positions. Each record
  starts with visible location and length, then selected location/length pairs.
- `selection` exercises cell thresholds, rectangles, words, lines, shell
  output, scrolling and tracked anchors on a real replay grid.
- `utf8` checks bulk and incremental decoding against standard-library
  replacement semantics, with incomplete tails deferred at read boundaries.
- `base64` checks the image, selection, clipboard and chunk policies.
- `osc` replays 310 captures from the previous parser tests at multiple
  chunk sizes. Each fixture records the selector, decoded fields, action
  and captured bytes including any trailing sentinel. Input is UTF-8 or
  Base64. An offset refers to the input after expanding repeated bytes.
  The fixtures check native dispatch and byte ranges. They do not provide
  a separate metadata parser for unsupported extensions.
- `tmux` checks DCS framing, notifications, layout and pane state.
- `lz4` includes an independent format walker, exact-size checks, corrupted
  blocks and truncated inputs. Set `GHOSTTY_LZ4_SLOW=1` for the full corpus.

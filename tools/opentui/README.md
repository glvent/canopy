# OpenTUI conformance fixtures

Canopy checks interaction, terminal and document behavior against OpenTUI's own conformance vectors. OpenTUI is MIT licensed;
`licenses/opentui-MIT.txt` keeps its notice. The vectors are data from its repository,
<https://github.com/anomalyco/opentui>, pinned to commit
`c958ac51041445e0ba03ddfa9487d48846f948a5`. Canopy tests consume checked-in JSON and require no OpenTUI checkout.

| Fixture in `tests/fixtures/opentui/` | OpenTUI source | Cases | Canopy test |
|---|---|---|---|
| `markdown.json` | `packages/core/src/renderables/markdown.conformance.json` | 870 | `tests/content/test_markdown.nim` |
| `markdown_tasks.json` | `packages/core/src/renderables/markdown-task-markers.conformance.json` | 7 | `tests/content/test_markdown.nim` |
| `markdown_blocks.json` | `packages/core/src/tests/markdown-block-rows.conformance.json` | 1 | `tests/content/test_markdown.nim` |
| `diff.json` | `packages/core/src/renderables/diff.conformance.json` | 15 | `tests/content/test_diff_table.nim` |
| `editor_controls.json` | `packages/core/src/renderables/editor-controls.conformance.json` | 10 | `tests/content/test_editor_view.nim` |
| `input_max_length.json` | `packages/core/src/renderables/input-max-length.conformance.json` | 14 | `tests/content/test_editor_view.nim` |
| `qr.json` | `packages/qrcode/src/lib/qrcode.ts` | 9 | `tests/content/test_qrcode.nim` |
| `interaction_machines.json` | `packages/core/src/tests/fixtures/interaction-machines.json` | 3 | ScrollBox and selection tests |
| `select.json` | `packages/native/src/tests/fixtures/text-corpus.json` | 10 | Selection tests |
| `terminal_replies.json` | `packages/native/src/tests/fixtures/terminal-replies.json` | 209 | `tests/runtime/test_protocols.nim` |
| `stdin_parser.json` | `packages/core/src/lib/stdin-parser.conformance.json` | 663 | `tests/runtime/test_opentui_parser.nim` |
| `paste.json` | `packages/core/src/renderables/paste.conformance.json` | 18 | `tests/interaction/test_opentui_paste.nim` |
| `theme_mode.json` | `packages/core/src/theme-mode.conformance.json` | 11 | `tests/runtime/test_terminal_state.nim` |
| `animation_tick.json` | `packages/core/src/tests/animation-tick.conformance.json` | 15 | `tests/animation/test_opentui_tick.nim` |

## Regenerating

```sh
git clone https://github.com/anomalyco/opentui && git -C opentui checkout c958ac51041445e0ba03ddfa9487d48846f948a5
nim r tools/opentui/import.nim opentui
```

The importer refuses a checkout at any other commit. It rewrites each row as a schema-v1 case
(`kind`, `name`, `input`, `expected`, and `issue` where OpenTUI names one) and writes bytes as
lowercase hex, so the fixtures are plain ASCII. To move the pin, change `PinnedCommit` in
`import.nim`, run it, and update this file and the counts the tests assert.

## Parser rows

Each row runs twice: with every step fed whole, and one byte at a time. A `null` step is the
Escape timeout (`InputParser.timeout`). 621 of the 663 rows decode as OpenTUI does. The other 42
differ on purpose and are listed by name in the test, which fails when a listed row starts to
match:

| Rows | Difference |
|---|---|
| 3 | `^J` is Enter in Canopy. OpenTUI names it `linefeed`. |
| 3 | `ESC` then a capital letter is Alt+Shift+letter. OpenTUI reads `ESC F` and `ESC B` as word motion, and a paused `ESC O` as a cut-off SS3. |
| 12 | `KeyCode` has no lock, media, modifier or Clear key. These arrive as `Unsupported` events with their bytes. |
| 21 | A Kitty keypad key decodes as the key it stands for. `KeyCode` has no keypad variants. |
| 2 | `CSI 29 ~` is F16, its VT220 meaning. OpenTUI names it `menu`. |
| 1 | `MouseButton` has no numbered extra buttons; they are `MouseButton.Other`. |

## Paste rows

Two Canopy settings differ from OpenTUI's defaults, and the test accounts for both: an editor
expands a tab to `tabWidth` spaces, and a single-line editor drops line breaks only under
`NewlinePolicy.Strip`.

## Theme rows

A background of red, green and blue bytes is light when `299r + 587g + 114b > 128000`, and dark
otherwise. `themeModeOf` in `canopy/runtime/terminal/state` is that rule.

## Tick rows

`Ticks` in `canopy/ui/timers` follows OpenTUI's `onAnimationTick` scheduler
(`packages/rust/crates/opentui/src/app/tick.rs`): the fastest rate wakes the loop at its own due
times, and slower rates tick on the wake nearest theirs. All 14 schedules match, and the last case bounds the wakes a schedule may use.

The terminal test feeds every reply stream through the incremental parser. It compares all 366
expectations for terminal identity, modes, graphics, colors, clipboard support,
notifications, width methods and program status. The unchanged cases ignore the
separate default background field that Canopy records from OSC 11.

The importer also converts the selection and scroll machines from
packages/core/src/tests/fixtures/interaction-machines.json. The scroll test walks every
legal four-operation path on both axes. A range of one cell keeps following at next layout.

select.json extracts all ten selection checks from six of the 437 rows of
packages/native/src/tests/fixtures/text-corpus.json. One deliberately wrong expectation
checks the harness. Two wcwidth-only examples use Canopy's grapheme widths. The selection
machine runs every legal depth-four path.

Markdown includes all 870 inputs, published frames and seven task marker cases. The spec
license and attribution live next to the fixtures. Run python3 tools/opentui/entities.py
to regenerate the HTML5 reference table from Python's standard library.
Diff tests cover all 15 first-file and hunk-boundary vectors including five known upstream defects.
The editor fixtures contain 10 application-control cases and 14 UTF-16 limit cases.

Use python3 tools/opentui/qr_tables.py build/opentui-reference for the block
tables and Python Shift JIS lookup. Run bun tools/opentui/qr_vectors.ts to
generate the nine complete matrices. Kanji optimization is enabled in both
encoders. Tests also check numeric, alphanumeric and Kanji bit streams,
ECI boundaries, Reed-Solomon codewords and maximum capacity.
Run python3 tools/opentui/matrices.py to extract the 14 row-major RGBA presets.

The Markdown block-row case checks the committed prefix and all six top-level
row ranges. Tests also compare all 159 published frames across 110 documents.

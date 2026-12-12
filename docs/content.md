# Content and presentation modules

## Markdown

Import `canopy/ui/widgets/markdown` and call `initMarkdown(streaming = true)`. Append chunks, then call finish. Use `lines(width)` for layout and `targetAt(x, y, width)` for links. A blank line seals preceding blocks outside a fence. A trailing list stays pending while it can still grow.

Tests compare 159 terminal frames from 110 documents, seven task cases and fresh parsing against streaming for 870 inputs. HTML equivalence is unverified.

## Syntax highlighting

Import `canopy/ui/widgets/code` and gutter. Set `code.gutter` to `initLineNumbers()` and choose `CodeWrap.Char` or `CodeWrap.Word`. The Highlighter callback returns half-open byte ranges. Assign the same callback to `Markdown.highlighter` for fences.

The companion package under tools/grammars prepares 14 languages from pinned revisions. The query evaluator supports common equality, membership and anchored character tests. It does not implement arbitrary regular expressions or local binding analysis.

## Diff and TextTable

Use `initDiff(patch)` or `diffTexts(before, after, split = true)`. Set concealed to signed row indices. Import `canopy/ui/widgets/texttable` for initTextTable. Set selected to a logical cell rectangle and call tsv to copy.

The parser displays the first patch. Myers bounds trace memory by rejecting edit distances over 4096. Intraline emphasis covers the changed middle between equal prefix and suffix graphemes.

## Editor annotations

Use `addExtmark` on a `TextAreaState` editor with half-open byte offsets. Set `TextArea.gutter`, highlighter, language and detectLinks as needed. Pass `maxUtf16` to initEditor or use `setMaxUtf16` when changing it. The separate `insertLiteral` path preserves application-supplied controls. Paste still uses `insertText`.

Virtual text overlays existing cells and never changes document offsets. Replacing the full document clears extmarks. The UTF-16 limit is independent of maxGraphemes.

## Flexbox

Create `initFlexTree(root)`, add children by parent index and call `layout(area)`. Node zero fills the supplied area. Use cells or percent for lengths. Pass `measured(widget)` to a leaf, and a revision if caching measured content. Import `canopy/ui/interaction/layers` for stable paint and hit order.

Twenty pinned Yoga cases cover flat flex, distribution and alignment. The solver does not infer all intrinsic sizes of nested containers. Scroll overflow preserves child geometry for a caller-owned viewport.

## Small widgets

Open Lab with 9 in the showcase. Left and Right cycle the samples. Import `canopy/ui/widgets/qrcode` for `encodeQr`, `halfBlocks` and svg. Use BigText with the original `pixelFont`, `jsonFont` or `figletFont`. Slider and TabSelect are separate control imports.

The FIGlet reader loads the 95 printable ASCII glyphs at full width. QR supports numeric, alphanumeric, UTF-8 byte and Shift JIS Kanji encoding with ECI. It does not implement structured append or FNC1.

## Buffer effects

Import `canopy/ui/effects/index` and apply an Effect after drawing, before frame diffing. Supply `app.now` minus the start time and the reduced-motion preference. The Lab display sample uses RainbowText and Clouds. The slider sets their strength.

The matrix input is RGBA. Terminal colors are opaque RGB, so the output alpha is only available from transform. The animated filters are native Canopy interpretations. Numerical equivalence to every upstream filter is unverified.

### Streaming into scrollback

Create one ScrollbackSurface per document and keep the width fixed. After each
append, call `surface.commit(terminal, document, width)` with a split-footer
terminal. It queues only the stable prefix. Call finish and commit once more to
flush the remaining rows. `blockRows(width)` exposes half-open visual ranges for
each top-level block. A list counts as one block.

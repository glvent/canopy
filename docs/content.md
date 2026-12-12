# Content and presentation modules

## Markdown

Import canopy/ui/widgets/markdown and call initMarkdown(streaming = true). Append chunks, then call finish. Use lines(width) for layout and targetAt(x, y, width) for links. A blank line outside a fence commits the preceding blocks.

Tests compare 110 final terminal frames, seven task cases and fresh parsing against streaming for 870 inputs. HTML equivalence and intermediate frames are not verified.

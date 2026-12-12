# Interaction, content and presentation validation

The implementation covers steps 15 through 26 of the earlier Canopy roadmap
spanning steps 12 through 39. The requested standalone planning file was absent
from the checkout. These results describe the local implementation. They do
not establish equivalence to a subsequent revision of the plan.

## Local gates

The development host ran macOS on arm64 with Nim 2.2.10. The baseline for the
stack was `8adcf31` on the recording branch. The commands below run at the
repository root.

- `nim r tools/tester.nim` and `nim r --mm:arc tools/tester.nim` each passed 71 test files
  with 512 successful unittest entries and no compiler warnings.
- `nimble examples` builds Agent, components, hello and the showcase.
- `nimble docs` generated the API without warnings. All local HTML links in the API index resolved.
- `nim r tools/ext_build.nim` and its ARC variant both built the C smoke module and tree-sitter.
- `nimble check` validates the package. The package smoke program ran after
  installing to an isolated directory with parent, user and project configuration
  disabled. It exercises the installed opt-in modules.
- The [grammar package](../../tools/grammars/README.md) built all 14 languages
  at ABI 15. The smoke program ran against local sources with ORC and against
  the installed packages with ARC. It checks an incremental JSON append and a
  Markdown fence that injects JSON.
- `nim check` passed for Agent and the showcase targeting Windows amd64 and
  Linux amd64. These checks do not compile the platform C or run a terminal.
- [Release-mode workloads](../../benchmarks/README.md#content-and-presentation-workloads)
  cover scroll, Markdown, code, diff, flexbox, QR and effects.

## Behavior checks

| Area | Evidence |
|---|---|
| Protocols | All 209 terminal reply cases and 366 expectations, 11 theme cases and NIST SHA-256 vectors |
| Interaction | Prefix timers, handlers and focus scopes, scroll and selection machines, ten text ranges from six corpus rows |
| Markdown | 870 streaming and fresh parses, 159 frames from 110 documents, seven task marker cases and the six-block scrollback case |
| Diffs and editing | 15 first-file patches, 10 control-character cases and 14 UTF-16 limit cases |
| Layout | 20 Yoga gentest cases, shared-edge rounding, measured lists, clipping and overlay order |
| QR | Nine complete reference matrices, ISO bit and codeword examples, all masks and numeric capacity boundaries through version 40 |
| Effects | Channel masks, wide glyphs, links, saturation endpoints and deterministic reduced motion |

The [OpenTUI importer](../../tools/opentui/README.md) and [Yoga generator](../../tools/flex/README.md)
describe fixture provenance. The data files are test inputs only.

## Terminal verification

All 30 cases in `scripts/agent.sh test` passed in 49.8 seconds, including split mode,
scroll-region restoration and permission previews. Interactive tui-test sessions also exercised a split Agent permission
dialog, showcase keyboard prefixes and the Lab page. The Lab session visited
all four tabs, changed the slider from 65% to 70%, and exited with the cursor
visible, alternate screen off and mouse mode disabled. A visual check caught a
QR panel two cells too narrow. The harness now verifies that it draws modules.

## Remaining validation

Native Windows and Linux execution, Nim 2.2.0, live system clipboard integration
and the hosted CI matrix remain unverified. No release was published. See
[API gaps](../planning/api-gaps.md) for the scope of the Markdown parser,
tree-sitter predicates, layout solver and other supported subsets.

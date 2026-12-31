# Canopy

Canopy is a native Nim immediate-mode terminal UI library. Its core follows Ratatui 0.30.2 cell
for cell, checked against fixtures generated from the Rust crate, and it adds an animation
toolkit, an interaction layer and modern terminal features on top. Version 0.2.0 declares stable
parity with Ratatui 0.30.2 for the audited API; the [parity record](docs/parity.md) lists the
evidence and its limits.

![The hello example: a rounded box saying "Hello from Canopy" above a gauge at 60%](docs/images/hello.svg)

## Quick start

Canopy needs Nim 2.2.0 or newer and a C compiler. Runtime and normal tests need Nim only; Rust
is used solely to regenerate the pinned compatibility fixtures. The core is Nim only; `canopy/ext/*`
modules compile bundled C, and only when an application imports one.

```sh
nimble install
nim r examples/hello.nim
```

[`examples/hello.nim`](examples/hello.nim) draws the screen above and follows the arrow keys:

```nim
import canopy
import canopy/runtime/terminal/input

var percent = 40
withTerminal(terminal, initAnsiBackend()):
  withInput(events, initInput(rawMode = false)):
    while true:
      discard terminal.draw(proc(frame: var Frame) =
        let rows = vertical([length(4), length(3), fill()]).split(frame.area)
        let greeting = initText([
          initLine([initSpan("Hello from "), "Canopy".green().bold(), initSpan(" 🌿")]),
          initLine("Left and Right change the gauge. q quits.".dim())])
        frame.renderWidget(initParagraph(greeting).centered()
          .withBlock(borderedBlock().withTitle(" hello ").withBorderType(BorderType.Rounded)), rows[0])
        frame.renderWidget(initGauge().withPercent(percent).withGaugeStyle(initStyle().cyan())
          .withBlock(borderedBlock().withTitle(" progress ").withBorderType(BorderType.Rounded)), rows[1]))
      let event = events.read()
      if event.kind != EventKind.Key or not event.isPress: continue
      case event.key.code
      of KeyCode.Left: percent = max(0, percent - 10)
      of KeyCode.Right: percent = min(100, percent + 10)
      of KeyCode.Escape: break
      else:
        if event.key.text == "q": break
```

Each `draw` renders the whole UI; Canopy sends only the changed cells. `withTerminal` and
`withInput` restore the terminal on exit, including on exceptions. The application owns the
event loop, and the library installs no threads, timers or signal handlers unless asked; the
opt-in `App` in `canopy/ui/app` merges animation and application deadlines into one poll.

## Features

- **Ratatui's widgets and layout**: Block, Paragraph, List, Table, Tabs, Gauge, LineGauge,
  Sparkline, BarChart, Chart, Canvas, Calendar and Scrollbar, the Cassowary layout solver with
  every constraint and flex mode, and inline, fixed and fullscreen viewports. Checked-in
  fixtures from the Rust crate cover cells, styles, diffs and layouts.
- **Unicode 17**: native grapheme segmentation and display widths, tested against every
  official grapheme case.
- **Terminal backends** for POSIX and Windows consoles, and a `TestBackend` for deterministic
  tests. Synchronized output, cursor shapes, window titles, OSC 52 clipboard requests and writes, OSC 8
  hyperlinks, curly and dotted underlines, and Kitty graphics builders are all opt-in.
- **Input** decoding for keys, mouse, paste, focus and resize, with the Kitty keyboard
  protocol, a capability query, a `Waker` for background threads and an opt-in SIGWINCH
  handler.
- **Animation** (`canopy/ui/animation/index`): typed tweens, easing, timelines, springs,
  spinners, buffer transitions and shared reduced motion. See [animation](docs/animation.md).
- **Interaction** (`canopy/ui/controls/index`): focus, hover, keymaps, text inputs and text
  areas with soft wrap, forms, a command palette, a tree, dialogs, checkboxes, radio groups,
  menus, selects, split panes, scroll boxes, key sequences and toasts. See
  [interaction](docs/interaction.md).
- **Documents and layout** include streaming Markdown, syntax highlighting,
  unified and split diffs, wrapped tables, editor annotations and flex trees.
  [Content modules](docs/content.md) also cover big text, QR codes and color effects.
  Tree-sitter users can prepare the [companion grammars](tools/grammars/README.md)
  and import only the languages their app uses.

## More

`import canopy` provides rendering, geometry, styles, text, buffers, widgets, terminal management
and backends. Import `canopy/runtime/terminal/input` for input. Layout caches, terminal palettes and hyperlink URLs are thread-local.
Optional output capture redirects stdout and stderr for the entire process. Focused imports such as
`canopy/core/layout/index` and `canopy/core/rendering/buffer` are supported.

- Start with the [usage guide](docs/guide.md) and the [Ratatui migration guide](docs/migration.md).
  The docs workflow publishes the [API documentation](https://glvent.github.io/canopy/) from
  `main`, so it also covers unreleased changes; `nimble docs` builds it locally under
  `build/docs`.
- `nim r examples/showcase/showcase.nim`, in a terminal of at least 80×24, tours every widget,
  style, layout, animation, input and control. `scripts/agent.sh` runs Canopy Agent, a scripted
  coding-agent harness built with Canopy, and `scripts/agent.sh test` drives it through every UI
  path in a pseudo-terminal. The showcase Recorder page and `scripts/agent.sh --record FILE`
  record a session as an asciicast or SVG. Use `scripts/agent.sh --split` to keep finished
  turns in terminal scrollback. In the showcase, press **9** for the Lab and use Left
  and Right to switch samples. A 100 × 32 terminal fits the complete QR sample.
- `nimble test` runs the tests, `nimble examples` compiles the examples, and `nimble bench` runs
  the recorded benchmark workloads.
- [CHANGELOG](CHANGELOG.md), [milestones](docs/planning/milestones.md),
  [shared interfaces](docs/interfaces.md), [reference generation](docs/reference.md),
  [upstream inventory](docs/planning/upstream-inventory.md) and
  [validation record](docs/validation/README.md).

Canopy is MIT licensed. Ported algorithms and data retain their upstream notices under
`licenses/`; Nimble installations include `canopy/THIRD_PARTY_NOTICES.txt`.

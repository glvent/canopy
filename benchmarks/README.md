# Native workloads

Run from the repository root. Benchmarks use only Canopy and Nim's standard
library; no Rust executable, network, or terminal interaction is needed.

```sh
nim c -d:release --mm:arc --path:src --nimcache:build/nimcache/bench-arc --out:build/benchmarks-arc benchmarks/benchmarks.nim
build/benchmarks-arc 1
nim c -d:release --mm:orc --path:src --nimcache:build/nimcache/bench-orc --out:build/benchmarks-orc benchmarks/benchmarks.nim
build/benchmarks-orc 1
```

The optional positional argument (1–100, default 1) multiplies every iteration
count. Each run reports its actual memory manager, Nim version, platform, seed,
elapsed wall-clock milliseconds, microseconds per iteration, and checksum.
Deterministic data uses an explicit 32-bit LCG seeded with 302. Dataset creation
is outside the timed sections. Rendering workloads include buffer reset.

Workloads:

- Layout: the same eight mixed constraints, nonzero origin, spacing, and Start
  flex. The uncached workload disables the layout cache. The cached workload
  restores the default capacity and populates the entry before measurement.
- Paragraph: wrap 1,500 mixed ASCII/Unicode words into 100×40, varying scroll
  position over 20 offsets.
- Table: 10,000 rows × 6 columns, rendered into a 160×50 viewport; selection
  advances through the data. This measures viewport rendering and selection
  bookkeeping, not displaying all 10,000 rows simultaneously.
- Text writes: `setStringn` fills 160×50 with mixed ASCII/Unicode text, once with an opaque
  style and once with a translucent background that blends every cell.
- Buffer diff: 240×80 cells, 5% with changed symbols/colors; each iteration
  constructs and counts the resulting update sequence.
- Frames: whole `Terminal.draw` calls against `TestBackend` at 120×40 and
  240×80 (buffer reset, callback, diff, backend draw and flush, buffer swap).
  The callbacks draw nothing, a wrapped paragraph in a bordered block, a full
  screen of text that never changes, and that screen with 5% of cells changed
  each frame. The backend's history is cleared every iteration so it does not
  grow. One more workload runs the 5% frame through `AnsiBackend` (TrueColor,
  synchronized output) writing to a temporary file.

Single local samples on 2026-09-05: Apple M4, arm64, 16 GiB RAM, macOS 27.0
(26A5421a), Nim 2.2.10 (`bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef`), release C
backend, scale 1. Builds used separate ARC/ORC outputs. These are uncontrolled
workstation measurements with no statistical or cross-library performance
claim.

| Workload | Iterations | ARC elapsed ms | ORC elapsed ms |
|---|---:|---:|---:|
| Layout uncached | 1,000 | 776.796 | 777.826 |
| Layout cached | 100,000 | 49.967 | 52.623 |
| Paragraph wrap | 100 | 404.613 | 454.254 |
| Table render | 200 | 212.639 | 230.796 |
| Buffer diff | 1,000 | 2,991.064 | 3,106.164 |

Both runs produced `checksum=90160057`. ARC validation explicitly skipped
parent/project Nim configuration files, then selected `--mm:arc`; this caught
and led to removal of an earlier configuration that forced ORC. Current project
configuration respects the memory-manager command-line option.

### Frame cost

Recorded on 2026-12-02 on the same Apple M4 machine, Nim 2.2.10, release build, `--mm:orc`,
scale 1. Each value is the mean of three runs. "Before" was measured ahead of the frame-cost
work, with a spread under 5%; "After" includes cached cell widths, in-place diffing, buffer
swaps, the sequence-based layout solver and the allocation-free text path, with a spread up to
25% on a busier machine. Both full runs printed `checksum=90445756`.

| Workload | Before µs | After µs |
|---|---:|---:|
| Layout uncached (8 constraints) | 388.8 | 86.8 |
| Layout cached (8 constraints) | 0.24 | 0.13 |
| Paragraph wrap | 2,084.3 | 669.1 |
| Table render | 543.3 | 328.8 |
| Buffer diff (240×80, 5% changed) | 1,473.2 | 180.9 |
| Frame empty, 120×40 | 308.0 | 46.2 |
| Frame static paragraph, 120×40 | 755.4 | 300.2 |
| Frame unchanged full text, 120×40 | 831.8 | 107.8 |
| Frame 5% changed, 120×40 | 891.7 | 123.5 |
| Frame empty, 240×80 | 1,227.9 | 206.8 |
| Frame static paragraph, 240×80 | 1,929.5 | 685.2 |
| Frame unchanged full text, 240×80 | 3,319.6 | 372.7 |
| Frame 5% changed, 240×80 | 3,528.8 | 487.2 |
| ANSI frame 5% changed, 240×80 | 3,785.7 | 640.7 |

### Text writes

`setStringn` over a 160×50 buffer, opaque and with a translucent background. Recorded on
2026-12-07 on the same machine, Nim 2.2.10, release build, `--mm:orc`, scale 1, best of five
runs. "Before" is the commit ahead of style alpha, which has no translucent path.

| Workload | Before µs | After µs |
|---|---:|---:|
| `setStringn` opaque, 160×50 | 251.5 | 242.5 |
| `setStringn` translucent, 160×50 | n/a | 355.9 |

The opaque difference is inside the run-to-run spread: a style without alpha takes one extra
branch per cell.

The noninteractive gallery example, since replaced by the interactive
`examples/showcase/`, rendered through `Terminal[TestBackend]` and printed a
120×47 screen as plain text. It demonstrated Block, Clear, Fill, Paragraph, List, Table, Tabs, Gauge,
LineGauge, Sparkline, Scrollbar, BarChart, Monthly, Canvas, Chart, RatatuiLogo,
and RatatuiMascot. Calendar date and all data are fixed. Colors remain in the
TestBackend buffer; plain output showed symbols only. Wide-character
continuations were omitted when printing. The ARC and ORC runs produced
identical 47-line, 10,186-byte UTF-8 output.
## Animation workloads

`nimble bench` also runs `animation_benchmarks.nim`: 1,000 active tweens and
80×24 Unicode fade/slide/wipe/dissolve regions. Separate ARC/ORC measurements,
checksums and timing boundaries are in [animation validation](../docs/validation/animation.md).

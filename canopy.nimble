version = "0.2.0"
author = "Canopy contributors"
description = "Native Nim immediate-mode terminal UI library"
license = "MIT"
srcDir = "src"
# `c` and `h` ship the sources under src/canopy/vendor, which only canopy/ext modules compile.
installExt = @["nim", "txt", "c", "h"]
requires "nim >= 2.2.0"

task test, "Run native Nim tests (no Rust required)":
  exec "nim r --path:src tools/tester.nim"

task examples, "Compile all examples":
  exec "nim r --path:src tools/tester.nim examples"

task bench, "Run native benchmarks":
  exec "nim c -r -d:release --path:src --out:build/benchmarks benchmarks/benchmarks.nim"
  exec "nim c -r -d:release --path:src --out:build/animation_benchmarks benchmarks/animation_benchmarks.nim"
  exec "nim c -r -d:release --path:src --out:build/interaction_benchmarks benchmarks/interaction_benchmarks.nim"
  exec "nim c -r -d:release --path:src --out:build/content_benchmarks benchmarks/content_benchmarks.nim"

task docs, "Generate API documentation into build/docs":
  # One tree rooted at src, so each module has one page and theindex.html covers all of them.
  # Documentation warnings, such as a broken link, fail the build.
  var flags = "--index:on --path:src --outdir:build/docs --docRoot:\"" & thisDir() & "/src\""
  for warning in ["AmbiguousLink", "BrokenLink", "LanguageXNotSupported", "FieldXNotSupported",
      "UnusedImportdoc", "CommentXIgnored", "warnRstStyle"]:
    flags.add " --warningAsError:" & warning & ":on"
  rmDir "build/docs"
  for project in ["src/canopy.nim", "src/canopy/ui/animation/index.nim",
      "src/canopy/ui/controls/index.nim"]:
    exec "nim doc --project " & flags & " " & project
  # Opt-in modules that `import canopy` does not reach.
  for module in ["runtime/terminal/input", "runtime/terminal/parser", "runtime/terminal/events",
      "runtime/terminal/capabilities", "runtime/terminal/graphics", "runtime/terminal/waker",
      "ui/interaction/selection", "ui/interaction/clipboard", "runtime/terminal/capture", "runtime/terminal/scripted", "runtime/terminal/state", "runtime/backends/sink", "runtime/backends/recording", "ui/app",
      "ui/timers", "ui/widgets/image", "ui/widgets/markdown", "ui/widgets/code", "ui/widgets/gutter", "ext/treesitter/treesitter", "ui/widgets/diff", "ui/widgets/texttable", "core/layout/flex", "ui/interaction/layers", "ui/widgets/qrcode", "ui/widgets/bigtext", "ui/controls/slider", "ui/controls/tabselect", "ui/effects/index", "ext/smoke/smoke"]:
    exec "nim doc " & flags & " src/canopy/" & module & ".nim"
  exec "nim buildIndex -o:build/docs/theindex.html build/docs"
  cpFile "docs/api-index.html", "build/docs/index.html"

## Builds every `canopy/ext` module, so each platform's C compiler sees the bundled C.
##
## Usage: `nim r tools/ext_build.nim`. Each module under src/canopy/ext/<feature>/ is compiled
## and linked on its own, with warnings from the C compiler shown. CI runs this on Linux, macOS
## and Windows with the oldest and newest supported Nim.
import std/[algorithm, os, osproc, strutils]

var modules: seq[string]
for dir in walkDirs("src/canopy/ext/*"):
  for file in walkFiles(dir / "*.nim"): modules.add file
modules.sort()
if modules.len == 0: quit("No ext modules found", 1)

let manager = if defined(gcArc): "arc" else: "orc"
let outputDir = "build" / ("ext-" & NimVersion & "-" & manager)
createDir(outputDir)
echo "Nim ", NimVersion, " / ", manager
for file in modules:
  let name = file.splitFile.dir.extractFilename & "_" & file.splitFile.name
  let command = "nim c --path:src --hints:off --mm:" & manager &
    " --nimcache:" & quoteShell(outputDir / "nimcache" / name) &
    " --out:" & quoteShell(outputDir / name) & " " & quoteShell(file.replace('\\', '/'))
  echo command
  if execCmd(command) != 0: quit(1)
echo modules.len, " ext module(s) built"

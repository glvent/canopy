## Portable Nim-only test/example runner; Rust fixture generation is separate.
##
## Usage: `nim r tools/tester.nim [examples] [path-prefix...]`. Files compile in
## parallel; test binaries then run one after another, in sorted order, because
## the PTY tests must not overlap.
import std/[os, osproc, strutils, algorithm]

var arguments = commandLineParams()
let examples = arguments.len > 0 and arguments[0] == "examples"
if examples: arguments.delete(0)
let folder = if examples: "examples" else: "tests"
var filters: seq[string]
for argument in arguments:
  filters.add(argument.replace('\\', '/').strip(leading = false, chars = {'/'}))

proc selected(file: string): bool =
  if filters.len == 0: return true
  let path = file.replace('\\', '/')
  for filter in filters:
    if path == filter or path.startsWith(filter & "/"): return true

var files: seq[string]
if examples:
  # Single-file examples, plus multi-module examples whose entry file is named after its folder.
  for file in walkFiles(folder / "*.nim"): files.add(file)
  for dir in walkDirs(folder / "*"):
    let entry = dir / extractFilename(dir) & ".nim"
    if fileExists(entry): files.add(entry)
else:
  for file in walkDirRec(folder):
    let name = extractFilename(file)
    if name.startsWith("test_") and name.endsWith(".nim"): files.add(file)
files.sort()
var names: seq[string]
for file in files:
  let name = splitFile(file).name
  if name in names: quit("Duplicate test name: " & name, 1)
  names.add(name)
var chosen: seq[string]
for file in files:
  if selected(file): chosen.add(file)
if chosen.len == 0: quit("No " & folder & " found", 1)

let manager = if defined(gcArc): "arc" else: "orc"
let outputDir = "build" / (NimVersion & "-" & manager)
createDir(outputDir / "logs")
echo "Nim ", NimVersion, " / ", manager

var commands, logs: seq[string]
for file in chosen:
  let name = splitFile(file).name
  let log = outputDir / "logs" / name & ".log"
  commands.add("nim c --path:src --hints:off --mm:" & manager &
    " --nimcache:" & quoteShell(outputDir / "nimcache" / name) &
    " --out:" & quoteShell(outputDir / name) & " " & quoteShell(file))
  logs.add(log)

var exitCodes = newSeq[int](chosen.len)
var redirected: seq[string]
for i, command in commands:
  let line = command & " > " & quoteShell(logs[i]) & " 2>&1"
  # poEvalCommand starts the line through /bin/sh on POSIX but hands it straight to
  # CreateProcess on Windows, so the redirection needs cmd there. `/s` keeps the inner quotes.
  when defined(windows): redirected.add("cmd /s /c \"" & line & "\"")
  else: redirected.add(line)
discard execProcesses(redirected, options = {poEvalCommand, poUsePath},
  afterRunEvent = proc(index: int, process: Process) =
    exitCodes[index] = process.peekExitCode())

for i, file in chosen:
  echo commands[i]
  let output = readFile(logs[i])
  if output.len > 0: stdout.write(output)
  if exitCodes[i] != 0: quit(1)
  if not examples:
    flushFile(stdout)
    if execCmd(quoteShell(absolutePath(outputDir / splitFile(file).name))) != 0: quit(1)

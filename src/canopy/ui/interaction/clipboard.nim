## Explicit clipboard destinations. System helpers receive text on stdin and never via a shell.
import std/[options, os, osproc, streams]
import ../../runtime/terminal/index as terminal

type
  ClipboardDestination* {.pure.} = enum TerminalOnly, HostOnly, BestAvailable, AllAvailable
  ClipboardResult* = object
    host*, terminal*: bool
  Helper = tuple[program: string, args: seq[string]]

proc hostAllowed*(allowRemote = false): bool =
  ## Skip local clipboard helpers in remote sessions unless explicitly enabled.
  allowRemote or (getEnv("SSH_TTY") == "" and getEnv("SSH_CONNECTION") == "")

proc helpers(read: bool): seq[Helper] =
  when defined(macosx):
    result.add ((if read: "pbpaste" else: "pbcopy"), newSeq[string]())
  elif defined(windows):
    if read: result.add ("powershell.exe", @["-NoProfile", "-NonInteractive", "-Command",
      "[Console]::OutputEncoding=[Text.Encoding]::UTF8; [Console]::Write((Get-Clipboard -Raw))"])
    else: result.add ("clip.exe", newSeq[string]())
  else:
    if getEnv("WAYLAND_DISPLAY") != "":
      if read: result.add ("wl-paste", @["--no-newline"])
      else: result.add ("wl-copy", newSeq[string]())
    if getEnv("DISPLAY") != "":
      result.add ("xclip", @["-selection", "clipboard", if read: "-out" else: "-in"])
      result.add ("xsel", @["--clipboard", if read: "--output" else: "--input"])

proc hostClipboard(read: bool, text: string, allowRemote: bool): Option[string] =
  if not hostAllowed(allowRemote): return
  for (name,args) in helpers(read):
    let path = findExe(name)
    if path == "": continue
    try:
      let child = startProcess(path, args = args, options = {})
      defer: child.close()
      if not read: child.inputStream.write(text)
      child.inputStream.close()
      let data = if read: child.outputStream.readAll() else: ""
      if child.waitForExit() == 0: return some(data)
    except IOError, OSError: discard

proc pasteHost*(allowRemote = false): Option[string] =
  ## Terminal reads are asynchronous and use App.query with TerminalQuery.Clipboard.
  hostClipboard(true,"",allowRemote)

proc copyText*[B](t: var Terminal[B], text: string, destination = ClipboardDestination.BestAvailable,
    allowRemote = false): ClipboardResult =
  ## A terminal result means the request was written. The terminal may refuse it.
  mixin copyToClipboard
  if destination != ClipboardDestination.TerminalOnly:
    result.host = hostClipboard(false,text,allowRemote).isSome
  if destination in {ClipboardDestination.TerminalOnly, ClipboardDestination.AllAvailable} or
      (destination == ClipboardDestination.BestAvailable and not result.host):
    when compiles(copyToClipboard(t.backend,text)):
      t.copyToClipboard(text)
      result.terminal = true

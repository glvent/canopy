## Where terminal output bytes go when they do not go to a file (Canopy extension).
##
## `AnsiBackend` and `Input` write to a `File` by default. Given an `OutputSink` they write to
## its procs instead and leave the process's own terminal alone, so the bytes can go to a
## recording, an SSH channel, a foreign caller's buffer or a browser.
type OutputSink* = object
  write*: proc(data: string) {.closure.}
    ## Takes the next bytes. Nil means "no sink": the owner writes to its file.
  flush*: proc() {.closure.}
    ## Called where a file would be flushed: at the end of a frame and after a control
    ## sequence that must take effect now. May be nil.

func isSet*(sink: OutputSink): bool = sink.write != nil
  ## Whether output goes to this sink.

proc initOutputSink*(write: proc(data: string) {.closure.},
    flush: proc() {.closure.} = nil): OutputSink =
  OutputSink(write: write, flush: flush)

proc bufferSink*(target: ref string): OutputSink =
  ## A sink that appends everything to `target`.
  OutputSink(write: proc(data: string) = target[].add data)

proc put*(sink: OutputSink, data: string) =
  ## Writes `data`; empty data is not passed on.
  if data.len > 0: sink.write(data)

proc flushSink*(sink: OutputSink) =
  if sink.flush != nil: sink.flush()

## Waking a blocked input poll from another thread or a signal handler (Canopy extension).
##
## `attach` a waker to an `Input`; `wake` then makes the current or next `poll` return a `Wake`
## event once already-decoded events have been served. Wakes coalesce: several calls before a
## poll yield one event. On POSIX the waker is a non-blocking self-pipe and `wake` is
## async-signal-safe. On Windows it is a manual-reset event object that `poll` waits on together
## with the console.
when defined(windows):
  import std/[os, winlean]

  proc resetEvent(event: Handle): WINBOOL {.stdcall, dynlib: "kernel32", importc: "ResetEvent".}
else:
  import std/[os, posix]

type
  Waker* = object
    ## A small value: copies share one channel, so a copy can be handed to another thread.
    ## `Waker()` is a closed waker that never fires. Close a waker once, after detaching it from
    ## every input.
    when defined(windows):
      event: Handle
    else:
      readEnd, writeEnd: cint

func isOpen*(waker: Waker): bool =
  when defined(windows): waker.event != 0
  else: waker.readEnd != waker.writeEnd

proc initWaker*(): Waker =
  ## Raises `OSError` when the pipe or event cannot be created.
  when defined(windows):
    result.event = createEvent(nil, 1, 0, nil)
    if result.event == 0: raiseOSError(osLastError())
  else:
    var fds: array[2, cint]
    if pipe(fds) != 0: raiseOSError(osLastError())
    for fd in fds:
      let flags = fcntl(fd, F_GETFL)
      if flags < 0 or fcntl(fd, F_SETFL, flags or O_NONBLOCK) < 0 or
          fcntl(fd, F_SETFD, FD_CLOEXEC) < 0:
        let error = osLastError()
        discard posix.close(fds[0]); discard posix.close(fds[1])
        raiseOSError(error)
    result = Waker(readEnd: fds[0], writeEnd: fds[1])

proc wake*(waker: Waker) =
  ## Makes the attached input's poll return `Wake`. Safe from any thread and, on POSIX, from a
  ## signal handler; does nothing once closed.
  when defined(windows):
    if waker.isOpen: discard setEvent(waker.event)
  else:
    if not waker.isOpen: return
    let saved = errno
    var signal = 1'u8
    # A full pipe already holds a pending wake, so a failed write loses nothing.
    discard posix.write(waker.writeEnd, addr signal, 1)
    errno = saved

proc drain*(waker: Waker): bool =
  ## Clears pending wakes and reports whether there were any. `Input.poll` calls it; loops that
  ## wait on other sources call it after `wakeFd` becomes readable or `wakeHandle` is signalled.
  when defined(windows):
    # A wake between the check and the reset is reported by this call, so none is lost.
    if not waker.isOpen or waitForSingleObject(waker.event, 0) != WAIT_OBJECT_0: return false
    discard resetEvent(waker.event)
    true
  else:
    if not waker.isOpen: return false
    var buffer: array[64, byte]
    while true:
      let count = posix.read(waker.readEnd, addr buffer[0], buffer.len)
      if count > 0: result = true
      elif count < 0 and errno == EINTR: continue
      else: break

when defined(windows):
  func wakeHandle*(waker: Waker): Handle =
    ## The event object that is signalled after `wake`, for loops that also wait on other
    ## handles; 0 when closed. Windows only.
    waker.event
else:
  func wakeFd*(waker: Waker): cint =
    ## The descriptor that becomes readable after `wake`, for loops that also poll other
    ## sources; -1 when closed. POSIX only.
    if waker.isOpen: waker.readEnd else: -1

proc close*(waker: var Waker) =
  ## Releases the channel. Other copies, including one attached to an input, must not be used
  ## afterwards; detach first.
  when defined(windows):
    if waker.isOpen: discard closeHandle(waker.event)
    waker.event = 0
  else:
    if waker.isOpen:
      discard posix.close(waker.readEnd); discard posix.close(waker.writeEnd)
    waker.readEnd = -1; waker.writeEnd = -1

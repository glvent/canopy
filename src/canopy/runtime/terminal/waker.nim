## Waking a blocked input poll from another thread or a signal handler (Canopy extension).
##
## `attach` a waker to an `Input`; `wake` then makes the current or next `poll` return a `Wake`
## event once already-decoded events have been served. Wakes coalesce: several calls before a
## poll yield one event. On POSIX the waker is a non-blocking self-pipe and `wake` is
## async-signal-safe. On Windows it is a flag that `poll` checks between waits of at most 50 ms,
## so a wake can take that long to arrive.
when defined(windows):
  import std/atomics
else:
  import std/[os, posix]

type
  Waker* = object
    ## A small value: copies share one channel, so a copy can be handed to another thread.
    ## `Waker()` is a closed waker that never fires. Close a waker once, after detaching it from
    ## every input.
    when defined(windows):
      flag: ptr Atomic[bool]
    else:
      readEnd, writeEnd: cint

func isOpen*(waker: Waker): bool =
  when defined(windows): waker.flag != nil
  else: waker.readEnd != waker.writeEnd

proc initWaker*(): Waker =
  ## Raises `OSError` when the pipe cannot be created.
  when defined(windows):
    result.flag = cast[ptr Atomic[bool]](allocShared0(sizeof(Atomic[bool])))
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
    if waker.flag != nil: waker.flag[].store(true)
  else:
    if not waker.isOpen: return
    let saved = errno
    var signal = 1'u8
    # A full pipe already holds a pending wake, so a failed write loses nothing.
    discard posix.write(waker.writeEnd, addr signal, 1)
    errno = saved

proc drain*(waker: Waker): bool =
  ## Clears pending wakes and reports whether there were any. `Input.poll` calls it; loops that
  ## wait on other sources call it after `wakeFd` becomes readable.
  when defined(windows):
    waker.flag != nil and waker.flag[].exchange(false)
  else:
    if not waker.isOpen: return false
    var buffer: array[64, byte]
    while true:
      let count = posix.read(waker.readEnd, addr buffer[0], buffer.len)
      if count > 0: result = true
      elif count < 0 and errno == EINTR: continue
      else: break

when not defined(windows):
  func wakeFd*(waker: Waker): cint =
    ## The descriptor that becomes readable after `wake`, for loops that also poll other
    ## sources; -1 when closed. POSIX only.
    if waker.isOpen: waker.readEnd else: -1

proc close*(waker: var Waker) =
  ## Releases the channel. Other copies, including one attached to an input, must not be used
  ## afterwards; detach first.
  when defined(windows):
    if waker.flag != nil: deallocShared(waker.flag)
    waker.flag = nil
  else:
    if waker.isOpen:
      discard posix.close(waker.readEnd); discard posix.close(waker.writeEnd)
    waker.readEnd = -1; waker.writeEnd = -1

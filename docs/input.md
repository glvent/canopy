# Input

Terminal input is optional and is not re-exported by `canopy`. Import it
explicitly:

```nim
import canopy/runtime/terminal/input

var source = initInput(
  input = stdin,
  output = stdout,
  capabilities = defaultInputCapabilities(),
  rawMode = true,
)
source.init()
try:
  let event = source.read()
finally:
  source.restore()
```

`defaultInputCapabilities()` enables focus and bracketed-paste reporting.
`InputCapabilities` can also enable mouse capture and the Kitty enhanced
keyboard protocol. Capability setup and cleanup sequences are paired, and
`init`/`restore` are explicit, idempotent, partial-failure-safe operations.
Use `withInput(name, value): ...` when a small scope should always restore its
terminal modes. A handled interrupt that raises or returns through this scope
runs the same `finally` cleanup. Input and output failures propagate to the
caller.

`read` blocks until an event or raises `EOFError` after the input closes.
`poll(timeoutMs)` returns `Option[Event]`; zero is nonblocking and a negative
timeout blocks. The blocking path checks dimensions periodically, so terminal
resizes become `Resize` events without relying on an unsafe signal handler.
The decoder waits briefly to distinguish a standalone Escape key from an Alt
key or longer escape sequence.

The decoder produces:

- `Key` events for Unicode text, control keys, navigation, Insert/Delete,
  PageUp/PageDown, F1-F12, modifiers, and press/repeat/release information when
  the terminal supplies it.
- `Mouse` events for SGR and legacy X10 mouse protocols, including buttons,
  drag/move, four scroll directions, modifiers, and zero-based coordinates.
- `FocusGained`, `FocusLost`, `Paste`, and `Resize` events.
- `Unsupported` with the original `raw` bytes for complete terminal sequences
  that Canopy does not recognize.
- `Wake` from an attached `Waker` (below); it never comes from the terminal.

Legacy key sequences honor an event-type sub-parameter (`CSI 1;1:3A` is an Up
release), as Kitty-protocol terminals send them when they report event types.

### Terminal replies

Replies to queries never become events. CSI sequences with a private prefix
(`?`, `>` or `=`), such as a DA1 or mode report, always go to the parser's reply
queue: read them with `parser.nextReply()`, `takeReplies()` or `hasReplies`. The
queue keeps the 64 newest. DCS (`ESC P`), APC (`ESC _`) and OSC (`ESC ]`)
strings are replies only while `parser.awaitReplies(true)` is in effect,
because the same bytes are also what Alt+P, Alt+_ and Alt+] type; turning it off
decodes an unfinished string as those keys. `Input.receive(timeoutMs)` waits for
bytes and decodes them without returning events, which stay queued for `poll`
in order.

### Querying capabilities

`canopy/runtime/terminal/capabilities` is built on the reply queue.
`queryCapabilities(input, queries = AllCapabilityQueries, timeoutMs = 100)`
writes the chosen queries with DA1 last, then reads replies with
`awaitReplies(true)` until DA1's reply or the timeout. Replies after DA1 stay
queued. `applyReply` decodes one reply and `querySequence` returns the bytes
written, for loops that send their own queries. Call it after `init`, since a
cooked terminal echoes replies instead of sending them. Nothing is queried by
default.

### Waking a poll

A `Waker` (Canopy extension) lets another thread, or a POSIX signal handler, end a
blocked `poll` so the loop can redraw after background work finishes:

```nim
var waker = initWaker()
events.attach(waker)
# On a worker thread, after storing its result somewhere the loop reads:
waker.wake()
# In the loop:
let event = events.poll(-1)
if event.isSome and event.get.kind == EventKind.Wake: discard # just redraw
# At exit:
events.detach(); waker.close()
```

Events already decoded are served before a `Wake`, and wakes that arrive before
the next poll coalesce into one event. A `Waker` is a small value: pass a copy to
the thread, and close it once, after every thread has stopped using it and it is
detached. On POSIX it is a non-blocking self-pipe watched alongside the input
descriptor, and `wake` is async-signal-safe; `wakeFd` and `drain` serve loops
that also wait on other descriptors. On Windows it is an atomic flag that `poll`
checks between console waits of at most 50 ms, so a wake can take up to 50 ms to
arrive and a poll with an attached waker never sleeps longer than that between
checks. The showcase Jobs page advances its jobs from a worker thread this way.

Small helpers read the common cases from an `Event`: `isPress` is true for a key
press or repeat and false for a release, `mousePosition` is the cell under the
pointer, `clickPosition(button = MouseButton.Left)` returns that cell for a press
of the button, and `wheel(area)` is -1 or 1 when the vertical wheel turns over
`area` and 0 otherwise.

`InputParser` is also public for deterministic sources and tests. Call `feed`
with a string or bytes, then use `nextEvent` or `drain`. It retains incomplete
UTF-8, escape, mouse, and paste sequences between calls. Invalid UTF-8 yields a
replacement-character key event instead of discarding following bytes.

POSIX polling uses `poll(2)` and raw reads. Windows polling uses the console
handle wait and `ReadFile`; resize detection uses the current console window.
Windows terminals must support virtual-terminal input for encoded enhanced
events. Basic redirected byte input remains decodable, while dimensions fall
back to 80 by 24 when the output is not attached to a console.

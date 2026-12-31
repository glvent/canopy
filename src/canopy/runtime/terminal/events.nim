## Terminal input events decoded by `canopy/runtime/terminal/parser`.
import std/options

import ../../core/layout/geometry

type
  EventKind* {.pure.} = enum Key, Mouse, Resize, FocusGained, FocusLost, Paste, Unsupported, Wake
    ## `Wake` comes from a `Waker` attached to the input, not from the terminal.
  KeyCode* {.pure.} = enum Character, Backspace, Enter, Left, Right, Up, Down, Home, End, PageUp, PageDown, Tab, BackTab, Delete, Insert, Escape, Function
  KeyEventKind* {.pure.} = enum Press, Repeat, Release
  KeyModifier* {.pure.} = enum Shift, Control, Alt, Super, Hyper, Meta, CapsLock, NumLock
  KeyModifiers* = set[KeyModifier]
  MouseEventKind* {.pure.} = enum Down, Up, Drag, Moved, ScrollUp, ScrollDown, ScrollLeft, ScrollRight
  MouseButton* {.pure.} = enum Left, Right, Middle, Other
  LifecycleSignal* {.pure.} = enum
    ## A request from outside the application, reported by `takeSignals`. On Windows a console
    ## Ctrl+C or Ctrl+Break is `Interrupt`, and a closed console, logoff or shutdown is `Hangup`.
    Interrupt ## SIGINT.
    Terminate ## SIGTERM.
    Hangup    ## SIGHUP.
    Suspend   ## SIGTSTP.
    Continue  ## SIGCONT.
  KeyEvent* = object
    code*: KeyCode
    kind*: KeyEventKind
    text*: string
    functionKey*: int
    modifiers*: KeyModifiers
  MouseEvent* = object
    kind*: MouseEventKind
    button*: Option[MouseButton]
    column*, row*: int
    modifiers*: KeyModifiers
  Event* = object
    ## Only the fields belonging to `kind` are meaningful; `raw` holds the undecoded bytes of an
    ## Unsupported sequence.
    kind*: EventKind
    key*: KeyEvent
    mouse*: MouseEvent
    width*, height*: int
    text*, raw*: string

func keyEvent*(code: KeyCode, text = "", modifiers: KeyModifiers = {}, kind = KeyEventKind.Press, functionKey = 0): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: code, text: text, modifiers: modifiers, kind: kind, functionKey: functionKey))

func unsupportedEvent*(raw: string): Event = Event(kind: EventKind.Unsupported, raw: raw)
func mouseEvent*(kind: MouseEventKind, column, row: int, button = MouseButton.Left,
    modifiers: KeyModifiers = {}): Event =
  ## A mouse event at a cell. `button` is kept for `Down`, `Up` and `Drag`; moves and wheel
  ## turns get none. (The parser reports no button for moves, but fills one in from the low
  ## bits for wheel turns; controls should not read the button of a wheel event.)
  let pressed = kind in {MouseEventKind.Down, MouseEventKind.Up, MouseEventKind.Drag}
  Event(kind: EventKind.Mouse, mouse: MouseEvent(kind: kind, column: column, row: row,
    button: (if pressed: some(button) else: none(MouseButton)), modifiers: modifiers))

func pasteEvent*(text: string): Event = Event(kind: EventKind.Paste, text: text)
func wakeEvent*(): Event = Event(kind: EventKind.Wake)
func resizeEvent*(width, height: int): Event = Event(kind: EventKind.Resize, width: max(0, width), height: max(0, height))

func isPress*(event: Event): bool =
  ## Key press or repeat; release events are ignored by built-in controls.
  event.kind == EventKind.Key and event.key.kind != KeyEventKind.Release

func mousePosition*(event: Event): Position =
  ## The cell under the pointer. Meaningful only for `Mouse` events.
  initPosition(event.mouse.column, event.mouse.row)

func clickPosition*(event: Event, button = MouseButton.Left): Option[Position] =
  ## The cell pressed when `event` is a mouse press of `button`, otherwise none.
  if event.kind == EventKind.Mouse and event.mouse.kind == MouseEventKind.Down and
      event.mouse.button == some(button):
    result = some(event.mousePosition)

func wheel*(event: Event, area: Rect): int =
  ## -1 when the wheel turns up over `area`, 1 when it turns down, otherwise 0. Horizontal
  ## scrolling counts as neither.
  if event.kind != EventKind.Mouse or not area.contains(event.mousePosition): return 0
  case event.mouse.kind
  of MouseEventKind.ScrollUp: -1
  of MouseEventKind.ScrollDown: 1
  else: 0

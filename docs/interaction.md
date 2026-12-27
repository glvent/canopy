# Interaction layer (Canopy extension)

Focus management, keybindings, text controls, forms, a command palette, a tree
and dialogs. These are Canopy extensions, not Ratatui compatibility claims.
`import canopy` is unchanged: the layer is opt-in.

```nim
import canopy
import canopy/runtime/terminal/input
import canopy/ui/interaction/index as interaction  # ids, focus, keymaps, routing
import canopy/ui/controls/index as controls        # controls; re-exports interaction
```

The layer has no global focus state, threads, timers or event loop. The
application owns every state object, the loop, the terminal and input
lifecycle. Nothing here reads input or draws on its own.

## Modules

| Module | Contents |
| --- | --- |
| `ui/interaction/ids` | `ControlId`, `ActionId` |
| `ui/interaction/focus` | `FocusManager`: per-frame registration, scopes, modals, traversal, hit testing |
| `ui/interaction/keymap` | `KeyChord`, `Keymap`, contexts, standard actions and defaults |
| `ui/interaction/routing` | `Route`, `EventResult`, `route`, `handleTraversal` |
| `ui/controls/editing` | Grapheme boundaries, word classes, input sanitizing, undo history |
| `ui/controls/textinput`, `textarea` | Single-line and multiline editors |
| `ui/controls/common` | `ControlTheme`, `defaultTheme`, `controlTheme(colors)`, `drawInteractive`, `Button` |
| `ui/controls/checkbox` | `Checkbox` and `RadioGroup` |
| `ui/controls/menu`, `select` | Popup and context menu, dropdown select |
| `ui/controls/form` | Labeled fields, validation, submit/reset |
| `ui/controls/palette` | Command registry, fuzzy ranking, modal palette |
| `ui/controls/tree` | Application-owned tree data, tree state and view |
| `ui/controls/dialog` | Modal dialog shell |

Interaction modules import only events, geometry and the standard library.
Controls import interaction, rendering, widgets and the terminal `Frame`.

## Identity and ownership

`ControlId` and `ActionId` are distinct strings supplied by the caller.
`controlId("")` raises `ValueError`. IDs must stay stable across frames; they
are the only link between a control's state, its registration and its focus.

Each control has a state object (`TextInputState`, `TreeState`, ...) created
with its ID and owned by the application. A control's widget value
(`TextInput`, `TreeView`, ...) is rebuilt each frame and holds configuration
only. Compound controls own their children: a `FormState` owns its field
editors, a `PaletteState` owns its query input. Data the application already
owns is passed in, never copied into hidden storage: the palette receives a
`CommandRegistry`, the tree receives `openArray[TreeItem]`.

## Frame registration

`terminal.drawInteractive(fm, frame): body` renders one frame like
`Terminal.draw`, but inlines `body` so it can use `var` state without a
closure. It calls `fm.beginFrame()` before the body and `fm.endFrame()` after,
and renders once more (at most one extra pass) when reconciliation moved focus.

```nim
discard terminal.drawInteractive(fm, frame):
  frame.renderControl(fm, initTextInput("Name"), nameArea, nameState)
  frame.renderControl(fm, initDialog("Quit?", "Unsaved changes."), frame.area, quit)
```

An application with its own draw procedure calls `fm.beginFrame()` and
`fm.endFrame()` around its rendering and redraws when `endFrame` returns
`true`. A frame that raises before `endFrame` is discarded at the next
`beginFrame`.

Between the two calls, every focusable control rendered this frame calls
`fm.register(id, area, enabled, tabStop, textEntry)`. `renderControl` does this
for built-in controls. Registration order is traversal order and paint order:
later registrations are on top for hit testing. Registering the same ID twice
in one frame raises `ValueError`. Hidden controls are not registered; an empty
or clipped area only removes a control from hit testing.

`endFrame` replaces the previous frame's registrations: a control that was not
registered no longer exists. A disabled control keeps its identity but cannot
take focus or pointer input. `endFrame` then reconciles focus (below) and
returns `true` when the focused control changed.

Scopes group registrations: `fm.beginScope(id, area, modal)` and
`fm.endScope()`, or the `withScope` template. A scope's area clips the hit
areas of everything inside it. Unbalanced scopes raise `ValueError` at
`endFrame`. A registration records its enclosing scopes innermost first in
`Registration.scopes`, which `route.scopes` copies.

## Focus

Focus is one `ControlId` or none, stored in the `FocusManager`. Nothing is
focused until the application calls `focus`, `focusFirst`, `focusNext`, opens a
modal, or the user clicks a control. Logical focus is independent of terminal
`FocusGained`/`FocusLost`; those events only update `fm.terminalFocused`.

- `fm.focus(id)` sets focus immediately. An ID unknown to the last frame stays
  pending and is validated at the next `endFrame`. Focusing a known control
  outside the active modal is refused and returns `false`. `fm.clearFocus()`
  removes focus.
- `fm.focusNext()` and `fm.focusPrevious()` move through the active domain in
  registration order, skipping disabled and non-tab-stop controls, and wrap.
  With no focus, next selects the first control and previous the last.
- A left button press on a focusable control focuses it (`route`).
- The *active domain* is the top modal's controls when a modal is open, and
  otherwise every control outside modal scopes. Controls in nested non-modal
  scopes belong to the enclosing domain.

At `endFrame`, if the focused control is missing, disabled or outside the
active domain, focus falls back in this order: the nearest following focusable
control from the previous frame's order that still exists in the domain; else
the nearest preceding one. If neither survives, focus moves to the first tab
stop in the active domain, or clears when the domain has no tab stops.
Traversal in an empty modal domain consumes Tab so it cannot escape; in an
empty base domain it is not consumed.

## Modals

A modal scope traps traversal, keyboard routing and pointer input.
`fm.openModal(scope, initialFocus)` is the only way to open one, so routing
changes before the modal's first frame and keys drained in the same batch
cannot leak to the controls behind it. Rendering `beginScope(..., modal =
true)` for a modal that is not open raises `ValueError`. Opening records the
focused control for restoration and moves focus to `initialFocus` (pending if
not yet registered) or, at the next `endFrame`, to the modal's first focusable
control. Until that first frame, Tab inside the modal is consumed without
moving because the modal has no registrations yet.

Modals stack in opening order and only the top one is active.
`fm.closeModal(scope)` removes it and, if it was on top, restores the recorded
focus immediately (`endFrame` applies the fallback if that control is no longer
focusable). Closing a lower modal hands its recorded focus to the modal opened
above it. `endFrame` never opens or closes modals: a modal that is not rendered
stays open and keeps trapping input, so the state object (`DialogState`,
`PaletteState`) and the focus manager cannot disagree.

## Routing

`let route = fm.route(event)` is called once per event before any control
handler. It never invokes handlers; the application dispatches in this order
and stops as soon as a result is consumed:

1. Open modal controls (palette, dialog). They check `route.modal` and act only
   on their own scope.
2. Other controls, only when `route.allowsApplication` is true. Each acts only
   when `route.targets(id)`, so only the focused or hit control responds.
   Compound controls (form) dispatch to their children first, so the innermost
   handler wins; `route.scopes` lists the target's scopes innermost first.
3. `fm.handleTraversal(route, keymap)` for focus movement.
4. Application bindings: `keymap.resolveApplication(route)`, which only
   matches the `global` context while a modal is open.

```nim
let route = fm.route(event)
var r = dialog.handle(fm, route, keys)
if not r.consumed and route.allowsApplication: r = nameState.handle(route, keys)
if not r.consumed: r = fm.handleTraversal(route, keys)
if not r.consumed:
  let action = keys.resolveApplication(route)
```

Raw application handlers that read `Event` values directly must also check
`route.allowsApplication`, or they will see keys meant for a modal.

`route` computes:

- Key and paste: `target` is the focused control in the active domain.
  `textEntry` is true when that control registered with `textEntry = true`.
- Mouse: hit testing uses the last completed frame, topmost first, within the
  active domain and clipped by scopes. A left press focuses the hit control
  (`focusChanged`) and captures the pointer; drag and release go to the
  captured control until release. Wheel and motion go to the control under the
  pointer. With a modal open, a press outside it has no target, so the modal
  can swallow or dismiss it.
- Resize marks geometry stale. Until the next `endFrame`, pointer events have
  no target, while keys still follow focus. Focus and terminal-focus events have
  no target.

### Hover

`route` also records the pointer: a mouse event moves it, and a resize or
`FocusLost` clears it. `fm.trackPointer(event)` does the same for events the
application does not route. `fm.pointer` is the cell under the pointer,
`fm.hovered(id)` is true when that control is the topmost hit in the last
completed frame, and `fm.hovered(area)` is true when the pointer is over an
area. While a modal is open, only areas inside the modal's scope can be hovered,
so the layer beneath shows no hover. `Button` patches `ControlTheme.hovered`
(underlined by default) over its style while enabled and hovered. Motion events
arrive only with `mouseCapture`, which turns on any-motion tracking.

`EventResult` has `consumed`, `redraw`, `changed`, `action: Option[ActionId]`
and `subject` (the ID the action concerns: a command, tree node, button, form or
dialog). `result.add(other)` merges results. Release key events are never
consumed by built-in controls.

A control that closes a modal returns a consumed result. Because the route was
computed before closing, the restored control does not match `route.target`,
so the same event never reaches it.

## Keymaps

`KeyChord` names a key code or produced character plus modifiers. `Keymap`
maps `(context, chord)` to an `ActionId`. `defaultKeymap()` contains the
standard bindings, and `standardKeymap` is a shared immutable copy. Controls
look up their context in their optional per-state override keymap first, then
in the keymap passed to `handle` (normally the application's copy of the
defaults). Applications customize with `bindKey`, `unbindKey` and
`unbindAction`. Binding a chord that is already bound to a different action in
the same context raises `KeymapConflictError` unless `replace = true`;
`keymap.conflicts(contexts)` lists chords bound in more than one of the given
contexts.

Matching rules:

- Bindings fire on press. A binding with `repeat = true` (editing and
  navigation defaults) also fires on repeat. Release never matches.
- Lock modifiers are ignored. `BackTab` matches Shift+Tab.
- Character chords match the produced text. Shift is meaningful only through
  letter case: Shift+`a` and `A` are the same chord, and Shift on other
  characters is ignored because legacy terminals do not report it.
- With `textEntry`, printable characters without Control, Alt, Super, Hyper or
  Meta never match a binding. Paste never matches a binding.
- Legacy encodings cannot distinguish Ctrl+H from Backspace, Ctrl+I from Tab,
  Ctrl+M or Ctrl+J from Enter, Ctrl+[ from Escape, or Ctrl+Shift+letter from
  Ctrl+letter. The Kitty enhanced keyboard capability removes most of these
  limits, and the defaults avoid relying on them.

- Alt followed by a legacy control byte (ESC DEL, ESC BS, ESC Ctrl+letter) is
  normalized to Alt plus the key, so Alt+Backspace matches on every terminal.
- `disableKey(context, chord)` in an override keymap hides a lower layer's
  binding without replacing it.

Key sequences (chords of chords) and configuration files are not supported.
`parseChord("ctrl+shift+left")` and `$chord` exist for code and hints.

### Default bindings

`text` bindings also apply in text areas, after `textarea`. The palette, radio
groups, menus and selects also use `list` navigation. Editing and navigation bindings repeat.

| Context | Action | Keys |
| --- | --- | --- |
| `focus` | `focus.next` | `Tab` |
| `focus` | `focus.previous` | `Shift+Tab` |
| `text` | `text.left` | `Left` |
| `text` | `text.right` | `Right` |
| `text` | `text.wordLeft` | `Ctrl+Left`, `Alt+Left`, `Alt+B` |
| `text` | `text.wordRight` | `Ctrl+Right`, `Alt+Right`, `Alt+F` |
| `text` | `text.home` | `Home` |
| `text` | `text.end` | `End`, `Ctrl+E` |
| `text` | `text.selectLeft` | `Shift+Left` |
| `text` | `text.selectRight` | `Shift+Right` |
| `text` | `text.selectWordLeft` | `Ctrl+Shift+Left` |
| `text` | `text.selectWordRight` | `Ctrl+Shift+Right` |
| `text` | `text.selectHome` | `Shift+Home` |
| `text` | `text.selectEnd` | `Shift+End` |
| `text` | `text.selectAll` | `Ctrl+A` |
| `text` | `text.backspace` | `Backspace` |
| `text` | `text.delete` | `Delete`, `Ctrl+D` |
| `text` | `text.deleteWordLeft` | `Ctrl+W`, `Alt+Backspace` |
| `text` | `text.deleteWordRight` | `Ctrl+Delete`, `Alt+D` |
| `text` | `text.undo` | `Ctrl+Z` |
| `text` | `text.redo` | `Ctrl+Y`, `Ctrl+Shift+Z` |
| `text` | `text.copy` | `Ctrl+Insert` |
| `text` | `text.cut` | `Ctrl+X` |
| `text` | `text.paste` | `Shift+Insert` |
| `text` | `text.submit` | `Enter` |
| `textarea` | `text.newline` | `Enter` |
| `textarea` | `text.up` | `Up` |
| `textarea` | `text.down` | `Down` |
| `textarea` | `text.selectUp` | `Shift+Up` |
| `textarea` | `text.selectDown` | `Shift+Down` |
| `textarea` | `text.pageUp` | `PageUp` |
| `textarea` | `text.pageDown` | `PageDown` |
| `textarea` | `text.documentStart` | `Ctrl+Home` |
| `textarea` | `text.documentEnd` | `Ctrl+End` |
| `textarea` | `text.selectDocumentStart` | `Ctrl+Shift+Home` |
| `textarea` | `text.selectDocumentEnd` | `Ctrl+Shift+End` |
| `list` | `list.previous` | `Up`, `Ctrl+P` |
| `list` | `list.next` | `Down`, `Ctrl+N` |
| `list` | `list.first` | `Home` |
| `list` | `list.last` | `End` |
| `list` | `list.pageUp` | `PageUp` |
| `list` | `list.pageDown` | `PageDown` |
| `list` | `list.activate` | `Enter` |
| `tree` | `tree.expand` | `Right` |
| `tree` | `tree.collapse` | `Left` |
| `tree` | `tree.toggle` | `Space` |
| `palette` | `palette.execute` | `Enter` |
| `palette` | `palette.dismiss` | `Esc` |
| `dialog` | `dialog.accept` | `Enter` |
| `dialog` | `dialog.cancel` | `Esc` |
| `dialog` | `focus.previous` | `Left` |
| `dialog` | `focus.next` | `Right` |
| `button` | `button.press` | `Enter`, `Space` |
| `form` | `form.submit` | `Enter` |
| `checkbox` | `checkbox.toggle` | `Space` |
| `radio` | `list.previous` | `Left` |
| `radio` | `list.next` | `Right` |
| `select` | `select.open` | `Enter`, `Space`, `Alt+Down` |
| `menu` | `menu.dismiss` | `Esc` |
| `menu` | `list.activate` | `Space` |
| `split` | `split.shrink` | `Left`, `Up` |
| `split` | `split.grow` | `Right`, `Down` |

## Text controls

Text is UTF-8. Three units stay distinct: byte offsets (storage and cursor),
grapheme clusters (movement, deletion, selection) and terminal cells
(rendering, scrolling, preferred column). The cursor and selection anchor are
always byte offsets on grapheme boundaries.

- Words: readline style. A word is a run of clusters whose first code point is a
  letter, digit or `_`. Other non-space clusters form punctuation runs.
  Ctrl+Left moves to the start of the previous run; Ctrl+Right moves to the end
  of the next run.
- Inserted and pasted text: invalid UTF-8 bytes become U+FFFD, tabs become
  `tabWidth` spaces (default 4), other C0/C1 controls and DEL are removed, and
  CRLF or CR become LF. `TextInput` applies its `NewlinePolicy` (`Space`
  default, `Strip`, `FirstLine`); `TextArea` keeps LF.
- Undo: consecutive typed insertions within one word merge, as do consecutive
  deletions in one direction. Paste, cut, newline, selection replacement and
  any cursor movement start a new step. The history keeps `undoLimit` steps
  (default 100) as edit deltas, not snapshots.
- Rendering: horizontal scrolling keeps the cursor visible with
  `scrollMargin`; a wide cluster cut by the left edge renders as blank cells.
  `state.cursor` holds the terminal cursor after rendering when focused and
  editable. Placeholder, read-only, disabled and invalid states each have a
  style. Invalid also adds a marker glyph so it never relies only on color.
- `TextArea` keeps a preferred display column for vertical movement and
  scrolls vertically and horizontally.
- Soft wrap: `initTextArea().withWrap()` word-wraps long lines with the same
  wrapper as `Paragraph` (`canopy/core/text/wrap`), keeping whitespace so every
  byte belongs to one row. `visualRows` gives each row as a byte range of its
  line; a position at a row's end belongs to the next row of the same line.
  Rows are one cell narrower than the text area so the cursor fits after a
  full row. Up, Down, PageUp and PageDown move by row and keep the preferred
  column, `top` and the wheel count rows, clicks map through rows, and the view
  never scrolls sideways. `wrappedLineCount(width)` measures the rows for
  sizing the control to its content.
- No clipboard dependency: copy and cut store text in `state.clipboard` and
  raise the `text.copy`/`text.cut` action; paste comes from bracketed `Paste`
  events or `state.insertText`.

## Compound controls

- **Form** (`FormState`, `Form`): labels, help, required markers (`*`),
  synchronous field validators (`nonEmpty`, `minGraphemes`, or any
  `proc(value: string): string` added with `addValidator`), form-level
  validators returning `FormIssue` values, and external errors set with
  `setExternalError` (cleared when the field is edited). Validation timing is
  `OnChange`, `OnBlur` (default) or `OnSubmit`. Errors show after blur or a
  submit attempt and always start with `✗`. Enter in a single-line field moves
  to the next field and submits from the last. Submit validates everything and
  focuses the first invalid field; a success returns `form.submit`. Reset
  restores initial values and clears touched state and errors.
- **Palette** (`PaletteState`, `CommandRegistry`, `Palette`): a modal query
  input over commands with stable IDs, labels, descriptions, optional shortcut
  hints and an enabled flag. `fuzzyMatch` is a case-insensitive grapheme
  subsequence match on the label; its scoring is documented on the proc.
  `rank` sorts by score, then label length in clusters, then registration
  order. Enter or a click on an enabled command closes the palette and returns
  the command's action once, with the command ID as subject; Escape or a press
  outside returns `palette.dismiss`. Focus returns to the control focused
  before opening.
- **Tree** (`TreeState`, `TreeView`, `TreeItem`): application-owned data with
  unique node IDs; only expanded nodes' children are visited. Up/Down,
  Home/End and PageUp/PageDown move; Right expands or enters; Left collapses or
  selects the parent; Space toggles; Enter or a click on the selected row
  returns `list.activate` with the node ID. Selection follows a collapsed
  ancestor and, when its node disappears, moves to the row that took its index.
- **Dialog** (`DialogState`, `Dialog`): a centered, clipped rounded block with
  title, body, buttons and an optional dimmed backdrop in a modal scope.
  `beginDialog`/`endDialog` render extra controls inside the body. Enter and
  Escape map to the `accept` and `cancel` buttons; Left/Right move between
  buttons. A press outside is swallowed, or cancels with `dismissOnOutside`.
  Opening animation is the caller-supplied `reveal` progress, normally a
  `Tween[float]` value with the `Decorative` role so reduced motion completes
  it at once.
- **Button** (`ButtonState`, `Button`): Enter, Space, or a left click released
  over it returns `button.press`. Focus shows `▸ label ◂`, not only color.

## Choice controls

- **Checkbox** (`CheckboxState`, `Checkbox`): draws `[x] label` or
  `[ ] label`, after the theme marker when focused. Space, or a left click
  released over it, flips `checked` and returns `checkbox.toggle` with the
  checkbox ID as subject.
- **RadioGroup** (`RadioGroupState`, `RadioGroup`): one choice among
  `options`, drawn `(•) chosen` and `( ) other`, one per row (`Vertical`) or
  on one row (`Horizontal`). Up/Down, Left/Right, Home and End move the
  choice; a left press on an option chooses it. A change returns
  `radio.select` with the group ID as subject. `size` gives the cells the
  group needs.
- **Menu** (`MenuState`, `Menu`): a modal list of palette `Command` values.
  `open(fm, anchor)` places it below the anchor rectangle, or above when there
  is more room there, shifted left to stay inside the bounds passed to
  `renderControl`; `openAt(fm, position)` opens a context menu at a point.
  Up/Down, Home/End and PageUp/PageDown move over enabled items; Enter, Space,
  or a release over an enabled item after a press inside the menu closes it and
  returns the item's action with its ID as subject. The release of the press
  that opened a context menu does not activate. Escape or a press outside
  returns `menu.dismiss`. Focus returns to the control focused before opening.
  Render the menu after everything it covers.
- **Select** (`SelectState`, `Select`): a one-line `label ▾` control over
  `options`. While closed, Up/Down/Home/End change the value directly, and
  Enter, Space, Alt+Down or a left press opens a dropdown menu below it.
  Choosing an option closes the menu and returns `select.choose` with the
  select ID as subject, `changed` when the value differs. Call
  `renderDropdown` after everything the dropdown covers.

## Layout and feedback controls

- **SplitPane** (`SplitPaneState`, `SplitPane`): divides an area into two
  panes side by side (`Horizontal`) or stacked (`Vertical`) with a one-cell
  divider at `position`, clamped so the panes keep `minFirst` and `minSecond`
  cells. `panes(state, area)` gives the two pane rectangles without drawing;
  `renderControl` draws and registers the divider and returns them. The
  divider is `│` or `─`, and `┃` or `━` in `focusedBorder` while focused or
  dragged. Left/Up and Right/Down move it by `step` cells, and a left drag
  moves it with the pointer; both return a consumed, `changed` result with no
  action.
- **Toast** (`ToastQueue`, `ToastView`): short timed notices. `push(text,
  now, durationMs, kind, id)` adds one and drops the oldest beyond `limit`; a
  nonempty `id` replaces the queued toast with that ID. `prune(now)` removes
  expired ones and reports whether any went; `msLeft(now)` is the milliseconds
  until the next expiry, -1 when empty, to merge into the poll deadline.
  `ToastView.render` stacks them away from the `anchor` corner of the area,
  the bottom right by default, with the newest in the corner. Each is one row,
  or with `boxed` a rounded box of up to `maxLines` wrapped rows. `Success`
  and `Error` toasts start with `✓` and `✗`; `withStyle` changes a kind's mark
  and colors. Toasts take no focus. To dismiss one on a click, find it with
  `layout(area, queue)`, which returns the rectangles `render` draws, and call
  `dismiss(index)`.

## Limitations

- No IME composition events: the parser delivers committed text only.
- No system clipboard; copy and cut use `state.clipboard`. Masked fields never
  copy or cut.
- Validators are synchronous. Async checks set `setExternalError` later.
- Soft wrap in text areas (`wrap`) breaks at word boundaries only; there is no
  hyphenation.
- Keymaps have no multi-chord sequences or configuration file format.

## Layered key sequences

Keep one KeySequenceState per input surface. Build layers with initKeyLayer or
asLayer(existingKeymap). Pass layers oldest first to state.resolve with the active contexts,
event, app.timers, app.now and focus manager. Higher priority wins, with the newest layer
first on ties. A handler may decline by returning false. A fallthrough binding allows lower
layers to run even when handled. A target matches focus exactly or, with within enabled,
a registered enclosing scope. Printable input can be reserved for an editor with textEntry.

Bind "g g", "ctrl+x ctrl+s", "<leader> f" or "{count}j" with bindKey. The default leader
is Space. Pending keys expire after 1500 ms. Set timeoutMs to 300 for ambiguous bindings
such as "g" alongside "g g". Call state.expire(app.timers, app.fired) after every poll to
obtain a deferred action. A mismatch cancels without replay. Escape cancels and Backspace
removes one chord. Use pendingHints to show completions and conflicts to inspect layers.

An ExLine exposes a TextInputState. Render and edit it like any other input. complete uses
the palette matcher over names and aliases. execute returns an action and whitespace-separated
arguments or an error. nargs accepts 0, 1, ?, * and +. No shell command runs.

## ScrollBox

Create a ScrollBox with a StickyEdge on either axis. Each frame, pass layout the viewport,
child heights and optional content width. Iterate visible to draw the intersecting slices
yourself, or call render with a callback that draws each visible child in local coordinates
through the clipped Frame. Use childAt for pointer mapping. Call anchor before a height
change to preserve a child's screen position, or scrollChildIntoView to reveal it.

Route wheel events through handleScroll from the deepest box first. A false result lets
the parent try. Shift switches axes. For a draggable bar, pass the same rectangle to
renderBar and handleBar, including drag and release events outside it. Call repeatBar
on timer wakes during an arrow hold. The initial delay is 500 ms and repeats are 200 ms apart.

## Logical selection

Import canopy/ui/interaction/selection. Attach a newSelection to a terminal and keep
the returned FrameHookId to detach it. Register each source during drawing with
registerText, or supply a CellOffset map to register. Each grapheme maps its visible
rectangle to a half-open UTF-8 byte range. Omit chrome. Register the entire source
even when only part is visible so selectedText can include rows outside the viewport.
Pass pointer events and app.now to handle. A single click selects a cell on release,
a double click selects a word and a triple click trims a logical line. Ctrl-click extends
the selection. The default highlight reverses the cells. Pass your ControlTheme's
selection style to override it.

Import canopy/ui/interaction/clipboard for copyText and pasteHost. BestAvailable tries
a host helper then OSC 52. TerminalOnly, HostOnly and AllAvailable give explicit routing.
Remote sessions skip host tools unless allowRemote is true. Terminal requests have no
acknowledgment. Request terminal reads separately with TerminalQuery.Clipboard.

### Editor decorations

TextArea reserves the gutter before wrapping or mapping pointer positions. Extmarks
are byte ranges that follow edits, including undo and redo. A zero-length mark
moves right when text is inserted at its anchor. Literal control data is opt-in
and rendered with caret or hexadecimal notation. Continue to pass pasted text
through insertText.

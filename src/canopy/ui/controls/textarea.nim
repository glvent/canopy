## Multiline Unicode text area with vertical and horizontal scrolling, or soft wrap (Canopy
## extension).
import std/options
import ../widgets/[gutter, code]
import ../../internal/links

import ./[common, editing, textinput]
export common, editing, textinput

type
  TextAreaState* = object
    id*: ControlId
    editor*: Editor
    enabled*, readOnly*: bool
    keymap*: Keymap ## Override layer searched before the keymap passed to `handle`.
    clipboard*: string
    top*: int ## First visible line, or visual row when wrapping.
    scroll*: int ## Horizontal scroll in cells; 0 while wrapping.
    area*: Rect ## Text area of the last render.
    cursor*: Option[Position]
    wrapWidth*: int ## Cells per row in the last render when it wrapped, otherwise 0.
    reveal: bool
    seenRevision: int
    seenCursor: TextPos
  TextArea* = object
    gutter*: LineNumbers
    highlighter*: Highlighter
    language*: string
    detectLinks*: bool
    placeholder*: string
    theme*: ControlTheme
    invalid*: bool
    scrollMargin*: int
    blk*: Option[Block]
    wrap*: bool ## Soft-wrap long lines at word boundaries instead of scrolling sideways.

func initTextAreaState*(id: ControlId, text = "", enabled = true, readOnly = false,
    undoLimit = 100, tabWidth = 4, maxGraphemes = 0): TextAreaState =
  TextAreaState(id: id, enabled: enabled, readOnly: readOnly, reveal: true, seenRevision: -1,
    editor: initEditor(text, true, undoLimit, tabWidth, maxGraphemes = maxGraphemes))

func text*(s: TextAreaState): string = s.editor.text
proc setText*(s: var TextAreaState, text: string) =
  s.editor.setText(text)
  s.reveal = true

proc insertText*(s: var TextAreaState, text: string): bool {.discardable.} =
  if s.readOnly: return false
  s.reveal = true
  s.editor.insertText(text)

func initTextArea*(placeholder = "", theme = defaultTheme()): TextArea =
  TextArea(placeholder: placeholder, theme: theme, scrollMargin: 2)

func withPlaceholder*(w: TextArea, text: string): TextArea =
  result = w
  result.placeholder = text

func withTheme*(w: TextArea, theme: ControlTheme): TextArea =
  result = w
  result.theme = theme

func withInvalid*(w: TextArea, invalid = true): TextArea =
  result = w
  result.invalid = invalid

func withBlock*(w: TextArea, b: Block): TextArea =
  result = w
  result.blk = some(b)

func withWrap*(w: TextArea, wrap = true): TextArea =
  ## Soft wrap: long lines continue on the next row, Up and Down move by row, and the view never
  ## scrolls sideways. One column stays free so the cursor fits after a full row.
  result = w
  result.wrap = wrap

func wrapColumns(width: int): int = max(1, width-1)

func wrappedLineCount*(state: TextAreaState, width: int): int =
  ## Rows the text fills in a wrapping text area whose text is `width` cells wide, for sizing
  ## the control to its content.
  state.editor.visualRows(wrapColumns(width)).len

func visualRows(state: TextAreaState): seq[VisualRow] =
  if state.wrapWidth > 0: state.editor.visualRows(state.wrapWidth) else: @[]

proc render*(w: TextArea, area: Rect, buf: var Buffer, state: var TextAreaState,
    focused = false) =
  ## Scrolls to the cursor after it moved or the text changed; otherwise keeps the wheel
  ## position.
  var inner = area
  if w.blk.isSome:
    var b = w.blk.get
    if focused: b = b.withBorderStyle(w.theme.focusedBorder)
    elif w.invalid: b = b.withBorderStyle(w.theme.error)
    b.render(area, buf)
    inner = b.inner(area)
  let margin = min(max(0,inner.width-1),w.gutter.width(state.editor.lineCount))
  if margin > 0:
    inner.x += margin
    inner.width -= margin
  state.area = inner
  state.cursor = none(Position)
  inner = inner.intersection(buf.area)
  if inner.isEmpty: return
  let style = controlStyle(w.theme, state.enabled, state.readOnly, w.invalid, focused)
  buf.setStyle(inner, style)
  template e: untyped = state.editor
  let cursor = e.cursor
  if e.revision != state.seenRevision or cursor != state.seenCursor: state.reveal = true
  state.seenRevision = e.revision
  state.seenCursor = cursor
  let rows = if w.wrap: e.visualRows(wrapColumns(inner.width)) else: @[]
  state.wrapWidth = if w.wrap: wrapColumns(inner.width) else: 0
  # Without wrapping every line is one row, so the same code scrolls both.
  let rowCount = if w.wrap: rows.len else: e.lineCount
  let cursorRow = if w.wrap: rows.rowOf(cursor) else: cursor.line
  let first = if w.wrap: rows[cursorRow].first else: 0
  let line = e.line(cursor.line)
  let cursorColumn = columnOf(line, cursor.col, first = first)
  if state.reveal:
    if cursorRow < state.top: state.top = cursorRow
    elif cursorRow >= state.top+inner.height: state.top = cursorRow-inner.height+1
    state.scroll = if w.wrap: 0 else: followCursor(state.scroll, cursorColumn,
      columnOf(line, line.len), inner.width, w.scrollMargin)
    state.reveal = false
  if w.wrap: state.scroll = 0
  state.top = clamp(state.top, 0, max(0, rowCount-inner.height))
  if e.isEmpty and w.placeholder.len > 0:
    buf.writeClipped(inner.x, inner.y, w.placeholder, inner.width,
      style.patch(w.theme.placeholder))
  else:
    let (a, b) = e.selection
    let selecting = focused and a != b
    var marks = e.extmarks
    if w.highlighter != nil:
      let theme = defaultSyntaxTheme()
      for c in w.highlighter(e.text,filetype(w.language)):
        marks.add Extmark(first: c.first,last: c.last,style: theme.resolve(c.scope))
    if w.detectLinks:
      for hit in detectLinks(e.text):
        marks.add Extmark(first: hit.first,last: hit.last,style: initStyle().withLink(hit.url).underlined)
    for row in 0..<inner.height:
      let r = state.top+row
      if r >= rowCount: break
      let (i, rowFirst, rowLast) = if w.wrap: rows[r] else: (r, 0, e.line(r).len)
      var selFrom, selTo = -1
      var trailing = false
      if selecting and i >= a.line and i <= b.line:
        selFrom = (if i == a.line: a.col else: 0) - rowFirst
        selTo = (if i == b.line: b.col else: e.line(i).len) - rowFirst
        trailing = i < b.line and rowLast == e.line(i).len
      renderTextLine(buf, inner.x, inner.y+row, inner.width, e.line(i)[rowFirst..<rowLast],
        state.scroll, selFrom, selTo, trailing, "", style, w.theme.selection)
      if margin > 0:
        buf.setSpan(inner.x-margin,inner.y+row,w.gutter.label(i+w.gutter.first,margin,rowFirst>0),margin)
      if marks.len > 0:
        let start = e.offsetOf(pos(i,rowFirst))
        let stop = start+rowLast-rowFirst
        for mark in marks:
          if mark.first > stop or mark.last < start: continue
          let x = inner.x+columnOf(e.line(i),rowFirst+max(0,mark.first-start),first = rowFirst)-state.scroll
          let right = inner.x+columnOf(e.line(i),rowFirst+min(stop,mark.last)-start,first = rowFirst)-state.scroll
          if min(inner.right,right) > max(inner.x,x):
            buf.setStyle(initRect(max(inner.x,x),inner.y+row,min(inner.right,right)-max(inner.x,x),1),mark.style)
          if mark.virtual.len > 0 and mark.first >= start and x in inner.x..<inner.right and
              (mark.first < stop or rowLast == e.line(i).len):
            buf.setStringn(x,inner.y+row,mark.virtual,inner.right-x,mark.style)
  let visible = cursorRow >= state.top and cursorRow < state.top+inner.height and
    cursorColumn >= state.scroll and cursorColumn < state.scroll+inner.width
  if focused and state.enabled and not state.readOnly and visible:
    state.cursor = some(initPosition(inner.x+cursorColumn-state.scroll,
      inner.y+cursorRow-state.top))

proc renderControl*(frame: var Frame, fm: var FocusManager, w: TextArea, area: Rect,
    state: var TextAreaState) =
  fm.register(state.id, area, state.enabled, textEntry = state.enabled and not state.readOnly)
  w.render(area, frame.buffer[], state, fm.isFocused(state.id))
  if state.cursor.isSome: frame.setCursorPosition(state.cursor.get)

proc scrollBy*(state: var TextAreaState, rows: int) =
  ## Scrolls the view by lines, or visual rows when wrapping, without moving the cursor;
  ## rendering clamps the result.
  state.top = max(0, state.top+rows)

proc handle*(state: var TextAreaState, route: Route,
    keymap: Keymap = standardKeymap): EventResult =
  ## Enter inserts a line break; Tab is never consumed so focus traversal keeps working.
  ## The wheel scrolls three lines.
  if not route.targets(state.id) or not state.enabled: return
  let event = route.event
  if event.kind == EventKind.Mouse:
    let m = event.mouse
    case m.kind
    of MouseEventKind.ScrollUp: state.scrollBy(-3); return consumed()
    of MouseEventKind.ScrollDown: state.scrollBy(3); return consumed()
    of MouseEventKind.Down, MouseEventKind.Drag:
      if m.button != some(MouseButton.Left): return
      let row = state.top+m.row-state.area.y
      let column = max(0, state.scroll+m.column-state.area.x)
      let extend = m.kind == MouseEventKind.Drag or KeyModifier.Shift in m.modifiers
      let rows = state.visualRows
      if rows.len > 0:
        state.editor.moveTo(state.editor.posAtRow(rows, row, column), extend)
      else:
        let line = clamp(row, 0, state.editor.lineCount-1)
        state.editor.moveTo(pos(line, colAtColumn(state.editor.line(line), column)), extend)
      return consumed()
    else: return
  handleText(state.editor, route, [TextAreaContext, TextContext], [state.keymap, keymap],
    state.readOnly, state.clipboard, state.id, max(1, state.area.height), "", state.visualRows)

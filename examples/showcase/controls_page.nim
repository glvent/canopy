## Interactive controls: a validated form, a tree with a context menu, a command palette, a
## dialog, and an Options panel with a checkbox, radio group and select behind a split pane, all
## driven by the opt-in interaction layer. Actions show toasts. The page routes every event
## itself through the shared focus manager.
import std/[monotimes, options, strutils]

import canopy
import canopy/runtime/terminal/input
import canopy/ui/controls/index as controls
import canopy/ui/animation/index as animation
import common

const help* = "Enter: start · Esc: leave · Ctrl+P: commands · right-click: menu"

let
  openPalette = actionId("showcase.palette")
  cmdFocusForm = actionId("showcase.focus-form")
  cmdFocusTree = actionId("showcase.focus-tree")
  cmdExpand = actionId("showcase.expand-all")
  cmdCollapse = actionId("showcase.collapse-all")
  cmdReset = actionId("showcase.reset")
  cmdAbout = actionId("showcase.about")
  confirmReset = actionId("showcase.confirm-reset")
  closeDialog = actionId("showcase.close-dialog")
  cmdOpenFile = actionId("showcase.open-file")
  cmdCopyName = actionId("showcase.copy-name")
  borderTypes = [BorderType.Rounded, BorderType.Plain, BorderType.Double]

var
  keys = block:
    var k = defaultKeymap()
    k.bindKey(GlobalContext, "ctrl+p", openPalette)
    k
  form = block:
    var f = initFormState(controlId("profile"))
    f.addField(controlId("name"), "Name", required = true, help = "Unicode is fine: Zoë, 世界, 👋")
    f.addField(controlId("email"), "Email", required = true)
    f.addValidator(controlId("email"), proc(v: string): string =
      if v.len > 0 and ('@' notin v or v.endsWith("@")): "Use an address like ada@example.com"
      else: "")
    f.addField(controlId("password"), "Password", mask = "•",
      validators = [minGraphemes(8)], help = "At least 8 characters; copy is disabled")
    f.addAreaField(controlId("bio"), "Bio", rows = 3, help = "Enter adds a line")
    f
  tree = initTreeState(controlId("files"))
  items = @[
    treeItem("src", "src", [treeItem("core", "core", [treeItem("buffer", "buffer.nim"),
      treeItem("layout", "layout.nim")]), treeItem("ui", "ui", [treeItem("controls",
      "controls", [treeItem("textinput", "textinput.nim"), treeItem("palette", "palette.nim")]),
      treeItem("widgets", "widgets")])]),
    treeItem("docs", "docs", [treeItem("interaction", "interaction.md"),
      treeItem("input", "input.md")]),
    treeItem("readme", "README.md")]
  palette = initPaletteState(controlId("palette"))
  registry = initCommandRegistry([
    command("focus-form", "Focus form", cmdFocusForm),
    command("focus-tree", "Focus file tree", cmdFocusTree),
    command("expand", "Expand all folders", cmdExpand),
    command("collapse", "Collapse all folders", cmdCollapse),
    command("reset", "Reset form…", cmdReset, description = "asks first"),
    command("about", "About the interaction layer", cmdAbout)])
  dialog = initDialogState(controlId("dialog"), [dialogButton("ok", "OK", closeDialog)])
  dialogTitle, dialogBody: string
  split = initSplitPaneState(controlId("split"), position = high(int), minFirst = 40,
    minSecond = 24)
  motionBox = initCheckboxState(controlId("motion"))
  borders = initRadioGroupState(controlId("borders"))
  borderGroup = initRadioGroup(["Rounded", "Square", "Double"])
  accentSelect = initSelectState(controlId("accent"))
  menu = initMenuState(controlId("file-menu"))
  menuTarget = ""
  toasts = initToastQueue()
  clock = getMonoTime()
  status = "Nothing yet"
  redraw = false

proc theme(): ControlTheme =
  ## The control styles follow the showcase palette, with filled accent rows.
  result = controlTheme(scheme)
  result.highlight = highlight()
  result.match = accent().bold().underlined()
  result.label = initStyle().bold()

proc showDialog(title, body: string, buttons: openArray[tuple[name, label: string,
    action: ActionId]]) =
  dialogTitle = title
  dialogBody = body
  dialog = initDialogState(controlId("dialog"), buttons)
  dialog.open(fm)

proc expandAll(list: openArray[TreeItem]) =
  for item in list:
    if item.children.len > 0:
      tree.expand(item.id)
      expandAll(item.children)

proc notify(text: string) =
  status = text
  toasts.push(text, clock)

proc renderOptions(frame: var Frame, area: Rect, t: ControlTheme) =
  let options = panel("Options")
  frame.renderWidget(options, area)
  let inner = options.inner(area)
  let rows = vertical([length(1), length(1), length(1), length(3), length(1), length(1),
    length(1), fill()]).split(inner)
  motionBox.checked = animator.reducedMotion
  frame.renderControl(fm, initCheckbox("Reduced motion", t), rows[0], motionBox)
  frame.renderWidget(initParagraph("Borders").withStyle(muted()), rows[2])
  frame.renderControl(fm, initRadioGroup(borderGroup.options, theme = t), rows[3], borders)
  frame.renderWidget(initParagraph("Accent").withStyle(muted()), rows[5])
  accentSelect.selected = themeIndex
  frame.renderControl(fm, initSelect(themeNames, t), rows[6], accentSelect)

proc render*(frame: var Frame, area: Rect) =
  ## Registration runs inside the showcase's normal draw; a focus change found while committing
  ## the frame asks for one more redraw through `update`.
  let t = theme()
  fm.beginFrame()
  let halves = frame.renderControl(fm, initSplitPane(t), area, split)
  renderOptions(frame, halves[1], t)
  let columns = horizontal([fill(), length(34)]).split(halves[0])
  let formBlock = panel("Profile")
  frame.renderWidget(formBlock, columns[0])
  frame.renderControl(fm, initForm(t, submitLabel = "Save"), formBlock.inner(columns[0]), form)
  let side = vertical([fill(), length(4)]).split(columns[1])
  var treeBlock = panel("Files")
  if fm.isFocused(tree.id): treeBlock = treeBlock.withBorderStyle(accent())
  frame.renderControl(fm, initTreeView(t).withBlock(treeBlock), side[0], tree, items)
  frame.renderWidget(initParagraph(initText([initLine(initSpan(status, accent())),
    initLine(initSpan(if fm.focused.isSome: "Focus: " & $fm.focused.get else:
    "Press Enter or click a field", muted()))])).withWrap(true).withBlock(panel("Last action")),
    side[1])
  frame.renderDropdown(fm, initSelect(themeNames, t), area, accentSelect)
  frame.renderControl(fm, initMenu(t), area, menu)
  frame.renderControl(fm, initPalette(theme = t), area, palette, registry)
  frame.renderControl(fm, initDialog(dialogTitle, dialogBody, t), area, dialog)
  # Inside the panels' bottom-right border, so toasts do not cover the frame lines.
  initToastView(t).render(initRect(area.x, area.y, max(0, area.width - 2), max(0, area.height - 1)),
    frame.buffer[], toasts)
  if fm.endFrame(): redraw = true
  if not palette.isOpen and not dialog.isOpen and not menu.isOpen and not accentSelect.isOpen:
    for box in [columns[0], side[0], side[1], halves[1]]: frame.hoverPanel(box)
  if fm.pointer.isSome:
    let hit = fm.hitTest(fm.pointer.get)
    if hit.isSome and hit.get.enabled:
      frame.hoverRow(hit.get.hitArea)

proc perform(r: EventResult) =
  if r.action.isNone: return
  let a = r.action.get
  if a == FormSubmit:
    notify("Saved " & form.value(controlId("name")))
    showDialog("Saved", "Profile for " & form.value(controlId("name")) & " saved.",
      [dialogButton("ok", "OK", closeDialog)])
  elif a == FormReset: notify("Form reset")
  elif a == ListActivate: notify("Opened " & r.subject)
  elif a == cmdOpenFile: notify("Opened " & menuTarget)
  elif a == cmdCopyName: notify("Copied " & menuTarget)
  elif a == CheckboxToggle:
    animator.reducedMotion = motionBox.checked
    notify("Reduced motion " & (if motionBox.checked: "on" else: "off"))
  elif a == RadioSelect:
    panelBorder = borderTypes[borders.selected]
    notify(borderGroup.options[borders.selected] & " borders")
  elif a == SelectChoose:
    setTheme(accentSelect.selected)
    notify(themeNames[themeIndex] & " accent")
  elif a == cmdFocusForm: fm.focus(form.fields[0].id); status = "Focused the form"
  elif a == cmdFocusTree: fm.focus(tree.id); status = "Focused the tree"
  elif a == cmdExpand: expandAll(items); notify("Expanded all folders")
  elif a == cmdCollapse: tree.expanded.clear(); notify("Collapsed all folders")
  elif a == cmdReset:
    showDialog("Reset form?", "All fields return to their initial values.",
      [dialogButton("reset", "Reset", confirmReset), dialogButton("keep", "Keep", closeDialog)])
  elif a == confirmReset: form.resetForm(); notify("Form reset")
  elif a == cmdAbout:
    showDialog("Interaction layer", "Focus, keymaps, text editing, forms, palette, tree and " &
      "dialogs are opt-in: import canopy/ui/controls/index. The app owns every state value.",
      [dialogButton("ok", "OK", closeDialog)])
  elif a == PaletteDismiss: status = "Palette dismissed"

proc handle*(event: input.Event): bool =
  ## Returns true when the page consumed the event, so showcase shortcuts see only the rest.
  if event.kind == input.EventKind.Resize: fm.markGeometryStale()
  let route = fm.route(event)
  var r = palette.handle(registry, fm, route, keys)
  if not r.consumed: r = dialog.handle(fm, route, keys)
  if not r.consumed: r = menu.handle(fm, route, keys)
  if not r.consumed: r = accentSelect.handle(initSelect(themeNames), fm, route, keys)
  if not r.consumed and route.allowsApplication:
    if event.kind == input.EventKind.Mouse and event.mouse.kind == MouseEventKind.Down and
        event.mouse.button == some(MouseButton.Right) and route.targets(tree.id):
      # Right-click a file row for its context menu.
      let i = tree.offset + event.mouse.row - tree.area.y
      if i in 0..<tree.rows.len:
        menuTarget = tree.rows[i].label
        menu.items = @[command("open", "Open " & menuTarget, cmdOpenFile),
          command("copy", "Copy name", cmdCopyName),
          command("collapse", "Collapse all folders", cmdCollapse)]
        menu.openAt(fm, event.mousePosition)
        return true
    r = form.handle(fm, route, keys)
    if not r.consumed: r = tree.handle(items, route, keys)
    if not r.consumed: r = split.handle(route, keys)
    if not r.consumed: r = motionBox.handle(route, keys)
    if not r.consumed: r = borders.handle(borderGroup, route, keys)
  if not r.consumed: r = fm.handleTraversal(route, keys)
  if not r.consumed:
    let action = keys.resolveApplication(route)
    if action == some(openPalette):
      palette.open(fm)
      return true
  perform(r)
  if r.consumed: return true
  if not event.isPress or route.modal.isSome: return route.modal.isSome
  # Keyboard entry and exit: Enter starts at the first field, Escape leaves the controls so
  # Tab and the number keys switch pages again.
  if event.key.code == KeyCode.Enter and fm.focused.isNone:
    fm.focusFirst()
    return true
  if event.key.code == KeyCode.Escape and fm.focused.isSome:
    fm.clearFocus()
    return true
  # While a control has focus, plain characters belong to it, not to showcase shortcuts.
  fm.focused.isSome and event.key.text.len > 0 and
    (event.key.modifiers * {KeyModifier.Control, KeyModifier.Alt}) == {}

proc eventTime*(now: MonoTime) =
  ## Sets the clock toasts are timed from to the time of the event about to be handled; the
  ## clock `update` set before the wait is stale after an idle stretch.
  clock = now

proc update*(now: MonoTime, active: bool): int =
  ## Asks for a redraw after a focus change or when a toast expires, and wakes for the next one.
  clock = now
  if not active: return -1
  if toasts.prune(now) or redraw:
    redraw = false
    return 0
  toasts.msLeft(now)

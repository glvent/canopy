import std/[unittest, os, json]
import canopy
import canopy/ui/controls/index
import canopy/ui/widgets/[gutter, code]
import ../support/paths

suite "Editor interoperability":
  test "UTF-16 limits in both setter orders":
    let cases = parseFile(FixturesDir/"opentui"/"input_max_length.json")["cases"]
    check cases.len == 14
    for row in cases:
      let a = row["input"]
      for before in [true,false]:
        var e = initEditor(a[0].getStr,newlinePolicy = NewlinePolicy.Strip,
          maxUtf16 = if before: a[1].getInt else: 0)
        if not before: e.setMaxUtf16(a[1].getInt)
        for _ in 0..<a[2].getInt: e.moveLeft(extend = true)
        e.insertText(a[3].getStr)
        check e.text == row["expected"].getStr
  test "programmatic controls round trip, paste stays sanitized":
    let cases = parseFile(FixturesDir/"opentui"/"editor_controls.json")["cases"]
    check cases.len == 10
    for row in cases:
      let a = row["input"]
      let multiline = a[0].getStr == "textarea"
      var e = initEditor(if a[1].getStr == "constructor": a[2].getStr else: "",
        multiline, maxUtf16 = if multiline: 0 else: 6,literal = true)
      case a[1].getStr
      of "insert": e.insertLiteral(a[2].getStr)
      of "value": e.setText(a[2].getStr,literal = true)
      else: discard
      e.insertText("!")
      check e.text == row["expected"].getStr
    var e = initEditor()
    e.insertText("\e[31ma\a")
    check e.text == "a"
    check visibleCluster("\a") == "^G"
  test "marks move with edits, undo, redo and paint with gutters":
    var state = initTextAreaState(controlId("editor"),"let x = 1\nhttps://example.com")
    let id = state.editor.addExtmark(4,5,initStyle().bold,"!")
    state.editor.moveTo(pos(0,0))
    state.editor.insertText("界")
    check state.editor.extmarks[0].first == 7
    state.editor.undo()
    check state.editor.extmarks[0].first == 4
    state.editor.redo()
    var view = initTextArea()
    view.gutter = initLineNumbers()
    view.highlighter = lex
    view.language = "nim"
    view.detectLinks = true
    var buf = initBuffer(initRect(0,0,40,3))
    view.render(buf.area,buf,state)
    check buf[0,0].symbol == "1"
    check buf[8,0].symbol == "!"
    check buf[2,1].link.url == "https://example.com"
    state.editor.removeExtmark(id)
    check state.editor.extmarks.len == 0

import std/[unittest, tables]
import canopy
import canopy/ui/widgets/[code, gutter, markdown]

suite "Code and line numbers":
  test "language names, scopes and overlapping captures":
    check filetype("src/main.nim") == "nim"
    check filetype(".bashrc") == "bash"
    check filetype("js title") == "javascript"
    var code = initCode("xyz","nim",proc(s,l: string): seq[Capture] =
      @[Capture(first: 0,last: 3,scope: "keyword"),Capture(first: 1,last: 2,scope: "string.a.b")])
    code.theme["string.a"] = initStyle().bold
    check code.highlighted[0].spans[1].style == code.theme["string"]
    code.conceal["string.a.b"] = "…"
    check $code.highlighted[0] == "x…z"
  test "wrapping keeps wide graphemes and aligns continuation rows":
    var code = initCode("a界b\n3","nim")
    code.gutter = initLineNumbers()
    code.gutter.signs[1] = initSpan(">")
    code.wrap = CodeWrap.Char
    let rows = code.lines(5)
    check $rows[0] == "> a界"
    check $rows[1] == "  b"
    check $rows[2] == "2 3"
    check code.lines(0).len == 0
  test "fences use the supplied highlighter":
    var md = initMarkdown("~~~nim\nlet x = 1\n~~~")
    md.highlighter = lex
    check md.lines(40)[0].spans[0].style == defaultSyntaxTheme()["keyword"]
    check lex("echo $HOME", "sh").len == 2
    check lex("{\"k\": true}", "json").len == 2

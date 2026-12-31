## Tree-sitter v0.25.10 (da6fe9b), compiled only by this module. Grammar packages
## provide generated C languages and trusted highlight and injection queries.
import std/[os, strutils, tables]
import ../../ui/widgets/code

const vendor = currentSourcePath().parentDir.parentDir.parentDir/"vendor"/"treesitter"
{.passC: "-I\"" & vendor/"include" & "\" -I\"" & vendor/"src" & "\"".}
{.compile: vendor/"src"/"lib.c".}

{.push header: "<tree_sitter/api.h>".}
type
  Node {.importc: "TSNode", bycopy.} = object
    context: array[4,uint32]
    id, tree: pointer
  Hit {.importc: "TSQueryCapture", bycopy.} = object
    node: Node
    index: uint32
  Match {.importc: "TSQueryMatch", bycopy.} = object
    id: uint32
    pattern_index, capture_count: uint16
    captures: ptr UncheckedArray[Hit]
  Step {.importc: "TSQueryPredicateStep", bycopy.} = object
    kind {.importc: "type".}: cint
    value_id: uint32
  Point {.importc: "TSPoint", bycopy.} = object
    row, column: uint32
  Edit {.importc: "TSInputEdit", bycopy.} = object
    start_byte, old_end_byte, new_end_byte: uint32
    start_point, old_end_point, new_end_point: Point
{.push importc, cdecl.}
proc ts_parser_new(): pointer
proc ts_parser_delete(p: pointer)
proc ts_parser_set_language(p, lang: pointer): bool
proc ts_parser_parse_string(p, tree: pointer, s: cstring, size: uint32): pointer
proc ts_tree_edit(t: pointer, e: ptr Edit)
proc ts_tree_delete(t: pointer)
proc ts_tree_root_node(t: pointer): Node
proc ts_node_start_byte(n: Node): uint32
proc ts_node_end_byte(n: Node): uint32
proc ts_query_new(lang: pointer, query: cstring, size: uint32, offset, kind: ptr uint32): pointer
proc ts_query_delete(q: pointer)
proc ts_query_cursor_new(): pointer
proc ts_query_cursor_delete(c: pointer)
proc ts_query_cursor_exec(c,q: pointer, root: Node)
proc ts_query_cursor_next_match(c: pointer, m: ptr Match): bool
proc ts_query_capture_name_for_id(q: pointer, id: uint32, size: ptr uint32): cstring
proc ts_query_string_value_for_id(q: pointer, id: uint32, size: ptr uint32): cstring
proc ts_query_predicates_for_pattern(q: pointer, id: uint32, size: ptr uint32): ptr UncheckedArray[Step]
{.pop.}
{.pop.}

type
  GrammarState = object
    language*: string
    parser, tree, highlights, injections: pointer
    previous: string
    endpoint: Point
  TreeGrammar* = ref GrammarState ## Owns parser, queries and the previous tree. Use on one thread.

proc `=destroy`(g: GrammarState) =
  if g.tree != nil: ts_tree_delete(g.tree)
  if g.parser != nil: ts_parser_delete(g.parser)
  if g.highlights != nil: ts_query_delete(g.highlights)
  if g.injections != nil: ts_query_delete(g.injections)
  `=destroy`(g.language)
  `=destroy`(g.previous)

proc query(lang: pointer, source: string): pointer =
  if source.len == 0: return
  var offset, kind: uint32
  result = ts_query_new(lang,source.cstring,source.len.uint32,addr offset,addr kind)
  if result == nil: raise newException(ValueError,"invalid tree-sitter query at byte " & $offset)

proc initTreeGrammar*(language: string, lang: pointer, highlights: string,
                      injections = ""): TreeGrammar =
  ## lang must point to a static TSLanguage returned by a generated grammar.
  result = TreeGrammar(language: language, parser: ts_parser_new())
  if lang == nil or not ts_parser_set_language(result.parser, lang):
    raise newException(ValueError,"incompatible tree-sitter grammar " & language)
  result.highlights = query(lang,highlights)
  result.injections = query(lang,injections)

proc parse(g: TreeGrammar, source: string) =
  if g.tree != nil and g.previous == source: return
  if source.len.uint64 > high(uint32).uint64: raise newException(ValueError,"source too long")
  let append = g.tree != nil and source.startsWith(g.previous)
  var finish = if append: g.endpoint else: Point()
  for i in (if append: g.previous.len else: 0)..<source.len:
    if source[i] == '\n':
      inc finish.row
      finish.column = 0
    else: inc finish.column
  if append:
    var edit = Edit(start_byte: g.previous.len.uint32, old_end_byte: g.previous.len.uint32,
      new_end_byte: source.len.uint32, start_point: g.endpoint, old_end_point: g.endpoint,
      new_end_point: finish)
    ts_tree_edit(g.tree,addr edit)
  let fresh = ts_parser_parse_string(g.parser,if append: g.tree else: nil,
    source.cstring,source.len.uint32)
  if g.tree != nil: ts_tree_delete(g.tree)
  g.tree = fresh
  if fresh == nil: raise newException(ValueError,"tree-sitter parse failed")
  g.previous = source
  g.endpoint = finish

func matches(s, expr: string): bool =
  # Anchored literals, alternatives and simple character classes used by the bundled queries.
  if expr.startsWith("^(") and expr.endsWith(")$"): return s in expr[2..^3].split('|')
  if not expr.startsWith("^"): return expr in s
  var i = 1
  var pos = 0
  while i < expr.len:
    if expr[i] == '$': return pos == s.len
    if expr[i] != '[':
      if pos >= s.len or s[pos] != expr[i]: return false
      inc pos
      inc i
      continue
    inc i
    var chars: set[char]
    while i < expr.len and expr[i] != ']':
      if i+2 < expr.len and expr[i+1] == '-':
        for c in expr[i]..expr[i+2]: chars.incl c
        i += 3
      elif expr.continuesWith("\\d",i):
        chars = chars + Digits
        i += 2
      else:
        chars.incl expr[i]
        inc i
    inc i
    let modifier = if i < expr.len: expr[i] else: '\0'
    let before = pos
    while pos < s.len and s[pos] in chars:
      inc pos
      if modifier notin {'+','*'}: break
    if modifier != '*' and before == pos: return false
    if modifier in {'+','*'}: inc i
  true

proc accepts(q: pointer, m: Match, source: string, injection: var string): bool =
  var count, size: uint32
  let steps = ts_query_predicates_for_pattern(q,m.pattern_index,addr count)
  var args: seq[string]
  for i in 0..<count.int:
    let step = steps[i]
    case step.kind
    of 1:
      var value = ""
      for j in 0..<m.capture_count.int:
        let hit = m.captures[j]
        if hit.index == step.value_id:
          value = source[ts_node_start_byte(hit.node).int..<ts_node_end_byte(hit.node).int]
          break
      args.add value
    of 2: args.add $ts_query_string_value_for_id(q,step.value_id,addr size)
    else:
      if args.len >= 3:
        case args[0]
        of "eq?":
          if args[1] != args[2]: return false
        of "not-eq?":
          if args[1] == args[2]: return false
        of "match?", "lua-match?":
          if not matches(args[1],args[2]): return false
        of "not-match?":
          if matches(args[1],args[2]): return false
        of "any-of?":
          if args[1] notin args[2..^1]: return false
        of "set!":
          if args[1] == "injection.language": injection = args[2]
        else: return false
      args.setLen(0)
  true

proc collect(grammars: Table[string,TreeGrammar], source, language: string,
             offset, depth: int, output: var seq[Capture]) =
  if depth > 8 or language notin grammars: return
  let g = grammars[language]
  g.parse(source)
  var nested: seq[Capture]
  for q in [g.highlights,g.injections]:
    if q == nil: continue
    let cursor = ts_query_cursor_new()
    defer: ts_query_cursor_delete(cursor)
    ts_query_cursor_exec(cursor,q,ts_tree_root_node(g.tree))
    var m: Match
    while ts_query_cursor_next_match(cursor,addr m):
      var injection = ""
      if not accepts(q,m,source,injection): continue
      var content: Capture
      for i in 0..<m.capture_count.int:
        let hit = m.captures[i]
        var size: uint32
        let name = $ts_query_capture_name_for_id(q,hit.index,addr size)
        let a = ts_node_start_byte(hit.node).int
        let b = ts_node_end_byte(hit.node).int
        if name == "injection.language": injection = filetype(source[a..<b])
        elif name == "injection.content": content = Capture(first: a,last: b)
        elif q == g.highlights and not name.startsWith("_"):
          output.add Capture(first: a+offset,last: b+offset,scope: name)
      if injection.len > 0 and content.last > content.first:
        content.scope = injection
        nested.add content
  # No live cursor may outlast the tree if an injection reuses this grammar.
  for c in nested:
    if c.scope == language and c.last-c.first == source.len: continue
    collect(grammars,source[c.first..<c.last],c.scope,offset+c.first,depth+1,output)

proc treeHighlighter*(languages: openArray[TreeGrammar]): Highlighter =
  ## Reuse this closure between frames to retain append-only incremental parsing.
  var grammars: Table[string,TreeGrammar]
  for lang in languages: grammars[lang.language] = lang
  result = proc(source, language: string): seq[Capture] =
    if language notin grammars: return lex(source,language)
    collect(grammars,source,language,0,0,result)

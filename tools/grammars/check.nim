import canopy/ext/treesitter/treesitter
import canopy_grammars/[bash, c, go, javascript, json, markdown, markdown_inline, nim, python, rust, typescript, tsx, yaml, zig]
let languages = @[bashGrammar(), cGrammar(), goGrammar(), javascriptGrammar(), jsonGrammar(), markdownGrammar(), markdown_inlineGrammar(), nimGrammar(), pythonGrammar(), rustGrammar(), typescriptGrammar(), tsxGrammar(), yamlGrammar(), zigGrammar()]
let highlight = treeHighlighter(languages)
for grammar in languages: discard highlight("x = 1", grammar.language)
doAssert highlight("{\"key\": 12}", "json").len > 0
let first = highlight("[1", "json")
let second = highlight("[1, 2]", "json")
doAssert second.len > first.len
let nested = highlight("~~~json\n42\n~~~", "markdown")
var found = false
for item in nested:
  if item.scope == "number" and item.first == 8 and item.last == 10: found = true
doAssert found

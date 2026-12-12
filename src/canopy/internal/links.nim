## Shared plain-text link detection.
import std/strutils
type LinkRange* = tuple[first,last: int, url: string]

func linkAt*(text: string, at: int): LinkRange =
  if at > 0 and text[at-1] notin Whitespace + {'(', '[', '<', '*', '~', '"', '\''}: return
  for prefix in ["https://","http://","ftp://","www."]:
    if not text.continuesWith(prefix, at): continue
    var stop = at + prefix.len
    var parens = 0
    while stop < text.len and text[stop] notin Whitespace + {'<','>','"', '\'', '\x60'}:
      if text[stop] == '(': inc parens
      if text[stop] == ')':
        if parens == 0: break
        dec parens
      inc stop
    while stop > at+prefix.len and text[stop-1] in {'.',',',':',';','!','?','*','~',']'}: dec stop
    if stop > at+prefix.len:
      return (at,stop,(if prefix == "www.": "http://" else: "") & text[at..<stop])

func detectLinks*(text: string): seq[LinkRange] =
  ## Byte ranges for plain URLs, without trailing sentence punctuation.
  var i = 0
  while i < text.len:
    let hit = linkAt(text,i)
    if hit.last > i:
      result.add hit
      i = hit.last
    else: inc i

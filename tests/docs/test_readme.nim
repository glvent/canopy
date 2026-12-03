import std/[os, strutils, unittest]

const Root = currentSourcePath.parentDir.parentDir.parentDir

suite "README":
  test "the quick start is examples/hello.nim without its doc comment":
    let readme = readFile(Root / "README.md")
    let start = readme.find("```nim\n")
    check start >= 0
    let body = readme[start + 7 ..< readme.find("```", start + 7)]
    var example = readFile(Root / "examples" / "hello.nim")
    while example.startsWith("##"): example = example[example.find('\n') + 1 .. ^1]
    check body.strip == example.strip

  test "the screenshot it shows exists":
    check fileExists(Root / "docs" / "images" / "hello.svg")

## Typed theme colors: JSON round trips and the control styles derived from them.
import std/[json, options, os, unittest]

import canopy
import canopy/ui/controls/index as controls

suite "theme colors":
  test "JSON round trips every field and keeps missing fields from the base":
    var colors = defaultThemeColors()
    colors.accent = rgbColor(154, 165, 177); colors.surface = indexedColor(236)
    check themeColorsFromJson(colors.toJson) == colors
    let partial = themeColorsFromJson(parseJson("""{"accent": "Magenta"}"""))
    check partial.accent == color(ColorKind.Magenta)
    check partial.text == defaultThemeColors().text
    check themeColorsFromJson(parseJson("{}"), colors) == colors

  test "invalid documents raise ValueError":
    expect ValueError: discard themeColorsFromJson(parseJson("[]"))
    expect ValueError: discard themeColorsFromJson(parseJson("""{"accnet": "Red"}"""))
    expect ValueError: discard themeColorsFromJson(parseJson("""{"accent": "Purple"}"""))

  test "save and load preserve the colors":
    let path = getTempDir() / "canopy-theme-colors.json"
    defer: removeFile(path)
    var colors = defaultThemeColors()
    colors.error = rgbColor(217, 142, 142)
    colors.saveThemeColors(path)
    check loadThemeColors(path) == colors
    check readFile(path)[^1] == '\n'

  test "control styles come from the colors and keep state modifiers":
    var colors = defaultThemeColors()
    colors.accent = rgbColor(1, 2, 3); colors.faint = indexedColor(240)
    let theme = controlTheme(colors)
    check theme.focusedBorder.fg == some(colors.accent)
    check theme.placeholder.fg == some(colors.faint)
    check theme.highlight.bg == some(colors.raisedSurface)
    check Modifier.Bold in theme.focused.addModifiers
    check Modifier.Dim in theme.disabled.addModifiers
    check Modifier.Underlined in theme.hovered.addModifiers
    check theme.marker == defaultTheme().marker

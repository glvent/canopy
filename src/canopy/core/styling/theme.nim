## Portable theme JSON: object mapping application names to Style objects, and typed color
## tokens (`ThemeColors`, a Canopy extension) that an application and the controls derive their
## styles from.
import std/[tables, json]

import ./style
export tables, style

type
  Theme* = Table[string, Style]
  ThemeColors* = object
    ## The colors an application is drawn with. Styles derive from these, so a palette swap is
    ## one value; `controlTheme` in `canopy/ui/controls` turns them into control styles.
    background*: Color    ## Behind everything.
    surface*: Color       ## Panels, pills and other raised areas.
    raisedSurface*: Color ## Rows under the pointer or selected, keycaps, code.
    border*: Color        ## Panel and field borders.
    text*: Color          ## Body text.
    muted*: Color         ## Secondary text.
    faint*: Color         ## Hints, gutters and placeholders.
    accent*: Color        ## Focus, titles and the main action.
    success*, warning*, error*, info*: Color

proc toJson*(theme: Theme): JsonNode =
  result = newJObject()
  for name, style in theme: result[name] = style.toJson

proc themeFromJson*(node: JsonNode): Theme =
  ## Raises ValueError when the document is not an object of valid Style values.
  if node.kind != JObject: raise newException(ValueError, "Theme must be an object")
  for name, style in node: result[name] = styleFromJson(style)

proc loadTheme*(path: string): Theme = themeFromJson(parseFile(path))
proc saveTheme*(theme: Theme, path: string) = writeFile(path, pretty(theme.toJson)&"\n")
  ## Overwrites `path` with pretty-printed JSON and a trailing newline.

func defaultThemeColors*(): ThemeColors =
  ## Sixteen named colors on the terminal's own background and foreground, so the palette
  ## follows the user's terminal scheme.
  ThemeColors(background: color(ColorKind.Reset), surface: color(ColorKind.Black),
    raisedSurface: color(ColorKind.DarkGray), border: color(ColorKind.DarkGray),
    text: color(ColorKind.Reset), muted: color(ColorKind.Gray), faint: color(ColorKind.DarkGray),
    accent: color(ColorKind.Cyan), success: color(ColorKind.Green),
    warning: color(ColorKind.Yellow), error: color(ColorKind.LightRed),
    info: color(ColorKind.LightBlue))

proc toJson*(colors: ThemeColors): JsonNode =
  ## An object with one color per field, in `colorFromJson`'s shape and declaration order.
  result = newJObject()
  for name, value in colors.fieldPairs: result[name] = value.toJson

proc themeColorsFromJson*(node: JsonNode, base = defaultThemeColors()): ThemeColors =
  ## Fields missing from the document keep their value in `base`. Raises ValueError when the
  ## document is not an object, names an unknown field or holds an invalid color.
  if node.kind != JObject: raise newException(ValueError, "ThemeColors must be an object")
  result = base
  for key, value in node:
    var found = false
    for name, field in result.fieldPairs:
      if name == key:
        field = colorFromJson(value); found = true
    if not found: raise newException(ValueError, "unknown ThemeColors field: " & key)

proc loadThemeColors*(path: string, base = defaultThemeColors()): ThemeColors =
  themeColorsFromJson(parseFile(path), base)
proc saveThemeColors*(colors: ThemeColors, path: string) =
  ## Overwrites `path` with pretty-printed JSON and a trailing newline.
  writeFile(path, pretty(colors.toJson) & "\n")

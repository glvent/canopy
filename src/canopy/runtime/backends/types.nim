## Backend-wide terminal operation types.
import ../../core/layout/geometry
import ../terminal/protocols
export geometry, protocols

type
  ClearType* {.pure.} = enum All, AfterCursor, BeforeCursor, CurrentLine, UntilNewLine
  ## Values map to DEC erase sequences used by viewport clearing fallbacks.
  CursorStyle* {.pure.} = enum
    ## Cursor shapes for DECSCUSR (Canopy extension); `Default` is the user's configured shape.
    Default, BlinkingBlock, SteadyBlock, BlinkingUnderline, SteadyUnderline, BlinkingBar, SteadyBar
  WindowSize* = object
    columnsRows*: Size
    pixels*: Size

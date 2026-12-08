## The measuring contract for widgets (Canopy extension).
##
## A widget whose height depends on the width it is given implements
##
## ```nim
## proc measure*(widget: MyWidget, width: int): int
## ```
##
## returning the rows it needs to render in full at an outer `width` of columns, borders and
## padding included. `Paragraph`, `List`, `Block`, `Text`, `Line` and `Span` implement it.
## Containers that lay out children of unknown height, such as a scrolling view, call
## `measureHeight` and never need to know the widget's type.
##
## The contract is duck-typed like `render`: `measureHeight` finds `measure` with `mixin`, so the
## proc only has to be visible where `measureHeight` is called.

template hasMeasure*(widget: typed): bool =
  ## Whether a `measure(widget, width)` is visible here, at compile time.
  mixin measure
  compiles(measure(widget, 0))

proc measureHeight*[W](widget: W, width: int): int =
  ## Rows `widget` needs at `width`, never negative. A negative `width` counts as 0. Does not
  ## compile for a widget with no `measure`: test with `hasMeasure` first to fall back.
  mixin measure
  max(0, measure(widget, max(0, width)))

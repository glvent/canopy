## Helpers for interaction and control tests.
import std/options

import canopy/ui/controls/index
from canopy/runtime/backends/test import rowText, rows, findText
export rowText, rows, findText

proc id*(name: string): ControlId = controlId(name)

proc key*(code: KeyCode, mods: KeyModifiers = {}): Event = keyEvent(code, modifiers = mods)
proc ch*(text: string, mods: KeyModifiers = {}): Event =
  keyEvent(KeyCode.Character, text, mods)

proc paste*(text: string): Event = Event(kind: EventKind.Paste, text: text)
proc mouse*(kind: MouseEventKind, x, y: int, button = some(MouseButton.Left),
    mods: KeyModifiers = {}): Event =
  Event(kind: EventKind.Mouse, mouse: MouseEvent(kind: kind, column: x, row: y, button: button,
    modifiers: mods))

const
  ctrl* = {KeyModifier.Control}
  shift* = {KeyModifier.Shift}
  alt* = {KeyModifier.Alt}

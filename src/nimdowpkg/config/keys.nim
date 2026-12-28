import
  strutils,
  tables

import ../wl/protocols/river_window_management_v1
import ../wl/xkb

## Key helpers for River's xkb bindings (xkbcommon keysyms).

type Keysym* = uint32

const NoSymbol* = 0'u32

## A table of key modifier names to their respective River modifier masks.
## River has no equivalent of caps lock/mod2 (num lock): they are not
## accepted, since a binding would silently lose its modifier.
const ModifierTable* = {
  "control": RIVER_SEAT_V1_MODIFIERS_CTRL,
  "ctrl": RIVER_SEAT_V1_MODIFIERS_CTRL,
  "shift": RIVER_SEAT_V1_MODIFIERS_SHIFT,
  "alt": RIVER_SEAT_V1_MODIFIERS_MOD1,
  "super": RIVER_SEAT_V1_MODIFIERS_MOD4,
  "mod1": RIVER_SEAT_V1_MODIFIERS_MOD1,
  "mod3": RIVER_SEAT_V1_MODIFIERS_MOD3,
  "mod4": RIVER_SEAT_V1_MODIFIERS_MOD4,
  "mod5": RIVER_SEAT_V1_MODIFIERS_MOD5,
}.toTable()

const XKB_KEYSYM_CASE_INSENSITIVE = 1.cint

proc toKeysym*(key: string): Keysym =
  ## Converts a key name (e.g. "Return", "i", "comma", "1") to an xkbcommon keysym.
  ## Returns NoSymbol if the name is unknown.
  ##
  ## River matches a binding against the keysym of the physical key at its base
  ## level (shift is NOT applied; Super+Shift+1 matches the keysym `1`, not
  ## `exclam`) and requires the modifiers to match exactly. So letters must be
  ## lowercase: a config key "R" (keysym `R`, shift level) could never match.
  ## This holds for any cased keysym, not only ASCII ("Adiaeresis" is lowered too).
  ##
  ## Also takes punctuation itself ("/" for "slash"), "Enter" and "Esc".
  let name =
    case key.toLowerAscii
    of "enter": "Return"
    of "esc": "Escape"
    else: key
  if name.len == 1 and name[0] in {'!' .. '~'}:
    # The keysym of a printable ASCII character is its code.
    return xkb_keysym_to_lower(name[0].Keysym)
  result = xkb_keysym_from_name(name.cstring, 0)
  if result == NoSymbol:
    # "return" for "Return" and the like.
    result = xkb_keysym_from_name(name.cstring, XKB_KEYSYM_CASE_INSENSITIVE)
  result = xkb_keysym_to_lower(result)

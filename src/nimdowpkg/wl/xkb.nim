## Hand-written bindings to the parts of libxkbcommon that nimdow uses
## (keysym lookup, keymap compilation, keyboard state).

import ./pkgconfig
pkgConfig "xkbcommon"

const XkbHeader = "<xkbcommon/xkbcommon.h>"

type
  XkbRuleNames* {.importc: "struct xkb_rule_names", header: XkbHeader.} = object
    rules*, model*, layout*, variant*, options*: cstring

proc xkb_keysym_to_lower*(keysym: uint32): uint32 {.
  importc, cdecl, header: XkbHeader.}
proc xkb_keysym_from_name*(name: cstring, flags: cint): uint32 {.
  importc, cdecl, header: XkbHeader.}

proc xkb_context_new*(flags: cint): pointer {.importc, header: XkbHeader.}
proc xkb_keymap_new_from_names*(
  ctx: pointer, names: ptr XkbRuleNames, flags: cint
): pointer {.importc, header: XkbHeader.}
proc xkb_keymap_new_from_buffer*(ctx: pointer, buffer: cstring, length: csize_t,
  format, flags: cint): pointer {.importc, header: XkbHeader.}
proc xkb_keymap_get_as_string*(keymap: pointer, format: cint): cstring {.
  importc, header: XkbHeader.}
proc xkb_keymap_unref*(keymap: pointer) {.importc, header: XkbHeader.}
proc xkb_state_new*(keymap: pointer): pointer {.importc, header: XkbHeader.}
proc xkb_state_unref*(state: pointer) {.importc, header: XkbHeader.}
proc xkb_state_update_mask*(state: pointer, depressed, latched, locked, depressedLayout,
  latchedLayout, lockedLayout: uint32): cint {.importc, header: XkbHeader.}
proc xkb_state_key_get_one_sym*(state: pointer, key: uint32): uint32
  {.importc, header: XkbHeader.}

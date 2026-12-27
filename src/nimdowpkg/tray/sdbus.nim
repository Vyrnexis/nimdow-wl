## Minimal hand-written bindings to sd-bus (libsystemd): just what the system
## tray needs. Every call here is non-blocking except `sd_bus_open_user`
## (connect + Hello, done once at startup).

# sd-bus comes from libsystemd on Linux and from basu elsewhere (or with
# -d:useBasu). With -d:noTray neither is needed, see sdbus_stub.c.
when not defined(noTray):
  import ../wl/pkgconfig

  when defined(useBasu) or not defined(linux):
    pkgConfig "basu"
    {.passC: "-DNIMDOW_USE_BASU".}
  else:
    pkgConfig "libsystemd"

type
  SdBusObj = object
  SdBusMessageObj = object
  SdBusSlotObj = object
  SdBus* = ptr SdBusObj
  SdBusMessage* = ptr SdBusMessageObj
  SdBusSlot* = ptr SdBusSlotObj

  SdBusError* {.bycopy.} = object
    name*: cstring
    message*: cstring

  SdBusMessageHandler* = proc(m: SdBusMessage, userdata: pointer,
    err: ptr SdBusError): cint {.cdecl.}

const
  ## Flags of org.freedesktop.DBus.RequestName.
  DBUS_NAME_FLAG_DO_NOT_QUEUE* = 4'u32

proc toStr*(s: cstring): string =
  ## "" for a NULL string.
  if s == nil: "" else: $s

# --- connection ---

proc sd_bus_open_user*(bus: ptr SdBus): cint {.importc, cdecl.}
proc sd_bus_close*(bus: SdBus) {.importc, cdecl.}
proc sd_bus_unref*(bus: SdBus): SdBus {.importc, cdecl, discardable.}
proc sd_bus_get_fd*(bus: SdBus): cint {.importc, cdecl.}
proc sd_bus_get_events*(bus: SdBus): cint {.importc, cdecl.}
proc sd_bus_get_timeout*(bus: SdBus, usec: ptr uint64): cint {.importc, cdecl.}
proc sd_bus_process*(bus: SdBus, ret: ptr SdBusMessage): cint {.importc, cdecl.}
proc sd_bus_get_unique_name*(bus: SdBus, unique: ptr cstring): cint {.importc, cdecl.}

# --- slots ---

proc sd_bus_slot_unref*(slot: SdBusSlot): SdBusSlot {.importc, cdecl, discardable.}

# --- calls, signals, matches ---

proc sd_bus_call_method_async*(bus: SdBus, slot: ptr SdBusSlot,
    destination, path, ifaceName, member: cstring,
    callback: SdBusMessageHandler, userdata: pointer,
    types: cstring): cint {.importc, cdecl, varargs.}
proc sd_bus_match_signal_async*(bus: SdBus, slot: ptr SdBusSlot,
    sender, path, ifaceName, member: cstring,
    callback, installCallback: SdBusMessageHandler,
    userdata: pointer): cint {.importc, cdecl.}
  ## The match is installed in the background (`installCallback` may be nil).
proc sd_bus_emit_signal*(bus: SdBus, path, ifaceName, member: cstring,
    types: cstring): cint {.importc, cdecl, varargs.}
proc sd_bus_emit_properties_changed*(bus: SdBus, path, ifaceName,
    name: cstring): cint {.importc, cdecl, varargs.}
proc sd_bus_reply_method_return*(call: SdBusMessage, types: cstring): cint
  {.importc, cdecl, varargs.}

# --- messages ---

proc sd_bus_message_get_sender*(m: SdBusMessage): cstring {.importc, cdecl.}
proc sd_bus_message_get_path*(m: SdBusMessage): cstring {.importc, cdecl.}
proc sd_bus_message_get_member*(m: SdBusMessage): cstring {.importc, cdecl.}
proc sd_bus_message_is_method_error*(m: SdBusMessage, name: cstring): cint
  {.importc, cdecl.}
proc sd_bus_message_append*(m: SdBusMessage, types: cstring): cint
  {.importc, cdecl, varargs.}
proc sd_bus_message_append_strv*(m: SdBusMessage, l: cstringArray): cint
  {.importc, cdecl.}
proc sd_bus_message_read*(m: SdBusMessage, types: cstring): cint
  {.importc, cdecl, varargs.}
proc sd_bus_message_read_array*(m: SdBusMessage, kind: char,
    p: ptr pointer, size: ptr csize_t): cint {.importc, cdecl.}
proc sd_bus_message_skip*(m: SdBusMessage, types: cstring): cint {.importc, cdecl.}
proc sd_bus_message_peek_type*(m: SdBusMessage, kind: ptr char,
    contents: ptr cstring): cint {.importc, cdecl.}
proc sd_bus_message_enter_container*(m: SdBusMessage, kind: char,
    contents: cstring): cint {.importc, cdecl.}
proc sd_bus_message_exit_container*(m: SdBusMessage): cint {.importc, cdecl.}

# --- the watcher object (see watcher_vtable.c) ---

when defined(noTray):
  # Every function bound here, failing: `newTray` returns nil.
  {.compile: "sdbus_stub.c".}
else:
  {.compile: "watcher_vtable.c".}

proc nimdow_watcher_install*(bus: SdBus, slot: ptr SdBusSlot,
    userdata: pointer): cint {.importc, cdecl.}

# --- typed readers and iteration ---
# (sd_bus_message_read returns 0 at the end of an array.)

proc readStr*(m: SdBusMessage, dest: var string): bool =
  ## Reads a string ("s"); `dest` is only set when that worked.
  var s: cstring
  result = sd_bus_message_read(m, "s", addr s) > 0
  if result:
    dest = toStr(s)

proc readStr*(m: SdBusMessage): string =
  ## A string ("s"), "" when it cannot be read.
  discard m.readStr(result)

proc readPath*(m: SdBusMessage): string =
  ## An object path ("o"), "" when it cannot be read.
  var s: cstring
  if sd_bus_message_read(m, "o", addr s) > 0:
    result = toStr(s)

proc readBool*(m: SdBusMessage, default: bool): bool =
  ## A boolean ("b"), `default` when it cannot be read.
  var b: cint
  if sd_bus_message_read(m, "b", addr b) > 0: b != 0 else: default

proc readInt32*(m: SdBusMessage, default: int32): int32 =
  ## A 32-bit integer ("i"), `default` when it cannot be read.
  var i: cint
  if sd_bus_message_read(m, "i", addr i) > 0: i.int32 else: default

iterator dictEntries*(m: SdBusMessage, failed: var bool): (string, string) =
  ## Walks an `a{sv}`: yields each key and the signature of its value, with
  ## the message positioned inside the variant (read the value there, or leave
  ## it: whatever the caller did not read is skipped). The containers are
  ## closed after each entry. A malformed entry sets `failed` and ends the
  ## walk.
  if sd_bus_message_enter_container(m, 'a', "{sv}") > 0:
    while sd_bus_message_enter_container(m, 'e', "sv") > 0:
      var
        key: cstring
        kind: char
        contents: cstring
      if sd_bus_message_read(m, "s", addr key) < 0 or
          sd_bus_message_peek_type(m, addr kind, addr contents) < 0 or
          sd_bus_message_enter_container(m, 'v', contents) < 0:
        failed = true
        discard sd_bus_message_exit_container(m)  # dict entry
        break
      yield (toStr(key), toStr(contents))
      if sd_bus_message_peek_type(m, addr kind, addr contents) > 0:
        # The value was not (fully) read.
        discard sd_bus_message_skip(m, nil)
      discard sd_bus_message_exit_container(m)  # variant
      discard sd_bus_message_exit_container(m)  # dict entry
    discard sd_bus_message_exit_container(m)

iterator dictEntries*(m: SdBusMessage): (string, string) =
  ## `dictEntries` for callers that do not care about a malformed entry.
  var failed = false
  for entry in m.dictEntries(failed):
    yield entry

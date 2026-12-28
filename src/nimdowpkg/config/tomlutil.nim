import
  std/editdistance,
  options,
  parsetoml,
  strutils

import ../sys/logger

# Typed accessors for TOML table values. The `require*` procs raise a ValueError
# for a value of the wrong type or out of range and give none for a missing key.
# The `get*` procs build on them: the error is logged and yields none instead, so
# the caller keeps its default.

proc didYouMean*(name: string, known: openArray[string]): string =
  ## ", did you mean "gapSize"?" for the most similar known name, "" if none is close.
  var
    best = max(1, name.len div 3) + 1
    match = ""
  for candidate in known:
    let distance = editDistanceAscii(name.toLowerAscii, candidate.toLowerAscii)
    if distance < best:
      best = distance
      match = candidate
  if match.len > 0:
    result = ", did you mean \"" & match & "\"?"

proc reportUnknown*(table: TomlTableRef, where: string, known: openArray[string]) =
  ## Logs the keys of the table that nimdow-wl does not know.
  for key in table.keys:
    if key notin known:
      log where & ": unknown key \"" & key & "\"" & didYouMean(key, known), lvlWarn

proc requireInt*(table: TomlTableRef, name: string, min = int.low): Option[int] =
  ## Raises for a non-integer or for a value below `min`.
  if not table.hasKey(name):
    return
  let value = table[name]
  if value.kind != TomlValueKind.Int:
    raise newException(ValueError, name & " is not an integer value!")
  if value.intVal < min:
    raise newException(ValueError, name & " must be at least " & $min & "!")
  result = some(value.intVal.int)

proc requireStr*(table: TomlTableRef, name: string): Option[string] =
  ## Raises for a non-string value.
  if not table.hasKey(name):
    return
  let value = table[name]
  if value.kind != TomlValueKind.String:
    raise newException(ValueError, name & " is not a string!")
  result = some(value.stringVal)

proc getInt*(table: TomlTableRef, name: string, min = int.low, max = int.high): Option[int] =
  ## A value below `min` is rejected; one above `max` is clamped to it.
  try:
    result = table.requireInt(name, min)
  except ValueError:
    log getCurrentExceptionMsg(), lvlWarn
    return
  if result.isSome and result.get > max:
    log name & " must be at most " & $max & "; using " & $max, lvlWarn
    result = some(max)

proc getStr*(table: TomlTableRef, name: string): Option[string] =
  try:
    result = table.requireStr(name)
  except ValueError:
    log getCurrentExceptionMsg(), lvlWarn

proc getBool*(table: TomlTableRef, name: string): Option[bool] =
  if not table.hasKey(name):
    return
  let value = table[name]
  if value.kind != TomlValueKind.Bool:
    log name & " is not true/false!", lvlWarn
  else:
    result = some(value.boolVal)

proc getFloat*(table: TomlTableRef, name: string, min, max: float): Option[float] =
  if not table.hasKey(name):
    return
  let value = table[name]
  var number: float
  case value.kind
  of TomlValueKind.Int: number = value.intVal.float
  of TomlValueKind.Float: number = value.floatVal
  else:
    log name & " is not a number!", lvlWarn
    return
  # Written so that NaN is rejected too.
  if not (number >= min and number <= max):
    log name & " must be between " & $min & " and " & $max & "!", lvlWarn
  else:
    result = some(number)

proc parseHex*(text: string): Option[int] =
  ## Parses "rrggbb", "#rrggbb" or "0xrrggbb": exactly six hex digits.
  var digits = text.strip()
  if digits.startsWith('#'):
    digits = digits[1 .. ^1]
  elif digits.startsWith("0x") or digits.startsWith("0X"):
    digits = digits[2 .. ^1]
  if digits.len != 6:
    return
  for c in digits:
    if c notin HexDigits:
      return
  result = some(fromHex[int](digits))

proc getHex*(table: TomlTableRef, name: string): Option[int] =
  ## A non-string value is already reported by `getStr`.
  let text = table.getStr(name)
  if text.isNone:
    return
  result = parseHex(text.get)
  if result.isNone:
    log name & " is not a valid hex color: \"" & text.get & "\"", lvlWarn

proc setNum*[T: SomeInteger](
  target: var T, table: TomlTableRef, name: string, min = 0, max = int.high
) =
  ## Sets `target` from an integer config value, if present and valid.
  let value = table.getInt(name, min, max)
  if value.isSome:
    target = T(value.get)

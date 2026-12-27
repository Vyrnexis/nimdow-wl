## Checks and cleanup of strings that arrive over D-Bus (pure, no D-Bus).
##
## The name validators follow the D-Bus specification. They are written here
## because basu (the sd-bus library used outside Linux) lacks
## sd_bus_service_name_is_valid and sd_bus_object_path_is_valid.

import std/strutils

const
  MaxNameLen = 255
  ## Longest label or tooltip string kept, in bytes.
  MaxTextLen* = 1024

proc validBusName*(name: string): bool =
  ## A well-known ("org.kde.Foo") or unique (":1.2") bus name.
  if name.len == 0 or name.len > MaxNameLen:
    return false
  let unique = name[0] == ':'
  var
    elements = 0
    atStart = true
  for i in int(unique) ..< name.len:
    let c = name[i]
    if c == '.':
      if atStart:
        return false
      atStart = true
    # Only the elements of a unique name may start with a digit.
    elif c in Letters + {'_', '-'} or (c in Digits and (unique or not atStart)):
      if atStart:
        inc elements
      atStart = false
    else:
      return false
  not atStart and elements >= 2

proc validObjectPath*(path: string): bool =
  if path.len == 0 or path[0] != '/':
    return false
  for i in 1 ..< path.len:
    if path[i] == '/':
      if path[i - 1] == '/':
        return false
    elif path[i] notin Letters + Digits + {'_'}:
      return false
  path.len == 1 or path[^1] != '/'

proc cleanText*(s: string): string =
  ## At most MaxTextLen bytes, cut between UTF-8 characters, with control
  ## characters (except the newline, which separates tooltip lines) replaced
  ## by spaces.
  var stop = min(s.len, MaxTextLen)
  if stop < s.len:
    while stop > 0 and (s[stop].ord and 0xC0) == 0x80:
      dec stop
  result = newStringOfCap(stop)
  var i = 0
  while i < stop:
    let c = s[i]
    if c == '\xC2' and i + 1 < stop and s[i + 1] in {'\x80' .. '\x9F'}:
      # A C1 control character.
      result.add ' '
      i += 2
      continue
    result.add(if (c < ' ' and c != '\n') or c == '\x7F': ' ' else: c)
    inc i

proc plainText*(markup: string): string =
  ## Simple markup (tags, a few entities) removed; `<br>` and `</p>` become
  ## line breaks. A '<' that does not open a tag ("CPU < 50%") is kept.
  var
    text = ""
    i = 0
  while i < markup.len:
    if markup[i] == '<' and i + 1 < markup.len and markup[i + 1] in Letters + {'/', '!'}:
      let close = markup.find('>', i + 1)
      if close > 0 and markup.find('<', i + 1, close) < 0:
        let name = markup[i + 1 ..< close].toLowerAscii().strip(chars = {'/', ' '})
        if name.startsWith("br") or name == "p":
          text.add '\n'
        i = close + 1
        continue
    text.add markup[i]
    inc i
  result = text.multiReplace(("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"),
    ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&"))

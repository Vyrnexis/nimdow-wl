## Reads what the `[status]` command prints (pure, no I/O): plain text, one line
## per update, or the i3bar protocol (https://i3wm.org/docs/i3bar-protocol.html).
## i3bar blocks are translated to the bar's own status text, one segment each.

import std/[json, options, strutils]

import ../tray/dbustext

const
  ## A line or update longer than this is dropped.
  MaxPending = 256 * 1024
  UrgentColors = "\e[38;2;255;255;255m\e[48;2;144;0;0m"
  ResetColors = "\e[0m"

type
  ReaderMode = enum
    rmStart, rmText, rmBlocks

  BlockId = object
    name, instance: string

  StatusReader* = object
    mode: ReaderMode
    clickEvents: bool
    ## Input that is not a complete line or update yet, scanned up to `pos`.
    pending: string
    pos: int
    ## State of the scan of an i3bar stream, which is one endless array of
    ## updates: updates are delimited by their brackets, not by lines.
    depth: int
    updateStart: int
    inString, escaped: bool
    ## What the segments of the last status are.
    blocks: seq[BlockId]

  BlockClick* = object
    button*: int
    ## Position on the screen, in the bar, and in the block.
    x*, y*, outputX*, outputY*, relativeX*, relativeY*: int
    width*, height*: int

proc wantsClicks*(this: StatusReader): bool = this.clickEvents

proc sgrColor(node: JsonNode, code: string): string =
  ## "#rrggbb" or "#rrggbbaa" (the alpha is ignored) as an escape sequence.
  let hex = node.getStr()
  if hex.len notin {7, 9} or hex[0] != '#' or not hex[1 .. ^1].allCharsInSet(HexDigits):
    return ""
  "\e[" & code & ";2;" & $fromHex[int](hex[1 .. 2]) & ";" & $fromHex[int](hex[3 .. 4]) &
    ";" & $fromHex[int](hex[5 .. 6]) & "m"

proc blockText(b: JsonNode): string =
  result = b{"full_text"}.getStr()
  if b{"markup"}.getStr() == "pango":
    result = plainText(result)
  # Escape sequences and segment separators are ours only.
  for c in result.mitems:
    if c < ' ':
      c = ' '

proc renderBlocks(this: var StatusReader, update: JsonNode): string =
  this.blocks.setLen 0
  var gap = ""
  for b in update:
    let text = blockText(b)
    if text.len == 0:
      continue
    if this.blocks.len > 0:
      result.add gap
    this.blocks.add BlockId(name: b{"name"}.getStr(), instance: b{"instance"}.getStr())
    result.add if b{"urgent"}.getBool(): UrgentColors
      else: sgrColor(b{"color"}, "38") & sgrColor(b{"background"}, "48")
    result.add text & ResetColors
    # What follows this block: powerline themes turn both of these off.
    gap =
      if b{"separator"}.getBool(true): " \x1F| "
      elif b{"separator_block_width"}.getInt(9) > 0: " \x1F"
      else: "\x1F"
  if gap.len > 1:
    result.add ' '

proc feedLines(this: var StatusReader): Option[string] =
  ## The last complete line; a header line switches to the i3bar protocol.
  var start = 0
  # What was read is removed once at the end: line by line it would take
  # quadratic time.
  defer:
    this.pending = this.pending.substr(start)
    this.pos = if this.mode == rmBlocks: 0 else: this.pending.len
  while true:
    let stop = this.pending.find('\n', max(start, this.pos))
    if stop < 0:
      return
    var line = this.pending[start ..< stop]
    line.removeSuffix '\r'
    start = stop + 1
    if this.mode == rmStart:
      this.mode = rmText
      if line.startsWith('{'):
        let header = try: parseJson(line) except CatchableError: nil
        if header != nil and header.hasKey("version"):
          this.mode = rmBlocks
          this.clickEvents = header{"click_events"}.getBool()
          return none(string)
    result = some(line)

proc feedBlocks(this: var StatusReader): Option[string] =
  ## The last complete update.
  var last = 0 .. -1
  while this.pos < this.pending.len:
    let c = this.pending[this.pos]
    if this.inString:
      if this.escaped: this.escaped = false
      elif c == '\\': this.escaped = true
      elif c == '"': this.inString = false
    else:
      case c
      of '"':
        this.inString = true
      of '[', '{':
        inc this.depth
        if this.depth == 2:
          this.updateStart = this.pos
      of ']', '}':
        if this.depth == 2:
          last = this.updateStart .. this.pos
        this.depth = max(0, this.depth - 1)
      else:
        discard
    inc this.pos

  if last.len > 0:
    let update = try: parseJson(this.pending[last]) except CatchableError: nil
    if update != nil and update.kind == JArray:
      result = some(this.renderBlocks(update))
  # Only an unfinished update is kept.
  if this.depth < 2:
    this.pending.setLen 0
    this.pos = 0
  elif this.updateStart > 0:
    this.pending.delete 0 ..< this.updateStart
    this.pos -= this.updateStart
    this.updateStart = 0

proc feed*(this: var StatusReader, data: string): Option[string] =
  ## Takes the next piece of output. Returns the status text if it holds a
  ## complete update (the last one, if there are more).
  this.pending.add data
  if this.mode != rmBlocks:
    result = this.feedLines()
  if this.mode == rmBlocks:
    result = this.feedBlocks()
  if this.pending.len > MaxPending:
    # Text: the rest of the line will show up as one. i3bar: up to the next
    # balanced bracket, at worst some updates are lost.
    this.pending.setLen 0
    this.pos = 0
    this.updateStart = 0

proc clickMessage*(this: StatusReader, segment: int, click: BlockClick): string =
  ## The i3bar click event for a segment (0: the first). Empty if there is no such block.
  if not this.clickEvents or segment notin 0 .. this.blocks.high:
    return
  let id = this.blocks[segment]
  var event = %*{
    "button": click.button, "modifiers": [], "x": click.x, "y": click.y,
    "relative_x": click.relativeX, "relative_y": click.relativeY,
    "output_x": click.outputX, "output_y": click.outputY,
    "width": click.width, "height": click.height
  }
  if id.name.len > 0: event["name"] = %id.name
  if id.instance.len > 0: event["instance"] = %id.instance
  $event

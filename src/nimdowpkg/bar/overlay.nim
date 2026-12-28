## The hotkey overlay: every key binding of the loaded config, listed in
## sections, or what is wrong with that config. `overlayContent` and
## `problemContent` build the text; `HotkeyOverlay`
## shows it as a `river_shell_surface_v1`, drawn with cairo + pango like the bar
## (same fonts and colors, fractional scale through wp_viewporter) and closed
## by a click. The surface only exists while the overlay is open and is only
## redrawn when the content, the output size or the scale changed.
##
## `flush` must only be called during a render sequence.

import
  std/[tables, strutils, unicode, wordwrap, sequtils],
  fonts,
  statusbar,
  types,
  ../config/configloader,
  ../wl/cairo,
  ../wl/shellsurface,
  ../wl/protocols/river_window_management_v1,
  ../wm/commands

# ---------------------------------------------------------------------------
# Content
# ---------------------------------------------------------------------------

type
  Section = enum
    secWindows = "Windows", secFloating = "Floating", secTags = "Tags",
    secLayout = "Layout", secMonitors = "Monitors", secScratchpad = "Scratchpad",
    secLaunch = "Launch", secMedia = "Media & hardware", secSession = "Session"

  OverlayRow = object
    label, keys: string

  OverlaySection = object
    title: string
    rows: seq[OverlayRow]

proc info(command: WMCommand): tuple[section: Section, label: string] =
  ## Where a control is listed and how it reads. Exhaustive: a new control
  ## does not compile until it has an entry here.
  case command
  of wmcFocusNext: (secWindows, "Focus next window")
  of wmcFocusPrevious: (secWindows, "Focus previous window")
  of wmcMoveWindowNext: (secWindows, "Move window down the stack")
  of wmcMoveWindowPrevious: (secWindows, "Move window up the stack")
  of wmcToggleFullscreen: (secWindows, "Toggle fullscreen")
  of wmcDestroySelectedWindow: (secWindows, "Close window")
  of wmcToggleFloating: (secFloating, "Toggle floating")
  of wmcCenterFloating: (secFloating, "Center floating window")
  of wmcMoveFloatingLeft: (secFloating, "Move floating window left")
  of wmcMoveFloatingDown: (secFloating, "Move floating window down")
  of wmcMoveFloatingUp: (secFloating, "Move floating window up")
  of wmcMoveFloatingRight: (secFloating, "Move floating window right")
  of wmcResizeFloatingNarrower: (secFloating, "Make floating window narrower")
  of wmcResizeFloatingWider: (secFloating, "Make floating window wider")
  of wmcResizeFloatingShorter: (secFloating, "Make floating window shorter")
  of wmcResizeFloatingTaller: (secFloating, "Make floating window taller")
  of wmcGoToTag: (secTags, "Go to tag")
  of wmcGoToLeftTag: (secTags, "Go to the tag on the left")
  of wmcGoToRightTag: (secTags, "Go to the tag on the right")
  of wmcGoToPreviousTag: (secTags, "Go to the previous tag")
  of wmcMoveWindowToTag: (secTags, "Move window to tag")
  of wmcMoveWindowToLeftTag: (secTags, "Move window to the tag on the left")
  of wmcMoveWindowToRightTag: (secTags, "Move window to the tag on the right")
  of wmcMoveWindowToPreviousTag: (secTags, "Move window to the previous tag")
  of wmcToggleTagView: (secTags, "Show or hide tag")
  of wmcToggleWindowTag: (secTags, "Add or remove window on tag")
  of wmcIncreaseMasterCount: (secLayout, "More master windows")
  of wmcDecreaseMasterCount: (secLayout, "Fewer master windows")
  of wmcIncreaseMasterWidth: (secLayout, "Widen master area or column")
  of wmcDecreaseMasterWidth: (secLayout, "Narrow master area or column")
  of wmcRotateClients: (secLayout, "Rotate windows")
  of wmcToggleLayout: (secLayout, "Switch between master and scrolling layout")
  of wmcFocusLeft: (secWindows, "Focus window on the left")
  of wmcFocusRight: (secWindows, "Focus window on the right")
  of wmcFocusUp: (secWindows, "Focus window above")
  of wmcFocusDown: (secWindows, "Focus window below")
  of wmcMoveWindowLeft: (secWindows, "Move window left")
  of wmcMoveWindowRight: (secWindows, "Move window right")
  of wmcMoveWindowUp: (secWindows, "Move window up")
  of wmcMoveWindowDown: (secWindows, "Move window down")
  of wmcStackWindowLeft: (secLayout, "Join or leave column to the left")
  of wmcStackWindowRight: (secLayout, "Join or leave column to the right")
  of wmcCycleColumnWidth: (secLayout, "Next column width")
  of wmcToggleColumnFullWidth: (secLayout, "Toggle full column width")
  of wmcCenterColumn: (secLayout, "Center column")
  of wmcToggleStatusBar: (secLayout, "Toggle status bar")
  of wmcFocusPreviousMonitor: (secMonitors, "Focus previous monitor")
  of wmcFocusNextMonitor: (secMonitors, "Focus next monitor")
  of wmcMoveWindowToPreviousMonitor: (secMonitors, "Move window to previous monitor")
  of wmcMoveWindowToNextMonitor: (secMonitors, "Move window to next monitor")
  of wmcMoveWindowToScratchpad: (secScratchpad, "Move window to scratchpad")
  of wmcPopScratchpad: (secScratchpad, "Show scratchpad window")
  of wmcToggleHotkeyOverlay: (secSession, "Show key bindings")
  of wmcLockSession: (secSession, "Lock screen")
  of wmcReloadConfig: (secSession, "Reload config")
  of wmcExitSession: (secSession, "Exit")
  of wmcStatus: (secSession, "Set status text")
  of wmcDumpState: (secSession, "Dump state")

const
  modifierNames = [
    (RIVER_SEAT_V1_MODIFIERS_MOD4, "Super"), (RIVER_SEAT_V1_MODIFIERS_CTRL, "Ctrl"),
    (RIVER_SEAT_V1_MODIFIERS_MOD1, "Alt"), (RIVER_SEAT_V1_MODIFIERS_SHIFT, "Shift"),
    (RIVER_SEAT_V1_MODIFIERS_MOD3, "Mod3"), (RIVER_SEAT_V1_MODIFIERS_MOD5, "Mod5")
  ]
  keyNames = {
    "return": "Enter", "kp_enter": "Enter", "space": "Space", "escape": "Esc",
    "comma": ",", "period": ".", "slash": "/", "backslash": "\\", "minus": "-",
    "equal": "=", "semicolon": ";", "apostrophe": "'", "grave": "`",
    "bracketleft": "[", "bracketright": "]",
    "xf86audioraisevolume": "Volume up", "xf86audiolowervolume": "Volume down",
    "xf86audiomute": "Mute", "xf86audiomicmute": "Mic mute",
    "xf86monbrightnessup": "Brightness up", "xf86monbrightnessdown": "Brightness down",
    "xf86kbdbrightnessup": "Keyboard light up", "xf86kbdbrightnessdown": "Keyboard light down",
    "xf86audioplay": "Play/pause", "xf86audionext": "Next track",
    "xf86audioprev": "Previous track", "xf86audiostop": "Stop"
  }.toTable

proc keyName(key: string): string =
  ## A key as it reads on screen: "Return" is "Enter", "j" is "J".
  let known = keyNames.getOrDefault(key.toLowerAscii)
  if known.len > 0: known
  elif key.len == 1: key.toUpperAscii
  elif key.toLowerAscii.startsWith("xf86"): key[4 .. ^1]
  else: key

proc keysText(modifiers: uint32, keys: seq[string]): string =
  ## "Super + Shift + J". Keys that are a run of digits are shown as a range
  ## ("Super + 1–9"), other keys are listed ("Super + Left / Right").
  for (mask, name) in modifierNames:
    if (modifiers and mask) != 0:
      result.add name & " + "
  var run = keys.len >= 3
  for i, key in keys:
    if key.len != 1 or key[0] notin {'0' .. '9'} or (i > 0 and key[0] != keys[i - 1][0].succ):
      run = false
  if run:
    return result & keys[0] & "–" & keys[^1]
  for i, key in keys:
    if i > 0:
      result.add " / "
    result.add keyName(key)

proc shorten(command: string, maxLen = 30): string =
  let text = command.strip()
  if text.runeLen <= maxLen: text else: text.runeSubStr(0, maxLen - 1) & "…"

proc overlayContent(config: Config): seq[OverlaySection] =
  ## The bound keys by section, in config order. Controls and click regions
  ## without keys do not appear; empty sections are left out.
  type Entry = object
    binding: Binding
    modifiers: uint32
    keys: seq[string]
  var entries: seq[Entry]
  for combo, binding in config.bindings.pairs:
    var found = false
    for entry in entries.mitems:
      if entry.binding == binding and entry.modifiers == combo.modifiers:
        entry.keys.add combo.key
        found = true
        break
    if not found:
      entries.add Entry(binding: binding, modifiers: combo.modifiers, keys: @[combo.key])
  var rows: array[Section, seq[OverlayRow]]
  for entry in entries:
    var section: Section
    var label: string
    if entry.binding.isProcess:
      section = secLaunch
      for key in entry.keys:
        if key.toLowerAscii.startsWith("xf86") or key.toLowerAscii == "print":
          section = secMedia
      label = if entry.binding.description.len > 0: entry.binding.description
        else: shorten(entry.binding.name)
    else:
      let command = parseCommand(entry.binding.name)
      if command.isNone:
        continue
      (section, label) = info(command.get)
      if entry.binding.argument.len > 0:
        label.add " " & entry.binding.argument
    rows[section].add OverlayRow(label: label, keys: keysText(entry.modifiers, entry.keys))
  for section in Section:
    if rows[section].len > 0:
      result.add OverlaySection(title: $section, rows: rows[section])

proc problemContent(problems: seq[string]): seq[OverlaySection] =
  ## The problems found while loading the config, wrapped.
  const
    maxProblems = 15
    lineLength = 90
  var rows: seq[OverlayRow]
  for problem in problems[0 ..< min(problems.len, maxProblems)]:
    for i, line in problem.wrapWords(lineLength).splitLines().toSeq:
      rows.add OverlayRow(label: (if i == 0: "• " else: "   ") & line)
  if problems.len > maxProblems:
    rows.add OverlayRow(label: "… and " & $(problems.len - maxProblems) & " more")
  @[
    OverlaySection(title: "Problems in the config file", rows: rows),
    OverlaySection(title: "Fix them and reload the config. Escape closes this list.")
  ]

# ---------------------------------------------------------------------------
# Layout and drawing
# ---------------------------------------------------------------------------

const
  border = 2
  pad = 20
  columnGap = 40
  keyGap = 24
  rowPad = 4
  sectionGap = 12
  ## The part of the output the overlay may use.
  screenPercent = 90

type
  ## What the layout and the buffer are made from.
  DrawKey = object
    areaWidth, areaHeight, scale120, gen: int

  Column = object
    first, last: int
    labelWidth, keysWidth: int

  HotkeyOverlay* = ref object
    ctx: BarContext
    ## The config the content was built from.
    config*: Config
    settings: BarSettings
    fonts: FontSet
    sections: seq[OverlaySection]
    ## It lists the config's problems instead of the key bindings.
    showsProblems*: bool
    ## Incremented when the content changed.
    gen: int
    ## Nil while closed.
    surf: ShellSurface
    target: InputTarget
    ## The overlay was clicked (handled by the window manager).
    clicked*: bool
    columns: seq[Column]
    ## The size of the content, and of the overlay: the content is scaled down
    ## when it does not fit the output.
    contentWidth, contentHeight, width, height, rowHeight: int
    laid, drawn: DrawKey
    hasLaid, hasDrawn: bool

proc newHotkeyOverlay*(ctx: BarContext): HotkeyOverlay =
  HotkeyOverlay(ctx: ctx)

proc isOpen*(this: HotkeyOverlay): bool = this.surf != nil

proc setContent*(
  this: HotkeyOverlay, config: Config, settings: BarSettings, problems: seq[string]
) =
  this.config = config
  this.settings = settings
  this.fonts = this.ctx.fontSetFor(settings.fonts)
  this.showsProblems = problems.len > 0
  this.sections = if this.showsProblems: problemContent(problems) else: overlayContent(config)
  if this.sections.len == 0:
    # Not a sliver: one row.
    this.sections = @[OverlaySection(title: "No key bindings")]
  inc this.gen

proc open*(this: HotkeyOverlay, scale120: int) =
  if this.isOpen:
    return
  let
    ctx = this.ctx
    overlay = this
  this.surf = ctx.newShellSurface("nimdow-overlay", scale120, proc() =
    overlay.target.scale120 = overlay.surf.scaled.scale120
    ctx.wake()
  )
  this.target = InputTarget(
    surface: this.surf.scaled.surface, scale120: this.surf.scaled.scale120,
    button: proc(button, x, y: int) =
      # Only the left button closes it: scrolling and the other buttons do not.
      if button != 1:
        return
      overlay.clicked = true
      ctx.wake()
  )
  ctx.targets.add this.target
  this.hasLaid = false
  this.hasDrawn = false
  this.clicked = false

proc close*(this: HotkeyOverlay) =
  if not this.isOpen:
    return
  this.ctx.removeTarget(this.target)
  this.surf.destroy()
  this.surf = nil
  this.target = nil

proc sectionHeight(this: HotkeyOverlay, section: int): int =
  (1 + this.sections[section].rows.len) * this.rowHeight + sectionGap

proc pack(this: HotkeyOverlay, limit: int): seq[Column] =
  ## Fills columns with whole sections, a new column when the next does not fit.
  var y = 0
  for i in 0 ..< this.sections.len:
    let h = this.sectionHeight(i)
    if result.len == 0 or y + h > limit:
      result.add Column(first: i, last: i)
      y = 0
    result[^1].last = i
    y += h

proc computeLayout(this: HotkeyOverlay, areaWidth, areaHeight: int) =
  ## Columns, as few as fit the output, and the size of the overlay (logical pixels).
  let desc = this.fonts.primary
  var
    labelWidths, keysWidths: seq[int]
    tallest, total = 0
  # Measured like drawn: with the device scale, so the font metrics match.
  withMeasureCr(this.surf.scaled.scale120, cr):
    this.rowHeight = textSize(cr, "Ag", desc).h + rowPad
    for i, section in this.sections:
      var label = textSize(cr, section.title, desc).w
      var keys = 0
      for row in section.rows:
        label = max(label, textSize(cr, row.label, desc).w)
        keys = max(keys, textSize(cr, row.keys, desc).w)
      labelWidths.add label
      keysWidths.add keys
      tallest = max(tallest, this.sectionHeight(i))
      total += this.sectionHeight(i)

  let availHeight = areaHeight * screenPercent div 100 - 2 * (pad + border)
  var limit = availHeight
  if this.sections.len > 0:
    # Balance the columns: the least height that keeps their number.
    let count = this.pack(availHeight).len
    limit = max(tallest, total div count)
    while limit < availHeight and this.pack(limit).len > count:
      limit += this.rowHeight
    limit = min(limit, availHeight)
  this.columns = this.pack(limit)
  var columnsHeight = 0
  this.contentWidth = 2 * (pad + border) - columnGap
  for column in this.columns.mitems:
    var height = 0
    for i in column.first .. column.last:
      column.labelWidth = max(column.labelWidth, labelWidths[i])
      column.keysWidth = max(column.keysWidth, keysWidths[i])
      height += this.sectionHeight(i)
    columnsHeight = max(columnsHeight, height - sectionGap)
    this.contentWidth += columnGap + column.labelWidth + keyGap + column.keysWidth
  this.contentHeight = columnsHeight + 2 * (pad + border)
  let shrink = min(1.0, min(
    areaWidth.float * screenPercent / 100 / this.contentWidth.float,
    areaHeight.float * screenPercent / 100 / this.contentHeight.float
  ))
  this.width = int(this.contentWidth.float * shrink)
  this.height = int(this.contentHeight.float * shrink)

proc draw(this: HotkeyOverlay, cr: Cairo) =
  ## Draws the content at its full size (scaled down to the overlay's).
  let
    settings = this.settings
    desc = this.fonts.primary
    background = toColor(settings.bgColor, settings.transparency)
    frame = toColor(settings.menuBorderColor)
    normal = toColor(settings.fgColor)
    heading = toColor(settings.selectionColor)
    keys = toColor(settings.hasWindowsColor)
  proc show(color: Color, text: string, x, y: int) =
    cr.drawText(text, desc, color, x, y + rowPad div 2)
  cr.fillRect(frame, 0, 0, this.contentWidth, this.contentHeight, true)
  cr.fillRect(background, border, border, this.contentWidth - 2 * border,
    this.contentHeight - 2 * border, true)
  var x = pad + border
  for column in this.columns:
    var y = pad + border
    for i in column.first .. column.last:
      let section = this.sections[i]
      show(heading, section.title, x, y)
      y += this.rowHeight
      for row in section.rows:
        show(normal, row.label, x, y)
        show(keys, row.keys, x + column.labelWidth + keyGap, y)
        y += this.rowHeight
      y += sectionGap
    x += column.labelWidth + keyGap + column.keysWidth + columnGap

proc flush*(this: HotkeyOverlay, x, y, width, height: int) =
  ## Centers the overlay in the output area, puts it on top of everything and
  ## redraws it if needed. Render sequence only.
  if not this.isOpen:
    return
  let key = DrawKey(
    areaWidth: width, areaHeight: height, scale120: this.surf.scaled.scale120, gen: this.gen
  )
  if not this.hasLaid or this.laid != key:
    this.computeLayout(width, height)
    this.laid = key
    this.hasLaid = true
  river_node_v1_set_position(
    this.surf.node, (x + (width - this.width) div 2).int32, (y + (height - this.height) div 2).int32
  )
  river_node_v1_place_top(this.surf.node)
  if this.hasDrawn and this.drawn == key:
    return
  if this.width <= 0 or this.height <= 0:
    return
  if this.surf.present(this.width, this.height, proc(cr: Cairo) = this.draw(cr),
      this.contentWidth, this.contentHeight):
    this.drawn = key
    this.hasDrawn = true

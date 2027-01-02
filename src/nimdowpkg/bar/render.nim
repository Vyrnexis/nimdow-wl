import
  std/[unicode, strutils, tables, math],
  types,
  fonts,
  statusparse,
  ../sys/logger,
  ../config/configloader,
  ../config/tagsettings,
  ../wl/cairo,
  ../wl/cursor,
  ../wl/shm,
  ../tray/tray,
  ../wl/protocols/[river_window_management_v1, viewporter, fractional_scale_v1]

const
  boxWidth = 4
  rightPadding = 4
  ## Non-clickable space characters in front of the status.
  statusPadding = 2

# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------

proc tagLabels*(tagSettings: TagSettings): seq[string] =
  ## The texts of the tags, ready to be drawn.
  for tagSetting in tagSettings.values():
    result.add sanitize(tagSetting.displayString)

proc setText(this: StatusBar, text: string, desc: PangoFontDescription,
    ellipsizeWidth = -1): PangoLayout =
  ## Sets up the bar's layout for the text: only valid until the next call.
  ## `ellipsizeWidth` >= 0: the text is ellipsized to that many logical pixels.
  result = this.layout
  pango_layout_set_font_description(result, desc)
  pango_layout_set_text(result, text.cstring, text.len.cint)
  if ellipsizeWidth >= 0:
    pango_layout_set_width(result, (ellipsizeWidth * PANGO_SCALE).cint)
    pango_layout_set_ellipsize(result, PANGO_ELLIPSIZE_END)
  else:
    pango_layout_set_width(result, -1)
    pango_layout_set_ellipsize(result, PANGO_ELLIPSIZE_NONE)

proc pixelSize(layout: PangoLayout): tuple[w, h: int] =
  var w, h: cint
  pango_layout_get_pixel_size(layout, addr w, addr h)
  (w.int, h.int)

proc measure(layout: PangoLayout): TextInfo =
  ## Size of the laid out text.
  let (w, h) = layout.pixelSize()
  TextInfo(valid: true, width: w, height: h)

proc characterOffsets(layout: PangoLayout, text: string): seq[int] =
  ## The x offset of each character of the laid out text from its start. Costs a
  ## pango call per character: only used for the clicked region.
  result = newSeqOfCap[int](text.len)
  var i = 0
  while i < text.len:
    var rect: PangoRectangle
    pango_layout_index_to_pos(layout, i.cint, addr rect)
    result.add rect.x div PANGO_SCALE
    i += max(1, runeLenAt(text, i))

proc cellEnd(layout: PangoLayout, text: string, width, cell: int): int =
  ## x offset where the character `cell` of the laid out text ends.
  var i = 0
  for _ in 0 .. cell:
    i += max(1, runeLenAt(text, i))
  if i >= text.len:
    return width
  var rect: PangoRectangle
  pango_layout_index_to_pos(layout, i.cint, addr rect)
  rect.x div PANGO_SCALE

proc drawLayout(this: StatusBar, layout: PangoLayout, height, x: int, color: Color) =
  ## Draws an already laid out text of the given height at x, vertically
  ## centered in the bar.
  this.cr.showLayout(layout, color, x, (this.wanted.height - height) div 2)

proc fontFor(this: StatusBar, index: int): PangoFontDescription =
  if index == -1:
    return this.fonts.primary
  if index > this.fonts.fonts.high:
    if not this.fontErrorLogged:
      log "Unable to select font " & $index &
        ", too few fonts defined in config.", lvlError
      this.fontErrorLogged = true
    return this.fonts.primary
  return this.fonts.fonts[index]

proc blockMetricsFor(this: StatusBar, probe: string): BlockMetrics =
  ## Vertical extent of the colored backgrounds, from the ink of `probe`.
  ## Cached per config generation and scale (`checkMetrics`).
  let cached = this.blockMetrics
  if cached.valid and cached.probe == probe:
    return cached
  result = BlockMetrics(valid: true, probe: probe)
  let layout = this.setText(probe, this.fonts.primary)
  var
    ink, logical: PangoRectangle
    pixelW, logicalH: cint
  pango_layout_get_extents(layout, addr ink, addr logical)
  pango_layout_get_pixel_size(layout, addr pixelW, addr logicalH)
  if ink.height > 0:
    let
      # Same vertical position as drawLayout uses.
      textTop = ((this.wanted.height - logicalH) div 2).float
      top = textTop + ink.y.float / PANGO_SCALE
      bottom = top + ink.height.float / PANGO_SCALE
      sy = if this.wanted.height > 0: this.surf.pool.height.float / this.wanted.height.float
        else: 1.0
      snappedTop = max(0.0, floor(top * sy) / sy)
      snappedBottom = min(this.wanted.height.float, ceil(bottom * sy) / sy)
    result.top = snappedTop
    result.size = snappedBottom - snappedTop
  this.blockMetrics = result

proc checkMetrics(this: StatusBar) =
  ## Drops the cached measurements when the config or the scale changed.
  if this.metricsGen == this.wanted.configGen and this.metricsScale == this.wanted.scale120:
    return
  this.metricsGen = this.wanted.configGen
  this.metricsScale = this.wanted.scale120
  this.tagInfos.setLen 0
  this.titleInfo.valid = false
  this.blockMetrics.valid = false
  for run in this.parsed.runs.mitems:
    run.info.valid = false

proc renderStringRightAligned(
  this: StatusBar,
  defaultColor: Color,
  x, minX: int
): int {.discardable.} =
  ## Renders the parsed status right aligned to position x and records its
  ## clickable regions. The first `statusPadding` characters are not clickable.
  ## Nothing is drawn (or clickable) left of `minX`: a status that is too wide
  ## loses its start. Returns the x position where the string starts.

  # Measure the runs not measured yet (the layout is set up again to draw).
  var stringWidth = 0
  for run in this.parsed.runs.mitems:
    if run.isSeparator:
      continue
    if not run.info.valid:
      run.info = measure(this.setText(run.text, this.fontFor(run.font)))
    stringWidth += run.info.width

  # Colored backgrounds are drawn as a block lined up with the glyphs used
  # for block style statusbars. When the status uses Powerline separators
  # (U+E0A0..U+E0D7, e.g. from Nerd Fonts), the block matches their height:
  # many fonts draw them over the full line height, but their "Full block"
  # (U+2588) shorter, which left the separators sticking out of the segment.
  # Otherwise the "Full block" symbol is used.
  # The block is snapped outwards to whole physical pixels: at fractional
  # scales rounding it in logical units can leave the top or bottom pixel row
  # of a segment unpainted.
  let metrics = this.blockMetricsFor(if this.parsed.probe.len == 0: "█" else: this.parsed.probe)
  let
    # No ink to line up with: the whole bar height.
    blockTop = if metrics.size > 0: metrics.top else: 0.0
    blockHeight = if metrics.size > 0: metrics.size else: this.wanted.height.float
    firstRegion = this.clickables.len
    overflow = stringWidth > x - minX

  if overflow:
    cairo_save(this.cr)
    cairo_rectangle(this.cr, minX.cdouble, 0, max(0, x - minX).cdouble,
      this.wanted.height.cdouble)
    cairo_clip(this.cr)

  result = x - stringWidth
  var
    xLoc = x - stringWidth
    last = xLoc
    current = xLoc
    ## The first run of the region being collected, and its x.
    firstRun = 0
    firstX = xLoc
  for i, run in this.parsed.runs:
    if run.isSeparator:
      this.clickables.add Clickable(
        start: last, stop: current, kind: ckStatus, first: firstRun, last: i,
        textX: firstX
      )
      last = current
      firstRun = i + 1
      firstX = current
      continue
    if run.bg != -1:
      this.cr.fillRect(toColor(run.bg), xLoc, blockTop, run.info.width, blockHeight, true)
    let layout = this.setText(run.text, this.fontFor(run.font))
    this.drawLayout(
      layout, run.info.height, xLoc,
      if run.fg == -1: defaultColor else: toColor(run.fg)
    )
    if run.first < statusPadding:
      # The region starts after the padding characters.
      let padded = min(run.count, statusPadding - run.first)
      last = xLoc + cellEnd(layout, run.text, run.info.width, padded - 1)
    xLoc += run.info.width
    current = xLoc
  this.clickables.add Clickable(
    start: last, stop: current, kind: ckStatus, first: firstRun,
    last: this.parsed.runs.len, textX: firstX
  )

  if overflow:
    cairo_restore(this.cr)
    # Clip the click regions the same way: starts and stops stay in order (the
    # character offsets are relative to the start, `regionAt` clips them).
    for i in firstRegion ..< this.clickables.len:
      let start = max(this.clickables[i].start, minX)
      this.clickables[i].stop = max(this.clickables[i].stop, start)
      this.clickables[i].start = start
    result = minX

proc renderTags(this: StatusBar, startX = 0): int =
  # Tag rendering layout is as follows:
  # <space><box><tag text><space><space>
  # Each <space> is the same width as the <box>
  let
    bg = toColor(this.settings.bgColor, this.settings.transparency)

  var
    pad = this.settings.tagPadding.int
    textXPos: int = startX + pad
    i = 0
  for text in this.tagLabels:
    let state =
      if i < this.wanted.tags.len: this.wanted.tags[i]
      else: BarTag(empty: true)
    inc i

    var fgColor = toColor(this.settings.fgColor)
    if state.selected:
      fgColor = toColor(this.settings.selectionColor)
    elif not state.empty:
      fgColor = toColor(this.settings.hasWindowsColor)

    let layout = this.setText(text, this.fonts.primary)
    if this.tagInfos.len < i:
      this.tagInfos.setLen i
    if not this.tagInfos[i - 1].valid:
      this.tagInfos[i - 1] = measure(layout)
    let info = this.tagInfos[i - 1]

    if state.selected and this.settings.activeColor >= 0:
      let h = this.wanted.height.float
      this.cr.fillRounded(toColor(this.settings.activeColor), (textXPos - pad).float + 2,
        4, (info.width + pad * 2).float - 4, h - 8, (h - 8) / 2)

    if not state.empty:
      let boxXLoc = textXPos - pad div 2
      if this.settings.showIndicator:
        this.cr.fillRect(fgColor, boxXLoc, 0, 4, 4)
        if not state.hasCurrent:
          this.cr.fillRect(bg, boxXLoc + 1, 1, 2, 2, true)

    this.drawLayout(layout, info.height, textXPos, fgColor)
    this.clickables.add Clickable(
      start: textXPos - pad, stop: textXPos + info.width + pad, kind: ckTag,
      first: i - 1, textX: textXPos
    )
    textXPos += info.width + pad * 2

  return textXPos

proc renderLayoutLabel(this: StatusBar, x: int): int =
  ## The symbol of the viewed tag's layout, right after the tags as if it was one
  ## more. Returns where it ends.
  let text = sanitize(this.wanted.layoutLabel)
  if text.len == 0:
    return x
  let
    layout = this.setText(text, this.fonts.primary)
    info = measure(layout)
  this.drawLayout(layout, info.height, x, toColor(this.settings.fgColor))
  x + info.width + this.settings.tagPadding.int * 2

proc renderTray(this: StatusBar, minX: int): int =
  ## Draws the tray icons at the right edge, as many as fit right of `minX`.
  ## Returns the x position where the tray starts (the right edge when there
  ## are no icons).
  result = this.wanted.width - rightPadding
  this.trayRegions.setLen 0
  if this.wanted.trayVersion < 0 or this.tray == nil:
    return
  let
    allItems = this.tray.visibleItems()
    padding = max(0, this.settings.trayIconPadding.int)
    spacing = max(0, this.settings.trayIconSpacing.int)
    size = max(1, this.wanted.height - 2 * padding)
    pixels = max(1, (size * this.wanted.scale120 + 60) div 120)
    # n icons take n * size + (n - 1) * spacing.
    fits = (this.wanted.width - rightPadding - minX + spacing) div (size + spacing)
    items = allItems[0 ..< clamp(fits, 0, allItems.len)]
  if items.len == 0:
    return
  var x = this.wanted.width - rightPadding - (items.len * size + (items.len - 1) * spacing)
  result = x - spacing
  let y = (this.wanted.height - size) div 2
  for item in items:
    let (surface, real) = item.iconSurface(pixels)
    if surface != nil:
      cairo_save(this.cr)
      cairo_translate(this.cr, x.cdouble, y.cdouble)
      cairo_scale(this.cr, size.float / pixels.float, size.float / pixels.float)
      cairo_set_source_surface(this.cr, surface, 0, 0)
      cairo_paint(this.cr)
      cairo_restore(this.cr)
    else:
      # No icon: the first letter of the id or title in a box.
      let
        fg = toColor(this.settings.fgColor)
        label = (if item.id.len > 0: item.id else: item.title).strip()
      this.cr.fillRect((fg.r, fg.g, fg.b, 0.35), x, y, size, size)
      if label.len > 0:
        let letter = sanitize($label.runeAt(0)).toUpper()
        let
          layout = this.setText(letter, this.fonts.primary)
          (w, h) = layout.pixelSize()
        this.cr.showLayout(layout, fg, x + (size - w) div 2, y + (size - h) div 2)
    this.trayRegions.add TrayRegion(
      uid: item.uid, id: item.id, status: item.status, hasIcon: real, x: x, width: size
    )
    x += size + spacing

proc renderStatus(this: StatusBar, rightEdge, minX: int): int =
  ## Returns the x position where the status starts.
  result = rightEdge
  if this.wanted.status.len > 0:
    if this.parsed.source != this.wanted.status:
      # Parsed once per status text, not on every redraw.
      this.parsed = parseStatus(' '.repeat(statusPadding) & sanitize(this.wanted.status, keepBell = true))
      this.parsed.source = this.wanted.status
      this.fontErrorLogged = false
    result = this.renderStringRightAligned(toColor(this.settings.fgColor), rightEdge, minX)

proc titleInfoFor(this: StatusBar, layout: PangoLayout, title: string, width: int): TextInfo =
  ## The measurement of the laid out title, kept while neither the title nor
  ## the width it is ellipsized to change.
  if not (this.titleInfo.valid and this.titleWidth == width and this.titleText == title):
    this.titleInfo = measure(layout)
    this.titleText = title
    this.titleWidth = width
  this.titleInfo

proc renderActiveWindowTitle(this: StatusBar, region, minRenderX, maxRenderX: int) =
  ## Draws the title between the tags and the status, ellipsized to fit. Its
  ## click region goes to the slot `region`, reserved to keep the order.
  let title = sanitize(this.wanted.title)
  let available = maxRenderX - minRenderX
  if title.len <= 0 or available <= 0:
    # Dummy clickable region so indexes stay consistent
    this.clickables[region] = Clickable(start: minRenderX, stop: minRenderX)
    return

  let
    textColor =
      if this.wanted.monitorSelected: toColor(this.settings.selectionColor)
      else: toColor(this.settings.fgColor)
    desc = this.fonts.primary
  # One layout is measured and drawn.
  case this.settings.windowTitlePosition
  of wtpLeft:
    let
      layout = this.setText(title, desc, available)
      info = this.titleInfoFor(layout, title, available)
    this.drawLayout(layout, info.height, minRenderX, textColor)
    this.clickables[region] = Clickable(
      start: minRenderX, stop: minRenderX + info.width, kind: ckTitle,
      first: available, textX: minRenderX
    )
  of wtpCenter:
    let layout = this.setText(title, desc)
    # Unconstrained size first; only the final text is measured per character.
    let fullWidth = layout.pixelSize().w
    var pos = max(minRenderX, this.wanted.width div 2 - fullWidth div 2)
    if pos + fullWidth > maxRenderX:
      # Does not fit centered: shift left, then clip.
      pos = max(minRenderX, maxRenderX - fullWidth)
    var width = -1
    if fullWidth > maxRenderX - pos:
      width = maxRenderX - pos
      discard this.setText(title, desc, width)
    let info = this.titleInfoFor(layout, title, width)
    this.drawLayout(layout, info.height, pos, textColor)
    this.clickables[region] = Clickable(
      start: pos, stop: pos + info.width, kind: ckTitle, first: width, textX: pos
    )

proc menuIcon(this: StatusBar): CairoSurface =
  ## The menu button's icon, loaded once per path.
  if this.menuIconPath != this.settings.menuIcon:
    if this.menuIconSurface != nil:
      cairo_surface_destroy(this.menuIconSurface)
      this.menuIconSurface = nil
    this.menuIconPath = this.settings.menuIcon
    if this.menuIconPath.len > 0:
      let s = cairo_image_surface_create_from_png(this.menuIconPath.cstring)
      if cairo_surface_status(s) == 0:
        this.menuIconSurface = s
      else:
        cairo_surface_destroy(s)
        log "Unable to load the menu icon " & this.menuIconPath, lvlWarn
  this.menuIconSurface

proc pill(this: StatusBar, color: int, x, w: int) =
  ## A rounded background for a button, `color` -1: none.
  if color < 0:
    return
  let h = this.wanted.height.float
  this.cr.fillRounded(toColor(color), x.float, 3, w.float, h - 6, (h - 6) / 2)

proc renderMenuButton(this: StatusBar): int =
  ## The menu button at the left (`barMenuCommand`): its icon, or its label.
  ## Returns where it ends (0: no button).
  if this.settings.menuCommand.len == 0:
    return 0
  let
    h = this.wanted.height
    icon = this.menuIcon()
    size = max(1, h - 10)
  var w: int
  if icon != nil:
    w = size + 24
    this.pill(this.settings.buttonColor, 4, w)
    let
      iw = cairo_image_surface_get_width(icon).float
      ih = cairo_image_surface_get_height(icon).float
      # The longer side fills the square, the other one is centred.
      scale = size.float / max(1.0, max(iw, ih))
    cairo_save(this.cr)
    cairo_translate(this.cr, 4 + (w.float - iw * scale) / 2, (h.float - ih * scale) / 2)
    cairo_scale(this.cr, scale, scale)
    cairo_set_source_surface(this.cr, icon, 0, 0)
    cairo_paint(this.cr)
    cairo_restore(this.cr)
  else:
    let
      label = sanitize(this.settings.menuLabel)
      layout = this.setText(label, this.fonts.primary)
      info = measure(layout)
    w = info.width + 24
    this.pill(this.settings.buttonColor, 4, w)
    this.drawLayout(layout, info.height, 16, toColor(this.settings.selectionColor))
  4 + w + 4

proc renderWindowList(this: StatusBar, minX, maxX: int) =
  ## The windows of the shown tags as buttons (`barWindowList`), from minX on,
  ## each at most `windowButtonWidth`, narrower when they do not fit.
  let n = this.wanted.windows.len
  if n == 0 or maxX - minX < 20:
    return
  const gap = 6
  let
    widest = this.settings.windowButtonWidth.int
    each = min(widest, (maxX - minX - gap * (n - 1)) div n)
  if each < 20:
    return
  var x = minX
  for win in this.wanted.windows:
    let
      # As the title: only the selected monitor has the focus.
      focused = win.focused and this.wanted.monitorSelected
      fg = if focused: toColor(this.settings.selectionColor) else: toColor(this.settings.fgColor)
    this.pill(if focused and this.settings.activeColor >= 0: this.settings.activeColor
              else: this.settings.buttonColor, x, each)
    let title = sanitize(if win.title.len > 0: win.title else: "?")
    let layout = this.setText(title, this.fonts.primary, max(0, each - 24))
    let info = measure(layout)
    this.drawLayout(layout, info.height, x + 12, fg)
    this.clickables.add Clickable(start: x, stop: x + each, kind: ckWindow, window: win.window, textX: x + 12)
    x += each + gap

proc renderAppMenus(this: StatusBar, minX, maxX: int): int =
  ## The focused window's menus (`barGlobalMenu`) from minX on, as many as fit
  ## before maxX, the open one on a rounded background. Their click regions
  ## are kept aside in `menus` (added after the others, see `draw`).
  ## Returns where they end.
  result = minX
  if this.wanted.appMenus.len == 0:
    return
  const pad = 10
  var x = minX + boxWidth
  for menu in this.wanted.appMenus:
    let
      label = sanitize(menu.label)
      layout = this.setText(label, this.fonts.primary)
      info = measure(layout)
      w = info.width + 2 * pad
    if x + w > maxX:
      break
    let open = menu.id == this.wanted.appMenuOpen
    if open:
      this.pill(if this.settings.activeColor >= 0: this.settings.activeColor
                else: this.settings.selectionColor, x, w)
    # Open: on barActiveColor in the text colour, else on the selection colour.
    let fg =
      if open and this.settings.activeColor < 0: toColor(this.settings.bgColor)
      else: toColor(this.settings.fgColor)
    this.drawLayout(layout, info.height, x + pad, fg)
    this.appMenuRegions.add Clickable(start: x, stop: x + w, kind: ckAppMenu, first: menu.id,
                                      textX: x + pad)
    x += w
  result = x + boxWidth

proc clickKind*(this: StatusBar, region: int): tuple[kind: ClickKind, window: RiverWindowV1] =
  ## What the clickable region `region` (of `regionAt`) is, and the window of a
  ## ckWindow: the one that was drawn there, which may be closed by now.
  if region in 0 ..< this.clickables.len:
    result = (this.clickables[region].kind, this.clickables[region].window)

proc draw*(this: StatusBar, cr: Cairo) =
  ## Draws the whole bar (in logical units).
  let
    width = this.wanted.width
    height = this.wanted.height
  this.cr = cr
  if this.layout == nil:
    this.layout = pango_cairo_create_layout(this.cr)
  else:
    # Follows the new surface (and its device scale).
    pango_cairo_update_layout(this.cr, this.layout)
  this.clickables.setLen 0
  this.checkMetrics()

  # Background, including its transparency.
  let bg = toColor(this.settings.bgColor, this.settings.transparency)
  this.cr.fillRect(bg, 0, 0, width, height, true)

  let menuRight = this.renderMenuButton()
  let
    tagsRight = this.renderTags(menuRight)
    tagLengthPixels = this.renderLayoutLabel(tagsRight)
  # The title needs to know where the status starts, but the click regions are
  # ordered tags, title, status: its slot is reserved here and filled last.
  let titleRegion = this.clickables.len
  this.clickables.add Clickable()
  let trayLeft = this.renderTray(tagLengthPixels)
  let statusLeft = this.renderStatus(trayLeft, tagLengthPixels)
  this.appMenuRegions.setLen 0
  let menusRight = this.renderAppMenus(tagLengthPixels, statusLeft - boxWidth * 2)
  if this.settings.windowList:
    this.clickables[titleRegion] = Clickable(start: menusRight, stop: menusRight)
    this.renderWindowList(menusRight + boxWidth * 2, statusLeft - boxWidth * 2)
  else:
    this.renderActiveWindowTitle(titleRegion, menusRight, statusLeft - boxWidth * 2)
  if this.settings.menuCommand.len > 0:
    # After the others: the regions' numbers (tags, title, status) stay as they were.
    this.clickables.add Clickable(start: 0, stop: menuRight, kind: ckMenu)
  if tagLengthPixels > tagsRight:
    let pad = this.settings.tagPadding.int
    this.clickables.add Clickable(start: tagsRight - pad, stop: tagLengthPixels - pad, kind: ckLayout)
  # Last, so the regions before keep their numbers.
  this.clickables.add this.appMenuRegions

  this.cr = nil

proc characterOffsets(this: StatusBar, region: Clickable): seq[int] =
  ## The x offsets of the characters of the region, relative to its start: the
  ## text is laid out again, only a clicked region needs this.
  case region.kind
  of ckNone, ckMenu, ckWindow, ckLayout, ckAppMenu:
    discard
  of ckTag:
    if region.first in 0 ..< this.tagLabels.len:
      let text = this.tagLabels[region.first]
      # From the start of the text, not of the region.
      result = characterOffsets(this.setText(text, this.fonts.primary), text)
  of ckTitle:
    result = characterOffsets(
      this.setText(this.titleText, this.fonts.primary, region.first), this.titleText
    )
  of ckStatus:
    var x = region.textX
    for r in region.first ..< min(region.last, this.parsed.runs.len):
      let run = this.parsed.runs[r]
      if run.isSeparator:
        continue
      let offsets = characterOffsets(
        this.setText(run.text, this.fontFor(run.font)), run.text
      )
      for k, offset in offsets:
        if run.first + k >= statusPadding:
          result.add max(0, x + offset - region.start)
      x += run.info.width

proc regionAt*(this: StatusBar, x, y: int): ClickedRegion =
  ## Finds the clickable region at the position (surface coordinates), as of the last draw.
  for i, segment in this.clickables:
    if segment.start <= x and segment.stop > x:
      let characters = this.characterOffsets(segment)
      for c, character in characters:
        if x < segment.start + character:
          return ClickedRegion(
            regionID: i,
            width: segment.stop - segment.start,
            index: c - 1,
            regionCord: (x: segment.start, y: 0),
            clickCord: (x: x, y: y)
          )
      return ClickedRegion(
        regionID: i,
        width: segment.stop - segment.start,
        index: characters.high,
        regionCord: (x: segment.start, y: 0),
        clickCord: (x: x, y: y)
      )
  return ClickedRegion(
    regionID: -1,
    width: -1,
    index: -1,
    regionCord: (x: -1, y: -1),
    clickCord: (x: -1, y: -1)
  )

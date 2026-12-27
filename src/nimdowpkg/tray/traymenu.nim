## Popup menus for the tray's dbusmenu sessions: one `river_shell_surface_v1`
## per menu level (the root menu and its open submenus), drawn with cairo +
## pango into a double-buffered wl_shm pool, like the status bar (same fonts
## and colors, fractional scale through wp_viewporter).
##
## The menu *data* lives in the tray (`Tray.menu`, see tray.nim); this module
## only shows it. The state machine runs in manage sequences (`manage`):
##  * pointer events of the popup surfaces (routed by bar/input.nim through
##    `InputTarget`) and key events of the seat's wl_keyboard are queued and
##    handled there; hover only changes the highlight, which is redrawn by
##    the next `flush`;
##  * popups are created/destroyed to follow the tray's session, positions
##    are computed from the clicked icon (below the bar, flipped up when it
##    does not fit, submenus to the right, flipped left when needed);
##  * the root popup gets the seat's keyboard focus (`keyboardShell`, applied
##    by the window manager with river_seat_v1.focus_shell_surface).
## `flush` (render sequence) positions the nodes, places them on top of
## everything and commits changed buffers.

import
  std/[posix, tables, strutils, json]

import
  ../config/configloader,
  ../bar/[statusbar, types, fonts],
  tray,
  icons,
  ../wl/client as wlclient,
  ../wl/cairo,
  ../wl/shellsurface,
  ../wl/xkb,
  ../wl/protocols/river_window_management_v1

const
  border = 1
  padV = 3
  markerW = 24
  textGap = 8
  arrowW = 20
  separatorH = 7
  iconSize = 16
  # Keysyms (xkbcommon-keysyms.h).
  keyEscape = 0xff1b'u32
  keyReturn = 0xff0d'u32
  keyKpEnter = 0xff8d'u32
  keySpace = 0x20'u32
  keyUp = 0xff52'u32
  keyDown = 0xff54'u32
  keyLeft = 0xff51'u32
  keyRight = 0xff53'u32
  # Timers (milliseconds).
  hoverOpenMs = 200
  hoverSwitchMs = 300
  tooltipMs = 600
  defaultRepeatRate = 25
  defaultRepeatDelay = 600
  tipPadH = 6

type
  Row = object
    ## Position inside the popup.
    y, h: int
    entry: MenuEntry

  ## What a popup's buffer was last drawn from.
  DrawKey = object
    width, height, scale120, contentGen, selected, scroll: int

  MenuPopup = ref object
    mgr: MenuManager
    ## 0: the root menu.
    level: int
    ## dbusmenu id of the entry this popup is the submenu of (0: the root).
    parentId: int
    entries: seq[MenuEntry]
    rows: seq[Row]
    ## Index of the highlighted row, -1: none.
    selected: int
    ## Row the pointer was last reported on (-1: none), to ignore the motion
    ## that stays on it.
    hoverRow: int
    ## Position on the screen and size, in logical pixels.
    x, y, width, height: int
    ## Height of everything; a menu higher than the area is `height` high and
    ## scrolled by `scroll` (row positions are content coordinates).
    contentHeight, scroll: int
    ## Incremented when the content or the layout changed.
    contentGen: int
    target: InputTarget
    surf: ShellSurface
    mapped: bool
    drawn: DrawKey
    ## `drawn` is valid.
    hasDrawn: bool
    ## Not empty: this is a tooltip showing these lines (no rows, no input).
    tip: seq[string]

  ## What the popups' look depends on besides their content (bar settings
  ## and fonts); a change restyles the open popups.
  StyleKey = object
    fg, bg, sel, border, widthMin, height: int
    area: tuple[x, y, w, h: int]
    fonts: FontSet

  MenuInputKind = enum
    miHover, miClick, miKey, miScroll

  MenuInput = object
    kind: MenuInputKind
    popup: MenuPopup
    row: int
    sym: uint32

  MenuManager* = ref object
    ctx: BarContext
    popups: seq[MenuPopup]
    ## The tray session and its tree version the popups show.
    gen, version: int
    ## The bar whose style (colors) and scale the popups use, and its fonts
    ## (own reference: the bar may be destroyed while popups are open).
    bar: StatusBar
    fonts: FontSet
    area: tuple[x, y, w, h: int]
    ## The clicked icon (position on the screen) and the bottom of the bar.
    anchorX, anchorY, anchorBottom: int
    inputs: seq[MenuInput]
    ## Hover intent: the submenu of entry `pendEntry` of `pendPopup` is opened
    ## (or the open one closed) at `pendDue` unless the pointer moved on.
    pendPopup: MenuPopup
    pendEntry: int
    pendDue: int64
    ## Submenu opened (AboutToShow/"opened" sent) whose children have not
    ## arrived yet: entry `waitEntry` of `waitPopup` (nil: none). Its popup
    ## opens in `refreshPopups` once the layout has them.
    waitPopup: MenuPopup
    waitEntry: int
    waitSelectFirst: bool
    ## Style the popups were laid out with.
    style: StyleKey
    ## Key repeat (wl_keyboard.repeat_info) of the held Up/Down key.
    repeatRate, repeatDelay: int
    heldKey, heldSym: uint32
    nextRepeat: int64
    repeatCount: int
    ## Tooltip: the tray icon under the pointer (-1: none) and when its
    ## tooltip is due (0: not pending).
    tip: MenuPopup
    tipUid: int
    hoverBar: StatusBar
    hoverUid, suppressUid: int
    hoverDue: int64
    ## `checkTimers` told the event loop about the due timers.
    timerNotified: bool
    keyboardFocused: bool
    keyboardSurface: WlSurface
    # xkbcommon
    xkbContext, xkbKeymap, xkbState: pointer

proc selectable(entry: MenuEntry): bool = entry.enabled and not entry.separator

# ---------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------

proc oneLine(s: string): string =
  result = s
  for c in result.mitems:
    if c in {'\n', '\r', '\t'}:
      c = ' '

proc fitArea(popup: MenuPopup) =
  ## Limits the natural size to the area; the rest of a menu is scrolled to.
  let a = popup.mgr.area
  popup.contentHeight = popup.height
  if a.w > 0 and a.h > 0:
    popup.width = min(popup.width, a.w)
    popup.height = min(popup.height, a.h)
  popup.scroll = min(popup.scroll, popup.contentHeight - popup.height)

proc reveal(popup: MenuPopup) =
  ## Scrolls so that the selected row is visible.
  if popup.selected < 0 or popup.selected >= popup.rows.len:
    return
  let row = popup.rows[popup.selected]
  popup.scroll = min(max(popup.scroll, row.y + row.h - popup.height + border + padV),
    row.y - border - padV)
  popup.scroll = max(0, min(popup.scroll, popup.contentHeight - popup.height))

proc computeLayout(popup: MenuPopup) =
  ## Rows and size from the entries and the bar's font.
  let
    m = popup.mgr
    settings = m.bar.barSettings
    desc = m.fonts.primary
  var
    y = border + padV
    maxText = 0
  # Measured like drawn: with the popup's device scale, so the font metrics
  # (hinting) match.
  withMeasureCr(popup.surf.scaled.scale120, cr):
    let
      textH = textSize(cr, "Ag", desc).h
      rowH = max(m.bar.height, textH + 6)
    if popup.tip.len > 0:
      var maxW = 0
      for line in popup.tip:
        maxW = max(maxW, textSize(cr, oneLine(line), desc).w)
      popup.width = maxW + 2 * (border + tipPadH)
      popup.height = textH * popup.tip.len + 2 * (border + padV)
      popup.fitArea()
      inc popup.contentGen
      return
    popup.rows.setLen 0
    for entry in popup.entries:
      if entry.separator:
        popup.rows.add Row(y: y, h: separatorH, entry: entry)
        y += separatorH
      else:
        maxText = max(maxText, textSize(cr, oneLine(entry.label), desc).w)
        popup.rows.add Row(y: y, h: rowH, entry: entry)
        y += rowH
  popup.width = max(settings.menuWidthMin.int, 2 * border + markerW + maxText + textGap + arrowW)
  popup.height = y + padV + border
  popup.fitArea()
  if popup.selected >= popup.rows.len:
    popup.selected = -1
  popup.hoverRow = -1
  inc popup.contentGen

proc rowAt(popup: MenuPopup, x, y: int): int =
  result = -1
  if x < border or x >= popup.width - border or y < border or y >= popup.height - border:
    return
  let contentY = y + popup.scroll
  for i, row in popup.rows:
    if contentY >= row.y and contentY < row.y + row.h:
      return i

proc firstSelectable(popup: MenuPopup): int =
  result = -1
  for i, row in popup.rows:
    if row.entry.selectable:
      return i

proc place(popup: MenuPopup, parent: MenuPopup) =
  ## Root: below the clicked icon (above it when that does not fit). Submenus:
  ## to the right of the parent, aligned with the entry that opened them.
  let
    m = popup.mgr
    a = m.area
    left = a.x
    right = a.x + a.w
    top = a.y
    bottom = a.y + a.h
  var x, y: int
  if parent == nil:
    x = m.anchorX
    y = m.anchorBottom
    if y + popup.height > bottom:
      if m.anchorY - popup.height >= top:
        y = m.anchorY - popup.height
      else:
        y = bottom - popup.height
  else:
    x = parent.x + parent.width - border
    y = parent.y
    for row in parent.rows:
      if row.entry.id == popup.parentId:
        y = parent.y + row.y - parent.scroll - padV - border
        break
    if x + popup.width > right:
      x = parent.x - popup.width + border
  x = max(left, min(x, right - popup.width))
  y = max(top, min(y, bottom - popup.height))
  popup.x = x
  popup.y = y

# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------

var
  iconCache: Table[(string, int), CairoSurface]
  ## The icon theme `iconCache` was filled for.
  iconCacheGen = -1

const maxCachedIcons = 128

proc iconFor(name: string, px: int): CairoSurface =
  ## The icon rendered at `px` pixels (cached by name and size, shared by all
  ## popups; nil: none). Valid until the next call (the cache may be emptied).
  let key = (name, px)
  if iconCacheGen != iconThemeGen:
    iconCacheGen = iconThemeGen
    for surface in iconCache.values:
      if surface != nil:
        cairo_surface_destroy(surface)
    iconCache.clear()
  if key in iconCache:
    return iconCache[key]
  if iconCache.len >= maxCachedIcons:
    for surface in iconCache.values:
      if surface != nil:
        cairo_surface_destroy(surface)
    iconCache.clear()
  let file = findIconFile(name, "", px)
  if file.len > 0:
    result = renderFile(file, px)
  iconCache[key] = result

proc ellipsize(layout: PangoLayout, width: int) =
  pango_layout_set_width(layout, cint(max(1, width) * PANGO_SCALE))
  pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END)

proc drawRow(popup: MenuPopup, cr: Cairo, index: int) =
  let
    m = popup.mgr
    settings = m.bar.barSettings
    desc = m.fonts.primary
    row = popup.rows[index]
    entry = row.entry
    fg = toColor(settings.fgColor)
    sel = toColor(settings.selectionColor)
    left = border
    width = popup.width - 2 * border
  if entry.separator:
    cr.fillRect((fg.r, fg.g, fg.b, 0.25), left + 6, row.y + row.h div 2, width - 12, 1)
    return
  let ink: Color = (fg.r, fg.g, fg.b, if entry.enabled: 1.0 else: 0.4)
  if index == popup.selected and entry.enabled:
    cr.fillRect((sel.r, sel.g, sel.b, 0.3), left, row.y, width, row.h)
  cr.setSource(ink)
  # Marker column: check mark, radio dot or the icon.
  let
    cx = left + markerW div 2
    cy = row.y + row.h div 2
  case entry.toggle
  of mtCheck:
    if entry.checked:
      cairo_set_line_width(cr, 1.6)
      cairo_new_path(cr)
      cairo_move_to(cr, (cx - 4).cdouble, (cy).cdouble)
      cairo_line_to(cr, (cx - 1).cdouble, (cy + 3).cdouble)
      cairo_line_to(cr, (cx + 4).cdouble, (cy - 3).cdouble)
      cairo_stroke(cr)
  of mtRadio:
    cairo_new_path(cr)
    cairo_arc(cr, cx.cdouble, cy.cdouble, 3.0, 0.0, 6.2831853)
    if entry.checked:
      cairo_fill(cr)
    else:
      cairo_set_line_width(cr, 1.0)
      cairo_stroke(cr)
  of mtNone:
    if entry.iconName.len > 0:
      let
        px = max(1, (iconSize * popup.surf.scaled.scale120 + 60) div 120)
        icon = iconFor(entry.iconName, px)
      if icon != nil:
        cairo_save(cr)
        cairo_translate(cr, (cx - iconSize div 2).cdouble, (cy - iconSize div 2).cdouble)
        cairo_scale(cr, iconSize.float / px.float, iconSize.float / px.float)
        cairo_set_source_surface(cr, icon, 0, 0)
        cairo_paint(cr)
        cairo_restore(cr)
  # Label.
  let layout = newLayout(cr, oneLine(entry.label), desc)
  var w, h: cint
  layout.ellipsize(popup.width - 2 * border - markerW - textGap - arrowW)
  pango_layout_get_pixel_size(layout, addr w, addr h)
  cr.showLayout(layout, ink, left + markerW, row.y + (row.h - h.int) div 2)
  g_object_unref(layout)
  # Submenu arrow.
  if entry.submenu:
    let arrow = newLayout(cr, "\xE2\x80\xBA", desc)
    pango_layout_get_pixel_size(arrow, addr w, addr h)
    cr.showLayout(arrow, ink, popup.width - border - arrowW + (arrowW - w.int) div 2 - 2,
      row.y + (row.h - h.int) div 2)
    g_object_unref(arrow)

proc draw(popup: MenuPopup, cr: Cairo) =
  let settings = popup.mgr.bar.barSettings
  # Opaque: the bar's transparency does not apply to the popups.
  cr.fillRect(toColor(settings.menuBorderColor), 0, 0, popup.width, popup.height, true)
  cr.fillRect(toColor(settings.bgColor), border, border, popup.width - 2 * border,
    popup.height - 2 * border, true)
  if popup.tip.len > 0:
    let
      fg = toColor(settings.fgColor)
      desc = popup.mgr.fonts.primary
      lineH = (popup.height - 2 * (border + padV)) div popup.tip.len
    for i, line in popup.tip:
      let layout = newLayout(cr, oneLine(line), desc)
      layout.ellipsize(popup.width - 2 * (border + tipPadH))
      cr.showLayout(layout, fg, border + tipPadH, border + padV + i * lineH)
      g_object_unref(layout)
  # Rows are clipped to the inside of the border and shifted by the scroll.
  cairo_save(cr)
  cairo_new_path(cr)
  cairo_rectangle(cr, border.cdouble, border.cdouble, (popup.width - 2 * border).cdouble,
    (popup.height - 2 * border).cdouble)
  cairo_clip(cr)
  cairo_translate(cr, 0, -popup.scroll.cdouble)
  for i, row in popup.rows:
    if row.y + row.h > popup.scroll and row.y < popup.scroll + popup.height:
      popup.drawRow(cr, i)
  cairo_restore(cr)

# ---------------------------------------------------------------------------
# Popups
# ---------------------------------------------------------------------------

proc requestManage(m: MenuManager) = m.ctx.wake()

proc setBar(m: MenuManager, bar: StatusBar) =
  m.bar = bar
  m.fonts = bar.fontSet

proc onMotion(popup: MenuPopup, x, y: int) =
  let
    m = popup.mgr
    row = popup.rowAt(x, y)
    newSel = if row >= 0 and popup.rows[row].entry.selectable: row else: -1
  if row == popup.hoverRow and newSel == popup.selected:
    return
  popup.hoverRow = row
  if row >= 0 or popup.selected != -1:
    popup.selected = newSel
    m.inputs.add MenuInput(kind: miHover, popup: popup, row: row)
    m.requestManage()

proc onScroll(popup: MenuPopup, direction, x, y: int) =
  let
    m = popup.mgr
    # Two rows per wheel notch.
    wanted = popup.scroll + direction * 2 * m.bar.height
    scroll = max(0, min(wanted, popup.contentHeight - popup.height))
  if scroll == popup.scroll:
    return
  popup.scroll = scroll
  m.inputs.add MenuInput(kind: miScroll, popup: popup)
  # Another row is under the pointer now.
  popup.hoverRow = -1
  popup.onMotion(x, y)
  m.requestManage()

proc newPopup(m: MenuManager, level, parentId: int, entries: seq[MenuEntry],
    tip: seq[string] = @[]): MenuPopup =
  let ctx = m.ctx
  result = MenuPopup(
    mgr: m, level: level, parentId: parentId, entries: entries, selected: -1,
    hoverRow: -1, tip: tip
  )
  GC_ref result
  let popup = result
  result.surf = ctx.newShellSurface("nimdow-menu", m.bar.scale120, proc() =
    # A tooltip has no input target.
    if popup.target != nil:
      popup.target.scale120 = popup.surf.scaled.scale120
    inc popup.contentGen
    popup.mgr.requestManage()
  )
  if tip.len > 0:
    # A tooltip never takes the pointer: an empty input region.
    let region = wl_compositor_create_region(ctx.compositor)
    wl_surface_set_input_region(result.surf.scaled.surface, region)
    wl_region_destroy(region)
    result.computeLayout()
    return
  result.target = InputTarget(
    surface: result.surf.scaled.surface, scale120: result.surf.scaled.scale120,
    enter: proc(x, y: int) = popup.onMotion(x, y),
    motion: proc(x, y: int) = popup.onMotion(x, y),
    button: proc(button, x, y: int) =
      if button in 1 .. 3:
        let row = popup.rowAt(x, y)
        if row >= 0:
          popup.mgr.inputs.add MenuInput(kind: miClick, popup: popup, row: row)
          popup.mgr.requestManage()
      elif button in 4 .. 5:
        popup.onScroll(if button == 4: -1 else: 1, x, y),
    leave: proc() =
      # The highlight stays on the entry that has its submenu open.
      let m = popup.mgr
      popup.hoverRow = -1
      m.inputs.add MenuInput(kind: miHover, popup: popup, row: -1)
      m.requestManage()
      let idx = m.popups.find(popup)
      if idx >= 0 and idx == m.popups.high:
        popup.selected = -1
        m.requestManage()
  )
  ctx.targets.add result.target
  result.computeLayout()

proc destroyPopup(m: MenuManager, popup: MenuPopup) =
  if popup.target != nil:
    m.ctx.removeTarget(popup.target)
  if m.pendPopup == popup:
    m.pendPopup = nil
  popup.surf.destroy()
  let index = m.popups.find(popup)
  if index >= 0:
    m.popups.delete index
  GC_unref popup

proc cancelWait(m: MenuManager, tray: Tray) =
  ## Gives up the submenu waiting for its children ("closed" for it).
  if m.waitPopup == nil:
    return
  m.waitPopup = nil
  if tray != nil:
    tray.menuSubmenuClosed(m.waitEntry)

proc closeFrom(m: MenuManager, tray: Tray, first: int) =
  ## Destroys the popups from index `first` on (the deepest first), telling
  ## the tray about the closed submenus.
  while m.popups.len > first and m.popups.len > 0:
    let popup = m.popups[^1]
    if popup == m.waitPopup:
      m.cancelWait(tray)
    if popup.level > 0 and tray != nil:
      tray.menuSubmenuClosed(popup.parentId)
    m.destroyPopup(popup)

proc openSubmenu(m: MenuManager, tray: Tray, popup: MenuPopup, row: int,
    selectFirst: bool) =
  let index = m.popups.find(popup)
  if index < 0 or row < 0 or row >= popup.rows.len:
    return
  let entry = popup.rows[row].entry
  if not entry.selectable or not entry.submenu:
    return
  if m.popups.len > index + 1:
    if m.popups[index + 1].parentId == entry.id:
      if selectFirst:
        m.popups[index + 1].selected = m.popups[index + 1].firstSelectable()
        m.popups[index + 1].reveal()
      return
    m.closeFrom(tray, index + 1)
  if m.waitPopup != nil and (m.waitPopup != popup or m.waitEntry != entry.id):
    m.cancelWait(tray)
  let kids = entry.visibleChildren()
  popup.selected = row
  if kids.len == 0:
    # Filled lazily (AboutToShow): wait for the layout with its children.
    m.waitPopup = popup
    m.waitEntry = entry.id
    m.waitSelectFirst = selectFirst
    tray.menuSubmenuOpened(entry.id)
    return
  m.waitPopup = nil
  let child = m.newPopup(popup.level + 1, entry.id, kids)
  if selectFirst:
    child.selected = child.firstSelectable()
    child.reveal()
  child.place(popup)
  m.popups.add child
  tray.menuSubmenuOpened(entry.id)

# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

proc moveSelection(popup: MenuPopup, step: int) =
  ## Up/Down: the next enabled entry, skipping separators, wrapping around.
  let n = popup.rows.len
  if n == 0:
    return
  var i = popup.selected
  for _ in 0 ..< n:
    i = if i < 0: (if step > 0: 0 else: n - 1) else: (i + step + n) mod n
    if popup.rows[i].entry.selectable:
      popup.selected = i
      popup.reveal()
      return

proc clearPending(m: MenuManager) =
  m.pendPopup = nil

proc schedule(m: MenuManager, popup: MenuPopup, entryId, delayMs: int) =
  if m.pendPopup == popup and m.pendEntry == entryId:
    return
  m.pendPopup = popup
  m.pendEntry = entryId
  m.pendDue = nowMs() + delayMs

proc runPending(m: MenuManager, tray: Tray) =
  ## Hover intent: the pointer stayed on the entry long enough.
  if m.pendPopup == nil or nowMs() < m.pendDue:
    return
  let
    popup = m.pendPopup
    id = m.pendEntry
    index = m.popups.find(popup)
  m.clearPending()
  if index < 0:
    return
  if m.waitPopup == popup and m.waitEntry != id:
    m.cancelWait(tray)
  for r, row in popup.rows:
    if row.entry.id != id:
      continue
    if row.entry.selectable and row.entry.submenu:
      m.openSubmenu(tray, popup, r, false)
    elif m.popups.len > index + 1:
      m.closeFrom(tray, index + 1)
    return

proc repeatKeys(m: MenuManager) =
  ## Queues the key events the held Up/Down key repeats since the last call.
  if m.heldSym == 0 or m.nextRepeat <= 0:
    return
  let
    now = nowMs()
    interval = int64(max(1, 1000 div max(1, m.repeatRate)))
  var steps = 0
  while now >= m.nextRepeat and steps < 8:
    m.inputs.add MenuInput(kind: miKey, sym: m.heldSym)
    inc m.repeatCount
    inc steps
    m.nextRepeat += interval
  if now >= m.nextRepeat:
    m.nextRepeat = now + interval

proc stopRepeat(m: MenuManager) =
  m.heldSym = 0
  m.heldKey = 0
  m.nextRepeat = 0

proc handleInputs(m: MenuManager, tray: Tray) =
  let inputs = m.inputs
  m.inputs.setLen 0
  for input in inputs:
    if tray.menu == nil:
      break
    case input.kind
    of miHover:
      let popup = input.popup
      let index = m.popups.find(popup)
      if index < 0:
        continue
      if input.row < 0 or input.row >= popup.rows.len:
        # The pointer left the rows: a pending open of this popup is moot.
        if m.pendPopup == popup:
          m.clearPending()
        continue
      let entry = popup.rows[input.row].entry
      # The pointer reached another popup: a pending switch is moot.
      if m.pendPopup != nil and m.pendPopup != popup:
        m.clearPending()
      let childOpen = m.popups.len > index + 1
      if not entry.selectable:
        if not childOpen:
          m.clearPending()
      elif entry.submenu:
        if childOpen and m.popups[index + 1].parentId == entry.id:
          m.clearPending()
        else:
          m.schedule(popup, entry.id, if childOpen: hoverSwitchMs else: hoverOpenMs)
      elif childOpen:
        # Another entry of the parent: its submenu goes away, after a short
        # grace for a pointer moving diagonally toward it.
        m.schedule(popup, entry.id, hoverSwitchMs)
      else:
        m.clearPending()
    of miClick:
      m.clearPending()
      let popup = input.popup
      if m.popups.find(popup) < 0 or input.row >= popup.rows.len:
        continue
      let entry = popup.rows[input.row].entry
      if not entry.selectable:
        continue
      if entry.submenu:
        m.openSubmenu(tray, popup, input.row, false)
      else:
        tray.menuActivate(entry.id)
    of miScroll:
      # The rows moved: an open submenu is no longer next to its entry.
      m.clearPending()
      let index = m.popups.find(input.popup)
      if index < 0:
        continue
      if m.waitPopup == input.popup:
        m.cancelWait(tray)
      if m.popups.len > index + 1:
        m.closeFrom(tray, index + 1)
    of miKey:
      if m.popups.len == 0:
        continue
      let
        top = m.popups[^1]
        sym = input.sym
      if sym == keyEscape:
        tray.closeMenu()
      elif sym == keyDown:
        top.moveSelection(1)
      elif sym == keyUp:
        top.moveSelection(-1)
      elif sym == keyLeft:
        if m.popups.len > 1:
          m.closeFrom(tray, m.popups.len - 1)
      elif sym == keyRight or sym in [keyReturn, keyKpEnter, keySpace]:
        if top.selected >= 0 and top.selected < top.rows.len:
          let entry = top.rows[top.selected].entry
          if entry.submenu:
            m.openSubmenu(tray, top, top.selected, true)
          elif sym != keyRight and entry.selectable:
            tray.menuActivate(entry.id)

proc keyboardKeymap(data: pointer, obj: WlKeyboard, format: uint32, fd: cint,
    size: uint32) {.cdecl.} =
  let m = cast[MenuManager](data)
  if format == WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 and size > 0:
    let mem = mmap(nil, size.int, PROT_READ, MAP_PRIVATE, fd, 0)
    if mem != MAP_FAILED:
      if m.xkbContext == nil:
        m.xkbContext = xkb_context_new(0)
      let keymap = xkb_keymap_new_from_buffer(
        m.xkbContext, cast[cstring](mem), (size - 1).csize_t, 1, 0)
      discard munmap(mem, size.int)
      if keymap != nil:
        if m.xkbState != nil:
          xkb_state_unref(m.xkbState)
        if m.xkbKeymap != nil:
          xkb_keymap_unref(m.xkbKeymap)
        m.xkbKeymap = keymap
        m.xkbState = xkb_state_new(keymap)
  discard close(fd)

proc keyboardEnter(data: pointer, obj: WlKeyboard, serial: uint32, surface: WlSurface,
    keys: ptr WlArray) {.cdecl.} =
  let m = cast[MenuManager](data)
  for popup in m.popups:
    if popup.surf.scaled.surface == surface:
      m.keyboardFocused = true
      m.keyboardSurface = surface

proc keyboardLeave(data: pointer, obj: WlKeyboard, serial: uint32,
    surface: WlSurface) {.cdecl.} =
  # A late leave of an already destroyed popup must not clear a newer focus.
  let m = cast[MenuManager](data)
  if surface.isNil or surface == m.keyboardSurface:
    m.keyboardFocused = false
    m.stopRepeat()

proc evdevSym(key: uint32): uint32 =
  ## Without a keymap: the navigation keys by their evdev codes.
  case key
  of 1: keyEscape
  of 28: keyReturn
  of 96: keyKpEnter
  of 57: keySpace
  of 103: keyUp
  of 108: keyDown
  of 105: keyLeft
  of 106: keyRight
  else: 0'u32

proc keyboardKey(data: pointer, obj: WlKeyboard, serial, time, key, state: uint32) {.cdecl.} =
  let m = cast[MenuManager](data)
  if state != WL_KEYBOARD_KEY_STATE_PRESSED:
    if key == m.heldKey:
      m.stopRepeat()
    return
  if not m.keyboardFocused:
    return
  let sym =
    if m.xkbState != nil: xkb_state_key_get_one_sym(m.xkbState, key + 8)
    else: evdevSym(key)
  m.inputs.add MenuInput(kind: miKey, sym: sym)
  if sym in [keyUp, keyDown] and m.repeatRate > 0:
    m.heldKey = key
    m.heldSym = sym
    m.nextRepeat = nowMs() + m.repeatDelay
  else:
    m.stopRepeat()
  m.requestManage()

proc keyboardRepeatInfo(data: pointer, obj: WlKeyboard, rate, delay: int32) {.cdecl.} =
  let m = cast[MenuManager](data)
  m.repeatRate = rate.int
  m.repeatDelay = max(0, delay.int)
  if rate <= 0:
    m.stopRepeat()

proc keyboardModifiers(data: pointer, obj: WlKeyboard, serial, depressed, latched, locked,
    group: uint32) {.cdecl.} =
  let m = cast[MenuManager](data)
  if m.xkbState != nil:
    discard xkb_state_update_mask(m.xkbState, depressed, latched, locked, 0, 0, group)

var keyboardListener = wl_keyboard_noop_listener()
keyboardListener.keymap = keyboardKeymap
keyboardListener.enter = keyboardEnter
keyboardListener.leave = keyboardLeave
keyboardListener.key = keyboardKey
keyboardListener.modifiers = keyboardModifiers
keyboardListener.repeat_info = keyboardRepeatInfo

proc newMenuManager*(ctx: BarContext): MenuManager =
  ## Hooks into the bar context's keyboards (set up before the seats' first
  ## capabilities event).
  result = MenuManager(ctx: ctx, version: -1, repeatRate: defaultRepeatRate,
    repeatDelay: defaultRepeatDelay, tipUid: -1, hoverUid: -1, suppressUid: -1)
  GC_ref result
  let m = result
  ctx.barHover = proc(bar: StatusBar, x, y: int) =
    let uid = bar.trayIconAt(x, y).uid
    if uid == m.hoverUid and bar == m.hoverBar:
      return
    m.hoverBar = bar
    m.hoverUid = uid
    if uid != m.suppressUid:
      m.suppressUid = -1
    m.hoverDue = if uid >= 0 and uid != m.suppressUid: nowMs() + tooltipMs else: 0
    if m.tip != nil:
      m.requestManage()
  ctx.barLeave = proc() =
    m.hoverUid = -1
    m.suppressUid = -1
    m.hoverDue = 0
    if m.tip != nil:
      m.requestManage()
  ctx.onKeyboard = proc(keyboard: WlKeyboard) =
    discard wl_keyboard_add_listener(keyboard, addr keyboardListener, cast[pointer](m))

# ---------------------------------------------------------------------------
# Manage / render sequences
# ---------------------------------------------------------------------------


proc keyboardShell*(m: MenuManager): RiverShellSurfaceV1 =
  ## The shell surface that should have the keyboard focus (nil: none, or not
  ## mapped yet).
  if m != nil and m.popups.len > 0 and m.popups[0].mapped:
    return m.popups[0].surf.shell

proc refreshPopups(m: MenuManager, tray: Tray) =
  ## The session's tree changed: update the popups (closing those whose
  ## submenu is gone) and open a submenu whose children arrived.
  var i = 0
  while i < m.popups.len:
    let popup = m.popups[i]
    var node: MenuEntry
    if i == 0:
      node = tray.menu.root
    else:
      # The entry of the parent popup (as just refreshed) that opened it.
      for entry in m.popups[i - 1].entries:
        if entry.id == popup.parentId:
          node = entry
          break
    let kids = node.visibleChildren()
    if node == nil or kids.len == 0 or (i > 0 and not node.submenu):
      if i == 0:
        tray.closeMenu()
      else:
        m.closeFrom(tray, i)
      return
    var selectedId = -1
    if popup.selected >= 0 and popup.selected < popup.rows.len:
      selectedId = popup.rows[popup.selected].entry.id
    popup.entries = kids
    popup.selected = -1
    popup.computeLayout()
    for r, row in popup.rows:
      if row.entry.id == selectedId and row.entry.selectable:
        popup.selected = r
        popup.reveal()
    popup.place(if i == 0: nil else: m.popups[i - 1])
    inc i
  if m.waitPopup != nil:
    let
      popup = m.waitPopup
      index = m.popups.find(popup)
      sel = popup.selected
    if index == m.popups.high and sel >= 0 and sel < popup.rows.len and
        popup.rows[sel].entry.id == m.waitEntry and popup.rows[sel].entry.submenu:
      # Still selected: open it once it has children (else keep waiting).
      if popup.rows[sel].entry.visibleChildren().len > 0:
        m.openSubmenu(tray, popup, sel, m.waitSelectFirst)
    else:
      m.cancelWait(tray)

proc beginManage*(m: MenuManager) =
  ## First call of a manage sequence: the due timers are being handled.
  m.timerNotified = false

proc hoverBar*(m: MenuManager): StatusBar = m.hoverBar

proc tooltipClicked*(m: MenuManager, uid: int) =
  ## The icon was clicked: no tooltip until the pointer leaves it.
  m.suppressUid = uid
  m.hoverDue = 0

proc hideTooltip(m: MenuManager) =
  if m.tip != nil:
    m.destroyPopup(m.tip)
    m.tip = nil
  m.tipUid = -1

proc placeTooltip(m: MenuManager, tip: MenuPopup, bar: StatusBar, uid: int): bool =
  ## Centres the tooltip under the tray icon `uid` of `bar`, inside `m.area`.
  ## False when the bar does not show that icon.
  for region in bar.trayLayout():
    if region.uid != uid:
      continue
    let a = m.area
    var
      x = region.x + region.width div 2 - tip.width div 2
      y = bar.origin.y + bar.height
    if a.w > 0 and a.h > 0:
      x = max(a.x, min(x, a.x + a.w - tip.width))
      y = max(a.y, min(y, a.y + a.h - tip.height))
    tip.x = x
    tip.y = y
    return true

proc showTooltip(m: MenuManager, bar: StatusBar, uid: int, lines: seq[string],
    area: tuple[x, y, w, h: int]) =
  ## Shows `lines` under the tray icon `uid` of `bar`.
  m.setBar(bar)
  m.area = area
  let tip = m.newPopup(0, 0, @[], lines)
  if not m.placeTooltip(tip, bar, uid):
    m.destroyPopup(tip)
    return
  m.tip = tip
  m.tipUid = uid

proc manageTooltip*(m: MenuManager, tray: Tray, bar: StatusBar,
    area: tuple[x, y, w, h: int]) =
  ## Shows the tooltip of the hovered tray icon once its delay passed, hides
  ## it when the pointer left, the icon was clicked or a menu is open. `bar`
  ## is the bar under the pointer (nil: it is gone). Manage sequence only.
  var want = -1
  var item: TrayItem
  if tray != nil and bar != nil and bar == m.hoverBar and tray.menu == nil and
      m.hoverUid >= 0 and m.hoverUid != m.suppressUid:
    item = tray.findItem(m.hoverUid)
    if item != nil and item.loaded:
      want = m.hoverUid
  if tray != nil and tray.menu != nil:
    m.hoverDue = 0
  if m.tip != nil and want != m.tipUid:
    m.hideTooltip()
  if m.tip != nil:
    # The item's tooltip changed while shown: the same surface shows the new
    # text.
    let lines = item.tooltipLines()
    if lines.len == 0:
      m.hideTooltip()
    elif lines != m.tip.tip:
      m.tip.tip = lines
      m.area = area
      m.tip.computeLayout()
      if not m.placeTooltip(m.tip, bar, want):
        m.hideTooltip()
  if m.hoverDue <= 0 or nowMs() < m.hoverDue:
    return
  # Due: consumed whether or not a tooltip can be shown (no timer spinning).
  m.hoverDue = 0
  if want < 0 or m.tip != nil:
    return
  let lines = item.tooltipLines()
  if lines.len == 0:
    return
  m.showTooltip(bar, want, lines, area)

proc timeoutMs*(m: MenuManager): int =
  ## How long the event loop may sleep for the hover, tooltip and key repeat
  ## timers (-1: no timer pending, or the loop was told already).
  result = -1
  if m == nil or m.timerNotified:
    return
  let now = nowMs()
  template consider(due: int64) =
    let wait = int(max(0'i64, due - now))
    if result < 0 or wait < result:
      result = wait
  if m.pendPopup != nil:
    consider m.pendDue
  if m.hoverDue > 0:
    consider m.hoverDue
  if m.heldSym != 0 and m.nextRepeat > 0:
    consider m.nextRepeat

proc checkTimers*(m: MenuManager): bool =
  ## True once when a timer is due: the caller starts a manage sequence.
  if m == nil or m.timerNotified or m.timeoutMs() != 0:
    return false
  m.timerNotified = true
  return true

proc manage*(m: MenuManager, tray: Tray, bar: StatusBar,
    area: tuple[x, y, w, h: int]) =
  ## Handles the queued input and brings the popups in line with the tray's
  ## menu session. `bar` is the bar of the monitor the menu was opened on
  ## (nil: none, the menu is closed) and `area` the area its popups must stay
  ## in. Manage sequence only.
  if tray != nil and tray.menu != nil and bar == nil:
    tray.closeMenu()
  if tray == nil or tray.menu == nil:
    m.closeFrom(nil, 0)
    m.clearPending()
    m.stopRepeat()
    m.inputs.setLen 0
    m.gen = 0
    m.version = -1
    return
  let session = tray.menu
  if m.gen != session.gen:
    m.closeFrom(nil, 0)
    m.inputs.setLen 0
    m.gen = session.gen
    m.version = -1
  if not session.loaded:
    return
  m.setBar(bar)
  m.area = area
  m.anchorX = session.anchorX
  m.anchorY = session.anchorY
  m.anchorBottom = bar.origin.y + bar.height
  let settings = bar.barSettings
  let style = StyleKey(fg: settings.fgColor, bg: settings.bgColor,
    sel: settings.selectionColor, border: settings.menuBorderColor,
    widthMin: settings.menuWidthMin.int, height: bar.height, area: area, fonts: m.fonts)
  if style != m.style:
    # Colors, fonts or the area changed: lay out and redraw the popups.
    m.style = style
    for i, popup in m.popups:
      popup.computeLayout()
      popup.place(if i == 0: nil else: m.popups[i - 1])

  if m.popups.len > 0:
    m.repeatKeys()
    m.handleInputs(tray)
    m.runPending(tray)
    if tray.menu == nil:
      m.closeFrom(nil, 0)
      m.gen = 0
      m.version = -1
      return
  if m.popups.len == 0:
    let kids = session.root.visibleChildren()
    if kids.len == 0:
      tray.closeMenu()
      return
    let popup = m.newPopup(0, 0, kids)
    popup.place(nil)
    m.popups.add popup
    m.version = session.version
  elif m.version != session.version:
    m.version = session.version
    m.refreshPopups(tray)

proc flush*(m: MenuManager) =
  ## Positions the popups, puts them on top of everything and redraws the
  ## ones that changed. Render sequence only.
  if m == nil:
    return
  var all = m.popups
  if m.tip != nil:
    all.add m.tip
  for popup in all:
    river_node_v1_set_position(popup.surf.node, popup.x.int32, popup.y.int32)
    river_node_v1_place_top(popup.surf.node)
    let key = DrawKey(
      width: popup.width, height: popup.height, scale120: popup.surf.scaled.scale120,
      contentGen: popup.contentGen, selected: popup.selected, scroll: popup.scroll
    )
    if popup.hasDrawn and popup.drawn == key:
      continue
    let p = popup
    if not popup.surf.present(popup.width, popup.height, proc(cr: Cairo) = p.draw(cr)):
      continue
    popup.drawn = key
    popup.hasDrawn = true
    if not popup.mapped:
      popup.mapped = true
      # The keyboard focus can go to it now.
      m.requestManage()

proc entryJson(entry: MenuEntry): JsonNode =
  %*{
    "id": entry.id, "label": entry.label, "enabled": entry.enabled,
    "type": (if entry.separator: "separator" else: "standard"),
    "toggle": (case entry.toggle
      of mtCheck: "checkmark"
      of mtRadio: "radio"
      of mtNone: ""),
    "checked": entry.checked, "submenu": entry.submenu
  }

proc dumpJson*(m: MenuManager, tray: Tray): JsonNode =
  ## The `menu` object of `--dumpState`.
  result = %*{
    "open": m != nil and m.popups.len > 0,
    "loading": tray != nil and tray.menu != nil and m.popups.len == 0,
    "itemUid": (if tray != nil and tray.menu != nil: tray.menu.uid else: -1),
    "keyboardFocus": m != nil and m.keyboardFocused,
    "submenuOpen": m != nil and m.popups.len > 1,
    "keyRepeats": (if m != nil: m.repeatCount else: 0),
    "tooltip": {"visible": false},
    "entries": newJArray(),
    "submenuEntries": newJArray(),
    "popups": newJArray()
  }
  if m == nil:
    return
  if m.tip != nil:
    result["tooltip"] = %*{
      "visible": m.tip.mapped, "text": m.tip.tip.join("\n"), "x": m.tip.x,
      "y": m.tip.y, "width": m.tip.width, "height": m.tip.height, "uid": m.tipUid
    }
  for popup in m.popups:
    var rows = newJArray()
    for row in popup.rows:
      rows.add %*{
        "id": row.entry.id, "y": popup.y + row.y - popup.scroll, "height": row.h,
        "label": row.entry.label
      }
    result["popups"].add %*{
      "level": popup.level, "x": popup.x, "y": popup.y, "width": popup.width,
      "height": popup.height, "mapped": popup.mapped, "selected": popup.selected,
      "scroll": popup.scroll,
      "parentId": popup.parentId, "rows": rows
    }
    let key = if popup.level == 0: "entries" else: "submenuEntries"
    if popup.level <= 1:
      for entry in popup.entries:
        result[key].add entryJson(entry)

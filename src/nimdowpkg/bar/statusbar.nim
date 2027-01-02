## The built-in status bar: a `river_shell_surface_v1` per monitor, drawn with
## cairo + pango into a double-buffered wl_shm pool.
##
## Input: the shell surface receives wl_pointer events directly on our own
## connection (we bind wl_seat and its pointer). Button presses and scrolls over
## a bar are queued in `BarContext.clicks` and handled by the window manager in
## the next manage sequence (a manage sequence is requested via
## `requestManage`, since pointer events do not start one by themselves).
##
## All bar commits happen in `flush`, which must only be called during a manage
## or render sequence (the commit is synchronised with `sync_next_commit`).
##
## Scale: with wp_fractional_scale_v1 + wp_viewporter the buffer is rendered at
## the physical size and the viewport destination is the logical size. Without
## them the integer wl_surface.preferred_buffer_scale is used with
## set_buffer_scale. Drawing code always works in logical units (the cairo
## surface has a device scale).
##
## A cursor image (wayland-cursor, XCURSOR_THEME/XCURSOR_SIZE) is set while the
## pointer is over a bar.

import
  std/[tables, math],
  types,
  fonts,
  input,
  render,
  ../config/configloader,
  ../config/tagsettings,
  ../wl/client as wlclient,
  ../wl/cairo,
  ../wl/cursor,
  ../wl/shm,
  ../wl/shellsurface,
  ../tray/tray,
  ../wl/protocols/[river_window_management_v1, viewporter, fractional_scale_v1]

export types.BarTag, types.FontSet, types.StatusBar, types.TrayRegion, types.ClickedRegion,
  types.BarClick, types.InputTarget, types.BarContext
export input.newBarContext, input.scale120, types.node
export fonts.primary, fonts.newLayout, fonts.textSize
export render.regionAt, render.clickKind, types.BarWindow, types.ClickKind

# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

proc newStatusBar*(
  ctx: BarContext,
  settings: BarSettings,
  tagSettings: TagSettings
): StatusBar =
  result = StatusBar(
    ctx: ctx, settings: settings, tagLabels: tagLabels(tagSettings),
    metricsGen: -1, metricsScale: -1
  )
  result.wanted.trayVersion = -1
  result.drawn.trayVersion = -1
  result.wanted.appMenuOpen = -1
  result.drawn.appMenuOpen = -1
  GC_ref result
  let bar = result
  # A new scale is drawn in the next manage sequence.
  result.surf = ctx.newShellSurface("nimdow-bar", 120, proc() = ctx.wake())
  result.fonts = ctx.fontSetFor(settings.fonts)
  ctx.bars.add bar

proc destroy*(ctx: BarContext) =
  ## Releases the cursor surface and themes. The bars must be destroyed first;
  ## the context must not be used afterwards.
  for theme in ctx.cursorThemes.values:
    if theme != nil:
      wl_cursor_theme_destroy(theme)
  ctx.cursorThemes.clear()
  if ctx.cursorSurface != nil:
    wl_surface_destroy(ctx.cursorSurface)
    ctx.cursorSurface = nil

proc removeTarget*(ctx: BarContext, target: InputTarget) =
  ## Stops routing pointer events to the target (its surface is going away).
  let index = ctx.targets.find(target)
  if index >= 0:
    ctx.targets.delete index
  for pointer in ctx.pointers:
    if pointer.target == target:
      pointer.target = nil

proc destroy*(this: StatusBar) =
  ## Releases the bar's Wayland objects. The bar must not be used afterwards.
  for pointer in this.ctx.pointers:
    if pointer.focus == this:
      pointer.focus = nil
  var i = 0
  while i < this.ctx.clicks.len:
    if this.ctx.clicks[i].bar == this:
      this.ctx.clicks.delete i
    else:
      inc i
  let index = this.ctx.bars.find(this)
  if index >= 0:
    this.ctx.bars.delete index
  if this.layout != nil:
    g_object_unref(this.layout)
  if this.menuIconSurface != nil:
    cairo_surface_destroy(this.menuIconSurface)
  this.surf.destroy()
  GC_unref this

proc setConfig*(this: StatusBar, settings: BarSettings, tagSettings: TagSettings) =
  this.settings = settings
  this.tagLabels = tagLabels(tagSettings)
  this.fonts = this.ctx.fontSetFor(settings.fonts)
  inc this.wanted.configGen

proc height*(this: StatusBar): int = this.settings.height.int

proc barSettings*(this: StatusBar): BarSettings = this.settings

proc fontSet*(this: StatusBar): FontSet =
  ## The bar's fonts (shared; keep the reference to keep using them).
  this.fonts

proc origin*(this: StatusBar): tuple[x, y: int] = (this.originX, this.originY)

proc update*(this: StatusBar, tags: openArray[BarTag], title: string, monitorSelected: bool,
    windows: openArray[BarWindow] = [], layoutLabel = "") =
  ## Sets what the bar shows for tags and the focused window; drawn by `flush`.
  ## Only writes what differs.
  if this.wanted.tags.len != tags.len:
    this.wanted.tags.setLen tags.len
  for i, tag in tags:
    if this.wanted.tags[i] != tag:
      this.wanted.tags[i] = tag
  if this.wanted.title != title:
    this.wanted.title = title
  if this.wanted.windows != @windows:
    this.wanted.windows = @windows
  if this.wanted.layoutLabel != layoutLabel:
    this.wanted.layoutLabel = layoutLabel
  this.wanted.monitorSelected = monitorSelected

proc setTray*(this: StatusBar, tray: Tray) =
  ## Shows the tray on this bar (nil: no tray here).
  this.tray = tray
  this.wanted.trayVersion = if tray != nil: tray.version else: -1
  var menus: seq[BarAppMenu]
  if tray != nil and this.settings.globalMenu:
    for entry in tray.appMenuEntries():
      if entry.label.len > 0:
        menus.add BarAppMenu(id: entry.id, label: entry.label)
  if this.wanted.appMenus != menus:
    this.wanted.appMenus = menus
  this.wanted.appMenuOpen = if tray != nil: tray.appMenuOpen() else: -1

iterator trayLayout*(this: StatusBar): TrayRegion =
  ## The icons of the last draw, with x relative to the screen.
  for region in this.trayRegions:
    var r = region
    r.x += this.originX
    yield r

proc trayIconAt*(this: StatusBar, x, y: int): tuple[uid, x, y: int] =
  ## The tray icon under the surface position (uid -1: none), with the icon's
  ## position on the screen.
  result = (-1, 0, 0)
  for region in this.trayRegions:
    if x >= region.x and x < region.x + region.width and y >= 0 and y < this.wanted.height:
      return (region.uid, this.originX + region.x,
        this.originY + (this.wanted.height - region.width) div 2)

proc tagCount*(this: StatusBar): int = this.tagLabels.len

proc regionX*(this: StatusBar, region: int): int =
  ## Where the clickable region `region` starts on the screen.
  if region in 0 ..< this.clickables.len: this.originX + this.clickables[region].start
  else: this.originX

proc appMenuId*(this: StatusBar, region: int): int =
  ## The top-level menu of a ckAppMenu region (-1: not one).
  if region in 0 ..< this.clickables.len and this.clickables[region].kind == ckAppMenu:
    this.clickables[region].first
  else:
    -1

# ---------------------------------------------------------------------------
# Committing
# ---------------------------------------------------------------------------

proc flush*(this: StatusBar, x, y, width: int, visible: bool) =
  ## Positions the bar's node and, if anything changed, redraws and commits it.
  ## Only valid during a manage or render sequence.
  river_node_v1_set_position(this.node, x.int32, y.int32)
  this.originX = x
  this.originY = y

  this.wanted.width = width
  this.wanted.height = this.settings.height.int
  this.wanted.scale120 = this.scale120
  this.wanted.visible = visible and width > 0 and this.settings.height > 0

  if not this.wanted.visible:
    this.trayRegions.setLen 0
    if this.drawn.visible:
      # Unmap the bar.
      river_shell_surface_v1_sync_next_commit(this.surf.shell)
      wl_surface_attach(this.surf.scaled.surface, nil, 0, 0)
      wl_surface_commit(this.surf.scaled.surface)
    # A hidden bar keeps no buffers; `resize` allocates them again on show.
    this.surf.pool.destroy()
    this.drawn = this.wanted
    return

  if this.wanted == this.drawn:
    return

  # On failure `drawn` stays stale, so a later flush tries again.
  if this.surf.present(width, this.wanted.height, proc(cr: Cairo) = this.draw(cr)):
    this.drawn = this.wanted

import
  std/[tables, times],
  types,
  outputs,
  windows,
  seats,
  overlay,
  clientlist,
  monitor,
  area,
  glide,
  ../bar/statusbar,
  ../tray/traymenu,
  ../tray/tray,
  ../config/configloader,
  ../wl/protocols/[river_window_management_v1, river_xkb_bindings_v1, river_layer_shell_v1],
  ../sys/logger

proc tagSignature(this: WindowManager): seq[int] =
  ## The selected tags of all monitors, as one bit mask per monitor (after its ID).
  for monitor in this.sortedMonitors():
    var mask = 0
    for id in monitor.selectedTags:
      mask = mask or (1 shl id)
    result.add monitor.id
    result.add mask

proc manageMenu(this: WindowManager) =
  ## Closes the tray menu when the tags changed and lets the popups follow the
  ## tray's menu session. Manage sequence only.
  if this.menu == nil:
    return
  this.menu.beginManage()
  var
    bar: StatusBar
    area: tuple[x, y, w, h: int]
  let session = if this.tray != nil: this.tray.menu else: nil
  if session != nil:
    let sig = this.tagSignature()
    if this.menuTagGen != session.gen:
      this.menuTagGen = session.gen
      this.menuTagSig = sig
    elif sig != this.menuTagSig:
      this.tray.closeMenu()
    if this.tray.menu != nil:
      let monitor = this.monitors.find(session.anchorX, session.anchorY)
      if monitor != nil and monitor.statusBar != nil and monitor.isStatusBarEnabled:
        bar = monitor.statusBar
        area = monitor.usableBox()
  this.menu.manage(this.tray, bar, area)

  # The tooltip of the tray icon under the pointer.
  var
    hoverBar: StatusBar
    hoverArea: tuple[x, y, w, h: int]
  let hovered = this.menu.hoverBar()
  if hovered != nil:
    let monitor = this.monitorOfBar(hovered)
    if monitor != nil and monitor.isStatusBarEnabled:
      hoverBar = hovered
      hoverArea = monitor.usableBox()
  this.menu.manageTooltip(this.tray, hoverBar, hoverArea)

proc timerTimeoutMs*(this: WindowManager): int =
  ## Event loop timeout for the menu, tooltip and key repeat timers (-1: none).
  result = if this.menu == nil: -1 else: this.menu.timeoutMs()
  let repeat = this.repeatTimeoutMs()
  if repeat >= 0 and (result < 0 or repeat < result):
    result = repeat
  if this.gliding:
    let frame = max(0, (this.glideDue - getMonoTime()).inMilliseconds.int)
    if result < 0 or frame < result:
      result = frame

proc fireTimers*(this: WindowManager) =
  ## Starts a manage sequence when a timer is due.
  let menuDue = this.menu != nil and this.menu.checkTimers()
  let glideDue = this.gliding and getMonoTime() >= this.glideDue
  if glideDue:
    this.gliding = false # Until the render sequence says otherwise.
  if this.repeatHeldKey() or menuDue or glideDue:
    this.markDirty()

# ---------------------------------------------------------------------------
# Manage / render sequences
# ---------------------------------------------------------------------------

proc currentClient(this: WindowManager): Client =
  ## The client of the selected monitor that should have the keyboard focus.
  if this.selectedMonitor != nil:
    result = this.selectedMonitor.taggedClients.currClient

proc flushVisibility(client: Client) =
  let shown = client.isVisible and not client.offscreen
  if shown != client.sentVisible:
    if shown:
      river_window_v1_show(client.window)
    else:
      river_window_v1_hide(client.window)
    client.sentVisible = shown

proc flushClip(client: Client, monitor: Monitor, scrolled: bool) =
  ## Cuts off what sticks out of the monitor in a scrolling layout: it would be
  ## visible on the monitor next to it.
  var clip: tuple[x, y, width, height: int]
  if scrolled and not client.fillsScreen:
    let
      usable = monitor.usableArea()
      border = client.borderWidth.int
      # (The window may be larger than it was asked to be.)
      width = max(client.width.int, client.reportedWidth) + border * 2
      left = client.drawn.x
    if not monitor.isInView(left, width):
      # Still on its way in. A box beside the window, as an empty one is no clip.
      clip = (-100_000, 0, 1, 1)
    elif left < usable.x or left + width > usable.x + usable.width.int:
      # Relative to the content, inside of the border.
      clip = (
        usable.x - left - border, monitor.area.y - client.drawn.y - border,
        usable.width.int, monitor.area.height.int
      )
  if clip != client.sentClip:
    river_window_v1_set_clip_box(
      client.window, clip.x.int32, clip.y.int32, clip.width.int32, clip.height.int32)
    client.sentClip = clip

proc applyManageState(this: WindowManager) =
  ## Sends window management state (and show/hide) to River.
  for monitor in this.monitors.values():
    # The mutators relayout themselves; this catches what they could not know.
    if monitor.layoutDirty:
      monitor.doLayout()
    for client in monitor.clients.items:
      if client.closeRequested:
        client.closeRequested = false
        river_window_v1_close(client.window)

      client.flushVisibility()

      # Fullscreen is handled by River (position and dimensions).
      if client.fillsScreen:
        if not client.sentFullscreen or client.sentFullscreenOutput != monitor.output:
          river_window_v1_fullscreen(client.window, monitor.output)
          client.sentFullscreen = true
          client.sentFullscreenOutput = monitor.output
      elif client.sentFullscreen:
        river_window_v1_exit_fullscreen(client.window)
        client.sentFullscreen = false
        client.sentFullscreenOutput = nil
      # The window keeps its fullscreen look (e.g. a video) in its column.
      if client.isFullscreen != client.sentInformed:
        if client.isFullscreen: river_window_v1_inform_fullscreen(client.window)
        else: river_window_v1_inform_not_fullscreen(client.window)
        client.sentInformed = client.isFullscreen

      # Floating clients without a size yet (0) let the window choose.
      # New windows always get a proposal, even when hidden (e.g. ruled onto
      # another tag): it is their initial configure, without which they never
      # map. After that, only propose when the size changes.
      if client.fillsScreen:
        client.sentWidth = -1
        client.sentHeight = -1
      elif client.isNew or (client.isVisible and
          (client.width.int != client.sentWidth or client.height.int != client.sentHeight)):
        river_window_v1_propose_dimensions(
          client.window, client.width.int32, client.height.int32
        )
        client.sentWidth = client.width.int
        client.sentHeight = client.height.int

      if client.isNew:
        # nimdow draws its own borders; ask clients not to draw title bars.
        river_window_v1_use_ssd(client.window)
      # Tiled windows drop shadows/rounded corners.
      let tiled = not client.isFloating and not client.isFullscreen
      if tiled != client.sentTiled:
        river_window_v1_set_tiled(client.window,
          if tiled:
            RIVER_WINDOW_V1_EDGES_TOP or RIVER_WINDOW_V1_EDGES_BOTTOM or
              RIVER_WINDOW_V1_EDGES_LEFT or RIVER_WINDOW_V1_EDGES_RIGHT
          else:
            RIVER_WINDOW_V1_EDGES_NONE)
        client.sentTiled = tiled
      client.isNew = false

  for client in this.scratchpad:
    client.isVisible = false
    client.flushVisibility()
    client.isNew = false
    # A hidden client cannot be moved/resized; a fullscreen request only
    # changes the state it gets when shown again (sent by the monitor loop).
    client.pointerRequest = prNone
    case client.fullscreenRequest
    of frEnter: client.isFullscreen = true
    of frExit: client.isFullscreen = false
    of frNone: discard
    client.fullscreenRequest = frNone

  # Keyboard focus follows the selected client of the selected monitor.
  let
    focusTarget = this.currentClient()
    menuShell = if this.menu != nil: this.menu.keyboardShell() else: nil
  for seat in this.seats:
    if seat.layerFocus == lfExclusive:
      # A layer surface holds the keyboard; River ignores focus requests until
      # focus_none, after which the window is focused again.
      continue
    if menuShell != nil:
      # The tray menu takes the keyboard while it is open.
      if seat.focusedShell != menuShell:
        river_seat_v1_focus_shell_surface(seat.obj, menuShell)
        seat.focusedShell = menuShell
        seat.focused = nil
      continue
    if seat.focusedShell != nil:
      # Back to the window that had the focus.
      seat.focusedShell = nil
      seat.focused = nil
      if focusTarget == nil:
        river_seat_v1_clear_focus(seat.obj)
    if focusTarget != nil:
      if seat.focused != focusTarget.window:
        river_seat_v1_focus_window(seat.obj, focusTarget.window)
        seat.focused = focusTarget.window
    elif seat.focused != nil:
      river_seat_v1_clear_focus(seat.obj)
      seat.focused = nil

  # New layer surfaces without an output go to the selected monitor.
  if this.selectedMonitor != nil and
      (this.layerDefault == nil or this.layerDefault.monitor != this.selectedMonitor):
    for output in this.outputs:
      if output.monitor == this.selectedMonitor and output.layerOutput != nil:
        river_layer_shell_output_v1_set_default(output.layerOutput)
        this.layerDefault = output
        break

  # Move the pointer along with a monitor focus change.
  if this.warpMonitor != nil and this.seats.len > 0:
    var x, y: int
    let client = this.warpClient
    if client != nil and not client.fillsScreen and client.isVisible:
      let middle = client.center
      x = middle.x
      y = middle.y
    else:
      let center = this.warpMonitor.area.center()
      x = center.x.int
      y = center.y.int
    river_seat_v1_pointer_warp(this.seats[0].obj, x.int32, y.int32)
  this.warpMonitor = nil
  this.warpClient = nil

proc opEdges(kind: PointerRequestKind, resizeEdges: uint32): uint32 =
  ## The edges an interactive op starts with: none for a move.
  if kind == prMove: 0'u32 else: resizeEdges

proc onManageStart*(this: WindowManager) =
  this.syncOutputs()

  # Remove closed windows.
  let closed = this.closedClients
  this.closedClients.setLen 0
  for client in closed:
    this.destroyClient(client)

  # The selected monitor follows the pointer.
  for seat in this.seats:
    if seat.pointerChanged:
      if this.config.focusFollowsMouse and (this.menu == nil or this.menu.keyboardShell() == nil):
        this.focusHovered(seat)
      seat.pointerChanged = false
      let monitor = this.monitors.find(seat.pointerX.int, seat.pointerY.int)
      if monitor != nil:
        this.selectedMonitor = monitor

  this.assignUnassigned()
  this.syncSeats()

  # Client requests and changed hints.
  var requests: seq[tuple[monitor: Monitor, client: Client]]
  for monitor in this.monitors.values():
    for client in monitor.clients.items:
      if client.titleChanged or client.hintsDirty or
         client.fullscreenRequest != frNone or client.pointerRequest != prNone:
        requests.add (monitor, client)
  for (monitor, client) in requests:
    if client.titleChanged:
      this.applyLateRules(client, monitor)
    if client.hintsDirty:
      this.applyHints(client, monitor)
    case client.fullscreenRequest
    of frEnter: monitor.setFullscreen(client, true)
    of frExit: monitor.setFullscreen(client, false)
    of frNone: discard
    client.fullscreenRequest = frNone
    if client.pointerRequest != prNone:
      for seat in this.seats:
        if seat.obj == client.pointerRequestSeat:
          this.startSeatOp(
            seat, client, client.pointerRequest,
            opEdges(client.pointerRequest, client.pointerRequestEdges)
          )
      client.pointerRequest = prNone

  # Click-to-focus.
  for seat in this.seats:
    if seat.interacted != nil:
      let client = seat.interacted.clientOf
      seat.interacted = nil
      if seat.layerFocus == lfNonExclusive:
        # A click on a window takes focus back from the layer surface.
        seat.focused = nil
      # A click on a window dismisses the tray menu.
      if this.tray != nil:
        this.tray.closeMenu()
      if client != nil:
        this.selectClient(client)

  this.handleBarClicks()
  this.manageOverlay()

  # modKey + button: move/resize the window under the pointer.
  for seat in this.seats:
    let pending = seat.pendingPointerOp
    seat.pendingPointerOp = prNone
    if pending != prNone and seat.hovered != nil:
      this.startSeatOp(
        seat, seat.hovered.clientOf, pending,
        opEdges(pending, RIVER_WINDOW_V1_EDGES_BOTTOM or RIVER_WINDOW_V1_EDGES_RIGHT)
      )

  # Key bindings. Actions may reload the config, so work on a copy.
  let combos = this.pressedCombos
  this.pressedCombos.setLen 0
  for combo in combos:
    if combo == EscapeCombo and this.overlayOpen:
      this.closeOverlay()
    elif this.selectedMonitor != nil and this.config.keyComboTable.hasKey(combo) and
       this.isActive(combo):
      try:
        this.config.keyComboTable[combo](combo)
      except Exception:
        log "Key action failed: " & getCurrentExceptionMsg(), lvlError
  # A reload in the loop above needs its bindings now.
  this.syncSeats()

  for seat in this.seats:
    this.manageSeatOp(seat)

  this.manageMenu()
  this.applyManageState()
  river_window_manager_v1_manage_finish(this.manager)

proc colorChannel(value: int, shift: int): uint32 =
  ## 8-bit channel to the 32-bit range used by River.
  uint32((value shr shift) and 0xff) * 0x01010101'u32

proc centerOnMonitor(client: Client, monitor: Monitor): bool =
  ## Centers a floating client whose size is known (the size it was given, or
  ## what the window chose) in the monitor's usable area. Returns if the client
  ## had to be shrunk, which needs a manage sequence to propose the new size.
  if client.width == 0: client.width = max(client.reportedWidth, 0).uint
  if client.height == 0: client.height = max(client.reportedHeight, 0).uint
  if client.width == 0 or client.height == 0:
    return false
  let area = monitor.usableArea()
  # Larger than the usable area: use the floating percentages instead.
  let settings = monitor.windowSettings
  if client.totalWidth > area.width.int:
    client.width = percentArea(
      area, settings.floatingWidth, settings.floatingHeight, client.borderWidth).width
    result = true
  if client.totalHeight > area.height.int:
    client.height = percentArea(
      area, settings.floatingWidth, settings.floatingHeight, client.borderWidth).height
    result = true
  let centered = centeredArea(area, client.width, client.height, client.borderWidth)
  client.x = centered.x
  client.y = centered.y
  client.needsCenter = false

var
  ## Scratch space of `applyRenderState`'s stacking (kept for its capacity).
  stack, floating, fullscreen: seq[RiverNodeV1]

proc applyRenderState(this: WindowManager) =
  ## Sends rendering state (position, borders, stacking) to River.
  var focusedClient = this.currentClient()
  # No window is focused while a layer surface (launcher, ...) holds the keyboard.
  for seat in this.seats:
    if seat.layerFocus == lfExclusive:
      focusedClient = nil

  # A window or column that follows the pointer must not lag behind it.
  var dragging = false
  for seat in this.seats:
    if seat.op != prNone:
      dragging = true
  let now = getMonoTime()

  let trayOn = this.trayMonitor()
  if this.tray != nil:
    # The global menu lives in the tray's bar, and follows the focused window.
    this.tray.setGlobalMenu(trayOn != nil and trayOn.monitorSettings.barSettings.globalMenu)
    if focusedClient != nil:
      this.tray.setFocus(focusedClient.pid, focusedClient.appId)
    else:
      this.tray.setFocus(0, "")
  for monitor in this.monitors.values():
    let settings = monitor.windowSettings
    if monitor.statusBar != nil:
      monitor.statusBar.setTray(if monitor == trayOn: this.tray else: nil)
      monitor.syncStatusBar(monitor == this.selectedMonitor)
      # Inside the layer surfaces reserving space at its edge.
      monitor.statusBar.flush(
        monitor.area.x + monitor.reserved.left.int,
        monitor.barY,
        monitor.area.width.int - monitor.reserved.left.int - monitor.reserved.right.int,
        monitor.isStatusBarEnabled
      )
    for client in monitor.clients.items:
      let scrolled = monitor.scrollLayout != nil and client.isOnStrip
      if not client.isVisible:
        if scrolled and monitor.taggedClients.isOnSelectedTags(client):
          # Behind a fullscreen one: it glides from its place when that is left.
          discard client.glide(now, 0)
        else:
          client.wasDrawn = false
        continue
      if client.needsCenter and client.isFloating:
        if client.centerOnMonitor(monitor):
          this.markDirty()
      if client.glide(now,
          if scrolled and not dragging: monitor.monitorSettings.layoutSettings.animationDuration
          else: 0):
        this.gliding = true
        this.glideDue = now + initDuration(milliseconds = FrameMs)
      client.offscreen = scrolled and not client.fillsScreen and
        not monitor.isInView(client.drawn.x, client.totalWidth) and
        not monitor.isInView(client.x, client.totalWidth)
      client.flushVisibility()
      client.flushClip(monitor, scrolled)
      let color =
        if client == focusedClient: settings.borderColorFocused
        else: settings.borderColorUnfocused
      let bw = if client.fillsScreen: 0'i32 else: client.borderWidth.int32
      # River positions fullscreen windows itself. Layout areas include the
      # border; River positions the window content.
      if client.fillsScreen:
        client.sentPosition = false
      elif not client.sentPosition or client.sentX != client.drawn.x + bw.int or
           client.sentY != client.drawn.y + bw.int:
        river_node_v1_set_position(
          client.node, (client.drawn.x + bw).int32, (client.drawn.y + bw).int32
        )
        client.sentX = client.drawn.x + bw.int
        client.sentY = client.drawn.y + bw.int
        client.sentPosition = true
      if not client.sentBorders or client.sentBorderWidth != bw or
         client.sentBorderColor != color:
        river_window_v1_set_borders(
          client.window,
          RIVER_WINDOW_V1_EDGES_TOP or RIVER_WINDOW_V1_EDGES_BOTTOM or
            RIVER_WINDOW_V1_EDGES_LEFT or RIVER_WINDOW_V1_EDGES_RIGHT,
          bw,
          colorChannel(color, 16), colorChannel(color, 8), colorChannel(color, 0),
          0xffffffff'u32
        )
        client.sentBorderWidth = bw
        client.sentBorderColor = color
        client.sentBorders = true

    # Stacking, bottom to top: tiled, floating (least recently selected
    # first), status bar, fullscreen. River does not render shell surfaces
    # below the top fullscreen window, so the bar hides while one is shown.
    # Only sent when the order changed.
    stack.setLen 0
    floating.setLen 0
    fullscreen.setLen 0
    for client in monitor.clientSelection:
      if client.isVisible:
        if client.fillsScreen: fullscreen.add client.node
        elif client.isFloating: floating.add client.node
        else: stack.add client.node
    stack.add floating
    if monitor.statusBar != nil:
      stack.add monitor.statusBar.node
    stack.add fullscreen
    if stack != monitor.sentStack:
      for node in stack:
        river_node_v1_place_top(node)
      monitor.sentStack = stack

  # The tray menu above everything.
  if this.menu != nil:
    this.menu.flush()
  this.flushOverlay()

proc onRenderStart*(this: WindowManager) =
  this.applyRenderState()
  river_window_manager_v1_render_finish(this.manager)

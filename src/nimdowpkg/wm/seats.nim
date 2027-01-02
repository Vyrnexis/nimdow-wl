import
  std/[tables, math, options, monotimes, times],
  parsetoml,
  types,
  actions,
  windows,
  inputconfig,
  clientlist,
  monitor,
  area,
  ../bar/[statusbar, statusreader],
  ../tray/traymenu,
  ../tray/tray,
  ../config/configloader,
  ../config/keys,
  ../sys/statusprogram,
  ../wl/protocols/[river_window_management_v1, river_xkb_bindings_v1, river_layer_shell_v1]

# ---------------------------------------------------------------------------
# Seats and key bindings
# ---------------------------------------------------------------------------

proc isActive*(this: WindowManager, combo: KeyCombo): bool =
  not this.locked or combo in this.config.whileLockedCombos

proc holdKey(this: WindowManager, combo: KeyCombo) =
  ## A key was pressed: starts repeating its action if it is one that repeats.
  let keyboard = this.config.input.keyboard
  this.heldCombo.reset()
  if this.config.bindings.getOrDefault(combo).repeat and
      keyboard.repeatRate.get(DefaultRepeatRate) > 0:
    this.heldCombo = some(combo)
    this.heldDue = getMonoTime() +
      initDuration(milliseconds = keyboard.repeatDelay.get(DefaultRepeatDelay))

proc repeatTimeoutMs*(this: WindowManager): int =
  ## Event loop timeout for the held key (-1: none).
  if this.heldCombo.isNone:
    return -1
  # Rounded up, so that the loop does not spin during the last millisecond.
  max(0, int((this.heldDue - getMonoTime()).inMicroseconds + 999) div 1000)

proc repeatHeldKey*(this: WindowManager): bool =
  ## Runs the held key's action again when it is due (in the next manage
  ## sequence, which the caller has to ask for if this returns true).
  if this.heldCombo.isNone or getMonoTime() < this.heldDue:
    return false
  let rate = this.config.input.keyboard.repeatRate.get(DefaultRepeatRate)
  if rate == 0 or not this.isActive(this.heldCombo.get):
    this.heldCombo.reset()
    return false
  this.heldDue = getMonoTime() + initDuration(microseconds = 1_000_000 div rate)
  # Skipped while River has not run the last one yet.
  if this.pressedCombos.len > 0:
    return false
  this.pressedCombos.add this.heldCombo.get
  return true

proc xkbBindingPressed(data: pointer, obj: RiverXkbBindingV1) {.cdecl.} =
  let combo = cast[XkbBinding](data).combo
  wm.pressedCombos.add combo
  wm.holdKey(combo)

proc xkbBindingReleased(data: pointer, obj: RiverXkbBindingV1) {.cdecl.} =
  if wm.heldCombo == some(cast[XkbBinding](data).combo):
    wm.heldCombo.reset()

var xkbBindingListener = river_xkb_binding_v1_noop_listener()
xkbBindingListener.pressed = xkbBindingPressed
xkbBindingListener.released = xkbBindingReleased
# Another key was pressed meanwhile.
xkbBindingListener.stop_repeat = xkbBindingReleased

proc pointerBindingPressed(data: pointer, obj: RiverPointerBindingV1) {.cdecl.} =
  let binding = cast[PointerBinding](data)
  binding.seat.pendingPointerOp = binding.kind

var pointerBindingListener = river_pointer_binding_v1_noop_listener()
pointerBindingListener.pressed = pointerBindingPressed

const
  BtnLeft = 0x110'u32
  BtnRight = 0x111'u32

const EscapeCombo* = ("Escape", 0'u32)

proc destroyBindings(seat: Seat) =
  wm.heldCombo.reset() # Its release event would be lost.
  if seat.escapeBinding != nil:
    river_xkb_binding_v1_destroy(seat.escapeBinding.obj)
    GC_unref seat.escapeBinding
    seat.escapeBinding = nil
    seat.escapeOn = false
  for binding in seat.xkbBindings:
    river_xkb_binding_v1_destroy(binding.obj)
    GC_unref binding
  seat.xkbBindings.setLen 0
  for binding in seat.pointerBindings:
    river_pointer_binding_v1_destroy(binding.obj)
    GC_unref binding
  seat.pointerBindings.setLen 0

proc applyLock(this: WindowManager, seat: Seat) =
  ## Enables or disables the existing bindings for the lock state.
  for binding in seat.xkbBindings:
    if this.isActive(binding.combo):
      river_xkb_binding_v1_enable(binding.obj)
    else:
      river_xkb_binding_v1_disable(binding.obj)
  for binding in seat.pointerBindings:
    if this.locked:
      river_pointer_binding_v1_disable(binding.obj)
    else:
      river_pointer_binding_v1_enable(binding.obj)

proc newXkbBinding(this: WindowManager, seat: Seat, combo: KeyCombo): XkbBinding =
  result = XkbBinding(combo: combo)
  result.obj = river_xkb_bindings_v1_get_xkb_binding(
    this.xkbBindings, seat.obj, combo.key.toKeysym(), combo.modifiers
  )
  GC_ref result
  discard river_xkb_binding_v1_add_listener(
    result.obj, addr xkbBindingListener, cast[pointer](result)
  )

proc syncEscape(this: WindowManager, seat: Seat) =
  ## Escape is only taken from the applications while the hotkey overlay is open.
  if seat.escapeBinding != nil and seat.escapeOn != this.overlayOpen:
    seat.escapeOn = this.overlayOpen
    if seat.escapeOn:
      river_xkb_binding_v1_enable(seat.escapeBinding.obj)
    else:
      river_xkb_binding_v1_disable(seat.escapeBinding.obj)

proc createBindings(this: WindowManager, seat: Seat) =
  for combo in this.config.keyComboTable.keys():
    let binding = this.newXkbBinding(seat, combo)
    if this.isActive(combo):
      river_xkb_binding_v1_enable(binding.obj)
    seat.xkbBindings.add binding
  if EscapeCombo notin this.config.keyComboTable:
    seat.escapeBinding = this.newXkbBinding(seat, EscapeCombo)

  # modKey + left button moves, modKey + right button resizes.
  let modKey = this.config.windowSettings.modKey.uint32
  for (button, kind) in [(BtnLeft, prMove), (BtnRight, prResize)]:
    let binding = PointerBinding(seat: seat, kind: kind)
    binding.obj = river_seat_v1_get_pointer_binding(seat.obj, button, modKey)
    GC_ref binding
    discard river_pointer_binding_v1_add_listener(
      binding.obj, addr pointerBindingListener, cast[pointer](binding)
    )
    if not this.locked:
      river_pointer_binding_v1_enable(binding.obj)
    seat.pointerBindings.add binding

proc layerFocusExclusive(data: pointer, obj: RiverLayerShellSeatV1) {.cdecl.} =
  cast[Seat](data).layerFocus = lfExclusive

proc layerFocusNonExclusive(data: pointer, obj: RiverLayerShellSeatV1) {.cdecl.} =
  cast[Seat](data).layerFocus = lfNonExclusive

proc layerFocusNone(data: pointer, obj: RiverLayerShellSeatV1) {.cdecl.} =
  let seat = cast[Seat](data)
  seat.layerFocus = lfNone
  # Return focus to the window: it is sent again in the next manage sequence.
  seat.focused = nil

var layerSeatListener = river_layer_shell_seat_v1_noop_listener()
layerSeatListener.focus_exclusive = layerFocusExclusive
layerSeatListener.focus_non_exclusive = layerFocusNonExclusive
layerSeatListener.focus_none = layerFocusNone

proc seatRemoved(data: pointer, obj: RiverSeatV1) {.cdecl.} =
  cast[Seat](data).removed = true

proc seatWindowInteraction(data: pointer, obj: RiverSeatV1, window: RiverWindowV1) {.cdecl.} =
  cast[Seat](data).interacted = window

proc seatPointerEnter(data: pointer, obj: RiverSeatV1, window: RiverWindowV1) {.cdecl.} =
  let seat = cast[Seat](data)
  seat.hovered = window
  seat.hoverPending = true

proc seatPointerLeave(data: pointer, obj: RiverSeatV1) {.cdecl.} =
  cast[Seat](data).hovered = nil

proc seatPointerPosition(data: pointer, obj: RiverSeatV1, x, y: int32) {.cdecl.} =
  let seat = cast[Seat](data)
  seat.pointerX = x
  seat.pointerY = y
  seat.pointerChanged = true

proc seatOpDelta(data: pointer, obj: RiverSeatV1, dx, dy: int32) {.cdecl.} =
  let seat = cast[Seat](data)
  seat.opDx = dx
  seat.opDy = dy

proc seatOpRelease(data: pointer, obj: RiverSeatV1) {.cdecl.} =
  cast[Seat](data).opRelease = true

var seatListener = river_seat_v1_noop_listener()
seatListener.removed = seatRemoved
seatListener.window_interaction = seatWindowInteraction
seatListener.pointer_enter = seatPointerEnter
seatListener.pointer_leave = seatPointerLeave
seatListener.pointer_position = seatPointerPosition
seatListener.op_delta = seatOpDelta
seatListener.op_release = seatOpRelease

proc wmSeat*(data: pointer, obj: RiverWindowManagerV1, s: RiverSeatV1) {.cdecl.} =
  let seat = Seat(obj: s, isNew: true)
  GC_ref seat
  discard river_seat_v1_add_listener(s, addr seatListener, cast[pointer](seat))
  if wm.layerShell != nil:
    seat.layerSeat = river_layer_shell_v1_get_seat(wm.layerShell, s)
    discard river_layer_shell_seat_v1_add_listener(
      seat.layerSeat, addr layerSeatListener, cast[pointer](seat)
    )
  wm.seats.add seat

proc syncSeats*(this: WindowManager) =
  var gone: seq[Seat]
  for seat in this.seats:
    if seat.removed:
      gone.add seat
    elif seat.isNew or this.bindingsDirty:
      seat.destroyBindings()
      this.createBindings(seat)
      seat.isNew = false
    elif this.locked != this.lockApplied:
      this.applyLock(seat)
    if not seat.removed:
      this.syncEscape(seat)
  for seat in gone:
    if seat.op == prResize and seat.opClient != nil and not seat.opClient.isClosed:
      # The op ends with the seat (destroyClient clears opClient of destroyed windows).
      river_window_v1_inform_resize_end(seat.opClient.window)
    seat.destroyBindings()
    if seat.layerSeat != nil:
      river_layer_shell_seat_v1_destroy(seat.layerSeat)
    river_seat_v1_destroy(seat.obj)
    this.seats.dropAt seat
    GC_unref seat
  this.bindingsDirty = false
  this.lockApplied = this.locked

# ---------------------------------------------------------------------------
# Status bar clicks
# ---------------------------------------------------------------------------

proc selectClient*(this: WindowManager, client: Client)

proc scrollColumns(monitor: Monitor, button: int) =
  ## Scrolling over the title or the window list moves along the columns.
  if button in 4 .. 5 and monitor.scrollLayout != nil:
    monitor.focusDirection(if button == 4: dirLeft else: dirRight)

proc handleBarClicks*(this: WindowManager) =
  ## Handles the clicks and scrolls queued by the bars' wl_pointer listeners.
  ## Manage sequence only.
  if this.barCtx == nil:
    return
  let clicks = this.barCtx.clicks
  this.barCtx.clicks.setLen 0
  for click in clicks:
    let monitor = this.monitorOfBar(click.bar)
    if monitor == nil:
      continue
    this.selectedMonitor = monitor

    let
      bar = click.bar
      trayIcon = bar.trayIconAt(click.x, click.y)
    if trayIcon.uid >= 0 and this.tray != nil:
      if this.menu != nil:
        this.menu.tooltipClicked(trayIcon.uid)
      this.tray.click(trayIcon.uid, click.button, trayIcon.x, trayIcon.y)
      continue
    let clicked = bar.regionAt(click.x, click.y)
    let appMenu = bar.appMenuId(clicked.regionID)
    if appMenu >= 0 and this.tray != nil:
      # A menu of the global menu: opens (or closes) below its title.
      if click.button == 1:
        this.tray.openAppMenu(appMenu, bar.regionX(clicked.regionID), bar.origin.y)
      continue
    # Any other click on the bar dismisses the tray menu.
    if this.tray != nil:
      this.tray.closeMenu()
    if clicked.regionID == -1:
      # Nothing was clicked
      continue

    let (kind, window) = bar.clickKind(clicked.regionID)
    if kind == ckMenu:
      if click.button == 1:
        runCommand(bar.barSettings.menuCommand)
      continue
    if kind == ckLayout:
      if click.button == 1:
        monitor.toggleLayout()
      continue
    if kind == ckWindow:
      if click.button == 1:
        for client in monitor.barWindows:
          if client.window == window:
            this.selectClient(client)
            break
      else:
        monitor.scrollColumns(click.button)
      continue

    if clicked.regionID in 0 ..< bar.tagCount:
      case click.button
      of 4, 5:
        let
          scrollUp = click.button == 4
          left = scrollUp != this.config.reverseTagScrolling
          tag = if left: this.findRelativeTag(-1) else: this.findRelativeTag(1)
        if tag != nil:
          this.goToTag(tag.id)
      else:
        this.goToTag(clicked.regionID + 1)
      continue

    # The window title is region 0, the status regions follow.
    let regionID =
      if clicked.regionID == bar.tagCount: 0
      else: clicked.regionID - bar.tagCount
    if this.config.regionClickActionTable.hasKey(regionID):
      this.config.regionClickActionTable[regionID](
        clicked.index,
        clicked.width,
        clicked.regionCord,
        clicked.clickCord,
        click.button
      )
    elif regionID == 0 and click.button in 4 .. 5:
      monitor.scrollColumns(click.button)
    elif regionID > 0 and this.statusProgram != nil and this.statusProgram.text == this.status:
      # (Not if `--status` replaced the text: its segments are not the program's.)
      this.statusProgram.click(regionID - 1, BlockClick(
        button: click.button,
        x: bar.originX + click.x, y: bar.originY + click.y,
        outputX: click.x, outputY: bar.originY + click.y - monitor.area.y,
        relativeX: click.x - clicked.regionCord.x, relativeY: click.y,
        width: clicked.width, height: monitor.barHeight.int
      ))

# ---------------------------------------------------------------------------
# Interactive move/resize
# ---------------------------------------------------------------------------

proc selectClient*(this: WindowManager, client: Client) =
  if client == nil:
    return
  let monitor = this.monitorOf(client)
  if monitor != nil:
    this.selectedMonitor = monitor
    monitor.setSelectedClient(client)

proc focusHovered*(this: WindowManager, seat: Seat) =
  ## `focusFollowsMouse`: focuses the window the pointer was moved onto. A window
  ## that merely appeared under a resting pointer has to wait for a motion.
  if not seat.hoverPending or not seat.pointerChanged:
    return
  seat.hoverPending = false
  if seat.hovered != nil and seat.op == prNone:
    this.selectClient(seat.hovered.clientOf)

proc startSeatOp*(
  this: WindowManager, seat: Seat, client: Client, kind: PointerRequestKind, edges: uint32
) =
  ## Starts moving/resizing the client with the seat's pointer. The client
  ## becomes floating with the first motion (op_delta).
  if seat.op != prNone or client == nil or client.isFullscreen or
     this.monitorOf(client) == nil:
    return
  this.selectClient(client)
  river_seat_v1_op_start_pointer(seat.obj)
  seat.op = kind
  seat.opClient = client
  seat.opEdges = edges
  seat.opStarted = false
  seat.opRelease = false
  seat.opDx = 0
  seat.opDy = 0
  if seat.op == prResize:
    river_window_v1_inform_resize_start(client.window)

proc manageSeatOp*(this: WindowManager, seat: Seat) =
  ## Advances the interactive op: the client's area follows the pointer.
  if seat.op == prNone:
    return
  let client = seat.opClient
  let monitor = this.monitorOf(client)
  if monitor == nil:
    seat.endSeatOp()
    return

  let scroll = monitor.scrollLayout
  if seat.op == prResize and scroll != nil and client.isTiled:
    # Resizes the column; the client stays in the layout.
    if seat.opDx != 0 or seat.opStarted:
      if not seat.opStarted:
        seat.opStarted = true
        seat.opStart = client.area
      let
        toLeft = (seat.opEdges and RIVER_WINDOW_V1_EDGES_LEFT) != 0
        width = seat.opStart.width.int + client.borderWidth.int * 2
      scroll.setColumnPixels(client, width + (if toLeft: -seat.opDx.int else: seat.opDx.int))
      monitor.doLayout()
    if seat.opRelease:
      seat.endSeatOp()
    return

  if not seat.opStarted and (seat.opDx != 0 or seat.opDy != 0):
    seat.opStarted = true
    monitor.setFloating(client, true)
    # A window that has not been sized by us yet is moved/resized as it is.
    if client.width == 0: client.width = max(client.reportedWidth, 1).uint
    if client.height == 0: client.height = max(client.reportedHeight, 1).uint
    client.needsCenter = false
    seat.opStart = client.area

  if seat.opStarted:
    let start = seat.opStart
    if seat.op == prMove:
      client.x = start.x + seat.opDx.int
      client.y = start.y + seat.opDy.int
    else:
      var
        width = start.width.int
        height = start.height.int
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_LEFT) != 0: width -= seat.opDx
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_RIGHT) != 0: width += seat.opDx
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_TOP) != 0: height -= seat.opDy
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_BOTTOM) != 0: height += seat.opDy
      # Within the client's size hints (0: none), before the left/top edge
      # positions are derived, so the opposite edge stays put.
      if client.maxWidth > 0: width = min(width, client.maxWidth)
      if client.maxHeight > 0: height = min(height, client.maxHeight)
      if client.minWidth > 0: width = max(width, client.minWidth)
      if client.minHeight > 0: height = max(height, client.minHeight)
      width = max(width, 1)
      height = max(height, 1)
      var x = start.x
      var y = start.y
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_LEFT) != 0:
        x += start.width.int - width
      if (seat.opEdges and RIVER_WINDOW_V1_EDGES_TOP) != 0:
        y += start.height.int - height
      client.resize(x, y, width.uint, height.uint)

  if seat.opRelease:
    let started = seat.opStarted
    seat.endSeatOp()
    if started:
      # Dropped on another monitor: the client belongs to that monitor now.
      let
        middle = client.center
        target = this.monitors.find(middle.x, middle.y)
      if target != nil and target != monitor:
        this.moveClientToMonitor(client, target, keepPosition = true)

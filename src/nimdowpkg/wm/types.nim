import
  std/[tables, algorithm, options],
  clientlist,
  monitor,
  area,
  ../bar/statusbar,
  ../bar/overlay as baroverlay,
  ../tray/traymenu,
  ../tray/tray,
  ../config/configloader,
  ../sys/statusprogram,
  ../wl/client as wlclient,
  ../wl/protocols/[river_window_management_v1, river_xkb_bindings_v1, river_layer_shell_v1]

type
  Output* = ref object
    obj*: RiverOutputV1
    ## Bound for the output's name ("DP-1"). `named`: the name has arrived, or
    ## the compositor does not send one. No monitor is created before.
    wlOutput*: WlOutput
    name*: string
    named*: bool
    x*, y*, width*, height*: int32
    hasGeometry*: bool
    removed*: bool
    monitor*: Monitor
    ## Nil when the layer shell is unavailable.
    layerOutput*: RiverLayerShellOutputV1
    ## The area left by layer surfaces' exclusive zones (global coordinates).
    freeX*, freeY*, freeWidth*, freeHeight*: int32
    hasFreeArea*: bool

  XkbBinding* = ref object
    obj*: RiverXkbBindingV1
    combo*: KeyCombo

  PointerBinding* = ref object
    obj*: RiverPointerBindingV1
    seat*: Seat
    kind*: PointerRequestKind

  ## Keyboard focus held by a layer shell surface (launcher, lock screen, ...).
  LayerFocus* = enum
    lfNone, lfNonExclusive, lfExclusive

  Seat* = ref object
    obj*: RiverSeatV1
    isNew*, removed*: bool
    layerSeat*: RiverLayerShellSeatV1
    layerFocus*: LayerFocus
    xkbBindings*: seq[XkbBinding]
    pointerBindings*: seq[PointerBinding]
    ## Escape without modifiers, enabled while the hotkey overlay is open (nil
    ## when the config binds Escape itself).
    escapeBinding*: XkbBinding
    escapeOn*: bool
    ## Window under the pointer.
    hovered*: Window
    ## `hovered` was entered and not yet focused (`focusFollowsMouse`).
    hoverPending*: bool
    pointerX*, pointerY*: int32
    pointerChanged*: bool
    ## Set by a pointer binding (modKey + button) and handled in the manage sequence.
    pendingPointerOp*: PointerRequestKind
    # Interactive move/resize (river_seat_v1.op_start_pointer).
    ## The interactive move/resize in progress.
    op*: PointerRequestKind
    opClient*: Client
    ## The client's area when its first op_delta arrived.
    opStart*: Area
    ## The client has been made floating and the start area was recorded.
    opStarted*: bool
    opDx*, opDy*: int32
    opRelease*: bool
    opEdges*: uint32
    ## Window that was last sent to River as keyboard focus.
    focused*: Window
    ## Shell surface (a tray menu popup) that was last sent as keyboard focus.
    focusedShell*: RiverShellSurfaceV1
    ## Window interacted with (clicked) since the last manage sequence.
    interacted*: Window

  WindowManager* = ref object
    display*: WlDisplay
    registry*: Registry
    manager*: RiverWindowManagerV1
    xkbBindings*: RiverXkbBindingsV1
    ## Nil when River does not offer layer shell: layer surfaces are then
    ## closed by River.
    layerShell*: RiverLayerShellV1
    ## The output set as default for new layer surfaces.
    layerDefault*: Output
    config*: Config
    outputs*: seq[Output]
    monitors*: OrderedTable[MonitorID, Monitor]
    ## The monitors of removed outputs by output name, for their state (viewed
    ## tags, layout) when the output returns.
    lostMonitors*: Table[string, Monitor]
    selectedMonitor*: Monitor
    seats*: seq[Seat]
    ## Clients that are not on any monitor (new, or their monitor went away).
    unassigned*: seq[Client]
    ## Hidden clients, not on any monitor. Last in, first out.
    scratchpad*: seq[Client]
    ## Windows River reported closed, destroyed at the next manage sequence.
    closedClients*: seq[Client]
    ## `sortedMonitors`, until the monitors or their areas change.
    sortedCache*: seq[Monitor]
    sortedDirty*: bool
    ## The pointer is moved here (to the client, else the monitor's center) in
    ## the next manage sequence.
    warpMonitor*: Monitor
    warpClient*: Client
    ## Nil when the status bar is unavailable.
    barCtx*: BarContext
    ## The system tray; nil when disabled or without a D-Bus session bus.
    tray*: Tray
    ## The popups of the tray's context menu; nil without the bar.
    menu*: MenuManager
    ## The tags (all monitors) when the open menu was first seen: it closes
    ## when they change.
    menuTagGen*: int
    menuTagSig*: seq[int]
    ## The status as set with `setStatus` (may contain per monitor statuses).
    status*: string
    ## The [status] command; nil without one.
    statusProgram*: StatusProgram
    ## Key combos pressed since the last manage sequence.
    pressedCombos*: seq[KeyCombo]
    ## The combo repeating while its key is held, and when it runs next.
    heldCombo*: Option[KeyCombo]
    heldDue*: MonoTime
    ## Windows are gliding to their places (scrolling layout), and when the next
    ## step is due.
    gliding*: bool
    glideDue*: MonoTime
    bindingsDirty*: bool
    ## The session is locked (ext-session-lock): the bindings are disabled,
    ## except the `whileLocked` ones. `lockApplied` is what the bindings show.
    locked*, lockApplied*: bool
    ## The hotkey overlay; nil without the bar. `overlayMonitor` is the monitor
    ## it is shown on (nil: closed). `overlayStartupDone`: the
    ## `hotkeyOverlayAtStartup` setting was handled.
    ## What was wrong with the config when it was last loaded; shown in the
    ## overlay. `problemsPending`: not shown yet.
    configProblems*: seq[string]
    problemsPending*: bool
    overlay*: baroverlay.HotkeyOverlay
    overlayMonitor*: Monitor
    overlayStartupDone*: bool

var wm*: WindowManager

proc overlayOpen*(this: WindowManager): bool = this.overlayMonitor != nil

proc markDirty*(this: WindowManager) =
  ## Ask River to start a manage sequence (used after actions that ran
  ## outside of one).
  river_window_manager_v1_manage_dirty(this.manager)

template dropAt*[T](s: var seq[T], item: T) =
  let i = s.find(item)
  if i >= 0: s.delete i

iterator allClients*(this: WindowManager): Client =
  for monitor in this.monitors.values():
    for client in monitor.clients.items:
      yield client

proc findClient*(this: WindowManager, window: Window): Client =
  for client in this.allClients:
    if client.window == window:
      return client
  for client in this.unassigned:
    if client.window == window:
      return client
  for client in this.scratchpad:
    if client.window == window:
      return client

proc clientOf*(window: Window): Client =
  ## The client of a River window (nil for nil): `wmWindow` sets it as the
  ## window's user data. Cheaper than `findClient`.
  if window != nil:
    result = cast[Client](river_window_v1_get_user_data(window))

proc monitorOfBar*(this: WindowManager, bar: StatusBar): Monitor =
  ## The monitor showing the bar (nil: none).
  for monitor in this.monitors.values():
    if monitor.statusBar == bar:
      return monitor

proc sortedMonitors*(this: WindowManager): lent seq[Monitor] =
  ## Monitors ordered by position (x, then y). A view of the cache: do not
  ## keep it across a change of the monitors.
  if this.sortedDirty:
    this.sortedCache.setLen 0
    for monitor in this.monitors.values():
      this.sortedCache.add monitor
    this.sortedCache.sort(proc(a, b: Monitor): int =
      result = cmp(a.area.x, b.area.x)
      if result == 0:
        result = cmp(a.area.y, b.area.y)
    )
    this.sortedDirty = false
  this.sortedCache

proc monitorNamed*(this: WindowManager, name: string, default: Monitor = nil): Monitor =
  ## The monitor with this output name ("" matches none).
  if name.len > 0:
    for monitor in this.monitors.values():
      if monitor.name == name:
        return monitor
  return default

proc monitorOf*(this: WindowManager, client: Client): Monitor =
  ## The monitor holding the client (nil: none).
  if client.monitorID > 0:
    return this.monitors.getOrDefault(client.monitorID)

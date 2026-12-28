import
  std/[tables, math, strutils, algorithm, parseutils],
  parsetoml,
  types,
  clientlist,
  monitor,
  area,
  ../bar/statusbar,
  ../tray/traymenu,
  ../tray/tray,
  ../config/configloader,
  ../wl/client as wlclient,
  ../wl/protocols/[river_window_management_v1, river_xkb_bindings_v1, river_layer_shell_v1],
  ../sys/[logger, statusprogram],
  listutils

const
  ## Per monitor statuses: "NIMDOW_MONITOR_INDEX=0 first NIMDOW_MONITOR_INDEX=1 second"
  StatusMonitorPrefix = "NIMDOW_MONITOR_INDEX="

proc applyStatus(this: WindowManager) =
  ## Hands the status to the bars of all monitors.
  let statuses = this.status.split(StatusMonitorPrefix)
  if statuses.len == 1:
    for monitor in this.monitors.values():
      if monitor.statusBar != nil:
        monitor.statusBar.wanted.status = statuses[0]
    return
  # Text before the first marker: for the monitors no marker names.
  let leading = statuses[0].strip()
  for monitor in this.monitors.values():
    if monitor.statusBar != nil:
      monitor.statusBar.wanted.status = leading
  try:
    for rawStatus in statuses[1 .. statuses.high]:
      let
        monitorIndexAsStr = rawStatus[0 .. skipUntil(rawStatus, Whitespace) - 1]
        monitorIndex = parseInt(monitorIndexAsStr)
      if monitorIndex notin 0 ..< high(int) or
          not this.monitors.hasKey(monitorIndex + 1):
        raise newException(ValueError, "monitor index " & monitorIndexAsStr & " is out of range")
      let monitorID = monitorIndex + 1
      let monitor = this.monitors[monitorID]
      if monitor.statusBar != nil:
        var status = rawStatus
        status.removePrefix(monitorIndexAsStr)
        monitor.statusBar.wanted.status = status.strip()
  except ValueError:
    let msg = getCurrentExceptionMsg()
    for monitor in this.monitors.values():
      if monitor.statusBar != nil:
        monitor.statusBar.wanted.status = msg
    log msg, lvlError

proc trayMonitor*(this: WindowManager): Monitor =
  ## The monitor whose bar shows the tray.
  if this.tray == nil or not this.config.trayEnabled:
    return nil
  if this.config.trayMonitor <= 0:
    return this.selectedMonitor
  let count = this.sortedMonitors().len
  if count == 0:
    return nil
  return this.sortedMonitors()[min(this.config.trayMonitor, count) - 1]

proc wantsTray*(this: WindowManager): bool =
  ## Without the bar there is no tray: another bar can then own the watcher name.
  this.config.trayEnabled and this.config.barEnabled

proc startTray*(this: WindowManager) =
  ## Starts the StatusNotifier tray (needs the bar and the D-Bus session bus).
  if not this.wantsTray or this.barCtx == nil or this.tray != nil:
    return
  this.tray = newTray(this.config.trayIconTheme, proc() = this.markDirty())

proc setStatus*(this: WindowManager, status: string): bool =
  ## Sets the text shown on the right of the status bars (`nimdow-wl --status`).
  ## Returns if it changed; only then must the caller `markDirty` so the bars
  ## are redrawn.
  if status == this.status:
    return false
  this.status = status
  this.applyStatus()
  return true

proc syncStatusProgram*(this: WindowManager) =
  ## Starts, replaces or stops the [status] command after a config (re)load.
  ## An unchanged one keeps running. None runs without the bar.
  let command = if this.config.barEnabled: this.config.statusCommand else: ""
  if this.statusProgram != nil:
    if this.statusProgram.command == command and this.statusProgram.fd >= 0:
      return
    this.statusProgram.stop()
    this.statusProgram = nil
    if command.len == 0 and this.setStatus(""):
      this.markDirty()
  if command.len > 0:
    this.statusProgram = newStatusProgram(command, proc(text: string) =
      if this.setStatus(text):
        this.markDirty()
    )

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

proc outputRemoved(data: pointer, obj: RiverOutputV1) {.cdecl.} =
  cast[Output](data).removed = true

proc outputPosition(data: pointer, obj: RiverOutputV1, x, y: int32) {.cdecl.} =
  let output = cast[Output](data)
  output.x = x
  output.y = y

proc outputDimensions(data: pointer, obj: RiverOutputV1, width, height: int32) {.cdecl.} =
  let output = cast[Output](data)
  output.width = width
  output.height = height
  output.hasGeometry = true

proc layerNonExclusiveArea(
  data: pointer, obj: RiverLayerShellOutputV1, x, y, width, height: int32
) {.cdecl.} =
  let output = cast[Output](data)
  output.freeX = x
  output.freeY = y
  output.freeWidth = width
  output.freeHeight = height
  output.hasFreeArea = true

proc wlOutputName(data: pointer, obj: WlOutput, name: cstring) {.cdecl.} =
  cast[Output](data).name = $name

proc wlOutputDone(data: pointer, obj: WlOutput) {.cdecl.} =
  let output = cast[Output](data)
  if not output.named:
    # The monitor is created now that its name (and so its settings) is known.
    output.named = true
    wm.markDirty()

var wlOutputListener = wl_output_noop_listener()
wlOutputListener.name = wlOutputName
wlOutputListener.done = wlOutputDone

proc outputWlOutput(data: pointer, obj: RiverOutputV1, name: uint32) {.cdecl.} =
  ## `name` is the number of the output's wl_output global. River sends this for
  ## every output, but when one is turned on only after its first manage sequence.
  let output = cast[Output](data)
  for global in wm.registry.globals:
    # The name event exists since version 4; the release request since 3.
    if global.name == name and global.version >= 4:
      output.wlOutput = bindGlobal[WlOutput](wm.registry, global, wl_output_interface, 4)
      discard wl_output_add_listener(
        output.wlOutput, addr wlOutputListener, cast[pointer](output)
      )
      return
  output.named = true
  wm.markDirty()

var layerOutputListener = river_layer_shell_output_v1_noop_listener()
layerOutputListener.non_exclusive_area = layerNonExclusiveArea

var outputListener = river_output_v1_noop_listener()
outputListener.removed = outputRemoved
outputListener.wl_output = outputWlOutput
outputListener.position = outputPosition
outputListener.dimensions = outputDimensions

proc wmOutput*(data: pointer, obj: RiverWindowManagerV1, o: RiverOutputV1) {.cdecl.} =
  let output = Output(obj: o)
  GC_ref output
  discard river_output_v1_add_listener(o, addr outputListener, cast[pointer](output))
  if wm.layerShell != nil:
    output.layerOutput = river_layer_shell_v1_get_output(wm.layerShell, o)
    discard river_layer_shell_output_v1_add_listener(
      output.layerOutput, addr layerOutputListener, cast[pointer](output)
    )
  wm.outputs.add output

proc outputArea(output: Output): Area =
  (output.x.int, output.y.int, output.width.uint, output.height.uint)

proc reservedEdges(output: Output): LayoutOffset =
  ## Space taken by layer surfaces at each edge of the output.
  if not output.hasFreeArea:
    return
  let
    top = clamp(output.freeY - output.y, 0, output.height)
    left = clamp(output.freeX - output.x, 0, output.width)
    bottom = clamp(
      (output.y + output.height) - (output.freeY + output.freeHeight), 0, output.height
    )
    right = clamp(
      (output.x + output.width) - (output.freeX + output.freeWidth), 0, output.width
    )
  # Never reserve the whole output.
  if top + bottom >= output.height or left + right >= output.width:
    return
  (top.uint, left.uint, bottom.uint, right.uint)

proc bringHome*(this: WindowManager, monitor, lost: Monitor) =
  ## Moves the clients back that were on the output of `lost` before it was
  ## removed. (Those still unassigned follow in `assignUnassigned`.)
  var clients: seq[Client]
  for client in this.allClients:
    if client.homeOutput == monitor.name and client.monitorID != monitor.id:
      clients.add client
  for client in clients:
    let host = this.monitorOf(client)
    if host.removeWindow(client.window):
      host.doLayout()
    client.homeOutput = ""
    if client.isFloating and client.homeArea.width > 0:
      client.area = fitInside(
        (monitor.area.x + client.homeArea.x, monitor.area.y + client.homeArea.y,
          client.homeArea.width, client.homeArea.height),
        monitor.usableArea(), client.borderWidth
      )
    monitor.addClient(client, assignToSelectedTags = false)
  # The windows were added in stack order: restore the order of selection.
  for client in lost.clientSelection:
    if client.monitorID == monitor.id:
      monitor.taggedClients.selectClient(client.window)
  monitor.doLayout()

proc syncOutputs*(this: WindowManager) =
  ## Creates monitors for new outputs (in position order), updates changed
  ## geometry and removes monitors of removed outputs (their clients move to
  ## another monitor).
  var gone: seq[Output]
  for output in this.outputs:
    if output.removed:
      gone.add output
      if output.monitor != nil:
        let monitor = output.monitor
        for client in monitor.clients.items:
          # Fullscreen is re-requested on the new monitor's output (the
          # window was already informed that it is fullscreen).
          client.sentFullscreenOutput = nil
          client.monitorID = 0
          if client.isFloating:
            # Relative to the monitor until `assignUnassigned` re-homes it.
            client.x = client.x - monitor.area.x
            client.y = client.y - monitor.area.y
          if monitor.name.len > 0 and client.homeOutput.len == 0:
            client.homeOutput = monitor.name
            client.homeArea = client.area
          this.unassigned.add client
        if monitor.name.len > 0:
          this.lostMonitors[monitor.name] = monitor
        if monitor.statusBar != nil:
          if this.tray != nil:
            # Its popups use the bar's font.
            this.tray.closeMenu()
            this.menu.manage(this.tray, nil, (0, 0, 0, 0))
          monitor.statusBar.destroy()
          monitor.statusBar = nil
        this.monitors.del monitor.id
        this.sortedDirty = true
        if this.warpMonitor == monitor:
          this.warpMonitor = nil
          this.warpClient = nil
        if this.selectedMonitor == monitor:
          this.selectedMonitor = nil
          for m in this.sortedMonitors():
            this.selectedMonitor = m
            break
    elif output.monitor != nil:
      let
        monitor = output.monitor
        reserved = output.reservedEdges()
      if output.hasGeometry and monitor.area != output.outputArea:
        let old = monitor.area
        monitor.area = output.outputArea
        monitor.reserved = reserved
        this.sortedDirty = true
        monitor.updateMonitor()
        # Floating clients move along with the monitor and stay inside it.
        let usable = monitor.usableArea()
        for client in monitor.clients.items:
          if client.isFloating and client.width > 0:
            client.area = clampFloating(
              (
                client.x + monitor.area.x - old.x, client.y + monitor.area.y - old.y,
                client.width, client.height
              ),
              usable, client.borderWidth
            )
      elif monitor.reserved != reserved:
        # A layer surface (another bar, ...) was mapped, changed or went away.
        monitor.reserved = reserved
        monitor.updateMonitor()

  for output in gone:
    if output.layerOutput != nil:
      river_layer_shell_output_v1_destroy(output.layerOutput)
      output.layerOutput = nil
    if this.layerDefault == output:
      this.layerDefault = nil
    if output.wlOutput != nil:
      wl_output_release(output.wlOutput)
      output.wlOutput = nil
    river_output_v1_destroy(output.obj)
    this.outputs.dropAt output
    GC_unref output

  var fresh: seq[Output]
  for output in this.outputs:
    if output.hasGeometry and output.named and output.monitor == nil:
      fresh.add output
  fresh.sort(proc(a, b: Output): int =
    result = cmp(a.x, b.x)
    if result == 0:
      result = cmp(a.y, b.y)
  )
  for output in fresh:
    # The lowest free ID: per monitor config and status indices (NIMDOW_MONITOR_INDEX)
    # then stay in step with the monitors' order after outputs come and go.
    var id = 1
    while this.monitors.hasKey(id):
      inc id
    output.monitor = newMonitor(id, output.obj, output.outputArea, this.config, output.name)
    output.monitor.reserved = output.reservedEdges()
    this.monitors[id] = output.monitor
    this.sortedDirty = true
    if this.barCtx != nil:
      let settings = output.monitor.monitorSettings
      output.monitor.statusBar = newStatusBar(
        this.barCtx, settings.barSettings, settings.tagSettings
      )
    var lost: Monitor
    if this.lostMonitors.pop(output.name, lost):
      output.monitor.restoreView(lost)
    # Applies the layer shell reservation and reserves the bar's space.
    output.monitor.updateMonitor()
    if lost != nil:
      this.bringHome(output.monitor, lost)
    if this.selectedMonitor == nil:
      this.selectedMonitor = output.monitor
  if fresh.len > 0:
    this.applyStatus()

import
  std/[options, tables],
  parsetoml,
  types,
  outputs,
  debug,
  inputconfig,
  clientlist,
  overlay,
  monitor,
  area,
  ../tray/tray,
  ../config/configloader,
  masterstack,
  commands,
  ../wl/protocols/[river_window_management_v1, river_xkb_bindings_v1, river_layer_shell_v1],
  ../sys/logger,
  ../sys/spawn

proc mapConfigActions*(this: WindowManager)

proc findRelativeTag*(this: WindowManager, offset: int): Tag =
  let selectedTag = this.selectedMonitor.taggedClients.findFirstSelectedTag
  if selectedTag.isNil:
    return

  var tagNumber = (selectedTag.id + offset) mod this.selectedMonitor.tags.len
  if tagNumber <= 0:
    tagNumber = this.selectedMonitor.tags.len
  return this.selectedMonitor.tags[tagNumber - 1]

template withLayout(this: WindowManager, layout, body: untyped) =
  ## Runs `body` with the layout of the first selected tag (if there is one).
  let firstSelectedTag = this.selectedMonitor.taggedClients.findFirstSelectedTag()
  if firstSelectedTag != nil:
    let layout {.inject.} = firstSelectedTag.layout
    body

proc modMasterCount(this: WindowManager, delta: int) =
  this.withLayout(layout):
    if delta > 0 or layout.masterSlots > 0:
      layout.masterSlots = (layout.masterSlots.int + delta).uint
      this.selectedMonitor.doLayout()

proc goToTag*(this: WindowManager, tagID: TagID) =
  # Check if only the same tag is shown
  let selectedTags = this.selectedMonitor.selectedTags

  var destTag = tagID
  if selectedTags.len == 1:
    # Find the only selected tag
    var selectedTag: TagID
    for tag in selectedTags:
      selectedTag = tag
      break

    # If attempting to select the same single tag, view the previous tag instead.
    if selectedTag == destTag:
      destTag = this.selectedMonitor.previousTagID

    # Swap the previous tag.
    this.selectedMonitor.previousTagID = selectedTag

  this.selectedMonitor.setSelectedTags(destTag)

proc modMasterWidth(this: WindowManager, sign: int) =
  ## Widens (`sign` 1) or narrows (-1) the master area, or the column in a
  ## scrolling layout, by the resize step.
  let diff = sign * this.selectedMonitor.monitorSettings.layoutSettings.resizeStep.int
  if this.selectedMonitor.scrollLayout != nil:
    this.selectedMonitor.withScrolled(layout, client):
      layout.setColumnPixels(client, layout.columnPixels(client) + diff)
    return
  this.withLayout(layout):
    let screenWidth = layout.calcScreenWidth(this.selectedMonitor.layoutOffset)
    if
      (diff > 0 and layout.widthDiff < 0) or
      (diff < 0 and layout.widthDiff > 0) or
      layout.calcClientWidth(screenWidth.uint).int - abs(layout.widthDiff) - abs(diff) > 0:
        layout.widthDiff += diff
        this.selectedMonitor.doLayout()

proc destroySelectedWindow*(this: WindowManager) =
  ## Asks the selected window to close (sent during the next manage sequence).
  this.selectedMonitor.taggedClients.withSomeCurrClient(client):
    client.closeRequested = true

proc focusMonitor(this: WindowManager, monitor: Monitor) =
  ## Selects the monitor; the pointer follows to its current client.
  if monitor == nil:
    return
  this.selectedMonitor = monitor
  this.warpMonitor = monitor
  this.warpClient = monitor.taggedClients.currClient

proc focusMonitorIndex(this: WindowManager, index: int) =
  ## `index` is zero-based, in position order.
  if index in 0 .. this.sortedMonitors().high:
    this.focusMonitor(this.sortedMonitors()[index])

proc focusMonitorStep(this: WindowManager, delta: int) =
  this.focusMonitorIndex(this.sortedMonitors().findStep(this.selectedMonitor, delta))

proc moveClientToMonitor*(
  this: WindowManager,
  client: Client,
  destination: Monitor,
  keepPosition: bool = false
) =
  ## Moves the client to the selected tags of `destination`, which becomes the
  ## selected monitor. A floating client keeps its offset in the monitor
  ## (or its absolute position if `keepPosition`).
  let start = this.monitorOf(client)
  if start == nil or destination == nil or start == destination:
    return

  if start.removeWindow(client.window):
    start.doLayout()

  if client.isFloating and not keepPosition:
    client.x = destination.area.x + (client.x - start.area.x)
    client.y = destination.area.y + (client.y - start.area.y)

    if client.width > 0:
      # The destination may be smaller.
      client.area = fitInside(client.area, destination.usableArea(), client.borderWidth)
  client.homeOutput = "" # The user chose its monitor.

  this.selectedMonitor = destination
  destination.addClient(client)
  if not keepPosition:
    # (A client dropped after a drag is already under the pointer.)
    this.warpMonitor = destination
    this.warpClient = client

proc moveSelectedClientToMonitor(this: WindowManager, destination: Monitor) =
  let client = this.selectedMonitor.taggedClients.currClient
  if client != nil:
    this.moveClientToMonitor(client, destination)

proc moveWindowToMonitorStep(this: WindowManager, delta: int) =
  let i = this.sortedMonitors().findStep(this.selectedMonitor, delta)
  if i >= 0:
    this.moveSelectedClientToMonitor(this.sortedMonitors()[i])

proc moveWindowToScratchpad(this: WindowManager) =
  let client = this.selectedMonitor.taggedClients.currClient
  if client == nil:
    return
  client.tagIDs = {}
  discard this.selectedMonitor.removeWindow(client.window)
  this.selectedMonitor.doLayout()
  client.isVisible = false
  this.scratchpad.add client

proc popScratchpad(this: WindowManager) =
  if this.scratchpad.len == 0:
    return
  let client = this.scratchpad.pop()
  client.homeOutput = "" # The user chose its monitor.
  let monitor = this.selectedMonitor
  let settings = this.config.scratchpadSettings

  # Placed in the middle of the usable area (below the bar and layer surfaces).
  let usable = monitor.usableArea()
  if not client.isFullscreen and not client.isFloating and not client.isFixedSize:
    client.borderWidth = this.config.windowSettings.borderWidth
    let
      width = clamp(settings.width, 1, max(usable.width.int - client.borderWidth.int * 2, 1))
      height = clamp(settings.height, 1, max(usable.height.int - client.borderWidth.int * 2, 1))
    client.area = centeredArea(usable, width.uint, height.uint, client.borderWidth)
    client.isFloating = true
  else:
    let centered = centeredArea(
      usable,
      (if client.width > 0: client.width.int else: max(client.reportedWidth, 0)).uint,
      (if client.height > 0: client.height.int else: max(client.reportedHeight, 0)).uint,
      client.borderWidth
    )
    client.x = centered.x
    client.y = centered.y
  client.needsCenter = false
  monitor.addClient(client)
  this.warpMonitor = monitor
  this.warpClient = client

proc applyConfig*(
  this: WindowManager, config: Config, configTable: TomlTable, requireBindings = false
) =
  ## Fills `config` from the config table and makes it the active config.
  ## The one place that runs the config population steps, in their required
  ## order (the actions must exist before key combos are bound to them).
  ## Raises if the config is invalid (with `requireBindings`, also if its key
  ## bindings are unusable); the previous config stays active then.
  let previous = this.config
  this.config = config
  try:
    # Actions must exist before the key combos are bound to them.
    this.mapConfigActions()
    if not config.load(configTable) and requireBindings:
      raise newException(ValueError,
        "[controls] is invalid or there are no key bindings")
    logger.enabled = config.loggingEnabled
  except Exception:
    this.config = previous
    raise

proc reloadConfig*(this: WindowManager) =
  let oldLoggingEnabled = logger.enabled

  var loaded = false
  this.configProblems = collectProblems:
    try:
      # strict: a broken file keeps the running config instead of the defaults.
      # requireBindings: a config without key bindings could not even be reloaded again.
      this.applyConfig(
        newConfig(), configloader.loadConfigFile(strict = true), requireBindings = true
      )
      loaded = true
    except Exception:
      # The old config stays active if the new one fails to load.
      logger.enabled = oldLoggingEnabled
      log "Config not reloaded: " & getCurrentExceptionMsg(), lvlError
  this.problemsPending = true
  if not loaded:
    return

  for monitor in this.monitors.mvalues():
    monitor.setConfig(this.config)

  applyInput(this.config.input)

  this.syncStatusProgram()

  # trayEnabled or barEnabled may have changed: start or stop the tray.
  if this.tray != nil and this.tray.alive:
    this.tray.setTheme(this.config.trayIconTheme)
  if this.wantsTray:
    if this.tray != nil and not this.tray.alive:
      this.tray = nil
    this.startTray()
  elif this.tray != nil:
    this.tray.stop()
    this.tray = nil

  # Bindings are re-created from the new key combos in the next manage sequence.
  this.bindingsDirty = true

template withTagArg(this: WindowManager, key: string, tagID, body: untyped) =
  ## Runs `body` with the tag number in the action argument `key` (if valid).
  let tagIDOpt = this.selectedMonitor.tagIDFromArg(key)
  if tagIDOpt.isSome:
    let tagID {.inject.} = tagIDOpt.get
    body

proc goToRelativeTag(this: WindowManager, offset: int, moveWindow: bool) =
  ## Views (or, with `moveWindow`, moves the selected window to) the tag
  ## `offset` places from the selected one.
  let tag = this.findRelativeTag(offset)
  if tag != nil:
    if moveWindow:
      this.selectedMonitor.moveSelectedWindowToTag(tag.id)
    else:
      this.goToTag(tag.id)

proc stepFloating(this: WindowManager, dx, dy, dw, dh: int) =
  ## Moves/resizes the selected floating window by the configured steps.
  let step = this.selectedMonitor.windowSettings.floatingStep
  this.selectedMonitor.adjustFloating(dx * step, dy * step, dw * step, dh * step)

proc moveWindow(this: WindowManager, direction: Direction) =
  let client = this.selectedMonitor.taggedClients.currClient
  if client != nil and client.isFloating:
    case direction
    of dirLeft: this.stepFloating(-1, 0, 0, 0)
    of dirRight: this.stepFloating(1, 0, 0, 0)
    of dirUp: this.stepFloating(0, -1, 0, 0)
    of dirDown: this.stepFloating(0, 1, 0, 0)
  else:
    this.selectedMonitor.moveDirection(direction)

proc perform(this: WindowManager, command: WMCommand, key: string) =
  ## Runs a command. `key` is its argument: the key name of the key combo, or
  ## the IPC argument (a tag number for tag actions, the file for `dumpState`).
  case command
  of wmcReloadConfig: this.reloadConfig()
  of wmcIncreaseMasterCount: this.modMasterCount(1)
  of wmcDecreaseMasterCount: this.modMasterCount(-1)
  of wmcMoveWindowToPreviousMonitor: this.moveWindowToMonitorStep(-1)
  of wmcMoveWindowToNextMonitor: this.moveWindowToMonitorStep(1)
  of wmcFocusPreviousMonitor: this.focusMonitorStep(-1)
  of wmcFocusNextMonitor: this.focusMonitorStep(1)
  of wmcGoToTag:
    this.withTagArg(key, tagID):
      this.goToTag(tagID)
  of wmcGoToLeftTag: this.goToRelativeTag(-1, moveWindow = false)
  of wmcGoToRightTag: this.goToRelativeTag(1, moveWindow = false)
  of wmcMoveWindowToLeftTag: this.goToRelativeTag(-1, moveWindow = true)
  of wmcMoveWindowToRightTag: this.goToRelativeTag(1, moveWindow = true)
  of wmcGoToPreviousTag:
    this.goToTag(this.selectedMonitor.previousTagID)
  of wmcMoveWindowToPreviousTag:
    this.selectedMonitor.moveSelectedWindowToTag(this.selectedMonitor.previousTagID)
  of wmcToggleTagView:
    this.withTagArg(key, tagID):
      this.selectedMonitor.toggleTags(tagID)
  of wmcToggleWindowTag:
    this.selectedMonitor.taggedClients.withSomeCurrClient(client):
      this.withTagArg(key, tagID):
        this.selectedMonitor.toggleTagsForClient(client, tagID)
  of wmcFocusNext: this.selectedMonitor.focusNextClient(reversed = false)
  of wmcFocusPrevious: this.selectedMonitor.focusNextClient(reversed = true)
  of wmcMoveWindowPrevious: this.selectedMonitor.moveClientNext(reversed = true)
  of wmcMoveWindowNext: this.selectedMonitor.moveClientNext(reversed = false)
  of wmcMoveWindowToTag:
    this.withTagArg(key, tagID):
      this.selectedMonitor.moveSelectedWindowToTag(tagID)
  of wmcToggleFullscreen: this.selectedMonitor.toggleFullscreenForSelectedClient()
  of wmcDestroySelectedWindow: this.destroySelectedWindow()
  of wmcToggleFloating: this.selectedMonitor.toggleFloatingForSelectedClient()
  of wmcMoveFloatingLeft: this.stepFloating(-1, 0, 0, 0)
  of wmcMoveFloatingDown: this.stepFloating(0, 1, 0, 0)
  of wmcMoveFloatingUp: this.stepFloating(0, -1, 0, 0)
  of wmcMoveFloatingRight: this.stepFloating(1, 0, 0, 0)
  of wmcResizeFloatingNarrower: this.stepFloating(0, 0, -1, 0)
  of wmcResizeFloatingTaller: this.stepFloating(0, 0, 0, 1)
  of wmcResizeFloatingShorter: this.stepFloating(0, 0, 0, -1)
  of wmcResizeFloatingWider: this.stepFloating(0, 0, 1, 0)
  of wmcCenterFloating: this.selectedMonitor.centerFloating()
  of wmcIncreaseMasterWidth: this.modMasterWidth(1)
  of wmcDecreaseMasterWidth: this.modMasterWidth(-1)
  of wmcMoveWindowToScratchpad: this.moveWindowToScratchpad()
  of wmcPopScratchpad: this.popScratchpad()
  of wmcRotateClients: this.selectedMonitor.rotateClients()
  of wmcToggleLayout: this.selectedMonitor.toggleLayout()
  of wmcFocusLeft: this.selectedMonitor.focusDirection(dirLeft)
  of wmcFocusRight: this.selectedMonitor.focusDirection(dirRight)
  of wmcFocusUp: this.selectedMonitor.focusDirection(dirUp)
  of wmcFocusDown: this.selectedMonitor.focusDirection(dirDown)
  of wmcMoveWindowLeft: this.moveWindow(dirLeft)
  of wmcMoveWindowRight: this.moveWindow(dirRight)
  of wmcMoveWindowUp: this.moveWindow(dirUp)
  of wmcMoveWindowDown: this.moveWindow(dirDown)
  of wmcStackWindowLeft:
    this.selectedMonitor.withScrolled(layout, client):
      layout.stack(client, dirLeft)
  of wmcStackWindowRight:
    this.selectedMonitor.withScrolled(layout, client):
      layout.stack(client, dirRight)
  of wmcCycleColumnWidth:
    this.selectedMonitor.withScrolled(layout, client):
      layout.cycleWidth(client, this.selectedMonitor.monitorSettings.layoutSettings.columnWidthPresets)
  of wmcToggleColumnFullWidth:
    this.selectedMonitor.withScrolled(layout, client):
      layout.toggleFullWidth(client)
  of wmcCenterColumn:
    this.selectedMonitor.withScrolled(layout, client):
      layout.center(client)
  of wmcToggleStatusBar: this.selectedMonitor.toggleStatusBar()
  of wmcDumpState: this.dumpState(key) # The key is the output file.
  # Ends the whole River session (killing nimdow alone leaves River running).
  of wmcExitSession: river_window_manager_v1_exit_session(this.manager)
  of wmcLockSession:
    if not spawnShell(this.config.lockCommand):
      log "Failed to start the lock command: " & this.config.lockCommand, lvlWarn
  of wmcToggleHotkeyOverlay: this.toggleOverlay()
  of wmcStatus: discard # Handled by the IPC server, not an action.

proc mapConfigActions*(this: WindowManager) =
  ## Maps available user configuration options to window manager actions.
  ## The `key` of the key combo is the argument for tag actions (a tag number).
  for command in WMCommand:
    if command == wmcStatus:
      continue
    closureScope:
      let command = command
      this.config.configureAction(
        $command, proc(keyCombo: KeyCombo) = this.perform(command, keyCombo.key)
      )

proc runIpcAction*(this: WindowManager, command: WMCommand, arg: string) =
  ## Runs the action for an IPC command (`arg` is e.g. a tag number).
  # Most actions work on the selected monitor, which is nil without outputs.
  if this.selectedMonitor == nil and
     command notin {wmcReloadConfig, wmcDumpState, wmcExitSession}:
    log "No monitor to run " & command.dashedName & " on", lvlWarn
    return
  this.perform(command, arg)
  # The state changed outside of a manage sequence: have River start one.
  this.markDirty()

import
  std/options,
  strutils,
  tables,
  listutils,
  sugar

import
  clientlist,
  area,
  ../config/configloader,
  ../bar/statusbar,
  ../wl/protocols/river_window_management_v1,
  ../sys/logger

export options

type
  Monitor* = ref object
    id*: MonitorID
    ## The output's name ("DP-1"); "" when unknown.
    name*: string
    ## The River output this monitor was built from.
    output*: RiverOutputV1
    area*: Area
    monitorSettings*: MonitorSettings
    windowSettings*: WindowSettings
    previousTagID*: TagID
    layoutOffset*: LayoutOffset
    ## Height reserved at the top of the monitor for the status bar
    ## (0 while the bar is disabled or unavailable).
    barHeight*: uint
    ## Space taken by layer shell surfaces (e.g. another bar) at each edge,
    ## from river_layer_shell_output_v1.non_exclusive_area.
    reserved*: LayoutOffset
    ## Nil when the bar is unavailable (no wl_compositor/wl_shm).
    statusBar*: StatusBar
    ## Hidden by the user (`toggleStatusBar`).
    statusBarHidden: bool
    taggedClients*: TaggedClients
    ## State the layout depends on changed outside of the mutators that relayout
    ## themselves; `doLayout` is due before the next manage sequence is applied.
    layoutDirty*: bool
    ## The stacking order last sent to River (bottom to top).
    sentStack*: seq[RiverNodeV1]

proc applyScrollSettings(this: Monitor)
proc doLayout*(this: Monitor)
proc scrollLayout*(this: Monitor): ScrollingLayout
proc updateMonitor*(this: Monitor)
proc setSelectedClient*(this: Monitor, client: Client)

proc newMonitor*(
  id: MonitorID,
  output: RiverOutputV1,
  area: Area,
  currentConfig: Config,
  name = ""
): Monitor =
  result = Monitor()
  result.id = id
  result.name = name
  result.output = output
  result.area = area
  result.monitorSettings = currentConfig.settingsFor(id, name)
  result.windowSettings = currentConfig.windowSettings
  result.taggedClients = newTaggedClients()
  for i in 1..tagCount:
    let tagSetting = result.monitorSettings.tagSettings[i]
    let tag: Tag = newTag(
      id = i,
      layout = newMasterStackLayout(
        monitorArea = area,
        gapSize = result.monitorSettings.layoutSettings.gapSize,
        defaultWidth = tagSetting.defaultMasterWidthPercentage,
        borderWidth = currentConfig.windowSettings.borderWidth,
        masterSlots = tagSetting.numMasterWindows.uint,
        layoutOffset = result.layoutOffset,
        outerGap = result.monitorSettings.layoutSettings.outerGap
      ),
      kind = tagSetting.layout
    )
    result.taggedClients.tags.add(tag)

  result.applyScrollSettings()

  # Select the 2nd tag as the previous tag (there may be only one, see `tagCount`).
  result.previousTagID = min(2, tagCount)

  result.taggedClients.selectedTags = initOrderedSet[TagID](tagCount)
  result.taggedClients.selectedTags.incl(1)
  result.updateMonitor()

proc applyScrollSettings(this: Monitor) =
  let settings = this.monitorSettings.layoutSettings
  for i, tag in this.taggedClients.tags:
    tag.scroll.gapSize = settings.gapSize
    tag.scroll.outerGap = settings.outerGap
    tag.scroll.borderWidth = this.windowSettings.borderWidth
    tag.scroll.centerFocused = settings.centerFocusedColumn
    tag.scroll.defaultWidth = this.monitorSettings.tagSettings[i + 1].columnWidthPercentage / 100

proc isStatusBarEnabled*(this: Monitor): bool =
  this.monitorSettings.barSettings.enabled and not this.statusBarHidden

proc reservedBarHeight(this: Monitor): uint =
  if this.statusBar != nil and this.isStatusBarEnabled:
    this.monitorSettings.barSettings.height
  else:
    0

proc barAtBottom*(this: Monitor): bool =
  this.monitorSettings.barSettings.position == bpBottom

proc calcLayoutOffset(this: Monitor): LayoutOffset =
  ## Layer shell reservations plus nimdow's own bar, which sits inside any
  ## layer surface reserving its edge (the top, or the bottom: `barPosition`).
  if this.barAtBottom:
    (this.reserved.top, this.reserved.left, this.reserved.bottom + this.barHeight, this.reserved.right)
  else:
    (this.reserved.top + this.barHeight, this.reserved.left, this.reserved.bottom, this.reserved.right)

proc barY*(this: Monitor): int =
  ## Where the bar goes on the screen (inside the layer surfaces at its edge).
  if this.barAtBottom:
    this.area.y + this.area.height.int - this.reserved.bottom.int -
      this.monitorSettings.barSettings.height.int
  else:
    this.area.y + this.reserved.top.int

proc usableArea*(this: Monitor): Area =
  ## The monitor's area without the space taken by layer shell surfaces and
  ## nimdow's own bar. Floating windows are placed and clamped inside it.
  let
    o = this.layoutOffset
    width = max(this.area.width.int - o.left.int - o.right.int, 1)
    height = max(this.area.height.int - o.top.int - o.bottom.int, 1)
  (this.area.x + o.left.int, this.area.y + o.top.int, width.uint, height.uint)

proc usableBox*(this: Monitor): tuple[x, y, w, h: int] =
  ## `usableArea` with signed sizes.
  let usable = this.usableArea()
  (usable.x, usable.y, usable.width.int, usable.height.int)

proc updateMonitor*(this: Monitor) =
  ## Recomputes the layout offset (bar space) and relayouts, e.g. after the
  ## output geometry changed.
  this.barHeight = this.reservedBarHeight()
  this.layoutOffset = this.calcLayoutOffset()
  for tag in this.taggedClients.tags:
    tag.layout.monitorArea = this.area
    # The width the user set (widthDiff) survives bar toggles and changes of
    # the reservation that leave the screen width as it was.
    if tag.layout.calcScreenWidth(this.layoutOffset) != tag.layout.widthBasis:
      tag.layout.setDefaultWidth(this.layoutOffset)
  this.doLayout()

template tags*(this: Monitor): seq[Tag] =
  this.taggedClients.tags

template selectedTags*(this: Monitor): OrderedSet[TagID] =
  this.taggedClients.selectedTags

template clients*(this: Monitor): DoublyLinkedList[Client] =
  this.taggedClients.clients

template clientSelection*(this: Monitor): seq[Client] =
  this.taggedClients.clientSelection

proc toggleStatusBar*(this: Monitor) =
  if this.statusBar == nil:
    log "Status bar is unavailable", lvlWarn
  elif not this.monitorSettings.barSettings.enabled:
    log "The status bar is turned off (barEnabled = false)"
  else:
    this.statusBarHidden = not this.statusBarHidden
    this.updateMonitor()

proc barWindows*(this: Monitor): seq[Client] =
  ## The windows the window list shows: those on the selected tags, in order.
  for client in this.clients.items:
    for tagID in client.tagIDs:
      if tagID in this.taggedClients.selectedTags:
        result.add client
        break

proc syncStatusBar*(this: Monitor, isSelected: bool) =
  ## Hands the bar what it should show. The bar redraws only when this differs
  ## from what it last drew (see `StatusBar.flush`).
  if this.statusBar == nil:
    return
  let currClient = this.taggedClients.currClient
  var perTag: array[TagID, BarTag]
  for state in perTag.mitems:
    state.empty = true
  for client in this.clients.items:
    for tagID in client.tagIDs:
      perTag[tagID].empty = false
      if client == currClient:
        perTag[tagID].hasCurrent = true
  var
    tagStates: array[TagID.high, BarTag]
    count = 0
  for tagID in this.monitorSettings.tagSettings.keys():
    tagStates[count] = perTag[tagID]
    tagStates[count].selected = tagID in this.selectedTags
    inc count
  const noTitle = ""
  let title {.cursor.} = if currClient != nil: currClient.title else: noTitle
  var windows: seq[BarWindow]
  if this.monitorSettings.barSettings.windowList:
    for client in this.barWindows:
      windows.add BarWindow(window: client.window, focused: client == currClient,
                            title: (if client.title.len > 0: client.title else: client.appId))
  let settings {.cursor.} = this.monitorSettings.barSettings
  this.statusBar.update(tagStates.toOpenArray(0, count - 1), title, isSelected, windows,
    if this.scrollLayout != nil: settings.layoutScrollingLabel else: settings.layoutMasterLabel)

proc setConfig*(this: Monitor, config: Config) =
  var oldMasterCounts, oldDefaultWidths: seq[int]
  var oldKinds: seq[LayoutKind]
  for i in 1..this.tags.len:
    let old = this.monitorSettings.tagSettings[i]
    oldMasterCounts.add old.numMasterWindows
    oldDefaultWidths.add old.defaultMasterWidthPercentage
    oldKinds.add old.layout

  this.windowSettings = config.windowSettings
  this.monitorSettings = config.settingsFor(this.id, this.name)

  this.barHeight = this.reservedBarHeight()
  this.layoutOffset = this.calcLayoutOffset()
  if this.statusBar != nil:
    this.statusBar.setConfig(
      this.monitorSettings.barSettings, this.monitorSettings.tagSettings
    )

  for i, tag in this.tags:
    let tagSetting = this.monitorSettings.tagSettings[i + 1]
    tag.layout.gapSize = this.monitorSettings.layoutSettings.gapSize
    tag.layout.borderWidth = this.windowSettings.borderWidth
    tag.layout.outerGap = this.monitorSettings.layoutSettings.outerGap
    if oldKinds[i] != tagSetting.layout:
      tag.kind = tagSetting.layout
    # The user's live tweaks (layout, master count, master width) survive a reload that
    # leaves the configured value as it was.
    if oldMasterCounts[i] != tagSetting.numMasterWindows:
      tag.layout.masterSlots = tagSetting.numMasterWindows.uint
    if oldDefaultWidths[i] != tagSetting.defaultMasterWidthPercentage:
      tag.layout.defaultWidth = tagSetting.defaultMasterWidthPercentage
      tag.layout.setDefaultWidth(this.layoutOffset)
    elif tag.layout.calcScreenWidth(this.layoutOffset) != tag.layout.widthBasis:
      tag.layout.setDefaultWidth(this.layoutOffset)

  this.applyScrollSettings()

  for client in this.taggedClients.clients:
    if client.borderWidth != 0 or this.monitorSettings.layoutSettings.outerGap > 0:
      client.borderWidth = this.windowSettings.borderWidth

  this.doLayout()

proc restoreView*(this, old: Monitor) =
  ## Takes over the viewed tags and the layout tweaks (master count and width, columns)
  ## of the monitor this output had before it was removed.
  this.selectedTags = old.selectedTags
  this.previousTagID = old.previousTagID
  this.statusBarHidden = old.statusBarHidden
  for i, tag in this.tags:
    let id = i + 1
    if this.monitorSettings.tagSettings[id].layout == old.monitorSettings.tagSettings[id].layout:
      tag.kind = old.tags[i].kind
    tag.scroll.adopt(old.tags[i].scroll)
    # Unless the config was changed meanwhile.
    if this.monitorSettings.tagSettings[id].numMasterWindows ==
        old.monitorSettings.tagSettings[id].numMasterWindows:
      tag.layout.masterSlots = old.tags[i].layout.masterSlots
    if tag.layout.defaultWidth == old.tags[i].layout.defaultWidth:
      # (`updateMonitor` drops the width if the screen width differs.)
      tag.layout.widthDiff = old.tags[i].layout.widthDiff
      tag.layout.widthBasis = old.tags[i].layout.widthBasis

proc scrollLayout*(this: Monitor): ScrollingLayout =
  ## The layout of the view, if it is a scrolling one (else nil).
  let tag = this.taggedClients.findFirstSelectedTag()
  if tag != nil and tag.kind == lkScrolling:
    result = tag.scroll

proc isOnStrip*(client: Client): bool =
  ## Whether the client has a place in a scrolling layout. It keeps that while
  ## it is fullscreen.
  not client.isFloating and not client.isFixedSize

proc setSelectedClient*(this: Monitor, client: Client) =
  ## Marks the client as the most recently selected. The selected client of the
  ## selected tags is what gets keyboard focus on the next manage sequence.
  if client != nil:
    if client.monitorID != this.id:
      log "Attempted to select a client of another monitor"
      return

    # The topmost fullscreen client depends on the selection order.
    for other in this.clients.items:
      if other.isFullscreen:
        this.layoutDirty = true
        break

    this.taggedClients.selectClient(client.window)
    if this.scrollLayout != nil:
      # It may have to scroll there.
      this.layoutDirty = true

proc tagIDFromArg*(this: Monitor, arg: string): Option[TagID] =
  ## Parses a tag number from an action argument (the key name or IPC argument).
  try:
    let tagNumber = parseInt(arg)
    if tagNumber < 1 or tagNumber > this.tags.len:
      log "Invalid tag number: " & $tagNumber, lvlError
      return
    return this.tags[tagNumber - 1].id.option
  except ValueError:
    log "Invalid tag number \"" & arg & "\": " & getCurrentExceptionMsg(), lvlError

proc isInView*(this: Monitor, x, width: int): bool =
  ## Whether something at `x` can be seen on this monitor, at least partly.
  let usable = this.usableArea()
  x < usable.x + usable.width.int and x + width > usable.x

var tiled: seq[Client]
  ## Scratch space of `doLayout` (kept for its capacity).

proc doLayout*(this: Monitor) =
  ## Revalidates the current layout of the viewed tag(s).
  ## Only computes areas and visibility; nothing is sent to River until the
  ## next manage/render sequence.
  let
    tag = this.taggedClients.findFirstSelectedTag()
    scroll = this.scrollLayout
  if scroll != nil:
    tiled.setLen 0
    for node in this.taggedClients.currClientsIter:
      if node.value.isOnStrip:
        tiled.add node.value
    scroll.arrange(tiled, this.taggedClients.currClient, this.usableArea())
  elif tag != nil:
    # Fullscreen, floating and fixed size clients are not tiled.
    tiled.setLen 0
    for node in this.taggedClients.currClientsIter:
      let client = node.value
      if client.isTiled:
        tiled.add client
    tag.layout.arrange(tiled, this.layoutOffset)
  this.layoutDirty = false

  # Only the topmost (most recently selected) fullscreen client is shown while
  # there is one on the viewed tags, and it gets the focus. One on the strip of a
  # scrolling layout is only shown so while it has the focus.
  let selected = this.taggedClients.currClient
  var topmostFullscreen: Client
  for client in this.taggedClients.currClientsSelectionNewToOldIter:
    if client.isFullscreen and (scroll == nil or client == selected or not client.isOnStrip):
      topmostFullscreen = client
      break
  if topmostFullscreen != nil and
     this.taggedClients.currClient != topmostFullscreen:
    this.taggedClients.selectClient(topmostFullscreen.window)

  for client in this.clients.mitems:
    let onViewedTags = this.taggedClients.isOnSelectedTags(client)
    client.isVisible =
      onViewedTags and (topmostFullscreen == nil or client == topmostFullscreen)
    if scroll != nil and onViewedTags and client.isOnStrip:
      client.fillsScreen = client == topmostFullscreen
    elif onViewedTags or not client.isFullscreen:
      client.fillsScreen = client.isFullscreen
    # (Else it stays as it was when its tag was viewed.)
    # Scrolled into view: shown before it gets the focus. (Hiding waits until it
    # has moved out, see `applyRenderState`.)
    if scroll == nil or not client.isOnStrip or this.isInView(client.x, client.totalWidth):
      client.offscreen = false

proc removeWindow*(this: Monitor, window: Window): bool =
  ## Returns if the window was removed.
  ## After a window is removed, you should typically call doLayout.
  result = this.taggedClients.removeByWindow(window)
  if result:
    this.sentStack.setLen 0

proc toggleTagsForClient*(
  this: Monitor,
  client: Client,
  tagIDs: varargs[TagID]
) =
  # Cache if the client was on the current tags.
  let wasOnCurrTags = this.taggedClients.isOnSelectedTags(client)

  var firstTagToggledOff: int = 0
  for id in tagIDs:
    if client.tagIDs.contains(id):
      if firstTagToggledOff == 0:
        firstTagToggledOff = id
      client.tagIDs.excl(id)
    else:
      client.tagIDs.incl(id)

  # Ensure the client is assigned at least one tag.
  if client.tagIDs.len == 0 and firstTagToggledOff != 0:
    client.tagIDs.incl(firstTagToggledOff.TagID)

  # Perform the layout if the client was added to or removed from the current tags.
  if wasOnCurrTags != this.taggedClients.isOnSelectedTags(client):
    this.doLayout()

proc addClient*(this: Monitor, client: Client, assignToSelectedTags: bool = true) =
  this.sentStack.setLen 0
  client.monitorID = this.id
  let covering = this.taggedClients.currClient
  this.clients.append(client)
  this.clientSelection.add(client)
  if assignToSelectedTags:
    client.tagIDs = {}
    for id in this.selectedTags:
      client.tagIDs.incl(id)
    # Nothing viewed: fall back to the previous tag.
    if client.tagIDs.len == 0:
      client.tagIDs.incl(this.previousTagID)
  if covering != nil and covering.fillsScreen:
    # A new window does not take the focus from a fullscreen one.
    this.taggedClients.selectClient(covering.window)
  this.doLayout()

proc rotateClients*(this: Monitor) =
  if this.scrollLayout != nil:
    this.scrollLayout.rotate()
    this.doLayout()
    return
  let clientNode = this.taggedClients.findLastLayoutNode()
  if clientNode != nil:
    this.clients.remove(clientNode)
    this.clients.prepend(clientNode)
    this.doLayout()

proc moveClientToTag*(this: Monitor, client: Client, destinationTagID: TagID) =
  if client.tagIDs == {destinationTagID}:
    return

  # Change client tags to only destinationTag id.
  client.tagIDs = {destinationTagID}

  this.doLayout()

  if destinationTagID in this.selectedTags:
    this.setSelectedClient(client)

proc moveSelectedWindowToTag*(this: Monitor, tagID: TagID) =
  this.taggedClients.withSomeCurrClient(client):
    this.moveClientToTag(client, tagID)

proc toggleTags*(this: Monitor, tagIDs: varargs[TagID]) =
  ## Toggles the given tags in the view. Never leaves the view empty (as dwm).

  var tags = this.selectedTags
  for id in tagIDs:
    if tags.contains(id):
      tags.excl(id)
    else:
      tags.incl(id)

  if tags.len == 0:
    return
  this.selectedTags = tags
  this.doLayout()

proc setSelectedTags*(this: Monitor, tagIDs: varargs[TagID]) =
  ## Views the given tags.

  # Select only the given tags
  this.selectedTags.clear()
  for id in tagIDs:
    this.selectedTags.incl(id)
  this.doLayout()

proc stepIndex*(i, n, delta: int): int =
  ## `i` moved by `delta` within 0 ..< n, wrapping around.
  (i + delta + n) mod n

proc keepsFocus(this: Monitor, client: Client): bool =
  ## A fullscreen client should be the ONLY thing you interact with, but on the
  ## strip of a scrolling layout the focus can move on.
  client.isFullscreen and (this.scrollLayout == nil or not client.isOnStrip)

proc focusNextClient*(this: Monitor, reversed: bool) =
  ## Focuses the next (`reversed`: previous) client in the stack.
  let currClient = this.taggedClients.currClient
  if currClient != nil and this.keepsFocus(currClient):
    return

  if this.scrollLayout != nil:
    # Along the strip, then the floating ones.
    var order = this.scrollLayout.order
    for node in this.taggedClients.currClientsIter:
      if not node.value.isOnStrip:
        order.add node.value
    let i = order.find(currClient)
    if i >= 0:
      this.setSelectedClient(order[stepIndex(i, order.len, if reversed: -1 else: 1)])
    return

  let node = this.taggedClients.findNextCurrClient(currClient, reversed)
  if node != nil:
    this.setSelectedClient(node.value)

proc clientTowards(this: Monitor, client: Client, direction: Direction): Client =
  ## The closest visible client in that direction, by the middles of the windows.
  let start = client.center
  var best = int.high
  for other in this.clients.items:
    if other == client or not other.isVisible:
      continue
    let
      dx = other.center.x - start.x
      dy = other.center.y - start.y
      (ahead, aside) =
        case direction
        of dirLeft: (-dx, abs(dy))
        of dirRight: (dx, abs(dy))
        of dirUp: (-dy, abs(dx))
        of dirDown: (dy, abs(dx))
    # More to the side than ahead is another direction.
    if ahead > 0 and aside <= ahead * 2 and ahead + aside * 2 < best:
      best = ahead + aside * 2
      result = other

proc neighbour(this: Monitor, client: Client, direction: Direction): Client =
  if this.scrollLayout != nil and client.isOnStrip:
    this.scrollLayout.neighbour(client, direction)
  else:
    this.clientTowards(client, direction)

proc focusDirection*(this: Monitor, direction: Direction) =
  this.taggedClients.withSomeCurrClient(client):
    if not this.keepsFocus(client):
      this.setSelectedClient(this.neighbour(client, direction))

proc moveDirection*(this: Monitor, direction: Direction) =
  ## Moves the selected client (in a scrolling layout to the left or right: its
  ## column) within the layout.
  this.taggedClients.withSomeCurrClient(client):
    if not client.isTiled:
      return
    if this.scrollLayout != nil:
      this.scrollLayout.move(client, direction)
      this.doLayout()
      return
    let other = this.clientTowards(client, direction)
    if other != nil and other.isTiled:
      swapValues(
        this.taggedClients.findNodeByWindow(client.window),
        this.taggedClients.findNodeByWindow(other.window)
      )
      this.doLayout()

proc toggleLayout*(this: Monitor) =
  ## Switches the viewed tag between the two layouts.
  let tag = this.taggedClients.findFirstSelectedTag()
  if tag != nil:
    tag.kind = if tag.kind == lkMaster: lkScrolling else: lkMaster
    this.doLayout()

template withScrolled*(this: Monitor, layout, client, body: untyped) =
  ## Runs `body` for the selected client if it is in a scrolling layout, and
  ## updates the layout.
  let
    layout {.inject.} = this.scrollLayout
    client {.inject.} = this.taggedClients.currClient
  if layout != nil and client != nil and client.isTiled:
    body
    this.doLayout()

proc moveClientNext*(this: Monitor, reversed: bool) =
  ## Moves the client to the next (`reversed`: previous) position in the stack.
  var currNode = this.taggedClients.currClientNode
  if currNode == nil or not currNode.value.isTiled:
    return

  var node = this.taggedClients.findNextCurrClient(
    currNode.value,
    reversed,
    (client: Client) => client.isTiled
  )

  if this.scrollLayout != nil:
    let
      order = this.scrollLayout.order
      i = order.find(currNode.value)
    if i >= 0:
      this.scrollLayout.swapClients(
        currNode.value, order[stepIndex(i, order.len, if reversed: -1 else: 1)])
      this.doLayout()
    return

  if node != nil and node.value != nil:
    # Swaps the clients of the nodes; the moved client stays the selected one.
    swapValues(currNode, node)
    this.doLayout()

proc setFullscreen*(this: Monitor, client: Client, fullscreen: bool) =
  ## Fullscreen is realised by `river_window_v1.fullscreen` in the next manage
  ## sequence; here only the state changes. The client's own area is kept so it
  ## is restored when leaving fullscreen.
  if client.isFullscreen == fullscreen:
    return
  client.isFullscreen = fullscreen
  # (Corrected by `doLayout`, if its tag is viewed.)
  client.fillsScreen = fullscreen
  let scroll = this.scrollLayout
  if scroll != nil and scroll.focused == client:
    # The column is as wide as the screen meanwhile, which moves the view.
    if fullscreen: scroll.viewBefore = scroll.view
    else: scroll.view = scroll.viewBefore
  this.doLayout()

proc toggleFullscreenForSelectedClient*(this: Monitor) =
  this.taggedClients.withSomeCurrClient(client):
    this.setFullscreen(client, not client.isFullscreen)

proc setFloating*(this: Monitor, client: Client, floating: bool, fit = false) =
  ## Changes the client's floating state and relayouts. A floating client keeps
  ## the area it had (the last tiled area when it was tiled before), unless
  ## `fit`: it then gets its last floating area, or is centered at the
  ## floatingWidth x floatingHeight percentages of the usable area.
  if floating == client.isFloating:
    return

  client.isFloating = floating

  if not floating:
    if client.width > 0 and client.height > 0:
      client.floatArea = (
        client.x - this.area.x, client.y - this.area.y, client.width, client.height
      )
  else:
    if client.borderWidth == 0:
      client.borderWidth = this.windowSettings.borderWidth
    let usable = this.usableArea()
    if fit:
      let settings = this.windowSettings
      if client.floatArea.width > 0:
        let last = client.floatArea
        client.area = clampFloating(
          (this.area.x + last.x, this.area.y + last.y, last.width, last.height),
          usable, client.borderWidth
        )
      else:
        client.area = percentArea(
          usable, settings.floatingWidth, settings.floatingHeight, client.borderWidth
        )
      client.needsCenter = false
    let
      maxWidth = usable.width.int - client.borderWidth.int * 2
      maxHeight = usable.height.int - client.borderWidth.int * 2
    if client.width.int > maxWidth and maxWidth > 0:
      client.width = maxWidth.uint
    if client.height.int > maxHeight and maxHeight > 0:
      client.height = maxHeight.uint

  this.doLayout()

proc toggleFloatingForSelectedClient*(this: Monitor) =
  this.taggedClients.withSomeCurrClient(client):
    if client.isFixedSize or client.isFullscreen:
      return
    this.setFloating(client, not client.isFloating, fit = true)

proc adjustFloating*(this: Monitor, dx, dy, dw, dh: int) =
  ## Moves/resizes the selected client by the deltas if it is floating.
  this.taggedClients.withSomeCurrClient(client):
    if client.isFloating and not client.isFullscreen and client.width > 0:
      client.area = clampFloating(
        (
          client.x + dx, client.y + dy,
          max(client.width.int + dw, 0).uint, max(client.height.int + dh, 0).uint
        ),
        this.usableArea(), client.borderWidth
      )

proc centerFloating*(this: Monitor) =
  ## Centers the selected client in the usable area if it is floating.
  this.taggedClients.withSomeCurrClient(client):
    if client.isFloating and not client.isFullscreen and client.width > 0:
      client.area = centeredArea(
        this.usableArea(), client.width, client.height, client.borderWidth
      )

proc findStep*(monitors: openArray[Monitor], current: Monitor, delta: int): int =
  ## The index of the monitor `delta` places after `current` (before, if
  ## negative), looping the array. -1 if `current` is not in it.
  for i in 0 ..< monitors.len:
    if monitors[i] == current:
      return stepIndex(i, monitors.len, delta)
  return -1

proc find*(monitors: OrderedTable[MonitorID, Monitor], x, y: int): Monitor =
  ## The monitor containing the location, else the one whose center is closest.
  ## Nil if there are no monitors.
  var shortestDist = float.high
  for monitor in monitors.values:
    if monitor.area.contains(x, y):
      return monitor
    let dist = monitor.area.distanceToCenterSquared(x, y)
    if dist < shortestDist:
      shortestDist = dist
      result = monitor

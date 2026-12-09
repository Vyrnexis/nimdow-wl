import
  client,
  area,
  ../sys/logger

type MasterStackLayout* = ref object
  monitorArea*: Area
  gapSize*: uint
  borderWidth*: uint
  masterSlots*: uint
  widthDiff*: int
  defaultWidth*: int
  outerGap*: uint
  ## The screen width `widthDiff` was last derived from (see `setDefaultWidth`).
  widthBasis*: int

func calcScreenWidth*(this: MasterStackLayout, offset: LayoutOffset): int =
  this.monitorArea.width.int - offset.left.int - offset.right.int

func calcScreenHeight*(this: MasterStackLayout, offset: LayoutOffset): int =
  this.monitorArea.height.int - offset.top.int - offset.bottom.int

func edgeGap(this: MasterStackLayout): uint =
  ## The gap between the clients and the screen edge: the outer gap, which
  ## falls back to the gap between clients while it is 0.
  if this.outerGap > 0: this.outerGap else: this.gapSize

proc setDefaultWidth*(this: MasterStackLayout, offset: LayoutOffset) =
  let screenWidth = calcScreenWidth(this, offset)
  this.widthBasis = screenWidth
  this.widthDiff = (this.defaultWidth - 50) * screenWidth div 100

proc newMasterStackLayout*(
  monitorArea: Area,
  gapSize: uint,
  defaultWidth: int,
  borderWidth: uint,
  masterSlots: uint,
  layoutOffset: LayoutOffset,
  outerGap: uint = 0
): MasterStackLayout =
  ## Creates a new MasterStack layout.
  ## masterSlots: The number of clients allowed on the left half of the screen (traditionally 1).
  result = MasterStackLayout(
    monitorArea: monitorArea,
    gapSize: gapSize,
    defaultWidth: defaultWidth,
    borderWidth: borderWidth,
    masterSlots: masterSlots,
    outerGap: outerGap
  )
  result.setDefaultWidth(layoutOffset)

func calcPaneSpace(this: MasterStackLayout, screenWidth: uint): int =
  ## The width shared by the master and stack panes (borders included): the
  ## screen without the edge gaps and the gap between the panes.
  screenWidth.int - this.edgeGap.int * 2 - this.gapSize.int

proc calcClientWidth*(this: MasterStackLayout, screenWidth: uint): uint =
  ## client width per pane excluding borders & gaps
  uint max(0, this.calcPaneSpace(screenWidth) div 2 - (this.borderWidth * 2).int)

proc calculateClientHeight(this: MasterStackLayout, clientsInColumn: uint, screenHeight: uint): uint =
  ## Calculates the height of a client (excluding borders) in a column,
  ## rounded down and at least 1 (0 asks the client to choose its height).
  ## The pixels lost by rounding are given to the last client (`calcRoundingErr`).
  if clientsInColumn <= 0:
    return 0

  let availableHeight =
    screenHeight.int -
      int((clientsInColumn - 1) * this.gapSize) -
        int(clientsInColumn * (this.borderWidth * 2)) -
          int(this.edgeGap * 2)

  result = max(1, availableHeight div clientsInColumn.int).uint

proc calcRoundingErr(this: MasterStackLayout, clientsInColumn, clientHeight, screenHeight: uint): uint =
  ## Calculates the pixels left over by dividing the height unevenly, which the
  ## last client of the column takes on top of `clientHeight`.
  ## E.g. A screen with a height of 1080px cannot be evenly divided by 7 clients.
  if clientsInColumn == 0:
    return 0
  uint max(
    0,
    screenHeight.int -
      int(clientsInColumn * (clientHeight + this.borderWidth * 2)) -
        int((clientsInColumn - 1) * this.gapSize) -
          int(this.edgeGap * 2)
  )

proc calcYPosition(
  this: MasterStackLayout,
  stackIndex,
  clientHeight: uint
): uint =
  ## Calculates the y position of a client within a client stack.
  this.edgeGap + stackIndex * (this.gapSize + clientHeight + this.borderWidth * 2)

proc layoutSingleClient(
  this: MasterStackLayout,
  client: Client,
  screenWidth: uint,
  screenHeight: uint,
  offset: LayoutOffset
) =
  # Hide border if it's the only client
  if this.outerGap == 0:
    client.borderWidth = 0

  client.resize(
    this.monitorArea.x + offset.left.int + int(this.outerGap),
    this.monitorArea.y + offset.top.int + int(this.outerGap),
    # Computed signed: narrow screens must not underflow.
    max(1, screenWidth.int - this.outerGap.int * 2 - client.borderWidth.int * 2).uint,
    max(1, screenHeight.int - this.outerGap.int * 2 - client.borderWidth.int * 2).uint
  )

proc layoutMultipleClients(
  this: MasterStackLayout,
  clients: seq[Client],
  screenWidth: uint,
  screenHeight: uint,
  offset: LayoutOffset
) =
  let clientCount = clients.len.uint
  let masterClientCount = min(clientCount, this.masterSlots)
  # Ensure stack size isn't negative
  let stackClientCount = max(0, clientCount.int - this.masterSlots.int).uint

  let hasBothPanes = masterClientCount != clientCount and masterClientCount != 0

  let masterClientHeight = this.calculateClientHeight(masterClientCount, screenHeight)
  let stackClientHeight = this.calculateClientHeight(stackClientCount, screenHeight)

  # The last client of a column takes the pixels lost by rounding.
  let masterExtraHeight = this.calcRoundingErr(masterClientCount, masterClientHeight, screenHeight)
  let stackExtraHeight = this.calcRoundingErr(stackClientCount, stackClientHeight, screenHeight)

  let outerGap = this.edgeGap

  # Total widths of the panes (borders included). Together with the gap they
  # fill the screen between the edge gaps exactly: the stack takes the odd pixel.
  var
    masterX = outerGap.int
    masterPaneWidth, stackPaneWidth, stackX: int
  let
    paneSpace = this.calcPaneSpace(screenWidth)
    minPaneWidth = this.borderWidth.int * 2 + 1
  if hasBothPanes:
    var masterShare = paneSpace div 2 + this.widthDiff
    if paneSpace >= minPaneWidth * 2:
      masterShare = clamp(masterShare, minPaneWidth, paneSpace - minPaneWidth)
    masterPaneWidth = masterShare
    stackPaneWidth = paneSpace - masterShare
    stackX = masterX + masterShare + this.gapSize.int
  else:
    # A single pane takes up all horizontal space.
    masterPaneWidth = screenWidth.int - outerGap.int * 2
    stackPaneWidth = masterPaneWidth
    stackX = masterX

  for (i, client) in clients.pairs():
    var xPos, yPos, clientWidth, clientHeight: uint
    if i.uint < masterClientCount:
      # Master layout
      xPos = masterX.uint
      yPos = this.calcYPosition(i.uint, masterClientHeight)
      clientHeight = masterClientHeight
      if i.uint == masterClientCount - 1:
        clientHeight += masterExtraHeight
      clientWidth = max(1, masterPaneWidth - this.borderWidth.int * 2).uint
    else:
      # Stack layout
      xPos = stackX.uint
      let stackIndex = i.uint - masterClientCount
      yPos = this.calcYPosition(stackIndex, stackClientHeight)
      clientHeight = stackClientHeight
      if stackIndex == stackClientCount - 1:
        clientHeight += stackExtraHeight
      clientWidth = max(1, stackPaneWidth - this.borderWidth.int * 2).uint

    client.borderWidth = this.borderWidth
    client.resize(
      this.monitorArea.x + (xPos + offset.left).int,
      this.monitorArea.y + (yPos + offset.top).int,
      clientWidth,
      clientHeight
    )

proc arrange*(
  this: MasterStackLayout,
  clients: seq[Client],
  offset: LayoutOffset
) =
  ## Aligns the clients in a master/stack fashion. `clients` are the ones to
  ## tile, in stack order (no floating, fullscreen or fixed size clients).
  if clients.len == 0:
    return
  let screenWidth = calcScreenWidth(this, offset)
  let screenHeight = calcScreenHeight(this, offset)

  if screenWidth <= 0 or screenHeight <= 0:
    # Happens on every layout while the screen is degenerate: not an error.
    log "Screen width and height must be > 0!", lvlDebug
    return

  if clients.len == 1:
    this.layoutSingleClient(clients[0], screenWidth.uint, screenHeight.uint, offset)
  else:
    this.layoutMultipleClients(clients, screenWidth.uint, screenHeight.uint, offset)

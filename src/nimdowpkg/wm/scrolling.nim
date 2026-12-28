import
  std/sequtils,
  client,
  area

## The scrolling layout: the windows are in columns on a strip that may be wider
## than the screen, and the view moves along it to show the focused column.
## Opening a window never changes the size of the others.

const
  minColumnWidth = 0.1
  maxColumnWidth = 1.0

type
  Direction* = enum
    dirLeft, dirRight, dirUp, dirDown

  Column* = ref object
    ## Top to bottom, never empty.
    clients*: seq[Client]
    ## Part of the screen width (0.1 to 1).
    width*: float
    ## Shown over the full width; `width` is kept for later.
    full*: bool
    ## The client that was focused last.
    active: Client

  ScrollingLayout* = ref object
    gapSize*, outerGap*, borderWidth*: uint
    ## Width of new columns.
    defaultWidth*: float
    ## Keep the focused column in the middle instead of scrolling only as far
    ## as needed.
    centerFocused*: bool
    columns*: seq[Column]
    ## The position on the strip that is at the left edge of the screen.
    view*: int
    ## `view` before the focused client became fullscreen, to return to.
    viewBefore*: int
    focused*: Client
    ## What the last `arrange` was given and got.
    usable: Area
    stripWidth: int

proc clampWidth(width: float): float = clamp(width, minColumnWidth, maxColumnWidth)

proc edge(this: ScrollingLayout): int =
  ## As in the master/stack layout: the outer gap, else the gap between windows.
  (if this.outerGap > 0: this.outerGap else: this.gapSize).int

proc screenWidth(this: ScrollingLayout): int =
  max(1, this.usable.width.int - this.edge * 2)

proc pixels(this: ScrollingLayout, column: Column): int =
  ## Width of the column with its borders. Columns whose parts add up to 1 fill
  ## the screen exactly, with the gaps between them.
  let
    full = column.full or column.clients.anyIt(it.isFullscreen)
    width = if full: maxColumnWidth else: column.width
  max(this.borderWidth.int * 2 + 1,
    int((this.screenWidth + this.gapSize.int).float * width) - this.gapSize.int)

proc start(this: ScrollingLayout, index: int): int =
  ## Position of the column on the strip.
  for i in 0 ..< index:
    result += this.pixels(this.columns[i]) + this.gapSize.int

proc columnIndex*(this: ScrollingLayout, client: Client): int =
  ## -1 if the client is not on the strip.
  for i, column in this.columns:
    if client in column.clients:
      return i
  -1

proc isWaiting(client: Client): bool =
  ## Its monitor returned, but it was not put back on it yet.
  client.monitorID == 0 and not client.isClosed and client.tagIDs != {}

proc sync(this: ScrollingLayout, members: seq[Client]) =
  ## Drops clients that are gone and gives new ones a column to the right of the
  ## focused one (if that is gone too: of the one that was left of it).
  var anchor = this.columnIndex(this.focused)
  if anchor < 0:
    anchor = this.columns.high
  for i in countdown(this.columns.high, 0):
    let column = this.columns[i]
    column.clients.keepItIf(it in members or it.isWaiting)
    if column.clients.len == 0:
      this.columns.delete i
      if i <= anchor and anchor > 0:
        dec anchor
  anchor = min(anchor, this.columns.high)
  if this.columnIndex(this.focused) < 0:
    this.focused = if anchor >= 0: this.columns[anchor].clients[0] else: nil
  for client in members:
    if this.columnIndex(client) < 0:
      inc anchor
      this.columns.insert(Column(clients: @[client], width: this.defaultWidth), anchor)

proc scrollTo(this: ScrollingLayout, index: int) =
  let
    first = this.start(index)
    width = this.pixels(this.columns[index])
  if this.centerFocused:
    this.view = first - (this.screenWidth - width) div 2
  elif first < this.view or width >= this.screenWidth:
    this.view = first
  elif first + width > this.view + this.screenWidth:
    this.view = first + width - this.screenWidth

proc place(this: ScrollingLayout, column: Column, x: int) =
  let
    count = column.clients.len
    gap = this.gapSize.int
    border = this.borderWidth.int * 2
    # Shared by the clients, borders included.
    height = this.usable.height.int - this.edge * 2 - (count - 1) * gap
  for i, client in column.clients:
    let
      top = height * i div count
      bottom = height * (i + 1) div count
    client.borderWidth = this.borderWidth
    client.resize(
      x, this.usable.y + this.edge + top + i * gap,
      max(1, this.pixels(column) - border).uint, max(1, bottom - top - border).uint
    )

proc arrange*(this: ScrollingLayout, members: seq[Client], focus: Client, usable: Area) =
  ## Lays out `members`, the clients that belong on the strip, and scrolls to
  ## `focus` (ignored if it is not one of them, e.g. a floating window).
  this.usable = usable
  this.sync(members)
  if focus != nil and focus in members:
    this.focused = focus
  if this.columns.len == 0:
    this.view = 0
    this.stripWidth = 0
    this.focused = nil
    return

  let
    last = this.columns.high
    stripWidth = this.start(last) + this.pixels(this.columns[last])
  if stripWidth != this.stripWidth:
    # No empty space at the end of the strip after a column is closed. (Not
    # done otherwise: `center` may leave some on purpose.)
    this.stripWidth = stripWidth
    this.view = clamp(this.view, 0, max(0, stripWidth - this.screenWidth))
  let index = this.columnIndex(this.focused)
  if index >= 0:
    this.columns[index].active = this.focused
    this.scrollTo(index)
  var x = this.usable.x + this.edge - this.view
  for column in this.columns:
    this.place(column, x)
    x += this.pixels(column) + this.gapSize.int

# ---------------------------------------------------------------------------
# Finding and moving clients. After a change `arrange` has to run.
# ---------------------------------------------------------------------------

proc neighbour*(this: ScrollingLayout, client: Client, direction: Direction): Client =
  ## The client to focus in that direction; nil at the end.
  let index = this.columnIndex(client)
  if index < 0:
    return
  case direction
  of dirLeft, dirRight:
    let other = if direction == dirLeft: index - 1 else: index + 1
    if other in 0 .. this.columns.high:
      let column = this.columns[other]
      result = if column.active in column.clients: column.active else: column.clients[0]
  of dirUp, dirDown:
    let
      clients = this.columns[index].clients
      other = clients.find(client) + (if direction == dirUp: -1 else: 1)
    if other in 0 .. clients.high:
      result = clients[other]

proc order*(this: ScrollingLayout): seq[Client] =
  ## All clients: column by column, top to bottom.
  for column in this.columns:
    result.add column.clients

proc swapClients*(this: ScrollingLayout, a, b: Client) =
  let (first, second) = (this.columnIndex(a), this.columnIndex(b))
  if first < 0 or second < 0:
    return
  let (i, j) = (this.columns[first].clients.find(a), this.columns[second].clients.find(b))
  this.columns[first].clients[i] = b
  this.columns[second].clients[j] = a

proc move*(this: ScrollingLayout, client: Client, direction: Direction) =
  ## Left and right move the whole column, up and down move the client in it.
  let index = this.columnIndex(client)
  if index < 0:
    return
  case direction
  of dirLeft, dirRight:
    let other = if direction == dirLeft: index - 1 else: index + 1
    if other in 0 .. this.columns.high:
      swap(this.columns[index], this.columns[other])
  of dirUp, dirDown:
    let other = this.neighbour(client, direction)
    if other != nil:
      this.swapClients(client, other)

proc stack*(this: ScrollingLayout, client: Client, direction: Direction) =
  ## `dirLeft` or `dirRight`: a client that is alone in its column joins the
  ## column on that side, one that is not gets a column of its own there.
  let index = this.columnIndex(client)
  if index < 0:
    return
  let column = this.columns[index]
  if column.clients.len > 1:
    column.clients.keepItIf(it != client)
    this.columns.insert(
      Column(clients: @[client], width: column.width),
      if direction == dirLeft: index else: index + 1
    )
  else:
    let other = if direction == dirLeft: index - 1 else: index + 1
    if other in 0 .. this.columns.high:
      this.columns[other].clients.add client
      this.columns.delete index

proc rotate*(this: ScrollingLayout) =
  ## The last column becomes the first.
  if this.columns.len > 1:
    this.columns.insert(this.columns.pop(), 0)

# ---------------------------------------------------------------------------
# Column widths
# ---------------------------------------------------------------------------

template withColumn(this: ScrollingLayout, client: Client, column, body: untyped) =
  let index = this.columnIndex(client)
  if index >= 0:
    let column {.inject.} = this.columns[index]
    body

proc columnPixels*(this: ScrollingLayout, client: Client): int =
  this.withColumn(client, column):
    result = this.pixels(column)

proc setColumnPixels*(this: ScrollingLayout, client: Client, width: int) =
  this.withColumn(client, column):
    column.full = false
    column.width = clampWidth(
      # Half a pixel more, so that `pixels` rounds down to the same width.
      (float(width + this.gapSize.int) + 0.5) / float(this.screenWidth + this.gapSize.int)
    )

proc cycleWidth*(this: ScrollingLayout, client: Client, percentages: seq[int]) =
  ## The next wider one of the widths, after the widest the narrowest.
  this.withColumn(client, column):
    if percentages.len == 0:
      return
    let current = if column.full: maxColumnWidth else: column.width
    var next, narrowest = 2.0
    for percentage in percentages:
      let width = clampWidth(percentage / 100)
      narrowest = min(narrowest, width)
      if width > current + 0.005:
        next = min(next, width)
    column.full = false
    column.width = if next <= maxColumnWidth: next else: narrowest

proc toggleFullWidth*(this: ScrollingLayout, client: Client) =
  this.withColumn(client, column):
    column.full = not column.full

proc center*(this: ScrollingLayout, client: Client) =
  ## Puts the client's column in the middle, until the view has to scroll again.
  let index = this.columnIndex(client)
  if index >= 0:
    this.view = this.start(index) - (this.screenWidth - this.pixels(this.columns[index])) div 2

proc adopt*(this, old: ScrollingLayout) =
  ## Takes over the columns of the monitor an output had before it was removed.
  this.columns = old.columns
  this.view = old.view
  this.viewBefore = old.viewBefore
  this.focused = old.focused
  this.stripWidth = old.stripWidth

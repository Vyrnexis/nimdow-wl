import
  nimtest,
  sequtils,
  wm/area,
  wm/client,
  wm/scrolling

const usable: Area = (0, 20, 1000.uint, 500.uint)

proc newLayout(): ScrollingLayout =
  ScrollingLayout(gapSize: 10, borderWidth: 1, defaultWidth: 0.5)

proc someClients(count: int): seq[Client] =
  for i in 0 ..< count:
    let client = newClient(nil)
    client.monitorID = 1
    result.add client

proc add(layout: ScrollingLayout, clients: seq[Client], count = clients.len) =
  ## As if the first `count` were opened one after the other.
  for i in 0 ..< count:
    layout.arrange(clients[0 .. i], clients[i], usable)

proc shape(layout: ScrollingLayout, clients: seq[Client]): seq[seq[int]] =
  layout.columns.mapIt(it.clients.mapIt(clients.find(it)))

describe "Scrolling layout":

  it "fits two half columns exactly, and scrolls for a third":
    let (layout, c) = (newLayout(), someClients(3))
    layout.add(c, 2)
    assert c[0].x == 10 and c[0].totalWidth == 485
    assert c[1].x == 505 and c[1].x + c[1].totalWidth == 990
    assert (c[0].y, c[0].totalHeight) == (30, 480)
    layout.arrange(c, c[2], usable)
    assert c[2].x == 505 and c[1].x == 10 and c[0].x == -485
    assert c[0].totalWidth == 485
    # A column that is visible already does not move the view.
    layout.arrange(c, c[1], usable)
    assert c[1].x == 10
    layout.arrange(c, c[0], usable)
    assert c[0].x == 10 and c[2].x == 1000

  it "opens a column next to the focused one":
    let (layout, c) = (newLayout(), someClients(4))
    layout.add(c, 3)
    layout.arrange(c[0 .. 2], c[0], usable)
    layout.arrange(c, c[3], usable)
    assert layout.shape(c) == @[@[0], @[3], @[1], @[2]]

  it "leaves no gap at the end when columns are closed":
    let (layout, c) = (newLayout(), someClients(3))
    layout.add(c)
    layout.arrange(c[0 .. 1], c[1], usable)
    assert c[0].x == 10 and c[1].x == 505
    layout.arrange(@[], nil, usable)
    assert layout.columns.len == 0 and layout.view == 0

  it "opens next to the left neighbour when the focused column is gone":
    let (layout, c) = (newLayout(), someClients(4))
    layout.add(c, 3)
    layout.arrange(c[0 .. 2], c[1], usable)
    layout.arrange(@[c[0], c[2], c[3]], c[3], usable)
    assert layout.shape(c) == @[@[0], @[3], @[2]]

  it "ignores the focus of a client that is not on the strip":
    let (layout, c) = (newLayout(), someClients(4))
    layout.add(c, 3)
    let view = layout.view
    layout.arrange(c[0 .. 2], c[3], usable)
    assert layout.view == view and layout.focused == c[2]

  it "stacks and unstacks windows":
    let (layout, c) = (newLayout(), someClients(3))
    layout.add(c)
    layout.stack(c[2], dirLeft)
    assert layout.shape(c) == @[@[0], @[1, 2]]
    layout.arrange(c, c[2], usable)
    # Two windows, a gap: the whole height is used.
    assert c[1].y == 30 and c[2].y == c[1].y + c[1].totalHeight + 10
    assert c[2].y + c[2].totalHeight == 510
    layout.stack(c[1], dirLeft)
    assert layout.shape(c) == @[@[0], @[1], @[2]]
    layout.stack(c[0], dirLeft) # Nothing there.
    assert layout.shape(c) == @[@[0], @[1], @[2]]

  it "finds neighbours, and returns to the window focused last in a column":
    let (layout, c) = (newLayout(), someClients(4))
    layout.add(c)
    layout.stack(c[2], dirLeft)
    layout.arrange(c, c[2], usable)
    assert layout.shape(c) == @[@[0], @[1, 2], @[3]]
    assert layout.neighbour(c[0], dirRight) == c[2]
    assert layout.neighbour(c[2], dirUp) == c[1] and layout.neighbour(c[2], dirDown) == nil
    assert layout.neighbour(c[0], dirLeft) == nil and layout.neighbour(c[3], dirRight) == nil
    assert layout.order == @[c[0], c[1], c[2], c[3]]

  it "moves columns and windows":
    let (layout, c) = (newLayout(), someClients(3))
    layout.add(c)
    layout.move(c[2], dirLeft)
    assert layout.shape(c) == @[@[0], @[2], @[1]]
    layout.move(c[0], dirLeft)
    assert layout.shape(c) == @[@[0], @[2], @[1]]
    layout.swapClients(c[0], c[1])
    assert layout.shape(c) == @[@[1], @[2], @[0]]
    layout.rotate()
    assert layout.shape(c) == @[@[0], @[1], @[2]]

  it "changes widths":
    let (layout, c) = (newLayout(), someClients(1))
    layout.add(c)
    template width: int =
      layout.arrange(c, c[0], usable)
      c[0].totalWidth
    let presets = @[33, 50, 67]
    layout.cycleWidth(c[0], presets)
    assert width == int(990 * 0.67) - 10
    layout.cycleWidth(c[0], presets)
    assert width == int(990 * 0.33) - 10
    layout.toggleFullWidth(c[0])
    assert width == 980
    layout.toggleFullWidth(c[0])
    assert width == int(990 * 0.33) - 10
    for wanted in [200, 333, 700, 979, 980]:
      layout.setColumnPixels(c[0], wanted)
      assert width == wanted
    layout.setColumnPixels(c[0], 5000)
    assert width == 980
    layout.setColumnPixels(c[0], -50)
    assert width == 89

  it "centers a column":
    let (layout, c) = (newLayout(), someClients(3))
    layout.add(c)
    layout.center(c[2])
    layout.arrange(c, c[2], usable)
    assert c[2].x == 257 or c[2].x == 258
    layout.centerFocused = true
    layout.arrange(c, c[0], usable)
    assert c[0].x == 257 or c[0].x == 258

  it "survives a tiny screen":
    let (layout, c) = (newLayout(), someClients(3))
    layout.arrange(c, c[0], (0, 0, 5.uint, 5.uint))
    layout.stack(c[1], dirLeft)
    layout.arrange(c, c[1], (0, 0, 1.uint, 1.uint))
    assert c.allIt(it.width >= 1 and it.height >= 1)

  it "keeps the place of windows that are on their way back to the monitor":
    let (old, c) = (newLayout(), someClients(3))
    old.add(c)
    old.stack(c[2], dirLeft)
    let layout = newLayout()
    layout.adopt(old)
    for client in c:
      client.tagIDs = {1}
      client.monitorID = 0
    c[0].isClosed = true
    layout.arrange(@[], nil, usable)
    assert layout.shape(c) == @[@[1, 2]]

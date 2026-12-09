import
  nimtest,
  wm/area,
  wm/client,
  wm/masterstack

proc tileClients(
  count: int,
  width, height: uint,
  gap, border: uint,
  masterSlots: uint = 1,
  defaultWidth = 50,
  outerGap: uint = 0
): seq[Client] =
  let offset: LayoutOffset = (0.uint, 0.uint, 0.uint, 0.uint)
  let layout = newMasterStackLayout(
    (0, 0, width, height), gap, defaultWidth, border, masterSlots, offset, outerGap
  )
  for i in 0 ..< count:
    result.add newClient(nil)
  layout.arrange(result, offset)

func right(c: Client): int = c.x + c.totalWidth
func bottom(c: Client): int = c.y + c.totalHeight

describe "MasterStack layout":

  it "keeps equal edge gaps when all clients are masters":
    for width in [1000.uint, 1001, 1280, 1921]:
      for gap in [0.uint, 5, 12]:
        for border in [0.uint, 2, 3]:
          let edge = gap.int
          let cs = tileClients(2, width, 600, gap, border, masterSlots = 2)
          for c in cs:
            assert c.x == edge
            assert c.right == width.int - edge

  it "keeps equal edge gaps with no master slots":
    let cs = tileClients(3, 1001, 600, 12, 2, masterSlots = 0)
    for c in cs:
      assert c.x == 12
      assert c.right == 1001 - 12

  it "fills the screen exactly with an exact gap between master and stack":
    for width in [1000.uint, 1001, 1279, 1921]:
      for gap in [0.uint, 5, 11, 12]:
        for border in [0.uint, 1, 2]:
          for pct in [30, 50, 67]:
            let cs = tileClients(3, width, 600, gap, border, defaultWidth = pct)
            let master = cs[0]
            let stack = cs[1]
            let edge = gap.int
            assert master.x == edge
            assert stack.right == width.int - edge
            assert stack.x - master.right == gap.int
            assert cs[2].x == stack.x
            assert cs[2].right == stack.right

  it "does not overshoot the default width on odd screen widths":
    let layout = newMasterStackLayout(
      (0, 0, 1001.uint, 600.uint), 12, 70, 2, 1, (0.uint, 0.uint, 0.uint, 0.uint)
    )
    assert layout.widthDiff == 200

  it "stacks clients without overlap and with exact gaps":
    for height in [599.uint, 600, 1080, 1081]:
      for count in [2, 3, 4, 7, 11]:
        for gap in [0.uint, 5, 12]:
          for border in [0.uint, 2]:
            let cs = tileClients(count, 1000, height, gap, border)
            let stack = cs[1 .. ^1]
            assert stack[0].y == gap.int
            for i in 1 ..< stack.len:
              assert stack[i].y - stack[i - 1].bottom == gap.int
            assert stack[^1].bottom == height.int - gap.int
            assert cs[0].y == gap.int
            assert cs[0].bottom == height.int - gap.int

  it "never proposes a zero height":
    let cs = tileClients(30, 1000, 100, 12, 2)
    for c in cs:
      assert c.height >= 1
      assert c.width >= 1

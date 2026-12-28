import
  nimtest,
  sets,
  config/configloader,
  wm/client,
  wm/clientlist,
  wm/monitor,
  wm/tags

proc newTestMonitor(): Monitor =
  newMonitor(1, nil, (0, 0, 1000.uint, 600.uint), newConfig())

describe "Monitor tags":

  it "keeps the last viewed tag when toggling it off":
    let m = newTestMonitor()
    m.toggleTags(TagID(1))
    assert m.selectedTags.len == 1
    assert 1 in m.selectedTags

  it "toggles tags while at least one stays viewed":
    let m = newTestMonitor()
    m.toggleTags(TagID(2))
    assert m.selectedTags.len == 2
    m.toggleTags(TagID(1))
    assert m.selectedTags.len == 1
    assert 2 in m.selectedTags

  it "adds a client to the viewed tags":
    let m = newTestMonitor()
    m.toggleTags(TagID(2))
    let c = newClient(nil)
    m.addClient(c)
    assert c.tagIDs == {TagID(1), 2}

  it "adds a client without a crash when no tag is viewed":
    let m = newTestMonitor()
    m.selectedTags.clear()
    let c = newClient(nil)
    m.addClient(c)
    assert c.tagIDs.len == 1

describe "Monitor layout tag":

  it "uses the selected tag with the lowest id regardless of toggle order":
    let m = newTestMonitor()
    m.toggleTags(TagID(3))
    m.toggleTags(TagID(2))
    assert m.taggedClients.findFirstSelectedTag().id == 1
    m.toggleTags(TagID(1))
    assert m.selectedTags.len == 2
    assert m.taggedClients.findFirstSelectedTag().id == 2

describe "Monitor of a returning output":

  it "gets its tags and layout tweaks back":
    let old = newTestMonitor()
    old.toggleTags(TagID(3))
    old.toggleTags(TagID(1))
    old.tags[2].layout.masterSlots = 4
    let m = newTestMonitor()
    m.restoreView(old)
    assert m.selectedTags.len == 1 and 3 in m.selectedTags
    assert m.tags[2].layout.masterSlots == 4
    assert m.tags[1].layout.masterSlots == newTestMonitor().tags[1].layout.masterSlots

describe "Scrolling layout on a monitor":

  proc scrollingMonitor(count: int): tuple[monitor: Monitor, clients: seq[Client]] =
    result.monitor = newTestMonitor()
    result.monitor.toggleLayout()
    for i in 0 ..< count:
      # (Selecting finds clients by their window, which is never dereferenced here.)
      let client = newClient(cast[Window](i + 1))
      result.clients.add client
      result.monitor.addClient(client)

  it "scrolls to the selected client":
    let (m, c) = scrollingMonitor(3)
    assert m.scrollLayout != nil and m.taggedClients.currClient == c[2]
    assert c[0].x < 0 and m.isInView(c[2].x, c[2].totalWidth)
    m.focusDirection(dirLeft)
    m.focusDirection(dirLeft)
    assert m.taggedClients.currClient == c[0] and m.layoutDirty
    m.doLayout()
    assert c[0].x == 12
    m.focusNextClient(reversed = true)
    assert m.taggedClients.currClient == c[2]

  it "gives a floating window its place outside of the strip":
    let (m, c) = scrollingMonitor(3)
    m.setFloating(c[1], true)
    assert m.scrollLayout.order == @[c[0], c[2]]
    m.setFullscreen(c[2], true)
    assert m.scrollLayout.order == @[c[0], c[2]]

  it "moves focus and windows by direction in the master layout too":
    let (m, c) = scrollingMonitor(3)
    m.toggleLayout()
    assert m.scrollLayout == nil
    # c[0] is the master, the others are the stack on the right.
    m.setSelectedClient(c[1])
    m.focusDirection(dirDown)
    assert m.taggedClients.currClient == c[2]
    m.focusDirection(dirLeft)
    assert m.taggedClients.currClient == c[0]
    m.moveDirection(dirRight)
    assert c[0].x > c[1].x or c[0].x > c[2].x

  it "restores the columns when an output returns":
    let (old, c) = scrollingMonitor(3)
    old.scrollLayout.stack(c[2], dirLeft)
    old.scrollLayout.toggleFullWidth(c[0])
    let returned = newTestMonitor()
    for client in c:
      client.monitorID = 0
    returned.restoreView(old)
    returned.doLayout()
    for client in c:
      returned.addClient(client, assignToSelectedTags = false)
    assert returned.scrollLayout != nil
    assert returned.scrollLayout.order == c and returned.scrollLayout.columns.len == 2
    assert returned.scrollLayout.columns[0].full

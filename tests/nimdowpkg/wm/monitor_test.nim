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

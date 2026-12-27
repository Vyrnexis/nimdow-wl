import
  nimtest,
  wm/tags,
  config/apprules,
  parsetoml

describe "App rules":

  it "validates a single app rule":
    let testToml: string = """
    [[appRule]]
    title = "Element | Billybob"
    class = "Element"
    instance = "element"
    monitor = 2
    tags = [ 1, 9 ]
    """

    let toml = parseString(testToml)
    let rules: seq[AppRule] = parseAppRules(toml.tableVal[])

    let firstRule = rules[0]
    doAssert firstRule.title == "Element | Billybob"
    doAssert firstRule.class == "Element"
    doAssert firstRule.instance == "element"
    doAssert firstRule.monitorID == 2.Positive
    doAssert firstRule.tagIDs == @[ 1.TagID, 9 ]

  it "validates multiple app rules":
    let testToml: string = """
    [[appRule]]
    title = "Element | Foobar"
    class = "Element"
    instance = "element"
    monitor = 2
    tags = [ 1, 9 ]
    state = "Fullscreen"

    [[appRule]]
    class = "st"
    instance = "st"
    monitor = 1
    tags = [ 3, 7, 8 ]
    state = "FLOATING"

    [[appRule]]
    class = "st"
    instance = "st"
    monitor = 1
    tags = [ 3, 7, 8 ]
    state = "normal"

    [[appRule]]
    class = "st"
    instance = "st"
    monitor = 1
    tags = [ 3, 7, 8 ]
    state = "fooBAR"

    [[appRule]]
    class = "st"
    instance = "st"
    monitor = 1
    tags = [ 3, 7, 8 ]
    """

    let toml = parseString(testToml)
    let rules: seq[AppRule] = parseAppRules(toml.tableVal[])

    assert rules.len == 5

    let firstRule = rules[0]
    doAssert firstRule.title == "Element | Foobar"
    doAssert firstRule.class == "Element"
    doAssert firstRule.instance == "element"
    doAssert firstRule.monitorID == 2.Positive
    doAssert firstRule.tagIDs == @[ 1.TagID, 9 ]
    doAssert firstRule.state == wsFullscreen

    let secondRule = rules[1]
    doAssert secondRule.class == "st"
    doAssert secondRule.instance == "st"
    doAssert secondRule.monitorID == 1.Positive
    doAssert secondRule.tagIDs == @[ 3.TagID, 7, 8 ]
    doAssert secondRule.state == wsFloating

    let thirdRule = rules[2]
    doAssert thirdRule.class == "st"
    doAssert thirdRule.instance == "st"
    doAssert thirdRule.monitorID == 1.Positive
    doAssert thirdRule.tagIDs == @[ 3.TagID, 7, 8 ]
    doAssert thirdRule.state == wsNormal

    let fourthRule = rules[3]
    doAssert fourthRule.class == "st"
    doAssert fourthRule.instance == "st"
    doAssert fourthRule.monitorID == 1.Positive
    doAssert fourthRule.tagIDs == @[ 3.TagID, 7, 8 ]
    doAssert fourthRule.state == wsNormal

    let fifthRule = rules[4]
    doAssert fifthRule.class == "st"
    doAssert fifthRule.instance == "st"
    doAssert fifthRule.monitorID == 1.Positive
    doAssert fifthRule.tagIDs == @[ 3.TagID, 7, 8 ]
    doAssert fifthRule.state == wsNormal

  it "does not raise an exception if there are no app rules":
    let testToml: string = ""

    let toml = parseString(testToml)
    let rules: seq[AppRule] = parseAppRules(toml.tableVal[])
    assert rules.len == 0

  it "skips a rule with an invalid title":
    let testToml: string = """
    [[appRule]]
    title = 9009
    class = "123"
    instance = "element"
    monitor = 2
    tags = [ 1, 9 ]
    """

    let toml = parseString(testToml)
    assert parseAppRules(toml.tableVal[]).len == 0

  it "skips a rule with an invalid class":
    let testToml: string = """
    [[appRule]]
    class = 123
    instance = "element"
    monitor = 2
    tags = [ 1, 9 ]
    """

    let toml = parseString(testToml)
    assert parseAppRules(toml.tableVal[]).len == 0

  it "skips a rule with an invalid instance":
    let testToml: string = """
    [[appRule]]
    class = "Element"
    instance = 142
    monitor = 2
    tags = [ 1, 9 ]
    """

    let toml = parseString(testToml)
    assert parseAppRules(toml.tableVal[]).len == 0

  it "skips a rule with an invalid monitor":
    let testToml: string = """
    [[appRule]]
    class = "Element"
    instance = "element"
    monitor = 0
    tags = [ 1, 9 ]
    """

    let toml = parseString(testToml)
    assert parseAppRules(toml.tableVal[]).len == 0

  it "accepts an output name as the monitor":
    let toml = parseString """
    [[appRule]]
    class = "Element"
    monitor = "DP-1"
    """
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert (rules[0].monitorName, rules[0].monitorID) == ("DP-1", -1)

  it "skips a rule with an invalid tags array":
    let testToml: string = """
    [[appRule]]
    class = "Element"
    instance = "element"
    monitor = 2
    tags = 1
    """

    let toml = parseString(testToml)
    assert parseAppRules(toml.tableVal[]).len == 0

  it "skips only the bad rules":
    let testToml: string = """
    [[appRule]]
    class = "a"
    monitor = 0

    [[appRule]]
    class = "b"
    tags = 12

    [[appRule]]
    class = "c"
    state = "bogus"
    """

    let toml = parseString(testToml)
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert rules[0].class == "c"
    assert rules[0].state == wsNormal
    assert rules[0].monitorID == -1

  it "skips a rule without title, class or instance":
    let toml = parseString """
    [[appRule]]
    state = "floating"

    [[appRule]]
    class = ""
    tags = [ 2 ]

    [[appRule]]
    title = "t"
    """
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert rules[0].title == "t"

  it "keeps a rule with an unknown key":
    let toml = parseString """
    [[appRule]]
    class = "a"
    tag = [ 2 ]
    """
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert rules[0].tagIDs.len == 0

  it "treats a negative size as unset":
    let toml = parseString """
    [[appRule]]
    class = "a"
    width = -5
    height = 300
    """
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert rules[0].width == 0
    assert rules[0].height == 300

  it "does not accept a style-insensitive state":
    let toml = parseString """
    [[appRule]]
    class = "a"
    state = "Full_Screen"
    """
    let rules = parseAppRules(toml.tableVal[])
    assert rules.len == 1
    assert rules[0].state == wsNormal

  it "globMatches":
    assert globMatches("", "") == true
    assert globMatches("foo", "") == true
    assert globMatches("", "foo") == false

    assert globMatches("foobar", "foo*") == true
    assert globMatches("foobar", "*bar") == true
    assert globMatches("foobar", "*oo*") == true
    assert globMatches("foobar", "bar*") == false

    assert globMatches("foobar", "Foobar") == false
    assert globMatches("Foobar", "foobar") == false
    assert globMatches("Foobar", "Foobar") == true


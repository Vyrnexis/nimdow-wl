import
  nimtest,
  options,
  os,
  parsetoml,
  sequtils,
  sets,
  strutils,
  tables,
  config/configloader,
  config/defaultkeys,
  config/keys,
  sys/logger,
  wm/clientlist,
  wm/commands,
  wm/tags

proc noop(keyCombo: KeyCombo) = discard

proc configWithActions(): Config =
  result = newConfig()
  for action in ["focusprevious", "focusnext", "killclient"]:
    result.configureAction(action, noop)

proc loaded(toml: string): Config =
  ## Without the default key bindings, unless there is a [keys] table.
  result = configWithActions()
  var table = parseConfig(toml)
  if not table.hasKey("controls") and not table.hasKey("keys"):
    table["controls"] = newTTable()
  result.load(table)

proc allActions(): Config =
  result = newConfig()
  for command in WMCommand:
    result.configureAction($command, noop)

proc keysConfig(toml: string): Config =
  ## With every action.
  result = allActions()
  result.load(parseConfig(toml))

proc problemsOf(toml: string): seq[string] =
  collectProblems:
    discard keysConfig(toml)

proc combo(config: Config, modifiers, key: string): string =
  ## What the key runs: a control with its argument, or a command. "" if nothing.
  var mask = 0'u32
  for name in modifiers.splitWhitespace:
    mask = mask or ModifierTable[name]
  for combo, binding in config.bindings.pairs:
    if combo.key.toKeysym == key.toKeysym and combo.modifiers == mask:
      return (binding.name & " " & binding.argument).strip()

proc uncommented(text: string): string =
  ## config.default.toml with the commented defaults (`#name = value`) in effect.
  var inInput = false
  for line in text.splitLines:
    let content = line.strip()
    if content.startsWith("[input"): inInput = true
    if content.startsWith('#') and content.len > 1 and not inInput and
        content[1] in Letters + {'"', ' ', ']'} and
        (content[1] != ' ' or content.startsWith("#  \"")):
      result.add content[1 .. ^1] & "\n"
    else:
      result.add line & "\n"

describe "Config key bindings":

  it "skips a binding with an invalid modifier instead of binding the bare key":
    let config = loaded """
    [controls.focusPrevious]
    keys = [ "k" ]
    modifiers = [ "Supr" ]

    [controls.focusNext]
    keys = [ "j" ]
    modifiers = [ "super", "shift" ]
    """
    assert config.keyComboTable.len == 1
    assert config.keyComboTable.hasKey(("j", ModifierTable["super"] or ModifierTable["shift"]))

  it "accepts modifier names in any case":
    let config = loaded """
    [controls.focusPrevious]
    keys = [ "k" ]
    modifiers = [ "Super" ]
    """
    assert config.keyComboTable.hasKey(("k", ModifierTable["super"]))

  it "keeps loading after a malformed control":
    let config = loaded """
    [controls]
    focusNext = 1

    [controls.focusPrevious]
    keys = [ "k" ]
    modifiers = [ "super" ]

    [controls.notAnAction]
    keys = [ "x" ]
    """
    assert config.keyComboTable.len == 1
    assert config.keyComboTable.hasKey(("k", ModifierTable["super"]))

  it "does not raise on malformed sections":
    let config = loaded """
    controls = 3
    monitors = "x"
    startProcess = 4
    appRule = 5
    settings = 6
    """
    assert config.defaultMonitorSettings.tagSettings.len == tagCount

  it "keeps one binding for keys that differ only in spelling":
    let config = loaded """
    [controls.focusPrevious]
    keys = [ "r", "R" ]
    modifiers = [ "super" ]

    [controls.focusNext]
    keys = [ "Return", "return" ]
    modifiers = [ "super" ]
    """
    assert config.keyComboTable.len == 2

  it "has monitor defaults without any config":
    let config = newConfig()
    assert config.defaultMonitorSettings.tagSettings.len == tagCount
    assert config.defaultMonitorSettings.barSettings.height == 20
    assert config.defaultMonitorSettings.barSettings.transparency == 255

describe "[keys] table":

  it "applies the defaults, and changes them":
    let config = keysConfig """
    [keys]
    "super+q" = "destroySelectedWindow"
    "super+shift+q" = "none"
    "super+z" = { run = "kitty", description = "Terminal" }
    """
    assert config.combo("super", "q") == "destroyselectedwindow"
    assert config.combo("super shift", "q") == ""
    assert config.combo("super", "z") == "kitty"
    assert config.combo("super", "j") == "focusnext"
    assert config.combo("super shift", "7") == "movewindowtotag"

  it "has no defaults next to a [controls] table, which is a complete list":
    let config = keysConfig """
    [controls.focusNext]
    keys = [ "n" ]
    modifiers = [ "super" ]
    [[startProcess]]
    command = "old"
    keys = [ "t" ]
    modifiers = [ "super" ]
    [keys]
    "super+t" = { run = "new" }
    """
    assert config.keyComboTable.len == 2
    assert config.combo("super", "n") == "focusnext" and config.combo("super", "t") == "new"

  it "replaces defaults and older tables without a warning, but reports duplicates":
    assert problemsOf("""
    [keys]
    "super+j" = "focusPrevious"
    "super+k" = "none"
    """).len == 0
    assert problemsOf("""
    [keys]
    "super+j" = "focusPrevious"
    "Super+J" = "focusNext"
    """).len == 1

  it "passes an argument to the control":
    var got: seq[string]
    let config = allActions()
    config.configureAction($wmcGoToTag, proc(combo: KeyCombo) = got.add combo.key)
    config.load(parseConfig """
    [keys]
    "alt+1..3" = "goToTag"
    "super+F1" = "go-to-tag 8"
    """)
    for (modifier, key) in [("alt", "2"), ("super", "F1")]:
      let combo = (key, ModifierTable[modifier])
      config.keyComboTable[combo](combo)
    assert got == @["2", "8"]
    assert config.combo("alt", "4") == ""

  it "reads the options":
    let config = keysConfig """
    [keys]
    "XF86AudioMute" = { run = "mute", whileLocked = true, repeat = true }
    "super+n" = { control = "focusNext", repeat = true }
    "super+l" = { control = "increaseMasterWidth", repeat = false }
    "super+m" = "increaseMasterWidth"
    """
    assert config.whileLockedCombos == [("XF86AudioMute", 0'u32)].toHashSet
    let super = ModifierTable["super"]
    assert config.bindings[("XF86AudioMute", 0'u32)].repeat
    assert config.bindings[("n", super)].repeat and config.bindings[("m", super)].repeat
    for combo, binding in config.bindings.pairs:
      if combo == ("l", super):
        assert not binding.repeat

  it "takes punctuation, the plus key and common names":
    let config = keysConfig """
    [keys]
    "super + /" = "focusNext"
    "super++" = "focusPrevious"
    "ctrl+Enter" = "rotateClients"
    "+" = "toggleFloating"
    """
    assert config.combo("super", "slash") == "focusnext"
    assert config.combo("super", "plus") == "focusprevious"
    assert config.combo("control", "Return") == "rotateclients"
    assert config.combo("", "plus") == "togglefloating"

  it "explains what is wrong and keeps the rest":
    for (entry, expected) in {
      "\"supr+x\" = \"none\"": "supr", "\"super+foo\" = \"none\"": "foo",
      "\"super+t\" = \"focusnxt\"": "focusNext", "\"super+t\" = \"kitty\"": "run =",
      "\"super+t\" = \"goToTag\"": "goToTag 1", "\"super+t\" = \"goToTag 10\"": "goToTag 1",
      "\"super+t\" = \"focusNext 1\"": "no argument", "\"super+t\" = 5": "must be",
      "\"super+t\" = {}": "needs run", "\"super+t\" = { run = 1 }": "string",
      "\"super+t\" = { run = \"a\", repat = true }": "repeat", "\"\" = \"none\"": "key"
    }:
      let found = problemsOf("[keys]\n" & entry & "\n\"super+y\" = \"focusNext\"")
      assert found.len == 1 and expected in found[0], entry & " -> " & $found
    assert keysConfig("[keys]\n\"x+y\" = 1\n\"super+y\" = \"focusNext\"").combo("super", "y") == "focusnext"

  it "is listed completely in config.default.toml":
    var listed: seq[string]
    for line in embeddedDefaultConfig.splitLines:
      if line.startsWith("#\""):
        listed.add line[1 .. ^1]
    var builtIn: seq[string]
    for (keys, control) in builtInKeys:
      builtIn.add "\"" & keys & "\" = \"" & control & "\""
    assert listed == builtIn

describe "Scrolling layout config":

  it "reads the layout of tags and the settings":
    let config = keysConfig """
    [settings]
    columnWidthPresets = [ 25, 100 ]
    centerFocusedColumn = true
    animationDuration = 0
    [monitors.default.tags]
    all.columnWidthPercentage = 60
    3.layout = "Scrolling"
    """
    let settings = config.defaultMonitorSettings
    assert settings.layoutSettings.columnWidthPresets == @[25, 100]
    assert settings.layoutSettings.centerFocusedColumn and settings.layoutSettings.animationDuration == 0
    assert settings.tagSettings[3].layout == lkScrolling and settings.tagSettings[2].layout == lkMaster
    assert settings.tagSettings[2].columnWidthPercentage == 60

  it "reports bad values and keeps the defaults":
    for toml in ["[settings]\ncolumnWidthPresets = [ 5 ]", "[settings]\ncolumnWidthPresets = 50",
        "[settings]\ncolumnWidthPresets = [ \"a\" ]", "[monitors.default.tags]\n1.layout = \"tabs\""]:
      assert problemsOf(toml).len == 1, toml
      let settings = keysConfig(toml).defaultMonitorSettings
      assert settings.layoutSettings.columnWidthPresets == @[33, 50, 67]
      assert settings.tagSettings[1].layout == lkMaster

describe "Unknown names":

  it "are reported in every section, with a suggestion":
    for (toml, expected) in {
      "[setings]": "settings", "[settings]\ngapsize = 1": "gapSize",
      "[input]\n[input.mose]": "mouse", "[monitors.1.tag]": "tags",
      "[monitors.default.tags]\nall.masters = 1": "masters",
      "[controls.focusNxt]\nkeys = [\"a\"]": "focusNext",
      "[[startProcess]]\ncommand = \"a\"\nkey = [\"a\"]\nclickRegion = 1": "keys"
    }:
      let found = problemsOf(toml)
      assert found.len == 1 and expected in found[0], toml & " -> " & $found

  it "do not include a setting of config.default.toml":
    assert problemsOf(uncommented(embeddedDefaultConfig)).len == 0
    var missing: seq[string]
    for setting in knownSettings:
      if setting & " = " notin embeddedDefaultConfig: missing.add setting
    assert missing.len == 0, $missing

describe "Config loading":

  it "has the built-in defaults of config.default.toml":
    let text = readFile(currentSourcePath().parentDir / ".." / ".." / ".." / "config.default.toml")
    let fromFile = loaded(uncommented(text))
    assert fromFile.defaultMonitorSettings.barSettings.fonts.len == 2
    let builtIn = loaded ""
    assert fromFile.windowSettings == builtIn.windowSettings
    assert fromFile.scratchpadSettings == builtIn.scratchpadSettings
    let a = fromFile.defaultMonitorSettings
    let b = builtIn.defaultMonitorSettings
    assert a.barSettings == b.barSettings
    assert a.layoutSettings == b.layoutSettings
    assert a.tagSettings.len == b.tagSettings.len
    for id, setting in a.tagSettings.pairs:
      assert setting[] == b.tagSettings[id][]
    assert (fromFile.loggingEnabled, fromFile.trayEnabled, fromFile.trayMonitor,
      fromFile.trayIconTheme, fromFile.lockCommand, fromFile.hotkeyOverlayAtStartup,
      fromFile.reverseTagScrolling, fromFile.focusFollowsMouse) == (builtIn.loggingEnabled, builtIn.trayEnabled,
      builtIn.trayMonitor, builtIn.trayIconTheme, builtIn.lockCommand,
      builtIn.hotkeyOverlayAtStartup, builtIn.reverseTagScrolling, builtIn.focusFollowsMouse)

  it "ignores settings and controls that were removed":
    let config = loaded """
    [settings]
    borderColorUrgent = "#ff5555"
    barUrgentColor = "#ff5555"
    barHeight = 25

    [controls.jumpToUrgentWindow]
    keys = [ "u" ]
    modifiers = [ "super" ]

    [controls.focusNext]
    keys = [ "j" ]
    modifiers = [ "super" ]
    """
    assert config.defaultMonitorSettings.barSettings.height == 25
    assert config.keyComboTable.len == 1

  it "warns about and skips negative sizes":
    let config = loaded """
    [settings]
    gapSize = -5
    barHeight = -1
    borderWidth = -2
    """
    assert config.defaultMonitorSettings.layoutSettings.gapSize == 12
    assert config.defaultMonitorSettings.barSettings.height == 20
    assert config.windowSettings.borderWidth == 1

  it "gives each clickRegion its own command":
    let dir = getTempDir() / "nimdow-wl-test-regions"
    removeDir(dir)
    createDir(dir)
    defer: removeDir(dir)
    let config = loaded("""
    [[startProcess]]
    command = "touch DIR/one"
    clickRegion = 1

    [[startProcess]]
    command = "touch DIR/two"
    clickRegion = 2
    """.replace("DIR", dir))
    assert config.regionClickActionTable.len == 2
    config.regionClickActionTable[1](0, 0, (0, 0), (0, 0), 1)
    for _ in 0 ..< 100:
      if fileExists(dir / "one"): break
      sleep 20
    sleep 100
    assert fileExists(dir / "one")
    assert not fileExists(dir / "two")

  it "falls back to the embedded default config when the file does not parse":
    let path = getTempDir() / "nimdow-wl-test-broken.toml"
    writeFile(path, "[settings\nthis is = = not toml")
    defer: removeFile(path)
    let saved = configLoc
    defer: configLoc = saved
    configLoc = path
    let table = loadConfigFile()
    assert table.hasKey("keys")
    assert table.hasKey("settings")
    var raised = false
    try:
      discard loadConfigFile(strict = true)
    except Exception:
      raised = true
    assert raised

  it "falls back to the embedded default config when the file is missing":
    let saved = configLoc
    defer: configLoc = saved
    configLoc = getTempDir() / "nimdow-wl-test-does-not-exist.toml"
    assert loadConfigFile().hasKey("keys")

  it "binds keys from the embedded default config":
    let config = newConfig()
    config.configureAction("killclient", noop)
    let saved = configLoc
    defer: configLoc = saved
    configLoc = getTempDir() / "nimdow-wl-test-does-not-exist.toml"
    config.load(loadConfigFile())
    assert config.keyComboTable.len > 0

describe "Config settings":

  it "falls back to the foreground color for the has-windows color":
    var config = loaded """
    [settings]
    barForegroundColor = "ff0000"
    """
    assert config.defaultMonitorSettings.barSettings.fgColor == 0xff0000
    assert config.defaultMonitorSettings.barSettings.hasWindowsColor == 0xff0000
    config = loaded """
    [settings]
    barForegroundColor = "ff0000"
    barHasWindowsColor = "00ff00"
    """
    assert config.defaultMonitorSettings.barSettings.hasWindowsColor == 0x00ff00
    config = loaded "[settings]\n"
    assert config.defaultMonitorSettings.barSettings.hasWindowsColor == 0xf8f8f2

  it "derives the menu border color from the selection color only when it is not set":
    var config = loaded """
    [settings]
    barSelectionColor = "112233"
    """
    assert config.defaultMonitorSettings.barSettings.menuBorderColor == 0x112233
    config = loaded """
    [settings]
    barSelectionColor = "112233"
    menuBorderColor = "445566"
    """
    assert config.defaultMonitorSettings.barSettings.menuBorderColor == 0x445566

  it "parses only six-digit hex colors":
    assert parseHex("ff8000") == some(0xff8000)
    assert parseHex("#ff8000") == some(0xff8000)
    assert parseHex("0xFF8000") == some(0xff8000)
    assert parseHex(" #00ff00 ") == some(0x00ff00)
    for bad in ["", "#", "#fff", "fff", "12345", "1234567", "#1234567", "0x", "gg0000", "#-00000", "0x0x0000"]:
      assert parseHex(bad).isNone, bad

  it "keeps the default for a malformed hex color":
    let config = loaded """
    [settings]
    barBackgroundColor = "#fff"
    barForegroundColor = ""
    borderColorFocused = "1234567"
    """
    assert config.defaultMonitorSettings.barSettings.bgColor == 0x282a36
    assert config.defaultMonitorSettings.barSettings.fgColor == 0xf8f8f2
    assert config.windowSettings.borderColorFocused == (0x50fa7b or (0xff shl 24))

  it "clamps huge numeric settings":
    let config = loaded """
    [settings]
    gapSize = 5000
    outerGap = 1001
    resizeStep = 99999
    borderWidth = 100000
    barHeight = 100000
    floatingStep = 2000
    menuWidthMin = 5000
    scratchpadWidth = 1000000
    trayMonitor = 1000
    """
    let monitor = config.defaultMonitorSettings
    assert monitor.layoutSettings.gapSize == 1000
    assert monitor.layoutSettings.outerGap == 1000
    assert monitor.layoutSettings.resizeStep == 1000
    assert config.windowSettings.borderWidth == 1000
    assert monitor.barSettings.height == 500
    assert config.windowSettings.floatingStep == 1000
    assert monitor.barSettings.menuWidthMin == 1000
    assert config.scratchpadSettings.width == 10000
    assert config.trayMonitor == 64

  it "ignores monitor tables whose id is not a canonical positive integer":
    let config = loaded """
    [settings]

    [monitors.0.tags.2]
    displayString = "zero"

    [monitors.01.tags.2]
    displayString = "padded"

    [monitors.-1.tags.2]
    displayString = "negative"

    [monitors.2.tags.2]
    displayString = "two"
    """
    assert config.monitorSettings.len == 1
    assert config.monitorSettings.hasKey(2)

  it "takes monitor settings by output name, then by number, then the defaults":
    let config = loaded """
    [settings]

    [monitors.2.tags.2]
    displayString = "two"

    [monitors.DP-1.tags.2]
    displayString = "named"
    """
    proc tag2(id: int, name: string): string =
      config.settingsFor(id, name).tagSettings[2].displayString
    assert config.monitorSettings.len == 1
    assert tag2(2, "DP-1") == "named"
    assert tag2(2, "HDMI-A-1") == "two"
    assert tag2(1, "") == "2"

  it "repeats the adjusting controls, unless told otherwise":
    let config = newConfig()
    for command in [wmcMoveFloatingLeft, wmcMoveFloatingRight, wmcFocusNext, wmcGoToTag]:
      config.configureAction($command, noop)
    config.load parseConfig """
    [controls.moveFloatingLeft]
    keys = [ "a" ]

    [controls.moveFloatingRight]
    keys = [ "b" ]
    repeat = false

    [controls.focusNext]
    keys = [ "c" ]
    repeat = true

    [controls.goToTag]
    keys = [ "d" ]

    [[startProcess]]
    command = "true"
    keys = [ "e" ]

    [[startProcess]]
    command = "true"
    keys = [ "f" ]
    repeat = true
    """
    for (key, repeat) in {"a": true, "b": false, "c": true, "d": false, "e": false, "f": true}:
      assert config.bindings[(key, 0'u32)].repeat == repeat, key

  it "accepts click region 0 and does not bind an entry with a bad region":
    let config = loaded """
    [[startProcess]]
    command = "true"
    clickRegion = 0

    [[startProcess]]
    command = "true"
    clickRegion = -1
    keys = [ "x" ]
    """
    assert config.regionClickActionTable.len == 1
    assert config.regionClickActionTable.hasKey(0)
    assert config.keyComboTable.len == 0

  it "reports the problems it finds":
    let problems = collectProblems:
      discard loaded """
      [input.keyboard]
      layuot = "us"

      [settings]
      barHeight = "x"
      """
    assert problems.len == 2, $problems
    assert problems.anyIt("layuot" in it)
    let none = collectProblems:
      discard loaded ""
    assert none.len == 0

  it "does not let a startProcess command replace the control of the same name":
    var killed = 0
    let config = newConfig()
    config.configureAction("reloadconfig", proc(keyCombo: KeyCombo) = inc killed)
    config.load(parseConfig """
    [controls.reloadConfig]
    keys = [ "q" ]
    modifiers = [ "super" ]

    [[startProcess]]
    command = "reloadconfig"
    keys = [ "w" ]
    modifiers = [ "super" ]
    """)
    assert config.keyComboTable.len == 2
    config.actionIdentifierTable["reloadconfig"](("q", 0'u32))
    assert killed == 1
    assert config.actionIdentifierTable.hasKey("exec:reloadconfig")
    assert config.keyComboTable[("w", ModifierTable["super"])] ==
      config.actionIdentifierTable["exec:reloadconfig"]

  it "accepts colors with a leading #":
    let config = loaded """
    [settings]
    barBackgroundColor = "#102030"
    """
    assert config.defaultMonitorSettings.barSettings.bgColor == 0x102030

  it "keeps the defaults for bad values":
    let config = loaded """
    [settings]
    barBackgroundColor = "nothex"
    barForegroundColor = 5
    barHeight = "tall"
    barTransparency = "x"
    barShowIndicator = "yes"
    windowTitlePosition = "middle"
    barFonts = [ 1, 2 ]
    gapSize = "big"
    resizeStep = 0
    """
    let bar = config.defaultMonitorSettings.barSettings
    assert bar.bgColor == 0x282a36
    assert bar.fgColor == 0xf8f8f2
    assert bar.height == 20
    assert bar.transparency == 255
    assert not bar.showIndicator
    assert bar.fonts.len == 2
    assert config.defaultMonitorSettings.layoutSettings.gapSize == 12
    assert config.defaultMonitorSettings.layoutSettings.resizeStep == 10

  it "applies good values next to bad ones":
    let config = loaded """
    [settings]
    barHeight = 30
    gapSize = "big"
    outerGap = 4
    trayIconTheme = "Papirus"
    """
    assert config.defaultMonitorSettings.barSettings.height == 30
    assert config.defaultMonitorSettings.layoutSettings.outerGap == 4
    assert config.trayIconTheme == "Papirus"

  it "reads the bar layout settings and keeps the defaults for bad values":
    var bar = loaded("[settings]\n").defaultMonitorSettings.barSettings
    assert bar.enabled
    assert bar.position == bpTop
    assert bar.menuCommand == "" and bar.menuLabel == "Menu"
    assert not bar.windowList and bar.windowButtonWidth == 180
    assert bar.layoutMasterLabel == "[]=" and bar.layoutScrollingLabel == "|||"
    assert bar.buttonColor == -1 and bar.activeColor == -1
    assert not bar.globalMenu
    bar = loaded("""
    [settings]
    barEnabled = false
    barPosition = "bottom"
    barMenuCommand = "wofi --show drun"
    barMenuIcon = "/usr/share/icons/menu.png"
    barMenuLabel = "Apps"
    barWindowList = true
    barWindowButtonWidth = 150
    barLayoutMasterLabel = ""
    barLayoutScrollingLabel = "scroll"
    barButtonColor = "#e5e8ec"
    barActiveColor = "#e2f3f1"
    barGlobalMenu = true
    """).defaultMonitorSettings.barSettings
    assert not bar.enabled
    assert bar.position == bpBottom
    assert bar.menuCommand == "wofi --show drun"
    assert bar.menuIcon == "/usr/share/icons/menu.png" and bar.menuLabel == "Apps"
    assert bar.windowList and bar.windowButtonWidth == 150
    assert bar.layoutMasterLabel == "" and bar.layoutScrollingLabel == "scroll"
    assert bar.buttonColor == 0xe5e8ec and bar.activeColor == 0xe2f3f1
    assert bar.globalMenu
    bar = loaded("""
    [settings]
    barEnabled = "no"
    barPosition = "left"
    barWindowList = "yes"
    barWindowButtonWidth = 0
    barButtonColor = "grey"
    """).defaultMonitorSettings.barSettings
    assert bar.enabled
    assert bar.position == bpTop
    assert not bar.windowList and bar.windowButtonWidth == 180
    assert bar.buttonColor == -1

  it "reads the floating settings and keeps the defaults for bad values":
    var config = loaded "[settings]\n"
    assert (config.windowSettings.floatingWidth, config.windowSettings.floatingHeight,
      config.windowSettings.floatingStep) == (50, 50, 40)
    config = loaded """
    [settings]
    floatingWidth = 70
    floatingHeight = 300
    floatingStep = 25
    """
    assert (config.windowSettings.floatingWidth, config.windowSettings.floatingHeight,
      config.windowSettings.floatingStep) == (70, 100, 25)
    config = loaded """
    [settings]
    floatingWidth = 0
    floatingHeight = "tall"
    floatingStep = 0
    """
    assert (config.windowSettings.floatingWidth, config.windowSettings.floatingHeight,
      config.windowSettings.floatingStep) == (50, 50, 40)

  it "survives an unknown modKey":
    var config = loaded """
    [settings]
    modKey = "Hyper"
    """
    assert config.windowSettings.modKey == ModifierTable["super"].int
    config = loaded """
    [settings]
    modKey = "Alt"
    """
    assert config.windowSettings.modKey == ModifierTable["alt"].int

  it "applies monitor tag settings and skips out-of-range tags":
    let config = loaded """
    [settings]

    [monitors.1.tags.2]
    displayString = "two"

    [monitors.1.tags.99]
    displayString = "nope"
    """
    assert config.monitorSettings[1].tagSettings[2].displayString == "two"
    assert config.defaultMonitorSettings.tagSettings[2].displayString == "2"

describe "Config lookup and first-run copy":

  proc tempRoot(name: string): string =
    result = getTempDir() / ("nimdow-wl-test-" & name & "-" & $getCurrentProcessId())
    removeDir(result)
    createDir(result)

  it "finds the first system config in XDG_CONFIG_DIRS":
    let root = tempRoot("sys")
    defer: removeDir(root)
    createDir(root / "b" / "nimdow-wl")
    writeFile(root / "b" / "nimdow-wl" / "config.toml", "# b")
    createDir(root / "c" / "nimdow-wl")
    writeFile(root / "c" / "nimdow-wl" / "config.toml", "# c")
    assert findSystemConfig(root / "a:" & root / "b:" & root / "c") == root / "b" / "nimdow-wl" / "config.toml"
    assert findSystemConfig(root / "a") == ""

  it "copies the system config to the user path and creates directories":
    let root = tempRoot("copy")
    defer: removeDir(root)
    let source = root / "sys.toml"
    writeFile(source, "# system")
    let user = root / "home" / "nimdow-wl" / "config.toml"
    assert seedUserConfig(user, source) == user
    assert readFile(user) == "# system"

  it "writes the embedded default when there is no source":
    let root = tempRoot("embedded")
    defer: removeDir(root)
    let user = root / "nimdow-wl" / "config.toml"
    assert seedUserConfig(user, "", "# embedded") == user
    assert readFile(user) == "# embedded"

  it "never overwrites an existing user config":
    let root = tempRoot("keep")
    defer: removeDir(root)
    let source = root / "sys.toml"
    writeFile(source, "# system")
    let user = root / "config.toml"
    writeFile(user, "# mine")
    assert seedUserConfig(user, source) == user
    assert readFile(user) == "# mine"

  it "keeps using the source when the copy fails":
    let root = tempRoot("fail")
    defer: removeDir(root)
    let source = root / "sys.toml"
    writeFile(source, "# system")
    writeFile(root / "file", "")  # a file where a directory is needed
    assert seedUserConfig(root / "file" / "nimdow-wl" / "config.toml", source) == source
    assert seedUserConfig(root / "file" / "nimdow-wl" / "config.toml", "") == ""

  it "findConfigPath seeds XDG_CONFIG_HOME from XDG_CONFIG_DIRS":
    let root = tempRoot("find")
    defer: removeDir(root)
    createDir(root / "etc" / "nimdow-wl")
    writeFile(root / "etc" / "nimdow-wl" / "config.toml", "# etc")
    let savedHome = getEnv("XDG_CONFIG_HOME")
    let savedDirs = getEnv("XDG_CONFIG_DIRS")
    defer:
      putEnv("XDG_CONFIG_HOME", savedHome)
      putEnv("XDG_CONFIG_DIRS", savedDirs)
      if savedHome.len == 0: delEnv("XDG_CONFIG_HOME")
      if savedDirs.len == 0: delEnv("XDG_CONFIG_DIRS")
    putEnv("XDG_CONFIG_HOME", root / "home")
    putEnv("XDG_CONFIG_DIRS", root / "etc")
    let expected = root / "home" / "nimdow-wl" / "config.toml"
    assert findConfigPath() == expected
    assert readFile(expected) == "# etc"

describe "Input settings":

  it "leaves everything unset without an [input] section":
    let input = loaded("").input
    assert input.keyboard.layout.isNone and input.keyboard.repeatRate.isNone
    assert input.touchpad.tap.isNone and input.mouse.accelSpeed.isNone

  it "parses every key":
    let input = loaded("""
    [input.keyboard]
    layout = "us,de"
    variant = ""
    options = "caps:escape"
    model = "pc105"
    repeatRate = 30
    repeatDelay = 300
    numlock = true

    [input.touchpad]
    tap = true
    naturalScroll = true
    disableWhileTyping = false
    accelSpeed = 0.5
    accelProfile = "Flat"
    clickMethod = "buttonareas"
    scrollMethod = "edge"

    [input.mouse]
    naturalScroll = false
    accelSpeed = -1
    accelProfile = "adaptive"
    leftHanded = true
    """).input
    assert input.keyboard.layout == some("us,de")
    assert input.keyboard.variant == some("")
    assert input.keyboard.options == some("caps:escape")
    assert input.keyboard.model == some("pc105")
    assert input.keyboard.repeatRate == some(30)
    assert input.keyboard.repeatDelay == some(300)
    assert input.keyboard.numlock == some(true)
    assert input.touchpad.tap == some(true)
    assert input.touchpad.naturalScroll == some(true)
    assert input.touchpad.disableWhileTyping == some(false)
    assert input.touchpad.accelSpeed == some(0.5)
    assert input.touchpad.accelProfile == some(apFlat)
    assert input.touchpad.clickMethod == some(cmButtonAreas)
    assert input.touchpad.scrollMethod == some(smEdge)
    assert input.mouse.naturalScroll == some(false)
    assert input.mouse.accelSpeed == some(-1.0)
    assert input.mouse.accelProfile == some(apAdaptive)
    assert input.mouse.leftHanded == some(true)

  it "ignores invalid values and keeps the valid ones":
    let input = loaded("""
    [input.keyboard]
    layout = 5
    repeatRate = -1
    repeatDelay = "slow"
    numlock = "yes"
    model = "pc105"

    [input.touchpad]
    tap = 1
    accelSpeed = 2.0
    accelProfile = "custom"
    clickMethod = "palm"
    scrollMethod = 3
    naturalScroll = true

    [input.mouse]
    accelSpeed = "fast"
    accelProfile = true
    """).input
    assert input.keyboard.layout.isNone and input.keyboard.repeatRate.isNone
    assert input.keyboard.repeatDelay.isNone and input.keyboard.numlock.isNone
    assert input.keyboard.model == some("pc105")
    assert input.touchpad.tap.isNone and input.touchpad.accelSpeed.isNone
    assert input.touchpad.accelProfile.isNone and input.touchpad.clickMethod.isNone
    assert input.touchpad.scrollMethod.isNone
    assert input.touchpad.naturalScroll == some(true)
    assert input.mouse.accelSpeed.isNone and input.mouse.accelProfile.isNone

  it "rejects NaN and extreme repeat values":
    let config = loaded """
    [input.keyboard]
    repeatRate = 2000000000
    repeatDelay = 600
    [input.mouse]
    accelSpeed = nan
    """
    assert config.input.keyboard.repeatRate.get(0) <= 1000
    assert config.input.keyboard.repeatDelay == some(600)
    assert config.input.mouse.accelSpeed.isNone

  it "ignores keys of the other device kind and non-table sections":
    let input = loaded("""
    [input]
    keyboard = 1

    [input.touchpad]
    leftHanded = true

    [input.mouse]
    tap = true
    clickMethod = "clickfinger"
    """).input
    assert input.keyboard.layout.isNone
    assert input.touchpad.leftHanded.isNone
    assert input.mouse.tap.isNone and input.mouse.clickMethod.isNone

  it "reloading drops the settings that were removed":
    let config = loaded("[input.touchpad]\ntap = true")
    assert config.input.touchpad.tap == some(true)
    config.load(parseConfig(""))
    assert config.input.touchpad.tap.isNone

describe "Status command config":

  it "is not set by default, so --status scripts are not replaced":
    assert loaded("").statusCommand == ""

  it "reads the command and reports unknown keys":
    var config: Config
    let problems = collectProblems:
      config = loaded """
      [status]
      command = "i3status"
      comand = "x"
      """
    assert config.statusCommand == "i3status"
    assert problems.anyIt("comand" in it)

  it "shows a clock with the embedded default config":
    assert loaded(embeddedDefaultConfig).statusCommand.len > 0

describe "Screen lock config":

  it "defaults lockCommand and reads it from [settings]":
    assert newConfig().lockCommand == "swaylock -f -c 282828"
    let config = loaded """
    [settings]
    lockCommand = "gtklock"
    """
    assert config.lockCommand == "gtklock"

  it "marks only the startProcess entries with whileLocked = true":
    let config = loaded """
    [[startProcess]]
    command = "a"
    keys = [ "F1" ]
    modifiers = []
    whileLocked = true

    [[startProcess]]
    command = "b"
    keys = [ "F2" ]
    modifiers = []
    whileLocked = false

    [[startProcess]]
    command = "c"
    keys = [ "F3" ]
    modifiers = []
    """
    assert config.keyComboTable.len == 3
    assert config.whileLockedCombos == [("F1", 0'u32)].toHashSet

  it "registers the lockSession control":
    let config = newConfig()
    config.configureAction($wmcLockSession, noop)
    config.load(parseConfig """
    [controls.lockSession]
    keys = [ "Escape" ]
    modifiers = [ "super" ]
    """)
    assert config.keyComboTable.hasKey(("Escape", ModifierTable["super"]))

describe "Desktop package config":

  it "shows every option of config.default.toml":
    # Users get a copy of this file, and find out from it what can be set.
    let text = readFile(currentSourcePath().parentDir / ".." / ".." / ".." / "packaging" / "desktop" / "config.toml")
    var missing: seq[string]
    for line in embeddedDefaultConfig.splitLines:
      let content = line.strip(chars = {'#', ' '})
      var name = content.split(" = ")[0]
      if not name.startsWith('"'):
        name = name.split('.')[^1] # Tag settings: for any tag.
      if " = " in content and ' ' notin name and name != "\"super+p\"" and name & " = " notin text:
        missing.add name
    assert missing.len == 0, $missing

  it "parses and wires the desktop programs":
    let text = readFile(currentSourcePath().parentDir / ".." / ".." / ".." / "packaging" / "desktop" / "config.toml")
    let table = parseConfig(text)
    let config = newConfig()
    for command in WMCommand:
      config.configureAction($command, noop)
    assert (collectProblems config.load(table)).len == 0
    assert config.combo("super", "q") == "destroyselectedwindow"
    assert config.combo("super", "Return") == "kitty" and config.combo("super", "j") == "focusnext"
    for region in [1, 2, 4, 7]:
      assert config.regionClickActionTable.hasKey(region), $region
    assert config.input.touchpad.tap == some(true)
    assert config.input.keyboard.layout.isNone and config.input.mouse.accelSpeed.isNone
    assert config.defaultMonitorSettings.barSettings.fonts[0] == "MesloLGS Nerd Font:size=12:antialias=true"
    assert config.defaultMonitorSettings.barSettings.height == 30
    assert config.statusCommand == "nimdow-wl-status --stdout"
    let autostart = table["autostart"]["exec"].arrayVal
    var cmds: seq[string]
    for c in autostart: cmds.add c.stringVal
    assert cmds == @["swaybg -i /usr/share/backgrounds/nimdow-wl/reverie.jpg -m fill -c '#282828'", "mako",
      "/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1",
      "swayidle -w timeout 600 'swaylock -f -c 282828' timeout 900 'systemctl suspend' before-sleep 'swaylock -f -c 282828'"]
    for key in ["XF86AudioRaiseVolume", "XF86AudioLowerVolume", "XF86AudioMute", "XF86AudioMicMute",
                "XF86MonBrightnessUp", "XF86MonBrightnessDown", "Print"]:
      assert config.keyComboTable.hasKey((key, 0'u32)), key
    for key in ["XF86AudioMute", "XF86MonBrightnessUp"]:
      assert (key, 0'u32) in config.whileLockedCombos, key
    assert ("Print", 0'u32) notin config.whileLockedCombos
    assert config.keyComboTable.hasKey(("Escape", ModifierTable["super"]))
    assert config.lockCommand == "swaylock -f -c 282828"

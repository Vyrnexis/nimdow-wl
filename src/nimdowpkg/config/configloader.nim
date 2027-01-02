import
  os,
  options,
  parsetoml,
  sets,
  strutils,
  tables

import
  apprules,
  defaultkeys,
  tagsettings,
  tomlutil,
  ../wm/area,
  keys,
  ../sys/spawn,
  ../sys/logger,
  ../wm/commands

export options
export tomlutil.parseHex

const embeddedDefaultConfig* = staticRead("../../../config.default.toml")
  ## Last-resort copy of config.default.toml, used when no config file can be read.

const processActionPrefix = "exec:"
  ## Keys the startProcess actions in `Config.actionIdentifierTable`, so a command
  ## equal to a control name cannot replace the built-in action.

var
  configLoc*: string
  ## The text of the config file as read last (see configwatch.nim).
  loadedText*: string

proc userConfigPath*(): string =
  getConfigDir() / "nimdow-wl" / "config.toml"

const defaultConfigDirs =
  # Ports and packages install below /usr/local on FreeBSD.
  when defined(freebsd): "/usr/local/etc/xdg:/etc/xdg" else: "/etc/xdg"

proc findSystemConfig*(xdgConfigDirs = getEnv("XDG_CONFIG_DIRS")): string =
  ## First `nimdow-wl/config.toml` in $XDG_CONFIG_DIRS (default /etc/xdg), or "".
  let dirs = if xdgConfigDirs.len == 0: defaultConfigDirs else: xdgConfigDirs
  for dir in dirs.split(':'):
    if dir.len == 0:
      continue
    let path = dir / "nimdow-wl" / "config.toml"
    if fileExists(path):
      return path

proc seedUserConfig*(userPath, sourcePath: string, embeddedText = embeddedDefaultConfig): string =
  ## Copies `sourcePath` (or the embedded default when empty) to `userPath` if that
  ## does not exist yet; an existing file is never overwritten. Returns the path to
  ## load: `userPath` on success, else `sourcePath` ("" means the embedded default).
  if fileExists(userPath):
    return userPath
  try:
    createDir(parentDir(userPath))
    let text = if sourcePath.len > 0: readFile(sourcePath) else: embeddedText
    writeFile(userPath, text)
    log "created " & userPath & " from " &
      (if sourcePath.len > 0: sourcePath else: "the built-in default config"), lvlInfo
    return userPath
  except Exception:
    log "could not create " & userPath & ": " & getCurrentExceptionMsg(), lvlWarn
    return sourcePath

proc existingConfigPath*(): string =
  ## As `findConfigPath`, but nothing is copied ("" : the built-in default).
  if fileExists(userConfigPath()): userConfigPath() else: findSystemConfig()

proc findConfigPath*(): string =
  ## User config, else the system one ($XDG_CONFIG_DIRS), else the embedded default
  ## (""). Without a user config, one is created from the chosen source.
  let user = userConfigPath()
  if fileExists(user):
    return user
  seedUserConfig(user, findSystemConfig())

type WindowTitlePosition* = enum
  wtpLeft, wtpCenter

type BarPosition* = enum
  bpTop, bpBottom

type
  AccelProfile* = enum
    apAdaptive = "adaptive", apFlat = "flat"
  ClickMethod* = enum
    cmClickfinger = "clickfinger", cmButtonAreas = "buttonareas"
  ScrollMethod* = enum
    smTwoFinger = "twofinger", smEdge = "edge", smNone = "none"

  ## Every field is optional: unset means "leave the default".
  KeyboardSettings* = object
    layout*, variant*, options*, model*: Option[string]
    repeatRate*, repeatDelay*: Option[int]
    numlock*: Option[bool]
  ## The settings of touchpads and mice; the keys of the other kind stay unset.
  PointerSettings* = object
    tap*, naturalScroll*, disableWhileTyping*, leftHanded*: Option[bool]
    accelSpeed*: Option[float]
    accelProfile*: Option[AccelProfile]
    clickMethod*: Option[ClickMethod]
    scrollMethod*: Option[ScrollMethod]
  InputSettings* = object
    keyboard*: KeyboardSettings
    touchpad*, mouse*: PointerSettings

type
  KeyCombo* = tuple[key: string, modifiers: uint32]
    ## `key` is an xkbcommon key name ("Return", "i", "1", ...). For tag actions it
    ## doubles as the argument (the tag number); IPC passes the argument as `key`.
  Action* = proc(keyCombo: KeyCombo): void
  RegionClickAction* = proc(idx: int, width: int, regionCord: Point[int], clickCord: Point[int], button: int): void

  WindowSettings* = object
    borderColorUnfocused*: int
    borderColorFocused*: int
    borderWidth*: uint
    modKey*: int
    ## Size (percent of the usable area) of a tiled window made floating.
    floatingWidth*, floatingHeight*: int
    ## Pixels per keyboard move/resize of a floating window.
    floatingStep*: int
  BarSettings* = object
    height*: uint
    windowTitlePosition*: WindowTitlePosition
    fonts*: seq[string]
    showIndicator*: bool
    # Hex values
    fgColor*, bgColor*, selectionColor*, hasWindowsColor*: int
    transparency*: uint8
    ## Tray icon size is the bar height minus twice the padding.
    trayIconPadding*, trayIconSpacing*: uint
    ## Space on each side of a tag label in the bar.
    tagPadding*: uint
    ## Tray context menus: border color (hex) and minimum width.
    menuBorderColor*: int
    menuWidthMin*: uint
    ## Off: no bar, no tray and no `[status]` command, e.g. to use another bar.
    enabled*: bool
    ## The screen edge the bar is on.
    position*: BarPosition
    ## A button at the bar's left that runs `menuCommand` (none when empty),
    ## showing the PNG `menuIcon` (or `menuLabel` when there is no icon).
    menuCommand*, menuIcon*, menuLabel*: string
    ## The windows of the shown tags as buttons, instead of the focused
    ## window's title; clicking one focuses it. Each at most `windowButtonWidth`.
    windowList*: bool
    windowButtonWidth*: uint
    ## What stands for the layout of the viewed tag, after the tags (empty: nothing).
    layoutMasterLabel*, layoutScrollingLabel*: string
    ## Rounded backgrounds (hex, -1: none): `buttonColor` behind the menu button
    ## and the window buttons, `activeColor` behind the selected tags and the
    ## focused window's button.
    buttonColor*, activeColor*: int
    ## The focused window's menus after the tags, as registered with the
    ## AppMenu registrar (a global menu). Needs the tray (D-Bus).
    globalMenu*: bool
  ScratchpadSettings* = object
    width*: int
    height*: int
  LayoutSettings* = object
    gapSize*: uint
    outerGap*: uint
    resizeStep*: uint
    ## Of the scrolling layout: the widths (percent) `cycleColumnWidth` goes
    ## through, and the time in ms a movement takes.
    columnWidthPresets*: seq[int]
    centerFocusedColumn*: bool
    animationDuration*: int
  MonitorSettings* = object
    tagSettings*: TagSettings
    barSettings*: BarSettings
    layoutSettings*: LayoutSettings

  ## What a key combo runs, for the hotkey overlay: a control (`name` is its
  ## lowercase name) or a startProcess entry (`name` is its command).
  Binding* = object
    name*: string
    isProcess*: bool
    ## Of a control ("goToTag 1"); "" if it is the key itself.
    argument*: string
    description*: string
    ## Runs again and again while the key is held.
    repeat*: bool

  ## Where a binding is from. A later source replaces the bindings of an earlier
  ## one; the same key twice in one source is reported.
  KeySource = enum
    ksDefault, ksTables, ksKeys

  MonitorID* = int
  KeyIdentity = tuple[keysym: uint32, modifiers: uint32]
  Config* = ref object
    actionIdentifierTable*: Table[string, Action]
    keyComboTable*: Table[KeyCombo, Action]
    ## What each combo of `keyComboTable` is bound to, in config order.
    bindings*: OrderedTable[KeyCombo, Binding]
    ## The combos (of `keyComboTable`) that stay bound while the session is locked.
    whileLockedCombos*: HashSet[KeyCombo]
    keyIndex: Table[KeyIdentity, KeyCombo]
      ## One canonical KeyCombo per keysym + modifiers, so "r" and "R" share a binding.
    keySources: Table[KeyIdentity, KeySource]
    regionClickActionTable*: Table[int, RegionClickAction]
    windowSettings*: WindowSettings
    scratchpadSettings*: ScratchpadSettings
    loggingEnabled*: bool
    reverseTagScrolling*: bool
    ## Moving the pointer onto a window focuses it.
    focusFollowsMouse*: bool
    trayEnabled*: bool
    ## 1-based index of the monitor (in screen order) whose bar shows the tray; 0 follows the selected monitor.
    trayMonitor*: int
    trayIconTheme*: string
    lockCommand*: string
    ## Prints the status text ([status] command); empty: none.
    statusCommand*: string
    hotkeyOverlayAtStartup*: bool
    defaultMonitorSettings*: MonitorSettings
    # Specific monitor settings, by number and by output name ("DP-1"); see `settingsFor`.
    monitorSettings*: Table[MonitorID, MonitorSettings]
    namedMonitorSettings*: Table[string, MonitorSettings]
    appRules*: seq[AppRule]
    input*: InputSettings

const
  maxPixels = 1000
    ## Upper bound of gaps, borders, paddings and steps; larger values only break the layout.
  maxBarHeight = 500
  maxMonitors = 64
  maxScratchpad = 10000
  maxRepeatRate = 1000
  maxRepeatDelay = 60_000
  knownSections = ["appRule", "startProcess", "autostart", "status", "settings", "input",
    "keys", "controls", "monitors"]
  knownSettings* = ["borderWidth", "borderColorUnfocused", "borderColorFocused", "gapSize",
    "outerGap", "resizeStep", "columnWidthPresets", "centerFocusedColumn", "animationDuration",
    "floatingWidth", "floatingHeight", "floatingStep",
    "scratchpadWidth", "scratchpadHeight", "focusFollowsMouse", "modKey",
    "reverseTagScrolling", "barEnabled", "barHeight", "barFonts", "barForegroundColor",
    "barBackgroundColor", "barTransparency", "barSelectionColor", "barHasWindowsColor",
    "barShowIndicator", "barTagPadding", "windowTitlePosition", "barPosition", "barMenuCommand",
    "barMenuIcon", "barMenuLabel", "barWindowList", "barGlobalMenu", "barWindowButtonWidth",
    "barButtonColor",
    "barActiveColor", "barLayoutMasterLabel", "barLayoutScrollingLabel", "trayEnabled", "trayMonitor",
    "trayIconPadding", "trayIconSpacing", "trayIconTheme", "menuBorderColor", "menuWidthMin",
    "lockCommand", "hotkeyOverlayAtStartup", "loggingEnabled"]
  ## Controls that repeat while their key is held (unless `repeat = false`).
  repeatingControls = {
    wmcIncreaseMasterWidth, wmcDecreaseMasterWidth, wmcMoveFloatingLeft, wmcMoveFloatingDown,
    wmcMoveFloatingUp, wmcMoveFloatingRight, wmcResizeFloatingNarrower,
    wmcResizeFloatingTaller, wmcResizeFloatingShorter, wmcResizeFloatingWider,
    wmcFocusLeft, wmcFocusRight
  }

proc removeTransparencyFromHexColor(color: int): int =
  return color or (0xff shl 24)

proc defaultMonitorSettings(): MonitorSettings =
  ## Must equal what config.default.toml sets (a unit test checks this).
  ## `menuBorderColor` and `hasWindowsColor` are the toml's values: the loader
  ## derives them from other colors only when `[settings]` leaves them unset.
  result.barSettings = BarSettings(
    enabled: true,
    height: 20,
    windowTitlePosition: wtpCenter,
    fonts: @[
      "monospace:size=10:antialias=true",
      "NotoColorEmoji:size=10:antialias=true"
    ],
    showIndicator: false,
    fgColor: 0xf8f8f2,
    bgColor: 0x282a36,
    selectionColor: 0x50fa7b,
    hasWindowsColor: 0xf5e0dc,
    transparency: 255,
    trayIconPadding: 2,
    trayIconSpacing: 4,
    tagPadding: 8,
    menuBorderColor: 0x50fa7b,
    menuWidthMin: 150,
    position: bpTop,
    menuLabel: "Menu",
    windowButtonWidth: 180,
    layoutMasterLabel: "[]=",
    layoutScrollingLabel: "|||",
    buttonColor: -1,
    activeColor: -1
  )
  result.layoutSettings = LayoutSettings(
    gapSize: 12,
    outerGap: 0,
    resizeStep: 10,
    columnWidthPresets: @[33, 50, 67],
    animationDuration: 150
  )
  result.tagSettings = createDefaultTagSettings()

proc newConfig*(): Config =
  Config(
    actionIdentifierTable: initTable[string, Action](),
    keyComboTable: initTable[KeyCombo, Action](),
    bindings: initOrderedTable[KeyCombo, Binding](),
    whileLockedCombos: initHashSet[KeyCombo](),
    windowSettings: WindowSettings(
      borderColorUnfocused: removeTransparencyFromHexColor(0x282a36),
      borderColorFocused: removeTransparencyFromHexColor(0x50fa7b),
      borderWidth: 1,
      modKey: ModifierTable["super"].int,
      floatingWidth: 50,
      floatingHeight: 50,
      floatingStep: 40
    ),
    scratchpadSettings: ScratchpadSettings(
      width: 500,
      height: 300,
    ),
    defaultMonitorSettings: defaultMonitorSettings(),
    trayEnabled: true,
    trayMonitor: 1,
    lockCommand: "swaylock -f -c 282828"
  )

proc barEnabled*(this: Config): bool = this.defaultMonitorSettings.barSettings.enabled

proc settingsFor*(this: Config, id: MonitorID, name: string): MonitorSettings =
  ## The settings of a monitor: those for its output name, else for its number,
  ## else the defaults.
  if this.namedMonitorSettings.hasKey(name): this.namedMonitorSettings[name]
  elif this.monitorSettings.hasKey(id): this.monitorSettings[id]
  else: this.defaultMonitorSettings

# Typed accessors for config values (tomlutil): a missing key yields none, a value of
# the wrong type is logged and also yields none, so the caller keeps its default.

proc getEnum[T: enum](table: TomlTableRef, name: string): Option[T] =
  ## A string value naming one of the enum's values (case-insensitive).
  let text = table.getStr(name)
  if text.isNone:
    return
  for value in T:
    if $value == text.get.toLowerAscii:
      return some(value)
  log name & " has an invalid value: \"" & text.get & "\"", lvlWarn

template setIfSome(target: untyped, value: untyped) =
  let opt = value
  if opt.isSome:
    target = opt.get

template guarded(what: string, body: untyped) =
  ## Logs and swallows errors, so one bad config section cannot stop the rest from loading.
  try:
    body
  except Exception:
    log what & ": " & getCurrentExceptionMsg(), lvlError

proc configureAction*(this: Config, actionName: string, actionInvokee: Action) =
  this.actionIdentifierTable[actionName] = actionInvokee

proc registerCombo(
  this: Config, keyCombo: KeyCombo, action: Action, binding: Binding, whileLocked = false,
  source = ksTables
) =
  ## Binds `action` to the combo; an equivalent combo spelled differently is replaced.
  let identity: KeyIdentity = (keyCombo.key.toKeysym(), keyCombo.modifiers)
  var combo = keyCombo
  if this.keyIndex.hasKey(identity):
    combo = this.keyIndex[identity]
    if this.keySources[identity] == source:
      log "Key \"" & keyCombo.key & "\" duplicates \"" & combo.key & "\"; using the later binding", lvlWarn
  else:
    this.keyIndex[identity] = keyCombo
  this.keySources[identity] = source
  this.keyComboTable[combo] = action
  this.bindings[combo] = binding
  if whileLocked:
    this.whileLockedCombos.incl combo
  else:
    this.whileLockedCombos.excl combo

proc unregisterCombo(this: Config, keyCombo: KeyCombo) =
  var combo: KeyCombo
  if this.keyIndex.pop((keyCombo.key.toKeysym(), keyCombo.modifiers), combo):
    this.keyComboTable.del combo
    this.bindings.del combo
    this.whileLockedCombos.excl combo

proc getModifierMask(modifier: TomlValueRef): Option[uint32] =
  if modifier.kind != TomlValueKind.String:
    log "Invalid key configuration: " & repr(modifier) & " is not a string", lvlError
    return
  let name = modifier.stringVal.toLowerAscii()
  if not ModifierTable.hasKey(name):
    log "Invalid key configuration: \"" & modifier.stringVal & "\" is not a valid key modifier", lvlError
    return
  result = some(ModifierTable[name])

proc bitorModifiers(modifiers: openarray[TomlValueRef]): Option[uint32] =
  ## None if any modifier is invalid: a partly parsed combo would bind the wrong keys.
  var mask = 0'u32
  for tomlElement in modifiers:
    let bit = getModifierMask(tomlElement)
    if bit.isNone:
      return
    mask = mask or bit.get
  result = some(mask)

proc getModifiersForAction(configTable: TomlTable): seq[TomlValueRef] =
  if configTable.hasKey("modifiers"):
    let modifiersConfig = configTable["modifiers"]
    if modifiersConfig.kind != TomlValueKind.Array:
      log "Invalid key configuration: " & repr(modifiersConfig) & " is not an array", lvlError
      raise newException(ValueError, "modifiers must be an array of strings")
    return modifiersConfig.arrayVal

proc getKeysForAction(configTable: TomlTable, action: string): seq[string] =
  if not configTable.hasKey("keys"):
    log "\"keys\" not found in config table for action \"" & action & "\"", lvlError
    return
  let tomlKeys = configTable["keys"]
  if tomlKeys.kind != TomlValueKind.Array:
    log "Invalid key config for action: " & action & "\n\"keys\" must be an array of strings", lvlError
    return

  for tomlKey in tomlKeys.arrayVal:
    if tomlKey.kind != TomlValueKind.String:
      log "Invalid key configuration: " & repr(tomlKey) & " is not a string", lvlError
      return
    result.add(tomlKey.stringVal)

proc getKeyCombos(configTable: TomlTable, action: string): seq[KeyCombo] =
  ## Gets the KeyCombos associated with the given `action` from the table.
  let keys = getKeysForAction(configTable, action)
  let modifiers = bitorModifiers(getModifiersForAction(configTable))
  if modifiers.isNone:
    log "Skipping the key bindings of action \"" & action & "\": invalid modifier", lvlError
    return
  for key in keys:
    if key.toKeysym() == NoSymbol:
      log "Unknown key name in config: \"" & key & "\" (action \"" & action & "\")", lvlError
      continue
    result.add((key, modifiers.get))

proc populateControlAction(
  this: Config, binding: Binding, configTable: TomlTable, whileLocked = false
) =
  let
    action = binding.name
    actionKey = if binding.isProcess: processActionPrefix & action else: action
    keyCombos = getKeyCombos(configTable, action)
  for keyCombo in keyCombos:
    if this.actionIdentifierTable.hasKey(actionKey):
      this.registerCombo(keyCombo, this.actionIdentifierTable[actionKey], binding, whileLocked)
    else:
      raise newException(Exception, "Invalid key config action: \"" & action & "\" does not exist")

proc runCommand*(cmd: string) =
  if not spawnShell(cmd):
    log "Failed to start command: " & cmd, lvlWarn

proc getAutostartCommands(configTable: TomlTable): seq[string] =
  if not configTable.hasKey("autostart"):
    return
  let autoStartTable = configTable["autostart"]
  if autoStartTable.kind != TomlValueKind.Table:
    raise newException(Exception,"Invalid autostart table")

  if not autoStartTable.tableVal[].hasKey("exec"):
    raise newException(Exception, "Autostart table does not have exec key")

  let execArray = autoStartTable.tableVal[]["exec"]
  if execArray.kind != TomlValueKind.Array:
    raise newException(Exception, "autostart exec must be an array of strings")
  for cmd in execArray.arrayVal:
    if cmd.kind == TomlValueKind.String:
      result.add(cmd.stringVal)
    else:
      log repr(cmd) & " is not a string", lvlWarn

proc runAutostartCommands*(this: Config, configTable: TomlTable) =
  for cmd in getAutostartCommands(configTable):
    if not spawnSessionProgram(cmd):
      log "Failed to start command: " & cmd, lvlWarn

proc runCommandWithArgs(this: Config, command: string, arguments: varargs[string]) =
  var cmd = command.replace("%0", arguments.join " ")
  for i, argument in arguments:
    cmd = cmd.replace("%" & $(i + 1), argument)
  runCommand(cmd)

proc populateAppRules*(this: Config, configTable: TomlTable) =
  guarded "appRule":
    this.appRules = configTable.parseAppRules()

proc configureExternalProcess(this: Config, command: string) =
  this.actionIdentifierTable[processActionPrefix & command] =
    proc(keyCombo: KeyCombo) =
      runCommand(command)

proc populateMonitorSettings(this: Config, configTable: TomlTable) =
  if not configTable.hasKey("monitors"):
    return

  let monitorsTable = configTable["monitors"]
  if monitorsTable.kind != TomlValueKind.Table:
    raise newException(Exception, "Invalid monitors config table")

  # Change default monitor settings.
  if monitorsTable.hasKey("default"):
    let changedDefaults = monitorsTable["default"]
    if changedDefaults.kind == TomlValueKind.Table and changedDefaults.hasKey("tags"):
      let tagsTable = changedDefaults["tags"]
      if tagsTable.kind == TomlValueKind.Table:
        guarded "[monitors.default.tags]":
          this.defaultMonitorSettings.tagSettings.populateTagSettings(tagsTable.tableVal)

  # Populate settings per-monitor
  for monitorIDStr, settingsToml in monitorsTable.tableVal.pairs():
    if monitorIDStr == "default":
      continue

    if settingsToml.kind != TomlValueKind.Table:
      log "Settings table incorrect type for monitor ID: " & monitorIDStr, lvlError
      continue

    # A number, or an output name ("DP-1"), which starts with a letter.
    let isName = monitorIDStr.len > 0 and monitorIDStr[0].isAlphaAscii
    var monitorID: MonitorID
    if not isName:
      try:
        monitorID = parseInt(monitorIDStr)
      except ValueError:
        monitorID = 0
      # Monitors count from 1; "01" or "+1" would be a second spelling of 1.
      if monitorID < 1 or $monitorID != monitorIDStr:
        log "Invalid monitor ID: " & monitorIDStr &
          " (use 1, 2, ... or an output name such as DP-1)", lvlError
        continue

    settingsToml.tableVal.reportUnknown("[monitors." & monitorIDStr & "]", ["tags"])
    var monitorSettings: MonitorSettings = deepcopy this.defaultMonitorSettings

    if settingsToml.hasKey("tags"):
      let tagsTable = settingsToml["tags"]
      if tagsTable.kind == TomlValueKind.Table:
        guarded "[monitors." & monitorIDStr & ".tags]":
          monitorSettings.tagSettings.populateTagSettings(tagsTable.tableVal)

    if isName:
      this.namedMonitorSettings[monitorIDStr] = monitorSettings
    else:
      this.monitorSettings[monitorID] = monitorSettings

proc parseCombos(text: string): seq[KeyCombo] =
  ## "super+shift+q", or "super+1..9" for a range of number keys.
  ## Raises a ValueError with what is wrong.
  var names = text.split('+')
  if text.endsWith("++") or text == "+":
    # The plus key itself.
    names.setLen names.len - 1
    names[^1] = "plus"
  var modifiers = 0'u32
  for name in names[0 ..< ^1]:
    let modifier = name.strip().toLowerAscii()
    if not ModifierTable.hasKey(modifier):
      raise newException(ValueError, "unknown modifier \"" & name.strip() &
        "\" (use super, shift, ctrl or alt)")
    modifiers = modifiers or ModifierTable[modifier]
  let key = names[^1].strip()
  if key.len == 4 and key[1 .. 2] == ".." and key[0] in Digits and key[3] in Digits:
    for digit in key[0] .. key[3]:
      result.add ($digit, modifiers)
  elif key.toKeysym() == NoSymbol:
    raise newException(ValueError, "unknown key \"" & key & "\"")
  else:
    result.add (key, modifiers)

proc bindControl(this: Config, combos: seq[KeyCombo], text: string, repeat: Option[bool],
    source: KeySource) =
  ## `text`: a control with its argument, if any ("goToTag 1").
  ## Raises a ValueError with what is wrong.
  let
    words = text.splitWhitespace()
    command = if words.len > 0: parseCommand(words[0]) else: none(WMCommand)
  if command.isNone or command.get == wmcStatus:
    var names: seq[string]
    for command in WMCommand:
      names.add command.controlName
    let hint = if words.len > 0: didYouMean(words[0], names) else: ""
    raise newException(ValueError, "unknown control \"" & text & "\"" &
      (if hint.len > 0: hint else: "; to run a program, use { run = \"...\" }"))
  let argument = words[1 .. ^1].join(" ")
  if command.get notin tagCommands and argument.len > 0:
    raise newException(ValueError, words[0] & " takes no argument")
  if not this.actionIdentifierTable.hasKey($command.get):
    return # (Only in unit tests.)
  let action = this.actionIdentifierTable[$command.get]
  for combo in combos:
    if command.get in tagCommands:
      let tag = if argument.len > 0: argument else: combo.key
      if tag.len != 1 or tag[0] notin {'1' .. '9'}:
        raise newException(ValueError, words[0] & " needs a tag from 1 to 9, e.g. \"" &
          command.get.controlName & " 1\"")
    this.registerCombo(
      combo,
      if argument.len > 0:
        proc(combo: KeyCombo) = action((argument, combo.modifiers))
      else:
        action,
      Binding(name: $command.get, argument: argument,
        repeat: repeat.get(command.get in repeatingControls)),
      source = source
    )

proc bindKeys(this: Config, keys: string, value: TomlValueRef) =
  ## One entry of `[keys]`. Raises a ValueError with what is wrong.
  let combos = parseCombos(keys)
  case value.kind
  of TomlValueKind.String:
    if value.stringVal == "none":
      for combo in combos:
        this.unregisterCombo(combo)
    else:
      this.bindControl(combos, value.stringVal, none(bool), ksKeys)
  of TomlValueKind.Table:
    let
      entry = value.tableVal
      control = entry.requireStr("control")
      run = entry.requireStr("run")
      repeat = entry.getBool("repeat")
    entry.reportUnknown("[keys] \"" & keys & "\"",
      if control.isSome: @["control", "repeat"]
      else: @["run", "description", "whileLocked", "repeat"])
    if control.isSome:
      this.bindControl(combos, control.get, repeat, ksKeys)
    elif run.isSome:
      let command = run.get
      for combo in combos:
        this.registerCombo(
          combo, (proc(combo: KeyCombo) = runCommand(command)),
          Binding(
            name: command, isProcess: true,
            description: entry.getStr("description").get(""), repeat: repeat.get(false)
          ),
          entry.getBool("whileLocked").get(false), ksKeys
        )
    else:
      raise newException(ValueError, "needs run = \"PROGRAM\" or control = \"NAME\"")
  else:
    raise newException(ValueError, "must be a control, \"none\" or { run = \"...\" }")

proc populateKeysTable(this: Config, configTable: TomlTable) =
  if not configTable.hasKey("keys"):
    return
  if configTable["keys"].kind != TomlValueKind.Table:
    raise newException(ValueError, "is not a table")
  for keys, value in configTable["keys"].tableVal.pairs:
    guarded "[keys] \"" & keys & "\"":
      this.bindKeys(keys, value)

proc bindDefaultKeys(this: Config, configTable: TomlTable) =
  if configTable.hasKey("controls"):
    return
  for (keys, control) in builtInKeys:
    this.bindControl(parseCombos(keys), control, none(bool), ksDefault)

proc populateControlsTable(this: Config, configTable: TomlTable) =
  if not configTable.hasKey("controls"):
    return
  # Populate window manager controls
  let controlsTable = configTable["controls"]
  if controlsTable.kind != TomlValueKind.Table:
    raise newException(Exception, "Invalid controls config table")

  for action, controlToml in controlsTable.tableVal.pairs():
    let commandOpt = parseCommand(action)
    if commandOpt.isNone:
      var names: seq[string]
      for command in WMCommand:
        names.add command.controlName
      log "Unknown control \"" & action & "\" ignored" & didYouMean(action, names), lvlWarn
    elif controlToml.kind != TomlValueKind.Table:
      log "Invalid control \"" & action & "\": expected a table with keys and modifiers", lvlError
    else:
      controlToml.tableVal.reportUnknown("[controls." & action & "]", ["keys", "modifiers", "repeat"])
      guarded "control \"" & action & "\"":
        this.populateControlAction(
          Binding(
            name: $commandOpt.get,
            repeat: controlToml.tableVal.getBool("repeat").get(commandOpt.get in repeatingControls)
          ),
          controlToml.tableVal[]
        )

proc regionAction(this: Config, command: string): RegionClickAction =
  ## A separate proc so each action captures its own `command` (a closure made
  ## directly in the loop would share the loop's variable: all run the last one).
  proc(idx: int, width: int, regionCord: Point[int], clickCord: Point[int], button: int) =
    this.runCommandWithArgs(
      command, $idx, $regionCord.x, $regionCord.y, $clickCord.x, $clickCord.y, $width, $button
    )

proc populateExternalProcessSettings(this: Config, configTable: TomlTable) =
  if not configTable.hasKey("startProcess"):
    return

  # Populate external commands
  let externalProcessesTable = configTable["startProcess"]

  if externalProcessesTable.kind != TomlValueKind.Array:
    raise newException(Exception, "No \"startProcess\" commands defined!")

  for commandDeclaration in externalProcessesTable.arrayVal:
    guarded "startProcess":
      if commandDeclaration.kind != TomlValueKind.Table:
        raise newException(Exception, "Invalid \"startProcess\" configuration command!")
      let declaration = commandDeclaration.tableVal
      let commandOpt = declaration.getStr("command")
      if commandOpt.isNone:
        raise newException(Exception, "Invalid \"startProcess\" configuration: Missing \"command\" string!")
      let command = commandOpt.get
      declaration.reportUnknown("startProcess \"" & command & "\"",
        ["command", "keys", "modifiers", "description", "whileLocked", "repeat", "clickRegion"])

      if declaration.hasKey("clickRegion"):
        # An invalid region is logged and does not turn the entry into a key binding.
        let clickRegion = declaration.getInt("clickRegion", 0)
        if declaration.hasKey("keys"):
          log "startProcess \"" & command & "\" sets both clickRegion and keys; " &
            "only clickRegion is used", lvlWarn
        if clickRegion.isSome:
          this.regionClickActionTable[clickRegion.get] = this.regionAction(command)
      else:
        this.configureExternalProcess(command)
        this.populateControlAction(
          Binding(
            name: command, isProcess: true,
            description: declaration.getStr("description").get(""),
            repeat: declaration.getBool("repeat").get(false)
          ),
          declaration[], declaration.getBool("whileLocked").get(false)
        )

proc populateLayoutSettings*(
  this: Config,
  layoutSettings: var LayoutSettings,
  settingsTable: TomlTableRef
) =
  layoutSettings.gapSize.setNum(settingsTable, "gapSize", 0, maxPixels)
  layoutSettings.outerGap.setNum(settingsTable, "outerGap", 0, maxPixels)
  layoutSettings.resizeStep.setNum(settingsTable, "resizeStep", 1, maxPixels)
  layoutSettings.animationDuration.setNum(settingsTable, "animationDuration", 0, 2000)
  setIfSome layoutSettings.centerFocusedColumn, settingsTable.getBool("centerFocusedColumn")
  if settingsTable.hasKey("columnWidthPresets"):
    var presets: seq[int]
    let list = settingsTable["columnWidthPresets"]
    if list.kind == TomlValueKind.Array:
      for value in list.arrayVal:
        if value.kind == TomlValueKind.Int and value.intVal in 10 .. 100:
          presets.add value.intVal.int
    if presets.len == 0 or presets.len != list.arrayVal.len:
      log "columnWidthPresets must be a list of percentages from 10 to 100; ignored", lvlWarn
    else:
      layoutSettings.columnWidthPresets = presets

proc populateBarSettings*(this: Config, barSettings: var BarSettings, settingsTable: TomlTableRef) =
  let wtp = settingsTable.getStr("windowTitlePosition")
  if wtp.isSome:
    case wtp.get.toLowerAscii()
    of "center", "centre":
      barSettings.windowTitlePosition = wtpCenter
    of "left":
      barSettings.windowTitlePosition = wtpLeft
    else:
      log "windowTitlePosition needs to be: center, centre, or left!", lvlWarn

  setIfSome barSettings.enabled, settingsTable.getBool("barEnabled")
  let position = settingsTable.getStr("barPosition")
  if position.isSome:
    case position.get.toLowerAscii()
    of "top": barSettings.position = bpTop
    of "bottom": barSettings.position = bpBottom
    else: log "barPosition needs to be: top or bottom!", lvlWarn
  setIfSome barSettings.menuCommand, settingsTable.getStr("barMenuCommand")
  setIfSome barSettings.menuIcon, settingsTable.getStr("barMenuIcon")
  setIfSome barSettings.menuLabel, settingsTable.getStr("barMenuLabel")
  setIfSome barSettings.windowList, settingsTable.getBool("barWindowList")
  barSettings.windowButtonWidth.setNum(settingsTable, "barWindowButtonWidth", 40, maxPixels)
  setIfSome barSettings.layoutMasterLabel, settingsTable.getStr("barLayoutMasterLabel")
  setIfSome barSettings.layoutScrollingLabel, settingsTable.getStr("barLayoutScrollingLabel")
  setIfSome barSettings.buttonColor, settingsTable.getHex("barButtonColor")
  setIfSome barSettings.activeColor, settingsTable.getHex("barActiveColor")
  setIfSome barSettings.globalMenu, settingsTable.getBool("barGlobalMenu")

  setIfSome barSettings.bgColor, settingsTable.getHex("barBackgroundColor")
  setIfSome barSettings.fgColor, settingsTable.getHex("barForegroundColor")
  setIfSome barSettings.selectionColor, settingsTable.getHex("barSelectionColor")

  let menuBorderColor = settingsTable.getHex("menuBorderColor")
  barSettings.menuBorderColor =
    if menuBorderColor.isSome: menuBorderColor.get else: barSettings.selectionColor

  let hasWindowsColor = settingsTable.getHex("barHasWindowsColor")
  barSettings.hasWindowsColor =
    if hasWindowsColor.isSome: hasWindowsColor.get else: barSettings.fgColor

  barSettings.transparency.setNum(settingsTable, "barTransparency", 0, 255)
  setIfSome barSettings.showIndicator, settingsTable.getBool("barShowIndicator")

  barSettings.trayIconPadding.setNum(settingsTable, "trayIconPadding", 0, maxPixels)
  barSettings.trayIconSpacing.setNum(settingsTable, "trayIconSpacing", 0, maxPixels)
  barSettings.menuWidthMin.setNum(settingsTable, "menuWidthMin", 0, maxPixels)
  barSettings.tagPadding.setNum(settingsTable, "barTagPadding", 0, maxPixels)
  barSettings.height.setNum(settingsTable, "barHeight", 0, maxBarHeight)

  if settingsTable.hasKey("barFonts"):
    let barFonts = settingsTable["barFonts"]
    if barFonts.kind != TomlValueKind.Array:
      log "barFonts is not an array of strings!", lvlWarn
    else:
      var fonts: seq[string]
      for font in barFonts.arrayVal:
        if font.kind == TomlValueKind.String:
          fonts.add(font.stringVal)
        else:
          log "Invalid font - must be a string!", lvlWarn
      if fonts.len > 0:
        barSettings.fonts = fonts
      else:
        log "barFonts has no valid font; keeping the default", lvlWarn

proc populateGeneralSettings*(this: Config, configTable: TomlTable) =
  ## Must run before `populateMonitorSettings`: the per-monitor settings are
  ## copies of the defaults made there, so they get these settings too.
  if not configTable.hasKey("settings"):
    return
  if configTable["settings"].kind != TomlValueKind.Table:
    log "settings is not a table; using defaults", lvlError
    return

  let settingsTable = configTable["settings"].tableVal
  settingsTable.reportUnknown("[settings]", knownSettings)
  guarded "bar settings":
    this.populateBarSettings(this.defaultMonitorSettings.barSettings, settingsTable)
  guarded "layout settings":
    this.populateLayoutSettings(this.defaultMonitorSettings.layoutSettings, settingsTable)

  # Window settings
  this.windowSettings.borderWidth.setNum(settingsTable, "borderWidth", 0, maxPixels)
  this.windowSettings.floatingWidth.setNum(settingsTable, "floatingWidth", 10, 100)
  this.windowSettings.floatingHeight.setNum(settingsTable, "floatingHeight", 10, 100)
  this.windowSettings.floatingStep.setNum(settingsTable, "floatingStep", 1, maxPixels)
  for (key, field) in [("borderColorUnfocused", addr this.windowSettings.borderColorUnfocused),
                       ("borderColorFocused", addr this.windowSettings.borderColorFocused)]:
    let color = settingsTable.getHex(key)
    if color.isSome:
      field[] = removeTransparencyFromHexColor(color.get)

  # General settings
  setIfSome this.loggingEnabled, settingsTable.getBool("loggingEnabled")
  setIfSome this.trayEnabled, settingsTable.getBool("trayEnabled")
  setIfSome this.trayMonitor, settingsTable.getInt("trayMonitor", 0, maxMonitors)
  setIfSome this.trayIconTheme, settingsTable.getStr("trayIconTheme")
  setIfSome this.lockCommand, settingsTable.getStr("lockCommand")
  setIfSome this.hotkeyOverlayAtStartup, settingsTable.getBool("hotkeyOverlayAtStartup")
  setIfSome this.reverseTagScrolling, settingsTable.getBool("reverseTagScrolling")
  setIfSome this.focusFollowsMouse, settingsTable.getBool("focusFollowsMouse")

  # Scratchpad settings
  setIfSome this.scratchpadSettings.width, settingsTable.getInt("scratchpadWidth", 1, maxScratchpad)
  setIfSome this.scratchpadSettings.height, settingsTable.getInt("scratchpadHeight", 1, maxScratchpad)

  let modKey = settingsTable.getStr("modKey")
  if modKey.isSome:
    let name = modKey.get.toLowerAscii()
    if ModifierTable.hasKey(name):
      this.windowSettings.modKey = ModifierTable[name].int
    else:
      log "modKey \"" & modKey.get & "\" is not a valid modifier; keeping the default", lvlWarn

proc populateInputSettings*(this: Config, configTable: TomlTable) =
  ## The optional [input.keyboard], [input.touchpad] and [input.mouse] tables.
  this.input = InputSettings()
  if not configTable.hasKey("input") or configTable["input"].kind != TomlValueKind.Table:
    return
  let input = configTable["input"].tableVal
  input.reportUnknown("[input]", ["keyboard", "touchpad", "mouse"])

  proc section(name: string, known: openArray[string]): TomlTableRef =
    ## The table (empty if missing); keys it does not support are reported.
    if input.hasKey(name):
      if input[name].kind == TomlValueKind.Table:
        input[name].tableVal.reportUnknown("[input." & name & "]", known)
        return input[name].tableVal
      log "[input." & name & "] is not a table", lvlWarn
    newTTable().tableVal

  let keyboard = section("keyboard",
    ["layout", "variant", "options", "model", "repeatRate", "repeatDelay", "numlock"])
  this.input.keyboard = KeyboardSettings(
    layout: keyboard.getStr("layout"),
    variant: keyboard.getStr("variant"),
    options: keyboard.getStr("options"),
    model: keyboard.getStr("model"),
    repeatRate: keyboard.getInt("repeatRate", 0, maxRepeatRate),
    repeatDelay: keyboard.getInt("repeatDelay", 0, maxRepeatDelay),
    numlock: keyboard.getBool("numlock")
  )
  proc pointerSettings(t: TomlTableRef, touchpad: bool): PointerSettings =
    result = PointerSettings(
      naturalScroll: t.getBool("naturalScroll"),
      accelSpeed: t.getFloat("accelSpeed", -1.0, 1.0),
      accelProfile: getEnum[AccelProfile](t, "accelProfile")
    )
    if touchpad:
      result.tap = t.getBool("tap")
      result.disableWhileTyping = t.getBool("disableWhileTyping")
      result.clickMethod = getEnum[ClickMethod](t, "clickMethod")
      result.scrollMethod = getEnum[ScrollMethod](t, "scrollMethod")
    else:
      result.leftHanded = t.getBool("leftHanded")
  const pointerKeys = @["naturalScroll", "accelSpeed", "accelProfile"]
  this.input.touchpad = section("touchpad",
    pointerKeys & @["tap", "disableWhileTyping", "clickMethod", "scrollMethod"]).pointerSettings(true)
  this.input.mouse = section("mouse", pointerKeys & @["leftHanded"]).pointerSettings(false)

proc populateStatusSettings*(this: Config, configTable: TomlTable) =
  if not configTable.hasKey("status"):
    return
  if configTable["status"].kind != TomlValueKind.Table:
    log "[status] is not a table", lvlWarn
    return
  let status = configTable["status"].tableVal
  status.reportUnknown("[status]", ["command"])
  setIfSome this.statusCommand, status.getStr("command")

proc populateKeyComboTable*(this: Config, configTable: TomlTable) =
  ## Reads the user's configuration file and set the keybindings.
  guarded "default keys":
    this.bindDefaultKeys(configTable)
  guarded "controls":
    this.populateControlsTable(configTable)
  guarded "monitors":
    this.populateMonitorSettings(configTable)
  guarded "startProcess":
    this.populateExternalProcessSettings(configTable)
  guarded "[keys]":
    this.populateKeysTable(configTable)

proc load*(this: Config, configTable: TomlTable): bool {.discardable.} =
  ## Populates the whole config. Never raises: bad entries are logged and skipped.
  ## Actions (`configureAction`) must be registered first, as controls refer to them.
  ## Returns false when the key bindings are unusable: `[controls]` is not a
  ## table, or no key binding was created at all.
  for key in configTable.keys:
    if key notin knownSections:
      log "unknown section or key \"" & key & "\"" & didYouMean(key, knownSections), lvlWarn
  this.populateAppRules(configTable)
  this.populateGeneralSettings(configTable)
  guarded "status":
    this.populateStatusSettings(configTable)
  this.populateKeyComboTable(configTable)
  guarded "input settings":
    this.populateInputSettings(configTable)
  let controlsValid =
    not configTable.hasKey("controls") or configTable["controls"].kind == TomlValueKind.Table
  result = controlsValid and this.keyComboTable.len > 0

proc parseConfig*(text: string): TomlTable =
  let loadedConfig = parsetoml.parseString(text)
  if loadedConfig.kind != TomlValueKind.Table:
    raise newException(ValueError, "Invalid config file!")
  loadedConfig.tableVal[]

proc loadConfigFile*(strict = false): TomlTable =
  ## Reads the user's configuration file into a table.
  ## Set configLoc before calling this procedure,
  ## if you would like to use an alternate config file.
  ##
  ## Unless `strict`, a missing or unparsable file is logged and the embedded
  ## default config is returned, so there are always key bindings. With `strict`
  ## the error is raised instead (e.g. to keep the running config on reload).
  if configLoc.len == 0:
    configLoc = findConfigPath()
  try:
    if configLoc.len == 0:
      return parseConfig(embeddedDefaultConfig)
    loadedText = readFile(configLoc)
    return parseConfig(loadedText)
  except Exception:
    if strict:
      raise
    log "Failed to load config \"" & configLoc & "\": " & getCurrentExceptionMsg() &
      "; using the built-in default config", lvlError
    result = parseConfig(embeddedDefaultConfig)

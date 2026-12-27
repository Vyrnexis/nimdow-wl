import
  options,
  parsetoml,
  strutils

import tomlutil, ../wm/tags, ../sys/logger

const tableName = "appRule"
const globChar = '*'
const knownKeys = [
  "title", "class", "instance", "monitor", "tags", "state", "x", "y", "width", "height"
]

type
  WindowState* = enum
    wsNormal = "normal",
    wsFloating = "floating",
    wsFullscreen = "fullscreen"
  AppRule* = ref object
    title*: string
    class*: string
    instance*: string
    ## The monitor, by position (-1: none) or by output name ("": none).
    monitorID*: int
    monitorName*: string
    tagIDs*: seq[TagID]
    state*: WindowState
    x*: int
    y*: int
    width*: int
    height*: int

proc newAppRule*(): AppRule =
  AppRule(
    title: "",
    class: "",
    instance: "",
    monitorID: -1,
    tagIDs: @[],
    state: wsNormal,
    x: -1,
    y: -1,
    width: 0,
    height: 0
  )

proc getStringProperty(appRuleTable: TomlTableRef, property: string): string =
  ## Returns the string property if it exists.
  appRuleTable.requireStr(property).get("")

proc getIntProperty(appRuleTable: TomlTableRef, property: string, default: int = 0): int =
  ## Returns the integer property if it exists.
  appRuleTable.requireInt(property).get(default)

proc readMonitor(appRule: AppRule, appRuleTable: TomlTableRef) =
  const propertyName = "monitor"
  if not appRuleTable.hasKey(propertyName):
    return
  if appRuleTable[propertyName].kind == TomlValueKind.String:
    appRule.monitorName = appRuleTable[propertyName].stringVal
    return
  let monitorID = appRuleTable.getIntProperty(propertyName)
  if monitorID < 1:
    raise newException(Exception,
      propertyName & " must be a positive integer or an output name!")
  appRule.monitorID = monitorID

proc getTagIDs(appRuleTable: TomlTableRef): seq[TagID] =
  const propertyName = "tags"
  if not appRuleTable.hasKey(propertyName):
    return @[]

  let tagIDsToml = appRuleTable[propertyName]
  if tagIDsToml.kind != TomlValueKind.Array:
    raise newException(Exception, propertyName & " must be an array!")

  if tagIDsToml.arrayVal.len < 1:
    raise newException(Exception, propertyName & " must contain at least one tag ID!")

  for tagIDToml in tagIDsToml.arrayVal:
    if tagIDToml.kind != TomlValueKind.Int:
      raise newException(Exception, propertyName & " must be an array of integers!")

    let tagID = tagIDToml.intVal
    if tagID < 1:
      raise newException(Exception, propertyName & " must be an array of positive integers!")

    if tagID > tagCount:
      raise newException(Exception, propertyName & " cannot be greater than " & $tagCount & "!")

    result.add(tagID)

proc parseAppRules*(table: TomlTable): seq[AppRule] =
  ## Parses the table, looking for an array of "appRule" tables.
  if not table.hasKey(tableName):
    return result

  let appRuleTables = table[tableName]
  if appRuleTables.kind != TomlValueKind.Array:
    raise newException(Exception, "appRule must be an array of tables!")

  for index, appRuleTableToml in appRuleTables.arrayVal:
    # A bad rule is skipped, the others stay.
    try:
      if appRuleTableToml.kind != TomlValueKind.Table:
        raise newException(Exception, "appRule must be a table!")

      let appRuleTable = appRuleTableToml.tableVal
      for key in appRuleTable.keys:
        if key notin knownKeys:
          log "appRule " & $(index + 1) & ": unknown key \"" & key & "\" ignored", lvlWarn
      let appRule = newAppRule()
      appRule.title = appRuleTable.getStringProperty("title")
      appRule.class = appRuleTable.getStringProperty("class")
      appRule.instance = appRuleTable.getStringProperty("instance")
      appRule.readMonitor(appRuleTable)
      appRule.tagIDs = appRuleTable.getTagIDs()
      for pattern in [appRule.title, appRule.class, appRule.instance]:
        if globChar in pattern.strip(chars = {globChar}):
          log "appRule " & $(index + 1) & ": \"" & pattern &
            "\": a * inside the text is taken literally", lvlWarn
      # A rule without a matcher would match every window (the first match wins).
      if appRule.title.len == 0 and appRule.class.len == 0 and appRule.instance.len == 0:
        log "appRule " & $(index + 1) & ": needs a title, class or instance; skipped", lvlWarn
        continue
      let state = appRuleTable.getStringProperty("state").toLower()
      var knownState = false
      for windowState in WindowState:
        if $windowState == state:
          appRule.state = windowState
          knownState = true
      if state.len > 0 and not knownState:
        log "appRule " & $(index + 1) & ": unknown state \"" & state & "\", using normal", lvlWarn
      appRule.x = appRuleTable.getIntProperty("x", -1)
      appRule.y = appRuleTable.getIntProperty("y", -1)
      appRule.width = appRuleTable.getIntProperty("width")
      appRule.height = appRuleTable.getIntProperty("height")
      for (name, size) in [("width", addr appRule.width), ("height", addr appRule.height)]:
        if size[] < 0:
          log "appRule " & $(index + 1) & ": " & name & " must not be negative; ignored", lvlWarn
          size[] = 0
      result.add(appRule)
    except Exception:
      log "appRule " & $(index + 1) & ": " & getCurrentExceptionMsg(), lvlError

proc globMatches*(str, sub: string): bool =
  ## Matches `sub` against `str`: exactly, or as "*bar*" (contains), "*bar"
  ## (suffix) or "foo*" (prefix). An empty `sub` matches anything.
  if sub.len == 0 or str == sub:
    return true
  if globChar notin sub:
    return false
  let
    text = sub.strip(chars = {globChar})
    leading = sub.startsWith(globChar)
    trailing = sub.endsWith(globChar)
  if leading and trailing: str.contains(text)
  elif leading: str.endsWith(text)
  elif trailing: str.startsWith(text)
  else: false

proc matches*(this: AppRule, title, instance, class: string): bool =
  return
    globMatches(instance, this.instance) and
    globMatches(class, this.class) and
    globMatches(title, this.title)


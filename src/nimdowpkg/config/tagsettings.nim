import
  std/options,
  parsetoml,
  strutils

import
  tomlutil,
  ../wm/tags,
  ../sys/logger

type
  TagSettings* = OrderedTable[TagID, TagSetting]

proc createDefaultTagSettings*(): TagSettings =
  for i in 1..tagCount:
    result[i] = newTagSetting($i, 1, 50)

const knownKeys = ["displayString", "numMasterWindows", "defaultMasterWidthPercentage",
  "layout", "columnWidthPercentage"]

type TagOverrides = object
  ## The keys a `[tags.*]` table sets; unset keys leave the tag as it is.
  displayString: Option[string]
  numMasterWindows, defaultMasterWidthPercentage, columnWidthPercentage: Option[int]
  layout: Option[LayoutKind]

proc parseOverrides(settingsTable: TomlTableRef): TagOverrides =
  ## Raises a ValueError for a bad value.
  settingsTable.reportUnknown("tag settings", knownKeys)
  result.displayString = settingsTable.requireStr("displayString")
  result.numMasterWindows = settingsTable.requireInt("numMasterWindows", 1)

  let percentage = settingsTable.requireInt("defaultMasterWidthPercentage")
  if percentage.isSome:
    result.defaultMasterWidthPercentage = some(percentage.get.clamp(10, 90))
    if result.defaultMasterWidthPercentage != percentage:
      log "Invalid defaultMasterWidthPercentage, clamped to 10-90%", lvlWarn

  let columnWidth = settingsTable.requireInt("columnWidthPercentage")
  if columnWidth.isSome:
    result.columnWidthPercentage = some(columnWidth.get.clamp(10, 100))
    if result.columnWidthPercentage != columnWidth:
      log "Invalid columnWidthPercentage, clamped to 10-100%", lvlWarn

  let layout = settingsTable.requireStr("layout")
  if layout.isSome:
    for kind in LayoutKind:
      if $kind == layout.get.toLowerAscii:
        result.layout = some(kind)
    if result.layout.isNone:
      log "Unknown layout \"" & layout.get & "\" (use master or scrolling)", lvlWarn

proc applyTo(overrides: TagOverrides, setting: TagSetting) =
  if overrides.displayString.isSome:
    setting.displayString = overrides.displayString.get
  if overrides.numMasterWindows.isSome:
    setting.numMasterWindows = overrides.numMasterWindows.get
  if overrides.defaultMasterWidthPercentage.isSome:
    setting.defaultMasterWidthPercentage = overrides.defaultMasterWidthPercentage.get
  if overrides.columnWidthPercentage.isSome:
    setting.columnWidthPercentage = overrides.columnWidthPercentage.get
  if overrides.layout.isSome:
    setting.layout = overrides.layout.get

proc populateTagSettings*(settings: var TagSettings, tagSettingsTable: TomlTableRef) =
  ## Applies the `[tags]` tables. A bad tag is logged and skipped (the rest is
  ## still applied). TagSetting is a ref, so changes are made in place.
  if tagSettingsTable.hasKey("all"):
    let allTagSettingsTable = tagSettingsTable["all"]
    if allTagSettingsTable.kind != TomlValueKind.Table:
      log "Settings table incorrect type for tag ID: all", lvlError
    else:
      try:
        let overrides = parseOverrides(allTagSettingsTable.tableVal)
        for setting in settings.mvalues:
          overrides.applyTo(setting)
      except ValueError:
        log "Invalid tag settings for \"all\": " & getCurrentExceptionMsg(), lvlError

  for tagIDstr, settingsToml in tagSettingsTable.pairs():
    # Special case handled above.
    if tagIDstr == "all":
      continue

    if settingsToml.kind != TomlValueKind.Table:
      log "Settings table incorrect type for tag ID: " & tagIDstr, lvlError
      continue

    var tagID: int
    try:
      tagID = parseInt(tagIDstr)
    except ValueError:
      log "Invalid tag id: " & tagIDstr, lvlError
      continue
    if tagID < 1 or tagID > tagCount:
      log "Tag id " & tagIDstr & " is out of range (1-" & $tagCount & ")", lvlError
      continue

    try:
      parseOverrides(settingsToml.tableVal).applyTo(settings[tagID])
    except ValueError:
      log "Invalid settings for tag " & tagIDstr & ": " & getCurrentExceptionMsg(), lvlError

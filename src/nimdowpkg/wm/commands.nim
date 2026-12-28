import
  std/enumutils,
  options,
  strutils

export options

type
  WMCommand* = enum
    wmcReloadConfig = "reloadconfig",
    wmcIncreaseMasterCount = "increasemastercount",
    wmcDecreaseMasterCount = "decreasemastercount",
    wmcMoveWindowToPreviousMonitor = "movewindowtopreviousmonitor",
    wmcMoveWindowToNextMonitor = "movewindowtonextmonitor",
    wmcFocusPreviousMonitor = "focuspreviousmonitor",
    wmcFocusNextMonitor = "focusnextmonitor",
    wmcGoToTag = "gototag",
    wmcGoToLeftTag = "gotolefttag",
    wmcGoToRightTag = "gotorighttag",
    wmcGoToPreviousTag = "gotoprevioustag",
    wmcMoveWindowToPreviousTag = "movewindowtoprevioustag",
    wmcToggleTagView = "toggletagview",
    wmcToggleWindowTag = "togglewindowtag",
    wmcFocusNext = "focusnext",
    wmcFocusPrevious = "focusprevious",
    wmcMoveWindowPrevious = "movewindowprevious",
    wmcMoveWindowNext = "movewindownext",
    wmcMoveWindowToTag = "movewindowtotag",
    wmcMoveWindowToLeftTag = "movewindowtolefttag",
    wmcMoveWindowToRightTag = "movewindowtorighttag",
    wmcToggleFullscreen = "togglefullscreen",
    wmcDestroySelectedWindow = "destroyselectedwindow",
    wmcToggleFloating = "togglefloating",
    wmcMoveFloatingLeft = "movefloatingleft",
    wmcMoveFloatingDown = "movefloatingdown",
    wmcMoveFloatingUp = "movefloatingup",
    wmcMoveFloatingRight = "movefloatingright",
    wmcResizeFloatingNarrower = "resizefloatingnarrower",
    wmcResizeFloatingTaller = "resizefloatingtaller",
    wmcResizeFloatingShorter = "resizefloatingshorter",
    wmcResizeFloatingWider = "resizefloatingwider",
    wmcCenterFloating = "centerfloating",
    wmcIncreaseMasterWidth = "increasemasterwidth"
    wmcDecreaseMasterWidth = "decreasemasterwidth"
    wmcMoveWindowToScratchpad = "movewindowtoscratchpad"
    wmcPopScratchpad = "popscratchpad"
    wmcRotateClients = "rotateclients"
    wmcToggleLayout = "togglelayout"
    wmcFocusLeft = "focusleft"
    wmcFocusRight = "focusright"
    wmcFocusUp = "focusup"
    wmcFocusDown = "focusdown"
    wmcMoveWindowLeft = "movewindowleft"
    wmcMoveWindowRight = "movewindowright"
    wmcMoveWindowUp = "movewindowup"
    wmcMoveWindowDown = "movewindowdown"
    wmcStackWindowLeft = "stackwindowleft"
    wmcStackWindowRight = "stackwindowright"
    wmcCycleColumnWidth = "cyclecolumnwidth"
    wmcToggleColumnFullWidth = "togglecolumnfullwidth"
    wmcCenterColumn = "centercolumn"
    wmcToggleStatusBar = "togglestatusbar"
    wmcStatus = "status"
    wmcDumpState = "dumpstate"
    wmcExitSession = "exitsession"
    wmcLockSession = "locksession"
    wmcToggleHotkeyOverlay = "togglehotkeyoverlay"

const
  ## Their argument is a tag number. On a number key it may be left out.
  tagCommands* = {wmcGoToTag, wmcMoveWindowToTag, wmcToggleTagView, wmcToggleWindowTag}

proc parseCommand*(name: string): Option[WMCommand] =
  ## The control with this name. Case, dashes and underscores do not matter:
  ## "goToTag", "go-to-tag" and "gototag" are the same.
  let plain = name.toLowerAscii.multiReplace(("-", ""), ("_", ""))
  for command in WMCommand:
    if $command == plain:
      return some(command)

proc controlName*(command: WMCommand): string =
  ## As written in the config: wmcGoToTag is "goToTag".
  result = command.symbolName["wmc".len .. ^1]
  result[0] = result[0].toLowerAscii

proc dashedName*(command: WMCommand): string =
  ## As shown by `--help`: wmcGoToTag is "go-to-tag".
  for c in command.symbolName["wmc".len .. ^1]:
    if c.isUpperAscii and result.len > 0:
      result.add '-'
    result.add c.toLowerAscii

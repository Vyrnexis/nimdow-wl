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
    wmcToggleStatusBar = "togglestatusbar"
    wmcStatus = "status"
    wmcDumpState = "dumpstate"
    wmcExitSession = "exitsession"
    wmcLockSession = "locksession"
    wmcToggleHotkeyOverlay = "togglehotkeyoverlay"

proc parseCommand*(name: string): Option[WMCommand] =
  ## The control with this name. Case, dashes and underscores do not matter:
  ## "goToTag", "go-to-tag" and "gototag" are the same.
  let plain = name.toLowerAscii.multiReplace(("-", ""), ("_", ""))
  for command in WMCommand:
    if $command == plain:
      return some(command)

proc dashedName*(command: WMCommand): string =
  ## As shown by `--help`: wmcGoToTag is "go-to-tag".
  for c in command.symbolName["wmc".len .. ^1]:
    if c.isUpperAscii and result.len > 0:
      result.add '-'
    result.add c.toLowerAscii

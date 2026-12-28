## The built-in key bindings of the controls, in the form of the `[keys]` table.
## They apply unless the config has a `[controls]` table (which is a complete list).
## config.default.toml lists them too (a unit test compares them), and so does doc/controls.md.

const builtInKeys*: seq[tuple[keys, control: string]] = @{
  "super+j": "focusNext",
  "super+k": "focusPrevious",
  "super+shift+j": "moveWindowNext",
  "super+shift+k": "moveWindowPrevious",
  "super+ctrl+Left": "focusLeft",
  "super+ctrl+Right": "focusRight",
  "super+ctrl+Up": "focusUp",
  "super+ctrl+Down": "focusDown",
  "super+ctrl+shift+Left": "moveWindowLeft",
  "super+ctrl+shift+Right": "moveWindowRight",
  "super+ctrl+shift+Up": "moveWindowUp",
  "super+ctrl+shift+Down": "moveWindowDown",
  "super+f": "toggleFullscreen",
  "super+shift+q": "destroySelectedWindow",

  "super+space": "toggleFloating",
  "super+c": "centerFloating",
  "super+ctrl+h": "moveFloatingLeft",
  "super+ctrl+j": "moveFloatingDown",
  "super+ctrl+k": "moveFloatingUp",
  "super+ctrl+l": "moveFloatingRight",
  "super+ctrl+shift+h": "resizeFloatingNarrower",
  "super+ctrl+shift+j": "resizeFloatingTaller",
  "super+ctrl+shift+k": "resizeFloatingShorter",
  "super+ctrl+shift+l": "resizeFloatingWider",

  "super+1..9": "goToTag",
  "super+shift+1..9": "moveWindowToTag",
  "super+ctrl+1..9": "toggleTagView",
  "super+ctrl+shift+1..9": "toggleWindowTag",
  "super+Left": "goToLeftTag",
  "super+Right": "goToRightTag",
  "super+w": "goToPreviousTag",
  "super+shift+Left": "moveWindowToLeftTag",
  "super+shift+Right": "moveWindowToRightTag",
  "super+shift+w": "moveWindowToPreviousTag",

  "super+z": "increaseMasterCount",
  "super+x": "decreaseMasterCount",
  "super+l": "increaseMasterWidth",
  "super+h": "decreaseMasterWidth",
  "super+r": "rotateClients",
  "super+b": "toggleStatusBar",

  "super+t": "toggleLayout",
  "super+bracketleft": "stackWindowLeft",
  "super+bracketright": "stackWindowRight",
  "super+v": "cycleColumnWidth",
  "super+m": "toggleColumnFullWidth",
  "super+shift+c": "centerColumn",

  "super+comma": "focusPreviousMonitor",
  "super+period": "focusNextMonitor",
  "super+shift+comma": "moveWindowToPreviousMonitor",
  "super+shift+period": "moveWindowToNextMonitor",

  "super+shift+s": "moveWindowToScratchpad",
  "super+s": "popScratchpad",

  "super+slash": "toggleHotkeyOverlay",
  "super+Escape": "lockSession",
  "super+shift+r": "reloadConfig",
  "ctrl+alt+Delete": "exitSession",
}

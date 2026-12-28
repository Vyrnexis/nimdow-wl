## The built-in key bindings of the controls, in the form of the `[keys]` table.
## They apply unless the config has a `[controls]` table (which is a complete list).
## config.default.toml lists them too (a unit test compares them), and so does doc/controls.md.

const builtInKeys*: seq[tuple[keys, control: string]] = @{
  "super+j": "focusNext",
  "super+k": "focusPrevious",
  "super+shift+j": "moveWindowNext",
  "super+shift+k": "moveWindowPrevious",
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

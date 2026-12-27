import
  std/[os, osproc, monotimes, times]

import logger, spawn

## Desktop-session integration, done once at startup (the job niri or sway do
## through their session scripts):
## - export the display variables to the systemd user manager and the D-Bus
##   activation environment, so D-Bus-activated programs (xdg-desktop-portal-gtk,
##   "Open with" from file managers, ...) can reach the display;
## - start `nimdow-wl-session.target`, which binds `graphical-session.target` and
##   pulls in `xdg-desktop-autostart.target` (~/.config/autostart entries).
## The target is stopped again when nimdow exits.
## Without a systemd user session (FreeBSD, other init systems) only the D-Bus
## activation environment is set, and the autostart entries are run by `dex` if
## that is installed.
## Set NIMDOW_NO_SESSION=1 to skip all of this (e.g. when nested for tests).

const
  sessionTarget = "nimdow-wl-session.target"
  exportedVars = [
    "WAYLAND_DISPLAY", "DISPLAY", "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP",
    "XDG_SESSION_TYPE", "GTK_THEME", "QT_QPA_PLATFORMTHEME", "XCURSOR_THEME",
    "XCURSOR_SIZE"
  ]
  ## A helper that runs longer (e.g. a hung user bus) is killed, so it cannot
  ## stall the start (River waits for the first manage sequence) or the exit.
  helperTimeout = initDuration(seconds = 5)

var started = false

proc enabled(): bool =
  getEnv("NIMDOW_NO_SESSION").len == 0

proc run(cmd: string, args: openArray[string]): bool =
  let exe = findExe(cmd)
  if exe.len == 0:
    log cmd & " not found; skipping session setup step", lvlWarn
    return false
  try:
    let p = startProcess(exe, args = args, options = {poParentStreams})
    defer: p.close()
    # Polled (no SIGCHLD reaper is installed while the helpers run).
    let deadline = getMonoTime() + helperTimeout
    while p.running():
      if getMonoTime() >= deadline:
        log cmd & " did not finish within " & $helperTimeout.inSeconds & " s; killed", lvlWarn
        p.kill()
        discard p.waitForExit()
        return false
      sleep(10)
    result = p.waitForExit() == 0
  except CatchableError:
    log "running " & cmd & " failed: " & getCurrentExceptionMsg(), lvlWarn

proc hasSystemdUser(): bool =
  ## The directory exists if and only if `systemd --user` runs.
  dirExists(getEnv("XDG_RUNTIME_DIR") / "systemd")

proc startSession*(resume = false) =
  ## Call after the Wayland connection is up and before autostart commands.
  ## `resume`: the session was already set up by an instance that crashed.
  if not enabled():
    return
  let systemd = hasSystemdUser()
  if resume:
    started = systemd
    return
  if not existsEnv("XDG_SESSION_TYPE"):
    putEnv("XDG_SESSION_TYPE", "wayland")
  if not existsEnv("XDG_CURRENT_DESKTOP"):
    putEnv("XDG_CURRENT_DESKTOP", "nimdow-wl")
  if not existsEnv("XDG_SESSION_DESKTOP"):
    putEnv("XDG_SESSION_DESKTOP", "nimdow-wl")

  var vars: seq[string]
  for v in exportedVars:
    if existsEnv(v):
      vars.add v
  if systemd:
    vars.insert "--systemd"
  if not run("dbus-update-activation-environment", vars):
    log "could not export the session environment to D-Bus/systemd", lvlWarn
  if not systemd:
    if findExe("dex").len == 0:
      log "no systemd user session and no dex: XDG autostart entries are not run"
    elif not spawnSessionProgram("exec dex --autostart --environment nimdow-wl"):
      log "could not start dex (XDG autostart disabled)", lvlWarn
    return

  # Portals started before the environment was exported (e.g. activated by
  # an early D-Bus call) cannot open the display: restart them if they run.
  discard run("systemctl", ["--user", "--no-block", "try-restart",
    "xdg-desktop-portal-gtk.service", "xdg-desktop-portal.service"])

  started = run("systemctl", ["--user", "--no-block", "start", sessionTarget])
  if not started:
    log "could not start " & sessionTarget & " (XDG autostart disabled)", lvlWarn

proc stopSession*() =
  if started:
    started = false
    discard run("systemctl", ["--user", "--no-block", "stop", sessionTarget])

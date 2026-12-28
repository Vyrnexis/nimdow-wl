## Restarting after a crash. River keeps running without its window manager, but
## the session is unusable then: no key binding works. So nimdow-wl replaces
## itself with a fresh process image (same PID, so the children stay its own).
##
## Everything `reexec` needs is prepared in `armRestart`, because it is also
## called from the handler of a fatal signal, where nothing may be allocated.

import std/[os, posix, strutils, times]

import logger, spawn

const
  ## "<quick restarts in a row> <start time> <autostart process groups...>"
  StateVar = "NIMDOW_RESTART"
  ## Set to any value to die on a crash instead (e.g. to get a core dump).
  DisableVar = "NIMDOW_NO_RESTART"
  ## A crash within this time of the start counts as a quick one ...
  QuickSeconds = 10
  ## ... and after this many in a row nimdow-wl gives up.
  MaxQuick = 3

var
  armed = false
  exe: cstring
  argv, envp: cstringArray
  quickRestarts = 0
  wasRestarted = false

proc restarted*(): bool =
  ## Whether this instance took over from one that crashed.
  wasRestarted

proc readRestartState*() =
  ## Call first: takes the state of the crashed instance (if any) out of the
  ## environment, so that programs started from here do not inherit it.
  let fields = getEnv(StateVar).splitWhitespace()
  delEnv(StateVar)
  if fields.len < 2:
    return
  wasRestarted = true
  try:
    if epochTime() - parseFloat(fields[1]) < QuickSeconds:
      quickRestarts = parseInt(fields[0]) + 1
    for field in fields[2 .. ^1]:
      trackSessionProgram(parseInt(field).Pid)
  except ValueError:
    discard

proc reexec*() =
  ## Replaces the process with a new instance; returns only if that is not
  ## possible (or not wanted). Async-signal-safe.
  if not armed:
    return
  armed = false
  # The new instance starts its own.
  endStatusProgram()
  # The mask survives execve, and a signal is blocked inside its own handler.
  var none, previous: Sigset
  discard sigemptyset(none)
  discard sigprocmask(SIG_SETMASK, none, previous)
  discard execve(exe, argv, envp)

proc onFatalSignal(sig: cint) {.noconv.} =
  const message = "nimdow-wl crashed (fatal signal); restarting\n"
  discard write(STDERR_FILENO, message.cstring, message.len)
  reexec()
  # Not restarted: die of the signal, as without a handler.
  discard signal(sig, SIG_DFL)
  discard kill(getpid(), sig)

proc armRestart*() =
  ## Call when the session is up (environment exported, autostart done).
  if existsEnv(DisableVar):
    return
  if quickRestarts >= MaxQuick:
    log "Crashed " & $quickRestarts & " times in a row right after the start: " &
      "not restarting again", lvlError
    return
  let state = $quickRestarts & " " & $epochTime() & " " & sessionProgramPids().join(" ")
  var env = @[StateVar & "=" & state]
  for name, value in envPairs():
    env.add name & "=" & value
  exe = allocCStringArray([getAppFilename()])[0]
  argv = allocCStringArray(@[getAppFilename()] & commandLineParams())
  envp = allocCStringArray(env)
  armed = true
  var sa: Sigaction
  sa.sa_handler = onFatalSignal
  discard sigemptyset(sa.sa_mask)
  for sig in [SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGABRT]:
    discard sigaction(sig, sa)

proc crashed*(where: string) =
  ## Call from an `except Exception` around code that must not fail: logs the
  ## current exception and restarts. Exits when that is not possible.
  log "Crashed in " & where & ": " & getCurrentExceptionMsg() & "\n" &
    getCurrentException().getStackTrace(), lvlError
  reexec()
  quit(1)

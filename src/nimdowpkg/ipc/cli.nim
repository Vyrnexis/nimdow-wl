import
  os,
  net,
  strutils,
  strformat

import
  ipc,
  ../config/configloader,
  ../wm/commands,
  ../sys/logger

const nimbleFile = staticRead("../../../nimdow.nimble")
  ## The single source of the version.

proc nimbleVersion(nimble: string): string =
  for line in nimble.splitLines:
    let line = line.strip
    if line.startsWith("version"):
      let first = line.find('"')
      let last = line.rfind('"')
      if first >= 0 and last > first:
        return line[first + 1 ..< last]
  raise newException(ValueError, "no version found in nimdow.nimble")

const version* = "v" & nimbleVersion(nimbleFile)
const commit* = getEnv("LATEST_COMMIT")

proc handleWMCommand(commandStr: string): bool =
  ## Returns if the command was sent.
  var socket: Socket
  try:
    socket = connectToRunning()
  except CatchableError:
    log "Failed to connect to live socket: " & getCurrentExceptionMsg(), lvlError
    return false

  let message = fmt"{ipcPrefix} {commandStr}"
  let success = socket.trySend(message)
  if not success:
    log "Failed to send message to socket", lvlError

  socket.close()
  return success

proc handleSpecialCommand(strArr: seq[string]): bool =
  ## Returns if nimdow-wl execution should continue.
  if strArr.len < 1:
    return true

  case strArr[0]:
    of "v", "version":
      if commit.len > 0:
        echo fmt"nimdow-wl {version} - Commit {commit}"
      else:
        echo fmt"nimdow-wl {version}"
    of "c", "config":
      if strArr.len < 2:
        log "config needs a path: nimdow-wl --config <path>", lvlError
        quit(1)
      configloader.configLoc = strArr[1]
      return true
    else:
      log "Unknown command: " & strArr[0], lvlError
      quit(1)
  return false

proc parseArguments(args: seq[string]): seq[string] =
  ## The command (leading dashes dropped, "--name=value" and "--name:value" split)
  ## followed by its arguments, taken literally: they may start with a dash
  ## ("--status -50%"). A "--" before the arguments is dropped.
  var rest = 0
  for index, arg in args:
    rest = index + 1
    if arg == "--":
      continue
    if arg.startsWith('-'):
      let option = arg.strip(trailing = false, chars = {'-'})
      let split = option.find({'=', ':'})
      if split >= 0:
        result.add option[0 ..< split]
        if split + 1 < option.len:
          result.add option[split + 1 .. ^1]
      else:
        result.add option
    else:
      result.add arg
    break
  if rest < args.len and args[rest] == "--":
    inc rest
  result.add args[rest .. ^1]

proc handleCommandLineParams*(): bool =
  ## Executes actions based on cli params.
  ## Returns if nimdow-wl is intended to be ran normally.
  ## Exits with code 1 when the command cannot be sent or is unknown.
  var strArr = parseArguments(commandLineParams())

  # The running instance has another working directory: send an absolute path.
  if strArr.len > 1 and strArr[0].toLowerAscii == "dumpstate":
    strArr[1] = absolutePath(strArr[1])

  if strArr.len == 0:
    return true

  let commandStr = strArr.join(" ")
  # The first param must be a valid command to be sent.
  if parseCommand(strArr[0].toLowerAscii).isSome:
    if not handleWMCommand(commandStr):
      quit(1)
    return false
  return handleSpecialCommand(strArr)

import
  os,
  strutils

import
  ipc,
  ../config/configloader,
  ../sys/logger,
  ../wm/commands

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

const usage = """
Usage: nimdow-wl [OPTION]             start the window manager (inside River: river -c nimdow-wl)
       nimdow-wl [--]COMMAND [ARG]    control the running instance

Options:
  -h, --help                show this help
  -v, --version             show the version
  -c, --config FILE         start with another config file
  --check-config [FILE]     print what is wrong with a config file, without applying it

Commands:
  --status TEXT             set the status text of the bar
  --reload-config           reload the config file and print its problems
  --dump-state [FILE]       print the state as JSON (or write it to FILE)
  --subscribe               print the state now and whenever it changes, one line of JSON each
  --go-to-tag N             view tag N (1-9)
  --CONTROL [N]             any control that can be bound to a key

Controls:
$1
Case, dashes and underscores do not matter: --goToTag 3 and gototag 3 are the same.
The exit status is 1 when the command failed. See nimdow-wl(1) for the details."""

proc controlList(): string =
  ## The control names, wrapped to the terminal width.
  var line = " "
  for command in WMCommand:
    if command in {wmcStatus, wmcDumpState}:
      continue
    let name = command.dashedName
    if line.len + 1 + name.len > 90:
      result.add line & "\n"
      line = " "
    line.add " " & name
  result.add line & "\n"

proc fail(message: string) {.noreturn.} =
  stderr.writeLine "nimdow-wl: " & message
  quit(1)

proc runCommand(command: WMCommand, arguments: seq[string]) =
  ## Has the running instance run the command and prints its reply.
  var reply: tuple[ok: bool, text: string]
  try:
    reply = request((@[ipcPrefix, $command] & arguments).join(" "))
  except CatchableError:
    fail getCurrentExceptionMsg()
  if not reply.ok:
    fail reply.text
  if reply.text.len > 0:
    echo reply.text

proc subscribe() =
  try:
    printStream(subscribeMessage)
  except CatchableError:
    fail getCurrentExceptionMsg()

proc checkConfig(path: string) {.noreturn.} =
  ## Prints the problems; exits with 1 if there are any.
  logger.silent = true
  configloader.configLoc = path
  let name = if path.len > 0: path else: "built-in config"
  let problems = collectProblems:
    try:
      let config = newConfig()
      for command in WMCommand:
        config.configureAction($command, proc(combo: KeyCombo) = discard)
      if not config.load(loadConfigFile(strict = true)):
        log "[controls] is invalid or there are no key bindings", lvlError
    except Exception:
      log getCurrentExceptionMsg(), lvlError
  for problem in problems:
    stderr.writeLine name & ": " & problem
  if problems.len == 0:
    echo name & ": no problems found"
  quit(if problems.len > 0: 1 else: 0)

proc handleOption(option: string, arguments: seq[string]): bool =
  ## Returns if nimdow-wl execution should continue.
  case option.toLowerAscii
  of "h", "help":
    echo usage % controlList()
  of "v", "version":
    echo "nimdow-wl ", version, (if commit.len > 0: " - Commit " & commit else: "")
  of "check-config", "checkconfig", "check_config":
    checkConfig(if arguments.len > 0: arguments[0] else: existingConfigPath())
  of "subscribe":
    subscribe()
  of "c", "config":
    if arguments.len == 0:
      fail "--config needs a file: nimdow-wl --config FILE"
    configloader.configLoc = arguments[0]
    return true
  else:
    fail "unknown command \"" & option & "\"; see nimdow-wl --help"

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
  ## Exits with code 1 when the command failed or is unknown.
  var args = parseArguments(commandLineParams())
  if args.len == 0:
    return true

  let command = parseCommand(args[0])
  if command.isNone:
    return handleOption(args[0], args[1 .. ^1])

  # The running instance has another working directory: send an absolute path.
  if command.get == wmcDumpState and args.len > 1:
    args[1] = absolutePath(args[1])
  runCommand(command.get, args[1 .. ^1])

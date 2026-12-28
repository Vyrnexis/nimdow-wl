import
  os,
  logging,
  strutils,
  times

export logging

var
  logger: RollingFileLogger
  ## Opening the log file failed: not retried on every message.
  openFailed: bool
  enabled*: bool = false
  ## Nothing is printed (the messages are still collected).
  silent*: bool
  ## While positive, warnings and errors are also kept in `problems`.
  collecting: int
  problems: seq[string]

proc writeLog(module, message: string, level: Level) =
  let line = "[$# $#][$#]: $#" % [getDateStr(), getClockStr(), module, message]
  let output = "$# $#" % [LevelNames[level], line]
  if collecting > 0 and level >= lvlWarn:
    problems.add message
  # A closed terminal or a full disk must not take the window manager down.
  try:
    if silent:
      discard
    elif level >= lvlWarn:
      stderr.writeLine output
    else:
      echo output
  except IOError:
    discard

  if enabled:
    if logger == nil and not openFailed:
      try:
        logger = newRollingFileLogger(getHomeDir() & ".nimdow-wl.log", fmAppend)
      except:
        openFailed = true
        let err = getCurrentExceptionMsg()
        echo "Failed to open log file for logging:"
        echo err

    if logger != nil:
      try:
        logger.log(level, line)
        # Warnings and errors are flushed at once, so they survive a crash.
        if level >= lvlWarn:
          logger.file.flushFile()
      except IOError:
        discard

template log*(message: string, level: Level = lvlInfo) =
  ## Debug messages are only formatted (the message is not even evaluated) and
  ## echoed while logging is enabled.
  if level != lvlDebug or enabled:
    const module = instantiationInfo().filename[0 .. ^5]
    writeLog(module, message, level)

proc startCollecting*(): int =
  ## See `collectProblems`.
  inc collecting
  problems.len

proc stopCollecting*(start: int): seq[string] =
  result = problems[start .. ^1]
  dec collecting
  if collecting == 0:
    problems.setLen 0

template collectProblems*(body: untyped): seq[string] =
  ## Runs `body` and returns the warnings and errors it logged, to show them to
  ## the user (a command's reply, the config problems panel). Calls may nest.
  let start = startCollecting()
  var found: seq[string]
  try:
    body
  finally:
    found = stopCollecting(start)
  found

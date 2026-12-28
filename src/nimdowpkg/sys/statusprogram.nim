## Runs the `[status]` command: its output goes to the bar, clicks go back to it
## (i3bar protocol), and it is started again when it ends.

import std/[monotimes, options, os, posix, times]

import logger, spawn
import ../bar/statusreader

const
  ## Wait before a restart. Doubled each time the program ended soon after its start.
  MinDelay = 1
  MaxDelay = 60
  QuickSeconds = 10

var PIPE_BUF {.importc, header: "<limits.h>".}: cint

type
  StatusProgram* = ref object
    command*: string
    ## The last status it printed.
    text*: string
    reader: StatusReader
    ## Our ends of its standard output and input (-1: not running).
    output, input: cint
    startedAt, restartAt: MonoTime
    delay: int
    clicksOpened, clickSent: bool
    ## Called with the new text.
    onText: proc(text: string) {.closure.}
    ## Called before the output's fd is closed.
    onClose*: proc(fd: int) {.closure.}

proc fd*(this: StatusProgram): int = this.output.int

proc newPipe(): array[2, cint] =
  if pipe(result) != 0:
    raiseOSError(osLastError())
  for fd in result:
    discard fcntl(fd, F_SETFD, FD_CLOEXEC)

proc start(this: StatusProgram) =
  this.reader = StatusReader()
  this.clicksOpened = false
  this.startedAt = getMonoTime()
  this.restartAt = this.startedAt + initDuration(seconds = this.delay)
  var toUs, toProgram: array[2, cint]
  try:
    toUs = newPipe()
    try:
      toProgram = newPipe()
    except OSError:
      discard close(toUs[0])
      discard close(toUs[1])
      raise
  except OSError:
    log "status command: " & getCurrentExceptionMsg(), lvlError
    return
  for fd in [toUs[0], toProgram[1]]:
    discard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) or O_NONBLOCK)
  let started = spawnStatusProgram(this.command, toProgram[0], toUs[1])
  discard close(toProgram[0])
  discard close(toUs[1])
  this.output = toUs[0]
  this.input = toProgram[1]
  if not started:
    # The output is at its end, so this is retried like a program that ended.
    log "status command: could not be started", lvlError

proc newStatusProgram*(command: string, onText: proc(text: string) {.closure.}): StatusProgram =
  result = StatusProgram(
    command: command, onText: onText, output: -1, input: -1, delay: MinDelay
  )
  result.start()

proc halt(this: StatusProgram) =
  if this.output >= 0:
    if this.onClose != nil:
      this.onClose(this.output.int)
    discard close(this.output)
    discard close(this.input)
    this.output = -1
    this.input = -1
  endStatusProgram()

proc stop*(this: StatusProgram) =
  this.onText = nil
  this.halt()

proc show(this: StatusProgram, text: string) =
  this.text = text
  if this.onText != nil:
    this.onText(text)

proc ended(this: StatusProgram) =
  ## Its output was closed. What it showed last stays until it runs again.
  this.halt()
  let now = getMonoTime()
  if now - this.startedAt >= initDuration(seconds = QuickSeconds):
    this.delay = MinDelay
  log "The status command ended, starting it again in " & $this.delay & " s", lvlWarn
  this.restartAt = now + initDuration(seconds = this.delay)
  this.delay = min(this.delay * 2, MaxDelay)
  if this.text.len == 0:
    this.show("status command failed")

proc send(this: StatusProgram, message: string): bool =
  ## Dropped when the program does not read its input: a write up to PIPE_BUF
  ## is done completely or not at all.
  let line = message & "\n"
  this.input >= 0 and line.len <= PIPE_BUF and
    write(this.input, line.cstring, line.len) == line.len

proc read*(this: StatusProgram) =
  ## Call when the output is readable. One read per call, so that a program
  ## which never stops printing cannot block the window manager.
  if this.output < 0:
    return
  var data = newString(64 * 1024)
  let count = read(this.output, addr data[0], data.len)
  if count < 0:
    if errno notin [EAGAIN, EINTR]:
      this.ended()
    return
  if count == 0:
    this.ended()
    return
  data.setLen count
  let text = this.reader.feed(data)
  if this.reader.wantsClicks and not this.clicksOpened:
    # The events are the elements of an endless array.
    this.clickSent = false
    this.clicksOpened = this.send("[")
  if text.isSome:
    this.show(text.get)

proc click*(this: StatusProgram, segment: int, click: BlockClick) =
  let message = this.reader.clickMessage(segment, click)
  if message.len > 0 and this.clicksOpened and
      this.send(if this.clickSent: "," & message else: message):
    this.clickSent = true

proc timeoutMs*(this: StatusProgram): int =
  ## Until the next restart (-1: it is running).
  if this.output >= 0: -1
  else: max(0, (this.restartAt - getMonoTime()).inMilliseconds.int + 1)

proc fireTimer*(this: StatusProgram) =
  if this.output < 0 and getMonoTime() >= this.restartAt:
    # (At least `MinDelay` after it was asked to end.)
    killEndedStatusProgram()
    this.start()

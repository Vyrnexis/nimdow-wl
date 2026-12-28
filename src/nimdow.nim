import
  std/exitprocs,
  std/posix,
  os,
  net,
  selectors,
  strutils

import
  nimdowpkg/wm/windowmanager,
  nimdowpkg/tray/tray,
  nimdowpkg/config/configloader,
  nimdowpkg/ipc/cli,
  nimdowpkg/ipc/ipc,
  nimdowpkg/ipc/incoming,
  nimdowpkg/ipc/subscribers,
  nimdowpkg/wm/commands,
  nimdowpkg/sys/spawn,
  nimdowpkg/sys/session,
  nimdowpkg/sys/configwatch,
  nimdowpkg/sys/restart,
  nimdowpkg/sys/statusprogram,
  nimdowpkg/sys/logger

from parsetoml import TomlTable

proc handleCommand(message: string, windowmanager: WindowManager): tuple[ok: bool, text: string] =
  ## Runs the action for an IPC message: `nimdow-ipc <command> [argument]`.
  ## The argument (e.g. a tag number for `goToTag`) is passed as the key.
  ## It is everything after the command, whitespace included (a status text,
  ## a path). Returns the reply: output, or the problems that were logged.
  let parts = message.split(' ', maxsplit = 2)
  if parts.len < 2 or parts[0] != ipcPrefix:
    return (false, "malformed command")
  let
    command = parseCommand(parts[1])
    arg = if parts.len > 2: parts[2] else: ""
  if command.isNone:
    return (false, "unknown command \"" & parts[1] & "\"")
  if command.get == wmcDumpState and arg.len == 0:
    return (true, windowmanager.stateJson())

  let problems = collectProblems:
    if command.get == wmcStatus:
      if windowmanager.setStatus(arg):
        windowmanager.markDirty()
    else:
      windowmanager.runIpcAction(command.get, arg)
  (problems.len == 0, problems.join("\n"))

proc acceptClient(ipcSocket: Socket, incoming: var Incoming, selector: Selector[int]) =
  var client: Socket
  try:
    ipcSocket.accept(client, flags = {})
  except CatchableError:
    # The client went away (or nothing is pending after all).
    return
  incoming.add(client, selector)

proc serveClient(
  client: Socket, message: string, windowmanager: WindowManager, subscribers: var Subscribers
) =
  ## Handles one command of the command line client. Whatever goes wrong in
  ## there must not take the window manager down.
  var keepOpen = false
  try:
    if message == subscribeMessage:
      keepOpen = client.startStream()
      if keepOpen:
        subscribers.add client
    else:
      let reply = handleCommand(message, windowmanager)
      client.sendReply(reply.ok, reply.text)
  except Exception:
    log "IPC command failed: " & getCurrentExceptionMsg(), lvlError
    client.sendReply(false, getCurrentExceptionMsg())
  finally:
    if not keepOpen:
      client.close()

proc fatal(msg: string) {.noreturn.} =
  stderr.writeLine msg
  quit(1)

var
  quitRequested = false
  ## Write end of the pipe that wakes the event loop on SIGTERM/SIGINT/SIGHUP.
  quitPipeWrite: cint = -1

proc onQuitSignal(sig: cint) {.noconv.} =
  ## Async-signal-safe: sets a flag and writes a byte to the self-pipe.
  let savedErrno = errno
  quitRequested = true
  var byte = 1'u8
  discard write(quitPipeWrite, addr byte, 1)
  errno = savedErrno

proc installQuitHandlers(): cint =
  ## Makes SIGTERM, SIGINT and SIGHUP end the event loop (so the exit procs run).
  ## Returns the read end of the self-pipe.
  var fds: array[2, cint]
  if pipe(fds) != 0:
    return -1
  for fd in fds:
    discard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) or O_NONBLOCK)
    discard fcntl(fd, F_SETFD, FD_CLOEXEC)
  quitPipeWrite = fds[1]
  var sa: Sigaction
  sa.sa_handler = onQuitSignal
  discard sigemptyset(sa.sa_mask)
  discard sigaction(SIGTERM, sa)
  discard sigaction(SIGINT, sa)
  discard sigaction(SIGHUP, sa)
  return fds[0]

proc runEventLoop(nimdow: WindowManager, ipcSocket: Socket, quitFd: cint) =
  ## Runs until a quit signal. Without IPC `ipcSocket` is nil.
  let
    ipcSocketFd = if ipcSocket != nil: ipcSocket.getFd().int else: -1
    selector = newSelector[int]()
    display = nimdow.display
    displayFd = display.fd().int

  # The selector's data is unused: events are told apart by their fd.
  selector.registerHandle(displayFd, {Event.Read}, 0)
  if ipcSocketFd >= 0:
    selector.registerHandle(ipcSocketFd, {Event.Read}, 0)
  if quitFd >= 0:
    selector.registerHandle(quitFd.int, {Event.Read}, 0)
  var configWatch = watchConfig(configloader.configLoc)
  if configWatch.fd >= 0:
    selector.registerHandle(configWatch.fd, {Event.Read}, 0)

  # What each handle is registered for (the selector is only told about changes).
  var
    displayWanted: set[Event] = {Event.Read}
    # The tray's D-Bus connection (-1 while it is not registered with the selector).
    trayFd = -1
    trayWanted: set[Event]
    # The output of the [status] command (-1 as above).
    statusFd = -1
    subscribers: Subscribers
    incoming: Incoming

  while not quitRequested:
    # Standard libwayland read protocol: dispatch whatever is queued, flush our
    # requests, wait for the sockets, then read and dispatch.
    if not display.prepareRead(): fatal "failed to dispatch Wayland events"

    var flushed = true
    if display.flush() < 0:
      if errno != EAGAIN:
        display.cancelRead()
        fatal "flush failed"
      flushed = false
    let displayInterest =
      if flushed: {Event.Read} else: {Event.Read, Event.Write}
    if displayInterest != displayWanted:
      selector.updateHandle(displayFd, displayInterest)
      displayWanted = displayInterest

    # The D-Bus connection: wait for what sd-bus asks for, wake up for its
    # timeouts and for the tray's debounced refetches.
    var timeout = -1
    let tray = nimdow.tray
    if tray != nil and tray.alive:
      let events = tray.events()
      var wanted: set[Event] = {Event.Read}
      if (events and POLLOUT.int) != 0: wanted.incl Event.Write
      if trayFd < 0:
        trayFd = tray.fd()
        selector.registerHandle(trayFd, wanted, 0)
        trayWanted = wanted
        # The fd must leave the selector before the bus closes it.
        tray.onClose = proc(fd: int) =
          if trayFd == fd:
            try:
              selector.unregister(fd)
            except CatchableError:
              discard
            trayFd = -1
      elif wanted != trayWanted:
        selector.updateHandle(trayFd, wanted)
        trayWanted = wanted
      timeout = tray.timeoutMs()

    # The [status] command: its output, and when to start it again.
    let status = nimdow.statusProgram
    if status != nil:
      if statusFd < 0 and status.fd >= 0:
        statusFd = status.fd
        selector.registerHandle(statusFd, {Event.Read}, 0)
        # The fd must leave the selector before it is closed (and reused).
        status.onClose = proc(fd: int) =
          if statusFd == fd:
            try:
              selector.unregister(fd)
            except CatchableError:
              discard
            statusFd = -1
      let restart = status.timeoutMs()
      if restart >= 0 and (timeout < 0 or restart < timeout):
        timeout = restart

    let reloadDue = configWatch.timeoutMs()
    if reloadDue >= 0 and (timeout < 0 or reloadDue < timeout):
      timeout = reloadDue

    let menuTimeout = nimdow.timerTimeoutMs()
    if menuTimeout >= 0 and (timeout < 0 or menuTimeout < timeout):
      timeout = menuTimeout

    let clientTimeout = incoming.timeoutMs()
    if clientTimeout >= 0 and (timeout < 0 or clientTimeout < timeout):
      timeout = clientTimeout

    subscribers.publish(proc(): string = nimdow.stateJson())
    let publishDue = subscribers.timeoutMs()
    if publishDue >= 0 and (timeout < 0 or publishDue < timeout):
      timeout = publishDue

    var displayReadable, ipcReadable, statusReadable = false
    for event in selector.select(timeout):
      if event.fd == displayFd:
        if Event.Read in event.events or Event.Error in event.events:
          displayReadable = true
      elif ipcSocketFd >= 0 and event.fd == ipcSocketFd:
        ipcReadable = true
      elif event.fd == configWatch.fd:
        configWatch.read()
      elif event.fd == statusFd:
        statusReadable = true
      elif quitFd >= 0 and event.fd == quitFd.int:
        quitRequested = true

    # Whatever woke us up may change the state: compared in `publish`.
    subscribers.touch()

    if displayReadable:
      if display.readEvents() < 0: fatal "failed to read Wayland events"
    else:
      display.cancelRead()

    # Before the IPC commands, which may replace the program.
    if status != nil:
      if statusReadable:
        status.read()
      status.fireTimer()

    if ipcReadable:
      ipcSocket.acceptClient(incoming, selector)
    incoming.receive(selector, proc(client: Socket, message: string) =
      client.serveClient(message, nimdow, subscribers))

    # After the IPC commands: one of them may have reloaded it already.
    if configWatch.changed(configloader.loadedText):
      nimdow.runIpcAction(wmcReloadConfig, "")

    # Always processed (not only when readable): sd-bus may have queued
    # messages or timeouts, and due refetches run here. Never blocks.
    if tray != nil and tray.alive:
      tray.process()

    nimdow.fireTimers()

    if display.dispatchPending() < 0: fatal "failed to dispatch Wayland events"

when isMainModule:
  if not cli.handleCommandLineParams():
    quit()
  readRestartState()

  let loadedConfig = newConfig()

  # Falls back to the built-in default config if the user's file is broken,
  # unless the file was given with --config: then a broken file is fatal.
  let explicitConfig = configloader.configLoc
  if explicitConfig.len == 0:
    configloader.configLoc = findConfigPath()
  var configTable: TomlTable
  let problems = collectProblems:
    try:
      configTable = loadConfigFile(strict = explicitConfig.len > 0)
    except Exception:
      fatal "Failed to load config \"" & explicitConfig & "\": " & getCurrentExceptionMsg()

  let quitFd = installQuitHandlers()

  var nimdow: WindowManager
  try:
    nimdow = newWindowManager(loadedConfig, configTable, problems)
  except CatchableError:
    fatal getCurrentExceptionMsg()

  # Only set once the IPC socket exists: the socket file is removed on exit.
  var ipcSocket: Socket

  addExitProc(proc() =
    if ipcSocket != nil:
      discard tryRemoveFile(ipc.socketLoc)
    stopSessionPrograms()
    # The session helpers are waited for: no reaper then.
    discard signal(SIGCHLD, SIG_DFL)
    stopSession()
  )

  log "Starting nimdow-wl " & version

  # Listen before anything is started, so early clients can already connect.
  # IPC is optional: without it nimdow-wl runs, but cannot be controlled from
  # the command line.
  try:
    ipcSocket = ipc.initIPCSocket()
  except CatchableError:
    log "IPC disabled, could not create the socket: " & getCurrentExceptionMsg(), lvlError

  # Export the display to systemd/D-Bus and start XDG autostart. Runs before
  # the child reaper is installed: the helpers are waited for.
  startSession(resume = restarted())

  # Reap spawned processes (autostart and key bindings).
  installChildReaper()

  nimdow.startTray()

  if not restarted():
    try:
      loadedConfig.runAutostartCommands(configTable)
    except Exception:
      log getCurrentExceptionMsg(), lvlError

  # From here on a crash restarts nimdow-wl: without it the session is unusable.
  armRestart()
  nimdow.syncStatusProgram()
  try:
    nimdow.runEventLoop(ipcSocket, quitFd)
  except Exception:
    crashed("the event loop")

  log "Shutting down"
  quit(0)

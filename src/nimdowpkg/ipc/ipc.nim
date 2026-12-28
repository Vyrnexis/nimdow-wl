import
  os,
  net,
  nativesockets,
  strutils,
  strformat,
  algorithm,
  times

from posix import kill, errno, recv, send, shutdown, poll, TPollfd, Pid, ESRCH, EINTR, EAGAIN,
  POLLIN, POLLOUT, POLLHUP, POLLERR, MSG_NOSIGNAL, STDOUT_FILENO, SIGPIPE, SIG_DFL, signal, SHUT_WR,
  stat, Stat, mkdir, getuid, S_IRWXU, EEXIST, Mode

import ../sys/logger

const
  ipcPrefix* = "nimdow-ipc"
  ## Keeps the connection open for the state, see `subscribers.nim`.
  subscribeMessage* = ipcPrefix & " subscribe"
  socketPrefix = "ipc-socket."
  ## Longest accepted IPC message.
  MaxMessageLength = 64 * 1024
  ## A client that is silent for this long is dropped (milliseconds).
  ClientTimeoutMs = 20
  ## How long the running instance may take to answer a command (milliseconds).
  ReplyTimeoutMs = 5000
  ## First line of a reply; the text (output or problems) follows.
  replyOk = "nimdow-reply ok"
  replyFailed = "nimdow-reply failed"

let
  ## Without XDG_RUNTIME_DIR the sockets live in a private directory of /tmp.
  privateDir = not existsEnv("XDG_RUNTIME_DIR")
  socketDir =
    if privateDir: fmt"/tmp/nimdow-wl-{getuid()}"
    else: getEnv("XDG_RUNTIME_DIR") & "/nimdow-wl"
  pid = getCurrentProcessId()
  ## The Wayland display is part of the name, so that a client reaches the
  ## instance of its own session. (The variable may also hold a path.)
  display = extractFilename(getEnv("WAYLAND_DISPLAY"))
  socketLoc* = socketDir / socketPrefix & $pid & (if display.len > 0: "." & display else: "")

proc parseSocketName*(name: string): tuple[pid: int, display: string] =
  ## The parts of `ipc-socket.<pid>[.<display>]`; the PID is -1 for other files.
  result.pid = -1
  if not name.startsWith(socketPrefix):
    return
  let parts = name[socketPrefix.len .. ^1].split('.', maxsplit = 1)
  try:
    result.pid = parseInt(parts[0])
  except ValueError:
    return
  if parts.len > 1:
    result.display = parts[1]

proc servesDisplay*(socketDisplay, wanted: string): bool =
  ## Whether a client on display `wanted` may talk to the socket. Outside of a
  ## Wayland session ("") any will do; a socket without display is of 0.8.0 or older.
  wanted.len == 0 or socketDisplay.len == 0 or socketDisplay == wanted

proc isAlive(pid: int): bool =
  ## Whether a process with this PID exists (EPERM: it does, but is not ours).
  pid > 0 and (kill(pid.Pid, 0) == 0 or errno != ESRCH)

proc checkSocketDir() =
  ## The /tmp directory must be ours and closed to others (anybody could have
  ## created it first). Raises OSError.
  if not privateDir:
    return
  var st: Stat
  if stat(socketDir.cstring, st) != 0 or st.st_uid != getuid() or (st.st_mode.int and 0o077) != 0:
    raise newException(OSError, socketDir & " is not a private directory of this user")

proc findSocketPaths(): seq[string] =
  ## The sockets of live instances on our display, newest first. A live PID can
  ## belong to an unrelated process that reused it (a stale socket): try them in order.
  checkSocketDir()
  var found: seq[(times.Time, string)]
  for kind, filePath in walkDir(socketDir):
    let socket = parseSocketName(extractFilename(filePath))
    if kind != pcFile or not socket.pid.isAlive() or
        not socket.display.servesDisplay(display):
      continue
    try:
      found.add (getLastModificationTime(filePath), filePath)
    except OSError:
      discard
  found.sort(proc(a, b: (times.Time, string)): int = cmp(b[0], a[0]))
  for (_, filePath) in found:
    result.add filePath

proc connectToRunning*(): Socket =
  ## A socket connected to the running instance: the newest socket that accepts
  ## the connection. Raises OSError when none does.
  var lastError = "no running instance found in " & socketDir
  if display.len > 0:
    lastError.add " for WAYLAND_DISPLAY=" & display
  for path in findSocketPaths():
    let socket = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
    try:
      socket.connectUnix(path)
      return socket
    except OSError:
      lastError = path & ": " & getCurrentExceptionMsg()
      socket.close()
  raise newException(OSError, lastError)

proc deleteOldIPCSockets() =
  ## Removes the sockets of instances that are no longer running.
  for kind, filePath in walkDir(socketDir):
    let owner = parseSocketName(extractFilename(filePath)).pid
    if kind == pcFile and owner >= 0 and not owner.isAlive():
      discard tryRemoveFile(filePath)
  # A leftover of an earlier process that had our PID.
  discard tryRemoveFile(socketLoc)

proc initIPCSocket*(): Socket =
  ## Creates and initializes a non-blocking socket at socketLoc.
  ## This proc can raise an Exception.
  if mkdir(socketDir.cstring, Mode(S_IRWXU)) != 0 and errno != EEXIST:
    raiseOSError(osLastError())
  checkSocketDir()
  deleteOldIPCSockets()

  result = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
  result.bindUnix(socketLoc)
  result.listen()
  # accept() must never block the event loop.
  result.getFd().setBlocking(false)
  log fmt"Created ipc socket: {socketLoc}"

proc waitFor(fd: SocketHandle, events: cshort, deadline: float): bool =
  ## Waits until the socket is ready; false when the deadline passed.
  while true:
    let remaining = int((deadline - epochTime()) * 1000)
    if remaining <= 0:
      return false
    var pfd = TPollfd(fd: fd.cint, events: events)
    let ready = poll(addr pfd, 1, remaining.cint)
    if ready > 0:
      return true
    if ready == 0 or errno != EINTR:
      return false

proc receiveAll(
  socket: Socket, timeoutMs, maxLength: int
): tuple[complete: bool, text: string] =
  ## Reads until the peer closes its side. Not `complete` on a timeout, an
  ## overflow or an error.
  let
    fd = socket.getFd()
    deadline = epochTime() + timeoutMs / 1000
  fd.setBlocking(false)
  var buffer: array[4096, char]
  while result.text.len < maxLength:
    let received = recv(fd, addr buffer[0], buffer.len, 0)
    if received > 0:
      let start = result.text.len
      result.text.setLen(start + received)
      copyMem(addr result.text[start], addr buffer[0], received)
    elif received == 0:
      result.complete = true
      return
    elif errno == EAGAIN:
      if not fd.waitFor(POLLIN, deadline):
        return
    elif errno != EINTR:
      return

proc sendAll(socket: Socket, text: string, timeoutMs: int): bool =
  let
    fd = socket.getFd()
    deadline = epochTime() + timeoutMs / 1000
  fd.setBlocking(false)
  var sent = 0
  while sent < text.len:
    # MSG_NOSIGNAL: the peer may be gone, which must not raise SIGPIPE.
    let count = send(fd, unsafeAddr text[sent], text.len - sent, MSG_NOSIGNAL)
    if count > 0:
      sent += count
    elif errno == EAGAIN:
      if not fd.waitFor(POLLOUT, deadline):
        return false
    elif errno != EINTR:
      return false
  return true

proc recvMessage*(client: Socket): string =
  ## Reads a client's message until it closes the connection, with a size and a
  ## time limit so a stalled client cannot freeze the window manager. Returns ""
  ## on a timeout, an overflow or an error: a truncated message must not run.
  let received = client.receiveAll(ClientTimeoutMs, MaxMessageLength)
  if received.complete:
    result = received.text

proc sendReply*(client: Socket, ok: bool, text: string) =
  ## Answers a command. A client that does not read it (as those of 0.8.0 and
  ## older) is not waited for longer than `ClientTimeoutMs`.
  discard client.sendAll(
    (if ok: replyOk else: replyFailed) & "\n" & text, ClientTimeoutMs
  )

proc startStream*(client: Socket): bool =
  ## Answers a subscription; the lines of the state follow.
  client.sendAll(replyOk & "\n", ClientTimeoutMs)

proc parseReply*(reply: string): tuple[ok: bool, text: string] =
  ## An instance of 0.8.0 or older closes the connection without a reply.
  if reply.len == 0:
    return (true, "")
  let lines = reply.split('\n', maxsplit = 1)
  (lines[0] == replyOk, if lines.len > 1: lines[1] else: "")

proc request*(message: string): tuple[ok: bool, text: string] =
  ## Sends a command to the running instance and waits for its reply. Raises
  ## OSError when there is no instance or it does not answer.
  let socket = connectToRunning()
  defer: socket.close()
  if not socket.sendAll(message, ReplyTimeoutMs):
    raise newException(OSError, "the running instance did not accept the command")
  discard shutdown(socket.getFd(), SHUT_WR)
  let reply = socket.receiveAll(ReplyTimeoutMs, high(int))
  if not reply.complete:
    raise newException(OSError, "the running instance did not answer")
  parseReply(reply.text)

proc printStream*(message: string) =
  ## Sends a command that is answered with an endless stream and prints that.
  ## Returns when nobody reads the output any more. Raises OSError when there is
  ## no instance, it refuses or it ends.
  let socket = connectToRunning()
  defer: socket.close()
  if not socket.sendAll(message, ReplyTimeoutMs):
    raise newException(OSError, "the running instance did not accept the command")
  let fd = socket.getFd()
  discard shutdown(fd, SHUT_WR)
  fd.setBlocking(true)
  # A closed pipe ends the client quietly.
  discard signal(SIGPIPE, SIG_DFL)
  var
    header: string
    started = false
    buffer: array[16 * 1024, char]
  while true:
    # Also wakes up when the reader of our output goes away.
    var pfds = [
      TPollfd(fd: fd.cint, events: POLLIN),
      TPollfd(fd: STDOUT_FILENO, events: 0)
    ]
    let ready = poll(addr pfds[0], 2, if started: -1 else: ReplyTimeoutMs)
    if ready < 0 and errno == EINTR:
      continue
    if ready == 0:
      raise newException(OSError, "the running instance did not answer")
    if (pfds[1].revents and (POLLERR or POLLHUP)) != 0:
      return
    let received = recv(fd, addr buffer[0], buffer.len, 0)
    if received < 0 and errno == EINTR:
      continue
    if received <= 0:
      if started:
        raise newException(OSError, "the running instance ended")
      let reply = parseReply(header)
      raise newException(OSError,
        if reply.ok or reply.text.len == 0: "the running instance did not answer"
        else: reply.text)
    var start = 0
    if not started:
      # A refusal is read to its end (above).
      for i in 0 ..< received:
        header.add buffer[i]
        if header == replyOk & "\n":
          started = true
          start = i + 1
          break
    if started and start < received:
      discard stdout.writeBuffer(addr buffer[start], received - start)
      stdout.flushFile()

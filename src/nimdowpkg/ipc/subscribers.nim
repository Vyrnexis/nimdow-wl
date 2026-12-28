## The clients of `nimdow-wl --subscribe`: each gets the state as one line of
## JSON, and again whenever it changed.

import std/[monotimes, nativesockets, net, times]

from std/posix import TPollfd, poll, send, errno, EAGAIN, EWOULDBLOCK, EINTR, POLLHUP, POLLERR,
  MSG_NOSIGNAL

const
  ## Changes that follow each other quickly (an animation) are sent as one.
  MinIntervalMs = 50
  ## When to try again to send to a client that does not keep up.
  RetryMs = 1000

type
  Subscriber = object
    socket: Socket
    ## The line that is being sent, and how much of it is.
    line: string
    sent: int
    ## Which state `line` holds.
    version: int
  Subscribers* = object
    clients: seq[Subscriber]
    state: string
    version: int
    ## Something happened since the state was last looked at.
    dirty: bool
    ## No new look at the state before this.
    due: MonoTime

proc flush(this: var Subscriber, state: string, version: int): bool =
  ## Sends what the socket takes, without waiting. A client that is behind gets
  ## the rest of its line and then the newest state, not those in between.
  ## False when the client is gone.
  while true:
    if this.sent == this.line.len:
      if this.version == version:
        return true
      this.line = state
      this.sent = 0
      this.version = version
    # MSG_NOSIGNAL: a client that is gone must not raise SIGPIPE.
    let count = send(this.socket.getFd(), addr this.line[this.sent],
      this.line.len - this.sent, MSG_NOSIGNAL)
    if count > 0:
      this.sent += count
    elif errno == EAGAIN or errno == EWOULDBLOCK:
      return true
    elif errno != EINTR:
      return false

proc isGone(this: Subscriber): bool =
  # Not only that it closed its writing side, as every client does (POLLRDHUP).
  var pfd = TPollfd(fd: this.socket.getFd().cint, events: 0)
  poll(addr pfd, 1, 0) > 0 and (pfd.revents and (POLLHUP or POLLERR)) != 0

proc add*(this: var Subscribers, client: Socket) =
  ## Takes the socket over. The client gets the current state with the next `publish`.
  # Clients that left are otherwise only noticed at the next change.
  for i in countdown(this.clients.high, 0):
    if this.clients[i].isGone:
      this.clients[i].socket.close()
      this.clients.del i
  client.getFd().setBlocking(false)
  this.clients.add Subscriber(socket: client, version: -1)
  this.dirty = true
  this.due = getMonoTime()

proc len*(this: Subscribers): int = this.clients.len

proc touch*(this: var Subscribers) =
  ## The state may have changed.
  this.dirty = true

proc publish*(this: var Subscribers, state: proc(): string) =
  ## Sends the state (JSON on one line) to the clients that do not have it yet.
  if this.clients.len == 0:
    return
  let now = getMonoTime()
  if this.dirty and now >= this.due:
    this.dirty = false
    this.due = now + initDuration(milliseconds = MinIntervalMs)
    let line = state() & "\n"
    if line != this.state:
      this.state = line
      inc this.version
  # Before the first look at the state there is nothing to send.
  if this.version == 0:
    return
  for i in countdown(this.clients.high, 0):
    if not this.clients[i].flush(this.state, this.version):
      this.clients[i].socket.close()
      this.clients.del i

proc timeoutMs*(this: Subscribers): int =
  ## When `publish` has to be called again; -1: only after a `touch`.
  if this.clients.len == 0:
    return -1
  if this.dirty:
    # Rounded up, not to wake up just before.
    return max((this.due - getMonoTime()).inMilliseconds.int + 1, 0)
  for client in this.clients:
    if client.sent < client.line.len:
      return RetryMs
  return -1

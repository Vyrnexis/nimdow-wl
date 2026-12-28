## The commands that are being received. A client may take its time to send one
## (on a busy machine): it is read piece by piece as the event loop wakes up, and
## never waited for.

import std/[monotimes, nativesockets, net, selectors, times]

from std/posix import recv, errno, EAGAIN, EWOULDBLOCK, EINTR

import ipc

const
  ## Longest accepted command.
  MaxMessageLength = 64 * 1024
  ## A client that did not send all of its command by then is dropped. The
  ## command line client does not wait longer for its reply either.
  TimeoutMs = 5000
  ## With more clients than this the oldest one is dropped.
  MaxClients = 64

type
  ReadState = enum
    rsUnfinished, rsComplete, rsTooLong, rsFailed

  Client = object
    socket: Socket
    message: string
    deadline: MonoTime

  Incoming* = object
    ## In the order they connected. Their sockets are registered with the
    ## selector, only to wake up the event loop.
    clients: seq[Client]

proc read(this: var Client): ReadState =
  ## Reads what has arrived. The message ends when the client closes its side.
  var buffer: array[4096, char]
  while true:
    let count = recv(this.socket.getFd(), addr buffer[0], buffer.len, 0)
    if count > 0:
      let start = this.message.len
      if start + count > MaxMessageLength:
        return rsTooLong
      this.message.setLen(start + count)
      copyMem(addr this.message[start], addr buffer[0], count)
    elif count == 0:
      return rsComplete
    elif errno == EAGAIN or errno == EWOULDBLOCK:
      return rsUnfinished
    elif errno != EINTR:
      return rsFailed

proc remove(this: var Incoming, index: int, selector: Selector[int]): Client =
  ## The fd leaves the selector before it is closed (and reused).
  result = this.clients[index]
  this.clients.delete index
  selector.unregister(result.socket.getFd())

proc refuse(client: Client, reason: string) =
  client.socket.sendReply(false, reason)
  client.socket.close()

proc add*(this: var Incoming, socket: Socket, selector: Selector[int]) =
  ## Takes the socket of a new client over.
  if this.clients.len >= MaxClients:
    this.remove(0, selector).refuse("too many clients")
  socket.getFd().setBlocking(false)
  selector.registerHandle(socket.getFd(), {Event.Read}, 0)
  this.clients.add Client(
    socket: socket, deadline: getMonoTime() + initDuration(milliseconds = TimeoutMs)
  )

proc receive*(
  this: var Incoming, selector: Selector[int], handle: proc(client: Socket, message: string)
) =
  ## Call at each wake-up. Hands the clients whose command is complete to
  ## `handle`, which has to close the socket.
  var i = 0
  while i < this.clients.len:
    let state = this.clients[i].read()
    if state == rsUnfinished and getMonoTime() < this.clients[i].deadline:
      inc i
      continue
    let client = this.remove(i, selector)
    case state
    of rsComplete: handle(client.socket, client.message)
    of rsUnfinished: client.refuse("the command did not arrive in time")
    of rsTooLong: client.refuse("the command is too long")
    of rsFailed: client.socket.close()

proc timeoutMs*(this: Incoming): int =
  ## Until the next client has to be dropped (-1: there is none).
  if this.clients.len == 0: -1
  # Rounded up, not to wake up just before.
  else: max((this.clients[0].deadline - getMonoTime()).inMilliseconds.int + 1, 0)

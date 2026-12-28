import
  std/[nativesockets, net, selectors, strutils],
  nimtest,
  ipc/incoming

from std/posix import socketpair, send, recv, shutdown, SHUT_WR

proc newPair(): tuple[ours, theirs: Socket] =
  var fds: array[2, cint]
  doAssert socketpair(posix.AF_UNIX, posix.SOCK_STREAM, 0, fds) == 0
  for i, fd in fds:
    let socket = newSocket(SocketHandle(fd), Domain.AF_UNIX, SockType.SOCK_STREAM,
      Protocol.IPPROTO_IP, buffered = false)
    SocketHandle(fd).setBlocking(false)
    if i == 0: result.ours = socket else: result.theirs = socket

proc write(socket: Socket, text: string) =
  doAssert send(socket.getFd(), text.cstring, text.len, 0) == text.len

proc finish(socket: Socket) =
  discard shutdown(socket.getFd(), SHUT_WR)

proc received(socket: Socket): string =
  var buffer = newString(4096)
  let count = recv(socket.getFd(), addr buffer[0], buffer.len, 0)
  if count > 0: buffer[0 ..< count] else: ""

describe "Incoming commands":

  it "waits until a command is complete, without holding up others":
    let selector = newSelector[int]()
    var
      incoming: Incoming
      got: seq[string]
    let handle = proc(client: Socket, message: string) =
      got.add message
      client.close()
    let (slow, slowClient) = newPair()
    let (quick, quickClient) = newPair()
    assert incoming.timeoutMs() == -1
    incoming.add(slow, selector)
    incoming.add(quick, selector)
    assert incoming.timeoutMs() in 1..5001
    slowClient.write "first "
    quickClient.write "quick"
    quickClient.finish()
    incoming.receive(selector, handle)
    assert got == @["quick"]
    slowClient.write "second"
    incoming.receive(selector, handle)
    assert got == @["quick"]
    slowClient.finish()
    assert selector.select(0).len == 1
    incoming.receive(selector, handle)
    assert got == @["quick", "first second"]
    assert incoming.timeoutMs() == -1 and selector.isEmpty

  it "keeps the order of clients that do not wait for a reply":
    let selector = newSelector[int]()
    var
      incoming: Incoming
      got: seq[string]
    for text in ["a", "b", "c"]:
      let (ours, client) = newPair()
      incoming.add(ours, selector)
      client.write text
      client.close()
    incoming.receive(selector, proc(client: Socket, message: string) =
      got.add message
      client.close())
    assert got == @["a", "b", "c"]

  it "refuses a command that is too long":
    let selector = newSelector[int]()
    var incoming: Incoming
    let (ours, client) = newPair()
    incoming.add(ours, selector)
    # In pieces: the socket buffers are small on FreeBSD.
    for _ in 1..17:
      client.write 'x'.repeat(4096)
      incoming.receive(selector, proc(client: Socket, message: string) = doAssert false)
    assert "too long" in client.received
    assert selector.isEmpty

  it "drops the oldest of too many clients":
    let selector = newSelector[int]()
    var
      incoming: Incoming
      clients: seq[Socket]
    for _ in 1..65:
      let (ours, client) = newPair()
      incoming.add(ours, selector)
      clients.add client
    assert "too many" in clients[0].received
    assert clients[1].received == ""

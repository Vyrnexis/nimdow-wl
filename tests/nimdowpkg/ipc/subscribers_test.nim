import
  std/[nativesockets, net, os, strutils],
  nimtest,
  ipc/subscribers

from std/posix import socketpair, recv, shutdown, SHUT_WR

proc newPair(): tuple[ours, theirs: Socket] =
  var fds: array[2, cint]
  doAssert socketpair(posix.AF_UNIX, posix.SOCK_STREAM, 0, fds) == 0
  for i, fd in fds:
    let socket = newSocket(SocketHandle(fd), Domain.AF_UNIX, SockType.SOCK_STREAM,
      Protocol.IPPROTO_IP, buffered = false)
    SocketHandle(fd).setBlocking(false)
    if i == 0: result.ours = socket else: result.theirs = socket

proc received(socket: Socket): string =
  ## What has arrived, without waiting.
  var buffer = newString(65536)
  while true:
    let count = recv(socket.getFd(), addr buffer[0], buffer.len, 0)
    if count <= 0:
      return
    result.add buffer[0 ..< count]

describe "Subscribers":

  it "gets the state at once, then only changes":
    var subscribers: Subscribers
    var state = "a"
    let get = proc(): string = state
    let (ours, client) = newPair()
    subscribers.add ours
    assert subscribers.timeoutMs() in 0..1
    subscribers.publish(get)
    assert client.received == "a\n"
    assert subscribers.timeoutMs() == -1
    sleep 60
    subscribers.touch()
    subscribers.publish(get)
    assert client.received == ""

  it "sends changes that follow each other quickly as one":
    var subscribers: Subscribers
    var state = "a"
    let get = proc(): string = state
    let (ours, client) = newPair()
    subscribers.add ours
    subscribers.publish(get)
    for next in ["b", "c"]:
      state = next
      subscribers.touch()
      subscribers.publish(get)
    assert client.received == "a\n"
    let timeout = subscribers.timeoutMs()
    assert timeout in 1..51
    sleep timeout
    subscribers.publish(get)
    assert client.received == "c\n"

  it "does not wait for a client that does not read, and gives it the newest state":
    var subscribers: Subscribers
    var state = ""
    let get = proc(): string = state
    let (ours, client) = newPair()
    subscribers.add ours
    for letter in ["a", "b", "c"]:
      state = letter.repeat(2_000_000)
      subscribers.touch()
      subscribers.publish(get)
      sleep 60
    assert subscribers.timeoutMs() > 0
    var text = ""
    while subscribers.timeoutMs() > 0:
      text.add client.received
      subscribers.publish(get)
    text.add client.received
    assert text == "a".repeat(2_000_000) & "\n" & "c".repeat(2_000_000) & "\n"

  it "drops clients that are gone":
    var subscribers: Subscribers
    let get = proc(): string = "a"
    let (first, firstClient) = newPair()
    subscribers.add first
    firstClient.close()
    subscribers.publish(get)
    assert subscribers.len == 0
    let (second, secondClient) = newPair()
    subscribers.add second
    subscribers.publish(get)
    secondClient.close()
    let (third, thirdClient) = newPair()
    subscribers.add third
    assert subscribers.len == 1
    thirdClient.close()

  it "keeps a client that only closed its writing side":
    var subscribers: Subscribers
    let get = proc(): string = "a"
    let (ours, client) = newPair()
    subscribers.add ours
    discard shutdown(client.getFd(), SHUT_WR)
    let (other, otherClient) = newPair()
    subscribers.add other
    assert subscribers.len == 2
    subscribers.publish(get)
    assert client.received == "a\n" and otherClient.received == "a\n"

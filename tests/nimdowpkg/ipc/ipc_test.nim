import
  nimtest,
  ipc/ipc

describe "IPC socket names":

  it "reads the PID and the display":
    assert parseSocketName("ipc-socket.12.wayland-1") == (12, "wayland-1")
    assert parseSocketName("ipc-socket.12.a.b") == (12, "a.b")
    # nimdow-wl 0.8.0
    assert parseSocketName("ipc-socket.12") == (12, "")

  it "rejects other files":
    for name in ["", "ipc-socket.", "ipc-socket.x.wayland-1", "log"]:
      assert parseSocketName(name).pid == -1, name

  it "only offers the instance of the own display":
    assert servesDisplay("wayland-1", "wayland-1")
    assert not servesDisplay("wayland-2", "wayland-1")
    # From a tty, and an old instance.
    assert servesDisplay("wayland-2", "")
    assert servesDisplay("", "wayland-1")

describe "IPC replies":

  it "splits the result from the text":
    assert parseReply("nimdow-reply ok\n") == (true, "")
    assert parseReply("nimdow-reply ok\na\nb") == (true, "a\nb")
    assert parseReply("nimdow-reply failed\nbad tag") == (false, "bad tag")

  it "takes no reply for success (nimdow-wl 0.8.0)":
    assert parseReply("") == (true, "")

  it "does not take garbage for success":
    assert not parseReply("hello").ok

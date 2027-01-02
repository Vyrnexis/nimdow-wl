import
  nimtest,
  tray/appmenus

proc pids(service: string): int =
  case service
  of ":1.5": 100
  of ":1.6": 200
  else: 0

proc names(pid: int): string =
  case pid
  of 100: "wkbenchless"
  of 200: "texteditor"
  else: ""

describe "Global menu: a window's menu bar":
  let menus = @[
    AppMenu(service: ":1.5", path: "/MenuBar"),
    AppMenu(service: ":1.6", path: "/menus/1"),
    AppMenu(service: ":1.5", path: "/MenuBar/2"),
  ]

  it "goes by the window's pid, the newest registration first":
    assert menus.pick(WindowInfo(pid: 100, appId: "wkbenchless"), pids, names) == 2
    assert menus.pick(WindowInfo(pid: 200), pids, names) == 1
    assert menus.pick(WindowInfo(pid: 300, appId: "wkbenchless"), pids, names) == -1

  it "goes by the program name without a pid":
    assert menus.pick(WindowInfo(appId: "org.gnome.TextEditor"), pids, names) == 1
    assert menus.pick(WindowInfo(appId: "WKBenchless"), pids, names) == 2
    assert menus.pick(WindowInfo(appId: "foot"), pids, names) == -1
    assert menus.pick(WindowInfo(), pids, names) == -1

  it "goes by the app id where the registration names one":
    let named = @[AppMenu(service: ":1.9", path: "/m", appId: "brave-browser"),
                  AppMenu(service: ":1.5", path: "/MenuBar")]
    assert named.pick(WindowInfo(pid: 100, appId: "brave-browser"), pids, names) == 0
    assert named.pick(WindowInfo(pid: 100, appId: "wkbenchless"), pids, names) == 1

  it "knows no menu of an owner whose pid is unknown":
    let unknown = @[AppMenu(service: ":1.7", path: "/MenuBar")]
    assert unknown.pick(WindowInfo(pid: 100), pids, names) == -1

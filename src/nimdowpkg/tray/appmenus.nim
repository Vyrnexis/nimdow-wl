## Which registered menu bar goes with a window, for the global menu (pure
## data, no D-Bus; tray.nim does the talking).
##
## On Wayland the window ids of AppMenu registrations mean nothing (Qt numbers
## its own windows), so a menu goes with a window by its process: the pid River
## gives for the window against the pid of the bus name that registered the
## menu. A registration that names the window's app id (nim-globalmenu's
## AppMenus) goes by that instead; without a pid from River the process's name
## is compared with the app id's last part ("org.kde.kate" matches the program
## "kate"). Of several menus of one window the newest registered wins.

type
  AppMenu* = object
    ## A menu bar as registered: the bus name and object path of its
    ## com.canonical.dbusmenu, and the window's app id where the registration
    ## says (else empty).
    service*, path*: string
    appId*: string

  WindowInfo* = object
    ## The window: its process (0: not given) and app id.
    pid*: int
    appId*: string

proc sameName(a, b: string): bool =
  ## Equal without regard to case.
  if a.len != b.len:
    return false
  for i in 0 ..< a.len:
    if a[i] notin {'A'..'Z', 'a'..'z'} or b[i] notin {'A'..'Z', 'a'..'z'}:
      if a[i] != b[i]:
        return false
    elif (ord(a[i]) or 0x20) != (ord(b[i]) or 0x20):
      return false
  true

proc lastPart(appId: string): string =
  ## "org.kde.kate" -> "kate".
  var start = 0
  for i, c in appId:
    if c == '.':
      start = i + 1
  appId[start .. ^1]

proc belongsTo*(menu: AppMenu, window: WindowInfo, ownerPid: int,
    ownerName: string): bool =
  ## Whether `menu` is the window's. `ownerPid`: the pid of the bus name that
  ## registered it (0: unknown); `ownerName`: that process's program name
  ## (only used when River gave no pid).
  if menu.appId.len > 0:
    menu.appId == window.appId
  elif ownerPid <= 0:
    false
  elif window.pid > 0:
    ownerPid == window.pid
  else:
    ownerName.len > 0 and window.appId.len > 0 and sameName(ownerName, window.appId.lastPart)

proc pick*(menus: openArray[AppMenu], window: WindowInfo,
    ownerPid: proc(service: string): int, ownerName: proc(pid: int): string): int =
  ## The index of the window's menu bar in `menus` (oldest first): the newest
  ## registration naming the window's app id, else the newest of its process;
  ## -1: none.
  for i in countdown(menus.high, 0):
    if menus[i].appId.len > 0 and menus[i].appId == window.appId:
      return i
  for i in countdown(menus.high, 0):
    if menus[i].appId.len == 0:
      let pid = ownerPid(menus[i].service)
      let name = if window.pid <= 0 and pid > 0: ownerName(pid) else: ""
      if menus[i].belongsTo(window, pid, name):
        return i
  -1

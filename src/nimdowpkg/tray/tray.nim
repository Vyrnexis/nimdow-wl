## System tray: StatusNotifierItem (SNI) over D-Bus, using sd-bus.
##
## Roles:
##  * Watcher: we try to own `org.kde.StatusNotifierWatcher` (without replacing
##    anybody). If we get it, apps register their items with us.
##  * Host: we own `org.kde.StatusNotifierHost-<pid>` and register it with the
##    watcher. If somebody else owns the watcher (noctalia, waybar, ...) we only
##    act as a host: we read its RegisteredStatusNotifierItems and follow its
##    StatusNotifierItem(Un)Registered signals. When that watcher goes away we
##    try to take over the name.
##  * Items: the properties of each item are fetched with an asynchronous
##    Properties.GetAll; the item's New* signals schedule a (debounced) refetch.
##
## Nothing here blocks once connected: calls and signal matches are asynchronous
## (`sd_bus_call_method_async`, `sd_bus_match_signal_async`) and the callbacks
## only change the tray state and call `onChange`. Only `sd_bus_open_user` in
## `newTray` connects synchronously, once at startup. The event loop
## (src/nimdow.nim) waits on `fd` with `events`/`timeoutMs` and calls `process`.
##
## Async call replies find their context through a request id passed as the
## userdata (so a reply for a removed item is simply ignored).
##
## Context menus (com.canonical.dbusmenu, see dbusmenu.nim): `openMenu` starts
## a `MenuSession` (AboutToShow(0), then GetLayout) whose tree the popup
## (traymenu.nim) draws. The session follows the menu's LayoutUpdated and
## ItemsPropertiesUpdated signals with debounced refetches until `closeMenu`.

import
  std/[posix, tables, strutils, sequtils]

import
  sdbus,
  ../sys/logger,
  ../wl/cairo,
  dbusmenu,
  dbustext,
  icons,
  appmenus

export icons.IconPixmap
export dbusmenu

const
  WatcherName = "org.kde.StatusNotifierWatcher"
  WatcherPath = "/StatusNotifierWatcher"
  ItemInterfaces = ["org.kde.StatusNotifierItem", "org.freedesktop.StatusNotifierItem"]
  DefaultItemPath = "/StatusNotifierItem"
  PropertiesInterface = "org.freedesktop.DBus.Properties"
  ## The global menu: where apps register their menu bar's dbusmenu (a
  ## registrar such as nim-globalmenu-registrar serves it; nimdow only reads).
  RegistrarName = "com.canonical.AppMenu.Registrar"
  RegistrarPath = "/com/canonical/AppMenu/Registrar"
  ## nim-globalmenu's addition: menus registered with their window's app id.
  AppMenusInterface = "org.nimglobalmenu.AppMenus"
  ## Most registered menus kept.
  MaxAppMenus = 256
  ## The tray menu session of an open global menu has the uid
  ## AppMenuUid - (the id of the top-level entry): never an item's.
  AppMenuUid* = -1000
  DebounceMs = 50
  ## A burst of New* signals delays the refetch at most this long.
  MaxDebounceMs = 500
  ## Retries of a failed first GetAll, and the wait between them.
  FetchRetries = 2
  RetryMs = 500
  MaxItems = 64
  MaxHosts = 64
  ## How long a missing item icon is remembered before it is looked up again
  ## (like the icon lookup's miss cache in icons.nim).
  IconMissMs = 30_000

type
  ItemStatus* = enum
    isPassive, isActive, isNeedsAttention

  ## One rendered icon of an item (normal or attention).
  IconSlot = object
    surface: CairoSurface
    ## Pixel size it was rendered at (0: empty).
    px: int
    desc: string
    ## `surface` is nil: when to look again.
    retryAt: int64

  TrayItem* = ref object
    uid*: int
    ## As registered: a bus name and an object path.
    service*, path*: string
    ## Unique bus name of the item (signals come from it).
    owner: string
    ## The SNI interface name that answered.
    iface*: string
    loaded*: bool
    id*, title*, tooltipTitle*, tooltipText*: string
    status*: ItemStatus
    iconName, attentionIconName, themePath: string
    pixmaps, attentionPixmaps: seq[IconPixmap]
    isMenu*: bool
    ## dbusmenu object path (for the menu popup).
    menu*: string
    refetchAt: int64
    ## When the first signal of the pending refetch arrived.
    pendingSince: int64
    ## A GetAll is under way / failed attempts of the first fetch. A refetch
    ## that becomes due meanwhile stays pending (`refetchAt`) and is sent
    ## from the reply.
    fetching: bool
    attempts: int
    ## Rendered icon cache: [normal, attention].
    icons: array[2, IconSlot]

  RequestKind = enum
    rkItemProps, rkWatcherItems, rkHostName, rkWatcherName, rkRegisterHost, rkAction,
    rkMenuAbout, rkMenuLayout, rkAppMenus, rkAppMenuList, rkAppMenuPid, rkAppMenuLayout

  Request = object
    kind: RequestKind
    uid: int
    ifaceIndex: int
    ## Member name, for logging failed actions.
    what: string
    ## Menu session the request belongs to, and the menu entry it is about.
    gen: int
    menuId: int
    ## rkAppMenuPid: the bus name asked about.
    service: string

  ## An open (or loading) context menu of an item.
  MenuSession* = ref object
    gen*: int
    uid*: int
    ## The clicked icon's position on the screen.
    anchorX*, anchorY*: int
    ## `root` is valid.
    loaded*: bool
    root*: MenuEntry
    ## Incremented whenever `root` is replaced.
    version*: int
    ## Where the menu lives.
    service, owner, path: string
    slots: seq[SdBusSlot]
    refetchAt: int64
    ## A GetLayout is under way; `layoutDirty`: the menu changed meanwhile,
    ## fetch it again when the reply came.
    layoutInFlight, layoutDirty: bool
    ## Menu ids an "opened" event was sent for (0: the root menu).
    openIds: seq[int]
    ## A global menu's session shows one top-level menu: its entry id (0: the
    ## whole menu, as for a tray item).
    subtree*: int

  ## The menu bar of the focused window, as the bar shows it.
  ShownAppMenu = ref object
    gen: int
    service, path: string
    ## `root` is valid (its visible children are the bar's menus).
    loaded: bool
    root: MenuEntry
    slots: seq[SdBusSlot]
    refetchAt: int64
    layoutInFlight, layoutDirty: bool

  Tray* = ref object
    bus: SdBus
    items*: seq[TrayItem]
    ## Incremented whenever what the bar draws changed.
    version*: int
    onChange*: proc() {.closure.}
    ## Called with the bus fd right before it is closed (to unregister it).
    onClose*: proc(fd: int) {.closure.}
    uniqueName: string
    hostName: string
    ## Unique bus name of the other watcher we follow (empty: unknown/none);
    ## only its StatusNotifierItem(Un)Registered signals count.
    watcherOwner: string
    ## The configured icon theme last applied.
    iconTheme: string
    nextUid, nextRequest, nextMenuGen: int
    requests: Table[int, Request]
    ## The open context menu (nil: none).
    menu*: MenuSession
    ownsWatcher*: bool
    hostNameDone, watcherDone, hostNameOwned: bool
    ## We already registered with / read the items of the other watcher.
    followingWatcher: bool
    ## Hosts registered with our own watcher, and the unique name of the
    ## connection that registered each (the host goes away with it).
    hosts: seq[tuple[name, owner: string]]
    ## The global menu (`enableGlobalMenu`): the registered menus, the pid of
    ## each bus name (0: unknown), the focused window and its menu.
    globalMenu: bool
    appMenus: seq[AppMenu]
    servicePids: Table[string, int]
    appMenusAt: int64
    appMenusInFlight, appMenusDirty: bool
    focusPid: int
    focusAppId: string
    shownMenu: ShownAppMenu
    nextShownGen: int

var gTray: Tray

template cguard(errValue: untyped, body: untyped) =
  ## For callbacks called from C: an exception must not unwind through sd-bus.
  try:
    body
  except Exception:
    log "tray: " & getCurrentExceptionMsg(), lvlError
    return errValue

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

proc nowUsec(): uint64 =
  var ts: Timespec
  discard clock_gettime(CLOCK_MONOTONIC, ts)
  ts.tv_sec.uint64 * 1_000_000'u64 + ts.tv_nsec.uint64 div 1000

proc nowMs*(): int64 =
  (nowUsec() div 1000).int64

proc tooltipLines*(item: TrayItem): seq[string] =
  ## What the tooltip shows: the ToolTip title (and the first line of its
  ## description), else the Title, else the Id.
  proc firstLine(s: string): string =
    for line in plainText(s).splitLines():
      if line.strip().len > 0:
        return line.strip()
  let title = firstLine(item.tooltipTitle)
  if title.len > 0:
    result.add title
    let desc = firstLine(item.tooltipText)
    if desc.len > 0:
      result.add desc
    return
  for candidate in [item.title, item.id]:
    let line = firstLine(candidate)
    if line.len > 0:
      return @[line]

proc notify(t: Tray) =
  ## Something changed that the bar does not draw (tooltip text, menu): wake
  ## the window manager without making the bar redraw.
  if t.onChange != nil:
    t.onChange()

proc changed(t: Tray) =
  ## What the bar draws changed.
  inc t.version
  t.notify()

proc shown(item: TrayItem): bool = item.loaded and item.status != isPassive

proc alive*(t: Tray): bool = t.bus != nil

proc fd*(t: Tray): int =
  if t.bus == nil: -1 else: sd_bus_get_fd(t.bus).int

proc events*(t: Tray): int =
  ## poll(2) event bits sd-bus wants to wait for.
  if t.bus == nil: 0 else: max(0, sd_bus_get_events(t.bus).int)

proc timeoutMs*(t: Tray): int =
  ## How long the event loop may sleep (-1: forever).
  if t.bus == nil:
    return -1
  result = -1
  template consider(wait: int) =
    if result < 0 or wait < result:
      result = wait
  var usec: uint64
  if sd_bus_get_timeout(t.bus, addr usec) >= 0 and usec != high(uint64):
    let now = nowUsec()
    consider(if usec <= now: 0 else: ((usec - now) div 1000 + 1).int)
  for item in t.items:
    # A refetch due while a GetAll is under way waits for its reply.
    if item.refetchAt > 0 and not item.fetching:
      consider max(0'i64, item.refetchAt - nowMs()).int
  if t.menu != nil and t.menu.refetchAt > 0:
    consider max(0'i64, t.menu.refetchAt - nowMs()).int
  if t.appMenusAt > 0:
    consider max(0'i64, t.appMenusAt - nowMs()).int
  if t.shownMenu != nil and t.shownMenu.refetchAt > 0:
    consider max(0'i64, t.shownMenu.refetchAt - nowMs()).int

proc newRequest(t: Tray, req: Request): pointer =
  inc t.nextRequest
  t.requests[t.nextRequest] = req
  cast[pointer](t.nextRequest)

template asyncCall(t: Tray, req: Request, send: untyped): bool =
  ## Registers `req` and runs `send`, a bool expression that sends the call
  ## with the request id (`reqId`) as its userdata. The request is forgotten
  ## when sending failed (returns false).
  let reqId {.inject.} = t.newRequest(req)
  let sent = send
  if not sent:
    t.requests.del cast[int](reqId)
  sent

proc findItem*(t: Tray, uid: int): TrayItem =
  for item in t.items:
    if item.uid == uid:
      return item

proc itemSpec(item: TrayItem): string = item.service & item.path

proc findBySpec(t: Tray, service, path: string): TrayItem =
  for item in t.items:
    if item.path == path and (item.service == service or item.owner == service):
      return item

proc freeCache(item: TrayItem) =
  for slot in item.icons.mitems:
    if slot.surface != nil:
      cairo_surface_destroy(slot.surface)
    slot = IconSlot()

# ---------------------------------------------------------------------------
# Own watcher: signals and properties
# ---------------------------------------------------------------------------

proc emitWatcher(t: Tray, member: string, arg = "") =
  if not t.ownsWatcher or t.bus == nil:
    return
  if arg.len > 0:
    discard sd_bus_emit_signal(t.bus, WatcherPath, WatcherName, member.cstring, "s", arg.cstring)
  else:
    discard sd_bus_emit_signal(t.bus, WatcherPath, WatcherName, member.cstring, "")

proc emitProperty(t: Tray, name: string) =
  if t.ownsWatcher and t.bus != nil:
    discard sd_bus_emit_properties_changed(t.bus, WatcherPath, WatcherName, name.cstring, nil)

proc closeMenu*(t: Tray)

proc removeItem(t: Tray, item: TrayItem) =
  let index = t.items.find(item)
  if index < 0:
    return
  if t.menu != nil and t.menu.uid == item.uid:
    t.closeMenu()
  t.items.delete index
  item.freeCache()
  t.emitWatcher("StatusNotifierItemUnregistered", item.itemSpec)
  t.emitProperty("RegisteredStatusNotifierItems")
  if item.shown:
    t.changed()
  else:
    t.notify()

# ---------------------------------------------------------------------------
# Async calls
# ---------------------------------------------------------------------------

proc onReply(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.}

proc fetchMenuLayout(t: Tray) =
  ## One GetLayout at a time: while one is under way, another is sent once
  ## its reply came.
  let menu = t.menu
  if menu == nil or t.bus == nil:
    return
  if menu.layoutInFlight:
    menu.layoutDirty = true
    return
  if not t.asyncCall(Request(kind: rkMenuLayout, gen: menu.gen),
      callGetLayout(t.bus, menu.service, menu.path, onReply, reqId)):
    return
  menu.layoutInFlight = true
  menu.layoutDirty = false

proc fetchItem(t: Tray, item: TrayItem, ifaceIndex: int): bool {.discardable.} =
  ## False when the call could not be sent.
  let iface =
    if ifaceIndex == 0 and item.iface.len > 0: item.iface
    else: ItemInterfaces[ifaceIndex]
  item.fetching = true
  if not t.asyncCall(Request(kind: rkItemProps, uid: item.uid, ifaceIndex: ifaceIndex),
      sd_bus_call_method_async(
        t.bus, nil, item.service.cstring, item.path.cstring, PropertiesInterface,
        "GetAll", onReply, reqId, "s", iface.cstring) >= 0):
    item.fetching = false
    return false
  true

proc addItem(t: Tray, service, path: string) =
  if t.bus == nil or t.items.len >= MaxItems or not validBusName(service) or
      not validObjectPath(path):
    return
  if t.findBySpec(service, path) != nil:
    return
  inc t.nextUid
  let item = TrayItem(
    uid: t.nextUid, service: service, path: path,
    owner: if service[0] == ':': service else: "",
    status: isActive
  )
  if not t.fetchItem(item, 0):
    return
  t.items.add item
  t.emitWatcher("StatusNotifierItemRegistered", item.itemSpec)
  t.emitProperty("RegisteredStatusNotifierItems")

proc splitSpec(spec, sender: string): tuple[service, path: string] =
  ## An item as registered: "service/path", a bare service, or a path (the
  ## sender is then the service).
  if spec.startsWith("/"):
    return (sender, spec)
  let slash = spec.find('/')
  if slash > 0:
    (spec[0 ..< slash], spec[slash .. ^1])
  else:
    (spec, DefaultItemPath)

proc addSpec(t: Tray, spec, sender: string) =
  let (service, path) = splitSpec(spec, sender)
  t.addItem(service, path)

proc addHost(t: Tray, name, owner: string) =
  ## A host of our own watcher.
  if t.hosts.len >= MaxHosts or not validBusName(name) or t.hosts.anyIt(it.name == name):
    return
  t.hosts.add (name, owner)
  if t.hosts.len == 1:
    t.emitProperty("IsStatusNotifierHostRegistered")
  t.emitWatcher("StatusNotifierHostRegistered")

proc registerHost(t: Tray) =
  ## Makes the watcher (ours or somebody else's) know about our host.
  if not (t.hostNameDone and t.watcherDone and t.hostNameOwned):
    return
  if t.ownsWatcher:
    t.addHost(t.hostName, t.uniqueName)
  else:
    discard t.asyncCall(Request(kind: rkRegisterHost),
      sd_bus_call_method_async(
        t.bus, nil, WatcherName, WatcherPath, WatcherName, "RegisterStatusNotifierHost",
        onReply, reqId, "s", t.hostName.cstring) >= 0)

proc fetchWatcherItems(t: Tray) =
  discard t.asyncCall(Request(kind: rkWatcherItems),
    sd_bus_call_method_async(
      t.bus, nil, WatcherName, WatcherPath, PropertiesInterface, "GetAll", onReply, reqId,
      "s", WatcherName) >= 0)

proc requestName(t: Tray, name: string, flags: uint32, kind: RequestKind) =
  discard t.asyncCall(Request(kind: kind),
    sd_bus_call_method_async(
      t.bus, nil, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
      "RequestName", onReply, reqId, "su", name.cstring, flags) >= 0)

proc watcherStatusKnown(t: Tray) =
  ## We know whether we own the watcher: host registration, or follow the
  ## other watcher.
  t.watcherDone = true
  if t.ownsWatcher:
    log "tray: acting as StatusNotifierWatcher", lvlDebug
  else:
    if t.followingWatcher:
      # Both the RequestName reply and NameOwnerChanged can get us here.
      return
    t.followingWatcher = true
    log "tray: another StatusNotifierWatcher exists, acting as a host only", lvlDebug
    t.fetchWatcherItems()
  t.registerHost()

# ---------------------------------------------------------------------------
# Reply parsing
# ---------------------------------------------------------------------------

proc readPixmaps(m: SdBusMessage): seq[IconPixmap] =
  if sd_bus_message_enter_container(m, 'a', "(iiay)") <= 0:
    return
  while sd_bus_message_enter_container(m, 'r', "iiay") > 0:
    var w, h: cint
    var p: pointer
    var size: csize_t
    if sd_bus_message_read(m, "ii", addr w, addr h) < 0 or
        sd_bus_message_read_array(m, 'y', addr p, addr size) < 0:
      discard sd_bus_message_exit_container(m)
      break
    # Only sane pixmaps are kept (and not many): they are copied and kept alive.
    if result.len < MaxPixmaps and w > 0 and h > 0 and w <= MaxPixmapSize and
        h <= MaxPixmapSize and p != nil and size.int >= w.int * h.int * 4:
      var pixmap = IconPixmap(width: w, height: h, data: newString(w.int * h.int * 4))
      copyMem(addr pixmap.data[0], p, pixmap.data.len)
      result.add pixmap
    discard sd_bus_message_exit_container(m)
  discard sd_bus_message_exit_container(m)

proc parseItemProps(m: SdBusMessage, item: TrayItem): bool =
  ## Parses a Properties.GetAll reply (a{sv}) into `item`, a scratch item
  ## (properties not in the reply keep their defaults). The caller commits it
  ## only when this returns true.
  item.status = isActive
  var
    count = 0
    failed = false
  for name, sig in m.dictEntries(failed):
    inc count
    case name
    of "Id": (if sig == "s": item.id = cleanText(m.readStr()))
    of "Title": (if sig == "s": item.title = cleanText(m.readStr()))
    of "IconName": (if sig == "s": item.iconName = m.readStr())
    of "AttentionIconName": (if sig == "s": item.attentionIconName = m.readStr())
    of "IconThemePath": (if sig == "s": item.themePath = m.readStr())
    of "Menu":
      if sig == "o":
        item.menu = m.readPath()
        if item.menu == "/":
          # "No menu".
          item.menu = ""
    of "Status":
      if sig == "s":
        case m.readStr()
        of "Passive": item.status = isPassive
        of "NeedsAttention": item.status = isNeedsAttention
        else: item.status = isActive
    of "ItemIsMenu": (if sig == "b": item.isMenu = m.readBool(item.isMenu))
    of "IconPixmap": (if sig == "a(iiay)": item.pixmaps = readPixmaps(m))
    of "AttentionIconPixmap": (if sig == "a(iiay)": item.attentionPixmaps = readPixmaps(m))
    of "ToolTip":
      if sig == "(sa(iiay)ss)" and sd_bus_message_enter_container(m, 'r', "sa(iiay)ss") > 0:
        discard m.readStr()
        discard sd_bus_message_skip(m, "a(iiay)")
        item.tooltipTitle = cleanText(m.readStr())
        item.tooltipText = cleanText(m.readStr())
        discard sd_bus_message_exit_container(m)
    else: discard
  return not failed and count > 0

proc showsAttention(item: TrayItem): bool =
  item.status == isNeedsAttention and
    (item.attentionIconName.len > 0 or item.attentionPixmaps.len > 0)

proc fallbackText(item: TrayItem): string =
  ## What the bar takes the placeholder letter from (see bar/render.nim).
  (if item.id.len > 0: item.id else: item.title).strip()

proc commitProps(item, fresh: TrayItem): tuple[changed, iconChanged, redraw: bool] =
  ## Copies the parsed properties into the item; reports whether anything
  ## changed, whether the rendered icon must be redone, and whether the bar
  ## draws something else now. (Status only matters to the icon through the
  ## attention icon, see `iconSurface`.)
  result.iconChanged =
    item.iconName != fresh.iconName or item.attentionIconName != fresh.attentionIconName or
    item.themePath != fresh.themePath or item.pixmaps != fresh.pixmaps or
    item.attentionPixmaps != fresh.attentionPixmaps
  result.changed = result.iconChanged or not item.loaded or item.id != fresh.id or
    item.title != fresh.title or item.tooltipTitle != fresh.tooltipTitle or
    item.tooltipText != fresh.tooltipText or item.status != fresh.status or
    item.isMenu != fresh.isMenu or item.menu != fresh.menu
  let visible = fresh.status != isPassive
  # Without a rendered icon the bar draws a letter of the id or title.
  result.redraw = item.shown != visible or (visible and (result.iconChanged or
    item.status != fresh.status or (item.icons[item.showsAttention.int].surface == nil and
    item.fallbackText != fresh.fallbackText)))
  item.id = fresh.id
  item.title = fresh.title
  item.tooltipTitle = fresh.tooltipTitle
  item.tooltipText = fresh.tooltipText
  item.status = fresh.status
  item.iconName = fresh.iconName
  item.attentionIconName = fresh.attentionIconName
  item.themePath = fresh.themePath
  item.pixmaps = fresh.pixmaps
  item.attentionPixmaps = fresh.attentionPixmaps
  item.isMenu = fresh.isMenu
  item.menu = fresh.menu

proc parseWatcherItems(t: Tray, m: SdBusMessage) =
  for name, sig in m.dictEntries():
    if name == "RegisteredStatusNotifierItems" and sig == "as":
      if sd_bus_message_enter_container(m, 'a', "s") > 0:
        var spec: string
        while m.readStr(spec):
          t.addSpec(spec, "")
        discard sd_bus_message_exit_container(m)

proc appMenusReply(t: Tray, m: SdBusMessage, kind: RequestKind, failed: bool)
proc selectAppMenu(t: Tray)
proc appMenuLayoutReply(t: Tray, m: SdBusMessage, gen: int, failed: bool)

proc onReply(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  let t = gTray
  if t == nil:
    return 0
  let id = cast[int](userdata)
  if id notin t.requests:
    return 0
  let req = t.requests[id]
  t.requests.del id
  let failed = sd_bus_message_is_method_error(m, nil) != 0
  cguard 0:
    case req.kind
    of rkItemProps:
      let item = t.findItem(req.uid)
      if item == nil:
        return 0
      let fresh = TrayItem()
      if not failed and parseItemProps(m, fresh):
        item.fetching = false
        item.attempts = 0
        if item.iface.len == 0:
          item.iface = ItemInterfaces[req.ifaceIndex]
        let sender = toStr(sd_bus_message_get_sender(m))
        if sender.len > 0:
          item.owner = sender
        let (somethingChanged, iconChanged, redraw) = item.commitProps(fresh)
        item.loaded = true
        if iconChanged:
          item.freeCache()
        if redraw:
          t.changed()
        elif somethingChanged:
          t.notify()
        if item.refetchAt > 0 and item.refetchAt <= nowMs():
          # A refetch became due while this GetAll was under way.
          item.refetchAt = 0
          t.fetchItem(item, 0)
      elif req.ifaceIndex + 1 < ItemInterfaces.len and item.iface.len == 0:
        # Some items only implement the org.freedesktop name.
        t.fetchItem(item, req.ifaceIndex + 1)
      else:
        item.fetching = false
        if not item.loaded:
          if item.attempts < FetchRetries:
            # The item may just not be ready yet.
            inc item.attempts
            item.refetchAt = nowMs() + RetryMs
          else:
            log "tray: dropping item " & item.itemSpec & " (properties unavailable)", lvlDebug
            t.removeItem(item)
    of rkWatcherItems:
      if not failed:
        # NameOwnerChanged is authoritative; the reply only fills in the
        # owner when it is not known yet.
        let sender = toStr(sd_bus_message_get_sender(m))
        if t.watcherOwner.len == 0 and sender.len > 0 and sender != t.uniqueName:
          t.watcherOwner = sender
        t.parseWatcherItems(m)
    of rkHostName:
      var code: uint32
      t.hostNameOwned = not failed and sd_bus_message_read(m, "u", addr code) >= 0 and
        (code == 1 or code == 4)
      t.hostNameDone = true
      t.registerHost()
    of rkWatcherName:
      var code: uint32
      t.ownsWatcher = not failed and sd_bus_message_read(m, "u", addr code) >= 0 and
        (code == 1 or code == 4)
      t.watcherStatusKnown()
    of rkRegisterHost:
      if failed:
        log "tray: RegisterStatusNotifierHost failed", lvlDebug
    of rkAction:
      if failed:
        log "tray: " & req.what & " failed", lvlDebug
    of rkMenuAbout:
      let menu = t.menu
      if menu == nil or menu.gen != req.gen:
        return 0
      var needsUpdate: cint
      if req.menuId == menu.subtree:
        # The result of AboutToShow of the menu's root and its errors do not matter.
        t.fetchMenuLayout()
      elif not failed and sd_bus_message_read(m, "b", addr needsUpdate) >= 0 and
          needsUpdate != 0:
        t.fetchMenuLayout()
    of rkMenuLayout:
      let menu = t.menu
      if menu == nil or menu.gen != req.gen:
        return 0
      menu.layoutInFlight = false
      var layout: tuple[ok: bool, root: MenuEntry]
      if not failed:
        layout = readLayout(m)
      if not layout.ok:
        log "tray: GetLayout failed", lvlDebug
        if not menu.loaded:
          t.closeMenu()
      else:
        let root =
          if menu.subtree == 0: layout.root
          else: layout.root.find(menu.subtree)
        if root == nil:
          # The global menu's top-level menu is gone.
          t.closeMenu()
          return 0
        log "tray: menu layout loaded: " & $root.children.len & " entries", lvlDebug
        menu.root = root
        menu.loaded = true
        inc menu.version
        t.notify()
      if t.menu == menu and menu.layoutDirty:
        t.fetchMenuLayout()
    of rkAppMenus, rkAppMenuList:
      t.appMenusReply(m, req.kind, failed)
    of rkAppMenuPid:
      var pid: uint32
      t.servicePids[req.service] =
        if not failed and sd_bus_message_read(m, "u", addr pid) > 0: pid.int else: 0
      t.selectAppMenu()
    of rkAppMenuLayout:
      t.appMenuLayoutReply(m, req.gen, failed)
  return 0

# ---------------------------------------------------------------------------
# Signals
# ---------------------------------------------------------------------------

proc scheduleRefetch(item: TrayItem) =
  ## Debounced: every signal of a burst pushes the refetch back, but by no
  ## more than MaxDebounceMs after the first one.
  let now = nowMs()
  if item.refetchAt == 0:
    item.pendingSince = now
  item.refetchAt = min(now + DebounceMs, item.pendingSince + MaxDebounceMs)

proc onItemSignal(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  let t = gTray
  if t == nil:
    return 0
  cguard 0:
    let
      sender = toStr(sd_bus_message_get_sender(m))
      path = toStr(sd_bus_message_get_path(m))
      member = toStr(sd_bus_message_get_member(m))
    if member notin ["NewIcon", "NewAttentionIcon", "NewStatus", "NewTitle", "NewToolTip",
        "NewIconThemePath"]:
      return 0
    for item in t.items:
      if item.loaded and item.owner == sender and item.path == path:
        item.scheduleRefetch()
  return 0

proc onWatcherSignal(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  ## Signals of another watcher (ours are ignored).
  let t = gTray
  if t == nil or t.ownsWatcher or t.watcherOwner.len == 0:
    return 0
  let sender = toStr(sd_bus_message_get_sender(m))
  if sender == t.uniqueName or sender != t.watcherOwner:
    return 0
  cguard 0:
    let member = toStr(sd_bus_message_get_member(m))
    var spec: string
    case member
    of "StatusNotifierItemRegistered":
      if m.readStr(spec):
        t.addSpec(spec, sender)
    of "StatusNotifierItemUnregistered":
      if m.readStr(spec):
        let (service, path) = splitSpec(spec, sender)
        let item = t.findBySpec(service, path)
        if item != nil:
          t.removeItem(item)
    else: discard
  return 0

proc onNameOwnerChanged(m: SdBusMessage, userdata: pointer,
    err: ptr SdBusError): cint {.cdecl.} =
  let t = gTray
  if t == nil:
    return 0
  cguard 0:
    var name, oldOwner, newOwner: cstring
    if sd_bus_message_read(m, "sss", addr name, addr oldOwner, addr newOwner) < 0:
      return 0
    let (n, o, w) = ($name, $oldOwner, $newOwner)
    if o.len > 0 and w.len > 0 and n.len > 0 and n[0] != ':':
      # A well-known name changed hands: the item is the new owner's now.
      for item in t.items:
        if item.service == n:
          item.owner = w
          item.scheduleRefetch()
    if t.globalMenu:
      if n == RegistrarName:
        # A registrar came or went: what it holds now.
        t.appMenusAt = nowMs()
      elif w.len == 0 and t.appMenus.anyIt(it.service == n):
        t.appMenus.keepItIf(it.service != n)
        t.servicePids.del n
        t.selectAppMenu()
    if n == WatcherName:
      t.watcherOwner = if w == t.uniqueName: "" else: w
    if n == WatcherName and o.len > 0:
      # The previous owner is gone (maybe replaced directly by another one).
      t.followingWatcher = false
    if w.len == 0:
      var gone: seq[TrayItem]
      # Only the item's service or its connection (its unique name, which gets
      # its own signal when it disconnects): a process releasing some other
      # name (`o` is then its unique name) is still alive.
      for item in t.items:
        if item.service == n or item.owner == n:
          gone.add item
      for item in gone:
        t.removeItem(item)
      let hadHosts = t.hosts.len > 0
      t.hosts.keepItIf(it.name != n and it.owner != n)
      if hadHosts and t.hosts.len == 0:
        t.emitProperty("IsStatusNotifierHostRegistered")
      if n == WatcherName and not t.ownsWatcher:
        # The other watcher is gone: take over.
        t.watcherDone = false
        t.requestName(WatcherName, DBUS_NAME_FLAG_DO_NOT_QUEUE, rkWatcherName)
    elif n == WatcherName and not t.ownsWatcher and w != t.uniqueName:
      # A (new) other watcher: register with it and read its items.
      t.watcherStatusKnown()
  return 0

# ---------------------------------------------------------------------------
# Our watcher's methods and properties (called from watcher_vtable.c)
# ---------------------------------------------------------------------------

proc watcherRegisterItem(m: SdBusMessage, userdata: pointer,
    err: ptr SdBusError): cint {.exportc: "nimdow_watcher_register_item", cdecl.} =
  cguard -1:
    var spec: string
    if not m.readStr(spec):
      return -22
    discard sd_bus_reply_method_return(m, nil)
    if gTray != nil:
      gTray.addSpec(spec, toStr(sd_bus_message_get_sender(m)))
  return 1

proc watcherRegisterHost(m: SdBusMessage, userdata: pointer,
    err: ptr SdBusError): cint {.exportc: "nimdow_watcher_register_host", cdecl.} =
  cguard -1:
    var name: string
    if not m.readStr(name):
      return -22
    discard sd_bus_reply_method_return(m, nil)
    if gTray != nil:
      gTray.addHost(name, toStr(sd_bus_message_get_sender(m)))
  return 1

proc watcherPropItems(bus: SdBus, path, ifaceName, property: cstring, reply: SdBusMessage,
    userdata: pointer, err: ptr SdBusError): cint
    {.exportc: "nimdow_watcher_prop_items", cdecl.} =
  cguard -1:
    var specs: seq[string]
    if gTray != nil:
      for item in gTray.items:
        specs.add item.itemSpec
    let arr = allocCStringArray(specs)
    result = sd_bus_message_append_strv(reply, arr)
    deallocCStringArray(arr)

proc watcherPropHost(bus: SdBus, path, ifaceName, property: cstring, reply: SdBusMessage,
    userdata: pointer, err: ptr SdBusError): cint
    {.exportc: "nimdow_watcher_prop_host", cdecl.} =
  cguard -1:
    let registered: cint = if gTray != nil and gTray.hosts.len > 0: 1 else: 0
    result = sd_bus_message_append(reply, "b", registered)

proc watcherPropVersion(bus: SdBus, path, ifaceName, property: cstring, reply: SdBusMessage,
    userdata: pointer, err: ptr SdBusError): cint
    {.exportc: "nimdow_watcher_prop_version", cdecl.} =
  cguard -1:
    result = sd_bus_message_append(reply, "i", 0.cint)

# ---------------------------------------------------------------------------
# Global menu: the focused window's menu bar, from the registrar
# ---------------------------------------------------------------------------
# Apps register their menu bar (a com.canonical.dbusmenu object) with
# com.canonical.AppMenu.Registrar. nimdow does not serve that name: a
# registrar daemon such as nim-globalmenu-registrar does, and keeps the
# registrations across restarts (Qt registers only once). nimdow reads them
# (GetMenus, and nim-globalmenu's AppMenus.List, which carries app ids) and
# follows WindowRegistered/WindowUnregistered.
#
# Which menu goes with the focused window: appmenus.nim.

proc onAppMenusSignal(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  ## WindowRegistered / WindowUnregistered: read the registrations again.
  let t = gTray
  cguard 0:
    if t != nil and t.globalMenu and t.appMenusAt == 0:
      t.appMenusAt = nowMs() + DebounceMs
  return 0

proc onShownSignal(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  ## LayoutUpdated / ItemsPropertiesUpdated of the shown menu bar.
  let t = gTray
  cguard 0:
    let shown = if t != nil: t.shownMenu else: nil
    if shown != nil and shown.gen == cast[int](userdata) and shown.refetchAt == 0:
      shown.refetchAt = nowMs() + DebounceMs
  return 0

proc fetchAppMenus(t: Tray) =
  ## The registrations, AppMenus.List first (then GetMenus, from its reply).
  ## Asking starts the registrar when it is D-Bus activatable.
  if t.bus == nil or not t.globalMenu:
    return
  if t.appMenusInFlight:
    t.appMenusDirty = true
    return
  if t.asyncCall(Request(kind: rkAppMenuList),
      sd_bus_call_method_async(t.bus, nil, RegistrarName, RegistrarPath, AppMenusInterface,
        "List", onReply, reqId, "") >= 0):
    t.appMenusInFlight = true
    t.appMenusDirty = false

proc readRegistrations(m: SdBusMessage, withAppId: bool): seq[AppMenu] =
  ## `a(sso)` (app id, bus name, path) or `a(uso)` (window id, bus name, path).
  let inner = if withAppId: "sso" else: "uso"
  if sd_bus_message_enter_container(m, 'a', ("(" & inner & ")").cstring) <= 0:
    return
  while result.len < MaxAppMenus and
      sd_bus_message_enter_container(m, 'r', inner.cstring) > 0:
    var entry: AppMenu
    if withAppId:
      var appId, service, path: cstring
      if sd_bus_message_read(m, "sso", addr appId, addr service, addr path) > 0:
        entry = AppMenu(appId: toStr(appId), service: toStr(service), path: toStr(path))
    else:
      var windowId: uint32
      var service, path: cstring
      if sd_bus_message_read(m, "uso", addr windowId, addr service, addr path) > 0:
        entry = AppMenu(service: toStr(service), path: toStr(path))
    discard sd_bus_message_exit_container(m)
    if entry.service.len > 0 and entry.path.len > 0:
      result.add entry
  discard sd_bus_message_exit_container(m)

proc appMenusReply(t: Tray, m: SdBusMessage, kind: RequestKind, failed: bool) =
  ## AppMenus.List (not served by every registrar: then empty), then GetMenus;
  ## the two together replace the known registrations.
  if kind == rkAppMenuList:
    t.appMenus = if failed: @[] else: readRegistrations(m, true)
    if not t.asyncCall(Request(kind: rkAppMenus),
        sd_bus_call_method_async(t.bus, nil, RegistrarName, RegistrarPath, RegistrarName,
          "GetMenus", onReply, reqId, "") >= 0):
      t.appMenusInFlight = false
    return
  t.appMenusInFlight = false
  if not failed:
    for entry in readRegistrations(m, false):
      if not t.appMenus.anyIt(it.service == entry.service and it.path == entry.path):
        t.appMenus.add entry
  log "global menu: " & $t.appMenus.len & " registered menus", lvlDebug
  for entry in t.appMenus:
    if entry.service notin t.servicePids:
      t.servicePids[entry.service] = 0
      discard t.asyncCall(Request(kind: rkAppMenuPid, service: entry.service),
        sd_bus_call_method_async(t.bus, nil, "org.freedesktop.DBus", "/org/freedesktop/DBus",
          "org.freedesktop.DBus", "GetConnectionUnixProcessID", onReply, reqId, "s",
          entry.service.cstring) >= 0)
  t.selectAppMenu()
  if t.appMenusDirty:
    t.fetchAppMenus()

proc processName(pid: int): string =
  ## The program name of a process (its `comm`), empty when unknown.
  try:
    readFile("/proc/" & $pid & "/comm").strip()
  except IOError, OSError:
    ""

proc dropShown(t: Tray) =
  let shown = t.shownMenu
  if shown == nil:
    return
  t.shownMenu = nil
  for slot in shown.slots:
    discard sd_bus_slot_unref(slot)
  if t.menu != nil and t.menu.uid <= AppMenuUid:
    t.closeMenu()
  t.changed()

proc fetchShownLayout(t: Tray) =
  ## One GetLayout of the shown menu bar at a time.
  let shown = t.shownMenu
  if shown == nil or t.bus == nil:
    return
  if shown.layoutInFlight:
    shown.layoutDirty = true
    return
  if t.asyncCall(Request(kind: rkAppMenuLayout, gen: shown.gen),
      callGetLayout(t.bus, shown.service, shown.path, onReply, reqId)):
    shown.layoutInFlight = true
    shown.layoutDirty = false

proc appMenuLayoutReply(t: Tray, m: SdBusMessage, gen: int, failed: bool) =
  let shown = t.shownMenu
  if shown == nil or shown.gen != gen:
    return
  shown.layoutInFlight = false
  let layout = if failed: (ok: false, root: MenuEntry(nil)) else: readLayout(m)
  if layout.ok:
    shown.root = layout.root
    shown.loaded = true
    t.changed()
  elif not shown.loaded:
    log "global menu: GetLayout failed for " & shown.service & shown.path, lvlDebug
  if shown.layoutDirty:
    t.fetchShownLayout()

proc selectAppMenu(t: Tray) =
  ## Shows the menu bar of the focused window (the newest registration that
  ## goes with it), or none.
  if not t.globalMenu:
    return
  let choice = t.appMenus.pick(WindowInfo(pid: t.focusPid, appId: t.focusAppId),
    proc(service: string): int = t.servicePids.getOrDefault(service), processName)
  if choice < 0:
    t.dropShown()
    return
  let entry = t.appMenus[choice]
  if t.shownMenu != nil and t.shownMenu.service == entry.service and
      t.shownMenu.path == entry.path:
    return
  t.dropShown()
  inc t.nextShownGen
  let shown = ShownAppMenu(gen: t.nextShownGen, service: entry.service, path: entry.path)
  t.shownMenu = shown
  for member in ["LayoutUpdated", "ItemsPropertiesUpdated"]:
    var slot: SdBusSlot
    if sd_bus_match_signal_async(t.bus, addr slot, entry.service.cstring, entry.path.cstring,
        MenuInterface, member.cstring, onShownSignal, nil, cast[pointer](shown.gen)) >= 0:
      shown.slots.add slot
  t.fetchShownLayout()

# ---------------------------------------------------------------------------
# Public interface
# ---------------------------------------------------------------------------

proc stop*(t: Tray) =
  ## Closes the bus connection (the tray names go away with it).
  if t.menu != nil:
    for slot in t.menu.slots:
      discard sd_bus_slot_unref(slot)
    t.menu = nil
  if t.bus != nil:
    if t.onClose != nil:
      t.onClose(t.fd())
    sd_bus_close(t.bus)
    sd_bus_unref(t.bus)
    t.bus = nil
  for item in t.items:
    item.freeCache()
  t.items.setLen 0
  t.changed()

proc process*(t: Tray) =
  ## Runs due refetches and processes everything sd-bus has pending. Never
  ## blocks: the caller waits on `fd`.
  if t.bus == nil:
    return
  let now = nowMs()
  for item in t.items:
    # One GetAll at a time: a refetch due meanwhile is sent from the reply.
    if item.refetchAt > 0 and item.refetchAt <= now and not item.fetching:
      item.refetchAt = 0
      t.fetchItem(item, 0)
  if t.menu != nil and t.menu.refetchAt > 0 and t.menu.refetchAt <= now:
    t.menu.refetchAt = 0
    t.fetchMenuLayout()
  if t.appMenusAt > 0 and t.appMenusAt <= now:
    t.appMenusAt = 0
    t.fetchAppMenus()
  let shown = t.shownMenu
  if shown != nil and shown.refetchAt > 0 and shown.refetchAt <= now:
    shown.refetchAt = 0
    t.fetchShownLayout()
  while t.bus != nil:
    let r = sd_bus_process(t.bus, nil)
    if r < 0:
      log "tray: lost the D-Bus connection (" & $r & ")", lvlWarn
      t.stop()
      break
    if r == 0:
      break

proc newTray*(iconTheme: string, onChange: proc() {.closure.}): Tray =
  ## Connects to the session bus and starts the watcher/host roles. Returns nil
  ## when there is no session bus. (sd_bus_open_user connects synchronously; it
  ## runs once at startup.)
  var bus: SdBus
  if sd_bus_open_user(addr bus) < 0 or bus == nil:
    when defined(noTray):
      log "tray: not built in (-d:noTray)", lvlInfo
    else:
      log "tray: cannot connect to the D-Bus session bus, the tray is disabled", lvlWarn
    return nil
  result = Tray(bus: bus, onChange: onChange, requests: initTable[int, Request]())
  gTray = result
  setIconTheme(iconTheme)
  result.iconTheme = iconTheme
  var unique: cstring
  discard sd_bus_get_unique_name(bus, addr unique)
  result.uniqueName = toStr(unique)
  result.hostName = "org.kde.StatusNotifierHost-" & $getpid()
  if nimdow_watcher_install(bus, nil, nil) < 0:
    log "tray: cannot export the watcher object", lvlWarn
  discard sd_bus_match_signal_async(bus, nil, "org.freedesktop.DBus", "/org/freedesktop/DBus",
    "org.freedesktop.DBus", "NameOwnerChanged", onNameOwnerChanged, nil, nil)
  for iface in ItemInterfaces:
    discard sd_bus_match_signal_async(bus, nil, nil, nil, iface.cstring, nil, onItemSignal, nil, nil)
  discard sd_bus_match_signal_async(bus, nil, nil, WatcherPath, WatcherName, nil,
    onWatcherSignal, nil, nil)
  result.requestName(result.hostName, DBUS_NAME_FLAG_DO_NOT_QUEUE, rkHostName)
  result.requestName(WatcherName, DBUS_NAME_FLAG_DO_NOT_QUEUE, rkWatcherName)
  result.process()

proc visibleItems*(t: Tray): seq[TrayItem] =
  if t == nil:
    return
  for item in t.items:
    if item.shown:
      result.add item

proc iconDesc*(item: TrayItem): string =
  ## Where the cached icon came from (file path or pixmap summary), for dumps.
  let slot = item.icons[item.showsAttention.int]
  if slot.px > 0: slot.desc else: ""

proc iconSurface*(item: TrayItem, px: int): tuple[surface: CairoSurface, real: bool] =
  ## The item's icon as a px*px surface (owned by the item; nil, real=false
  ## when there is none: the caller draws a placeholder). The normal and the
  ## attention icon are cached separately; a missing icon is looked up again
  ## after IconMissMs.
  let attention = item.showsAttention
  template slot: untyped = item.icons[attention.int]
  if slot.px == px and (slot.surface != nil or nowMs() < slot.retryAt):
    return (slot.surface, slot.surface != nil)
  if slot.surface != nil:
    cairo_surface_destroy(slot.surface)
  slot = IconSlot()
  let
    name = if attention: item.attentionIconName else: item.iconName
    pixmaps = if attention: item.attentionPixmaps else: item.pixmaps
  var
    surface: CairoSurface
    desc = "none"
  if name.len > 0:
    let file = findIconFile(name, item.themePath, px)
    if file.len > 0:
      surface = renderFile(file, px)
      if surface != nil:
        desc = "file:" & file
  if surface == nil:
    let index = choosePixmap(pixmaps, px)
    if index >= 0:
      surface = renderPixmap(pixmaps[index], px)
      if surface != nil:
        let p = pixmaps[index]
        desc = "pixmap:" & $p.width & "x" & $p.height & ":" &
          toHex(p.data[1 .. 3]) & "-" & toHex(p.data[p.data.len - 3 .. ^1])
  slot = IconSlot(surface: surface, px: px, desc: desc,
    retryAt: if surface == nil: nowMs() + IconMissMs else: 0)
  return (surface, surface != nil)

proc itemIface(item: TrayItem): string =
  if item.iface.len > 0: item.iface else: ItemInterfaces[0]

proc callPosition(t: Tray, item: TrayItem, member: string, x, y: int) =
  ## Activate, SecondaryActivate, ContextMenu: member(x, y).
  if t.bus == nil:
    return
  discard t.asyncCall(Request(kind: rkAction, what: member),
    sd_bus_call_method_async(t.bus, nil, item.service.cstring, item.path.cstring,
      item.itemIface.cstring, member.cstring, onReply, reqId, "ii", x.cint, y.cint) >= 0)

proc callScroll(t: Tray, item: TrayItem, delta: int) =
  ## Scroll(delta, "vertical").
  if t.bus == nil:
    return
  discard t.asyncCall(Request(kind: rkAction, what: "Scroll"),
    sd_bus_call_method_async(t.bus, nil, item.service.cstring, item.path.cstring,
      item.itemIface.cstring, "Scroll", onReply, reqId, "is", delta.cint,
      "vertical".cstring) >= 0)

proc setTheme*(t: Tray, iconTheme: string) =
  ## Applies a changed `trayIconTheme` (config reload): the icons are looked
  ## up and rendered again. Nothing happens when it did not change.
  if iconTheme == t.iconTheme:
    return
  t.iconTheme = iconTheme
  setIconTheme(iconTheme)
  for item in t.items:
    item.freeCache()
  t.changed()

# ---------------------------------------------------------------------------
# Context menus
# ---------------------------------------------------------------------------

proc onMenuSignal(m: SdBusMessage, userdata: pointer, err: ptr SdBusError): cint {.cdecl.} =
  ## LayoutUpdated / ItemsPropertiesUpdated of the open menu: refetch.
  let t = gTray
  cguard 0:
    if t == nil or t.menu == nil or t.menu.gen != cast[int](userdata):
      return 0
    if t.menu.refetchAt == 0:
      t.menu.refetchAt = nowMs() + DebounceMs
  return 0

proc menuCall(t: Tray, session: MenuSession, id: int, event: string) =
  ## Event(id, event) of the session's menu (best effort).
  if t.bus == nil:
    return
  discard t.asyncCall(Request(kind: rkAction, what: "menu event " & event),
    callEvent(t.bus, session.service, session.path, id, event,
      (nowMs() and 0xffffffff).uint32, onReply, reqId))

proc closeMenu*(t: Tray) =
  ## Closes the open context menu: "closed" for its open submenus, signals
  ## unsubscribed.
  let menu = t.menu
  if menu == nil:
    return
  t.menu = nil
  log "tray: menu closed (" & menu.path & ")", lvlDebug
  # The submenus first, the root menu (0, opened first) last.
  for i in countdown(menu.openIds.high, 0):
    t.menuCall(menu, menu.openIds[i], "closed")
  for slot in menu.slots:
    discard sd_bus_slot_unref(slot)
  t.notify()

proc openMenu*(t: Tray, item: TrayItem, x, y: int) =
  ## Starts the context menu of the item (closing the open one): AboutToShow(0),
  ## then GetLayout; `t.menu.loaded` tells when the tree can be drawn.
  t.closeMenu()
  if t.bus == nil or item.menu.len == 0:
    return
  inc t.nextMenuGen
  let menu = MenuSession(
    gen: t.nextMenuGen, uid: item.uid, anchorX: x, anchorY: y,
    service: item.service, owner: if item.owner.len > 0: item.owner else: item.service,
    path: item.menu
  )
  t.menu = menu
  for member in ["LayoutUpdated", "ItemsPropertiesUpdated"]:
    var slot: SdBusSlot
    if sd_bus_match_signal_async(t.bus, addr slot, menu.owner.cstring, menu.path.cstring,
        MenuInterface, member.cstring, onMenuSignal, nil, cast[pointer](menu.gen)) >= 0:
      menu.slots.add slot
  if not t.asyncCall(Request(kind: rkMenuAbout, gen: menu.gen, menuId: 0),
      callAboutToShow(t.bus, menu.service, menu.path, 0, onReply, reqId)):
    t.closeMenu()
    return
  menu.openIds.add 0
  t.menuCall(menu, 0, "opened")
  t.notify()

proc menuActivate*(t: Tray, id: int) =
  ## The entry was clicked: Event(id, "clicked"), then the menu closes.
  let menu = t.menu
  if menu == nil:
    return
  t.menuCall(menu, id, "clicked")
  t.closeMenu()

proc menuSubmenuOpened*(t: Tray, id: int) =
  let menu = t.menu
  if menu == nil or id in menu.openIds:
    return
  menu.openIds.add id
  discard t.asyncCall(Request(kind: rkMenuAbout, gen: menu.gen, menuId: id),
    callAboutToShow(t.bus, menu.service, menu.path, id, onReply, reqId))
  t.menuCall(menu, id, "opened")

proc menuSubmenuClosed*(t: Tray, id: int) =
  let menu = t.menu
  if menu == nil or id notin menu.openIds:
    return
  menu.openIds.delete menu.openIds.find(id)
  t.menuCall(menu, id, "closed")

proc menuOpenFor(t: Tray, uid: int): bool =
  t != nil and t.menu != nil and t.menu.uid == uid

proc toggleMenu(t: Tray, item: TrayItem, x, y: int) =
  ## Clicking the icon of the open menu closes it.
  if t.menuOpenFor(item.uid):
    t.closeMenu()
  else:
    t.openMenu(item, x, y)

proc click*(t: Tray, uid, button, x, y: int) =
  ## A click or scroll on the item's icon (button numbers as in the bar:
  ## 1 left, 2 middle, 3 right, 4 scroll up, 5 scroll down). x/y: the icon's
  ## position on the screen.
  let item = t.findItem(uid)
  if item == nil:
    return
  case button
  of 1:
    if item.isMenu and item.menu.len > 0:
      t.toggleMenu(item, x, y)
    elif item.isMenu:
      t.callPosition(item, "ContextMenu", x, y)
    else:
      t.callPosition(item, "Activate", x, y)
  of 2: t.callPosition(item, "SecondaryActivate", x, y)
  of 3:
    if item.menu.len > 0:
      t.toggleMenu(item, x, y)
    else:
      t.callPosition(item, "ContextMenu", x, y)
  of 4: t.callScroll(item, -1)
  of 5: t.callScroll(item, 1)
  else: discard

# ---------------------------------------------------------------------------
# Global menu: public interface
# ---------------------------------------------------------------------------

proc setGlobalMenu*(t: Tray, on: bool) =
  ## Follows the registrar's menus (on), or forgets them. Turning it on asks
  ## the registrar, which starts it where it is D-Bus activatable: Qt apps
  ## started afterwards then hide their own menu bars.
  if t == nil or on == t.globalMenu:
    return
  t.globalMenu = on
  if on:
    discard sd_bus_match_signal_async(t.bus, nil, nil, RegistrarPath, RegistrarName,
      nil, onAppMenusSignal, nil, nil)
    t.appMenusAt = nowMs()
  else:
    t.dropShown()
    t.appMenus.setLen 0
    t.servicePids.clear()

proc setFocus*(t: Tray, pid: int, appId: string) =
  ## The focused window: its process (0: unknown) and app id.
  if t == nil or (pid == t.focusPid and appId == t.focusAppId):
    return
  t.focusPid = pid
  t.focusAppId = appId
  t.selectAppMenu()

proc appMenuEntries*(t: Tray): seq[MenuEntry] =
  ## The top-level menus of the focused window's menu bar (empty: none).
  if t != nil and t.shownMenu != nil and t.shownMenu.loaded:
    result = t.shownMenu.root.visibleChildren()

proc openAppMenu*(t: Tray, id, x, y: int) =
  ## Opens the top-level menu `id` of the shown menu bar below (x, y), the
  ## position of its title on the screen; clicking the open one closes it.
  let shown = t.shownMenu
  if t.bus == nil or shown == nil or not shown.loaded:
    return
  if t.menu != nil and t.menu.uid == AppMenuUid - id:
    t.closeMenu()
    return
  let entry = shown.root.find(id)
  if entry == nil:
    return
  t.closeMenu()
  inc t.nextMenuGen
  let menu = MenuSession(
    gen: t.nextMenuGen, uid: AppMenuUid - id, anchorX: x, anchorY: y,
    service: shown.service, owner: shown.service, path: shown.path,
    subtree: id, root: entry, loaded: true
  )
  t.menu = menu
  for member in ["LayoutUpdated", "ItemsPropertiesUpdated"]:
    var slot: SdBusSlot
    if sd_bus_match_signal_async(t.bus, addr slot, menu.owner.cstring, menu.path.cstring,
        MenuInterface, member.cstring, onMenuSignal, nil, cast[pointer](menu.gen)) >= 0:
      menu.slots.add slot
  # Shown at once from the bar's copy; AboutToShow, then GetLayout, refresh it.
  discard t.asyncCall(Request(kind: rkMenuAbout, gen: menu.gen, menuId: id),
    callAboutToShow(t.bus, menu.service, menu.path, id, onReply, reqId))
  menu.openIds.add id
  t.menuCall(menu, id, "opened")
  t.notify()

proc appMenuOpen*(t: Tray): int =
  ## The top-level menu of the global menu that is open (-1: none).
  if t != nil and t.menu != nil and t.menu.uid <= AppMenuUid: AppMenuUid - t.menu.uid
  else: -1

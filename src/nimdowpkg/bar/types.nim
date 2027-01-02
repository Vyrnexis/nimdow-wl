import
  std/[tables, math],
  ../wm/area,
  ../config/configloader,
  ../wl/client as wlclient,
  ../wl/cairo,
  ../wl/cursor,
  ../wl/shellsurface,
  ../tray/tray,
  ../wl/protocols/[river_window_management_v1, viewporter, fractional_scale_v1]

type
  BarTag* = object
    selected*, empty*, hasCurrent*: bool

  ## A window of the shown tags, for the window list (`barWindowList`).
  BarWindow* = object
    window*: RiverWindowV1
    title*: string
    focused*: bool

  ## A top-level menu of the focused window's menu bar (`barGlobalMenu`).
  BarAppMenu* = object
    id*: int
    label*: string

  BarState* = object
    tags*: seq[BarTag]
    title*, status*: string
    ## The symbol of the layout ("": none).
    layoutLabel*: string
    windows*: seq[BarWindow]
    monitorSelected*: bool
    width*, height*: int
    ## Output scale times 120 (wp_fractional_scale units).
    scale120*: int
    visible*: bool
    configGen*: int
    ## `Tray.version` while this bar shows the tray, else -1.
    trayVersion*: int
    ## The global menu: the focused window's menus, and the open one (-1: none).
    appMenus*: seq[BarAppMenu]
    appMenuOpen*: int

  ## The fonts of a bar configuration: one description per configured font
  ## (at least one; the first is the default). Shared by the bars and the menu
  ## popups; the descriptions are freed with the last reference.
  FontSetObj = object
    names*: seq[string]
    fonts*: seq[PangoFontDescription]
  FontSet* = ref FontSetObj

  TextInfo* = object
    valid*: bool
    width*, height*: int

  ClickKind* = enum
    ckNone, ckTag, ckTitle, ckStatus, ckMenu, ckWindow, ckLayout, ckAppMenu

  ## A clickable region of the last draw. The x offsets of its characters are
  ## only worked out when it is clicked (`regionAt`), from what it shows.
  Clickable* = object
    start*, stop*: int
    kind*: ClickKind
    ## ckTag: the tag. ckTitle: the width the title is ellipsized to (-1: not).
    ## ckStatus: the first run of the region. ckAppMenu: the id of the
    ## top-level menu (dbusmenu).
    first*: int
    ## ckWindow: the window. Only to be compared: it may be closed by now.
    window*: RiverWindowV1
    ## ckStatus: the run after the last one of the region.
    last*: int
    ## x of the text (ckTag, ckTitle) or of the first run (ckStatus).
    textX*: int

  ## A piece of the status with the same colors and font.
  Run* = object
    text*: string
    ## -1: default.
    fg*, bg*, font*: int
    isSeparator*: bool
    ## Index of the first character (the unit separators count as one).
    first*: int
    count*: int
    info*: TextInfo

  ParsedStatus* = object
    ## The status text this was parsed from.
    source*: string
    runs*: seq[Run]
    ## Powerline glyphs without background, see `renderStringRightAligned`.
    probe*: string

  ## Vertical extent of the colored status backgrounds.
  BlockMetrics* = object
    valid*: bool
    probe*: string
    top*, size*: float

  StatusBar* = ref object
    ctx*: BarContext
    surf*: ShellSurface
    settings*: BarSettings
    ## The (sanitized) tag texts, in drawing order.
    tagLabels*: seq[string]
    ## What should be shown, and what is shown right now.
    wanted*, drawn*: BarState
    fonts*: FontSet
    fontErrorLogged*: bool
    parsed*: ParsedStatus
    ## Text measurements are valid for this config generation and scale.
    metricsGen*, metricsScale*: int
    tagInfos*: seq[TextInfo]
    ## The measurement of the title as drawn last, for `titleText` ellipsized
    ## to `titleWidth` (-1: not ellipsized).
    titleInfo*: TextInfo
    titleText*: string
    titleWidth*: int
    blockMetrics*: BlockMetrics
    ## The one layout all text is laid out with, kept for the bar's lifetime
    ## (nil until the first draw).
    layout*: PangoLayout
    # Drawing context, only valid while drawing.
    cr*: Cairo
    clickables*: seq[Clickable]
    ## The global menu's regions while drawing (see `renderAppMenus`).
    appMenuRegions*: seq[Clickable]
    tray*: Tray
    ## The tray icons as drawn last (surface coordinates), see `trayLayout`.
    trayRegions*: seq[TrayRegion]
    ## Position of the bar on the screen, from the last `flush`.
    originX*, originY*: int
    ## The menu button's icon, loaded from `menuIconPath` (nil: none or failed).
    menuIconSurface*: CairoSurface
    menuIconPath*: string

  TrayRegion* = object
    uid*: int
    id*: string
    status*: ItemStatus
    hasIcon*: bool
    ## Logical x of the icon in the bar, and its width (= height).
    x*, width*: int

  ClickedRegion* = object
    regionID*: int
    width*: int
    index*: int
    regionCord*: Point[int]
    clickCord*: Point[int]

  BarClick* = object
    bar*: StatusBar
    x*, y*: int
    ## 1 left, 2 middle, 3 right, 4 scroll up, 5 scroll down.
    button*: int

  ## A non-bar surface (a menu popup) that receives the pointer events of
  ## its `surface`. Positions are surface coordinates; `button` gets X11 style
  ## button numbers (1 left, 2 middle, 3 right).
  InputTarget* = ref object
    surface*: WlSurface
    ## Scale (x120) used for the cursor image.
    scale120*: int
    enter*, motion*: proc(x, y: int) {.closure.}
    button*: proc(button, x, y: int) {.closure.}
    leave*: proc() {.closure.}

  BarPointer* = ref object
    obj*: WlPointer
    ctx*: BarContext
    focus*: StatusBar
    target*: InputTarget
    x*, y*: int
    version*: uint32
    ## Scroll state: accumulated pixel-like axis value, accumulated wheel
    ## notches (x120), and what the current frame carries.
    axisAcc*: float
    wheelAcc*: int
    frameAxis*: float
    frameWheel*: int
    frameHasWheel*: bool

  BarContext* = ref object
    compositor*: WlCompositor
    shm*: WlShm
    manager*: RiverWindowManagerV1
    viewporter*: WpViewporter
    fractionalManager*: WpFractionalScaleManagerV1
    ## Popup surfaces that get pointer input (see `InputTarget`).
    targets*: seq[InputTarget]
    ## Called with every wl_keyboard created for a seat (the menu popup adds
    ## its listener there).
    onKeyboard*: proc(keyboard: WlKeyboard) {.closure.}
    ## The pointer moved over a bar (surface coordinates) / left it.
    barHover*: proc(bar: StatusBar, x, y: int) {.closure.}
    barLeave*: proc() {.closure.}
    # Pointer cursor
    cursorSurface*: WlSurface
    ## Loaded cursor themes by integer scale.
    cursorThemes*: Table[int, WlCursorTheme]
    pointers*: seq[BarPointer]
    ## All bars, to find the one a pointer entered.
    bars*: seq[StatusBar]
    fontCache*: FontSet
    clicks*: seq[BarClick]
    requestManage*: proc() {.closure.}

proc `=destroy`(f: var FontSetObj) =
  for desc in f.fonts:
    pango_font_description_free(desc)
  # A custom hook replaces the generated one, which would have freed these.
  `=destroy`(f.names)
  `=destroy`(f.fonts)

proc wake*(ctx: BarContext) =
  ## Requests a manage sequence (pointer events and buffer releases do not
  ## start one by themselves).
  if ctx.requestManage != nil:
    ctx.requestManage()

proc newShellSurface*(ctx: BarContext, name: cstring, scale120: int,
    onScale: proc() {.closure.}): ShellSurface =
  ## A shell surface that requests a manage sequence when a buffer is released.
  newShellSurface(
    ctx.compositor, ctx.viewporter, ctx.fractionalManager, ctx.manager, ctx.shm,
    name, scale120, onScale, proc() = ctx.wake()
  )

proc node*(this: StatusBar): RiverNodeV1 = this.surf.node

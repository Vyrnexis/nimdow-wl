# Configuration

[Back to README](../README.md)

- [Config file](#config-file)
- [Settings](#settings)
- [Key bindings and programs](#key-bindings-and-programs)
- [Status text](#status-text)
- [Monitors and tags](#monitors-and-tags)
- [App rules](#app-rules)
- [Input devices](#input-devices)
- [Screen lock](#screen-lock)
- [Key bindings overlay](#key-bindings-overlay)
- [Other programs](#other-programs)

The config you get at the first start lists every option: lines starting with `#` show the defaults. After an update,
look for new ones in `/usr/share/nimdow-wl/config.default.toml`, or below.

## Config file

nimdow-wl uses the first of these:

1. the file given with `nimdow-wl --config FILE`
2. `~/.config/nimdow-wl/config.toml` (or below `$XDG_CONFIG_HOME`)
3. `nimdow-wl/config.toml` in one of `$XDG_CONFIG_DIRS`: `/etc/xdg` by default, on FreeBSD `/usr/local/etc/xdg` first
4. the built-in copy of `config.default.toml`

If your own file (2) does not exist yet, 3 or 4 is copied there at startup. An existing file is never overwritten.

Only what differs from the defaults has to be in effect: remove the `#` of a line to change it.

**Reloading.** On Linux a saved file is applied at once. Super+Shift+R or `nimdow-wl --reload-config` does it by hand. A
file with a syntax error, or without any key binding, is not applied and the running config stays. Master counts and
widths you changed with keys are kept, unless their configured value changed.

**Mistakes.** Problems, such as names nimdow-wl does not know, are listed in a panel after a start or reload. Escape or
a click closes it. `nimdow-wl --check-config [FILE]` prints them without applying anything. A value of the wrong
type or out of range is ignored in favour of the default, a number that is too high is lowered to the limit, and the rest
of the file still applies. With `--config FILE`, a missing or broken file is an error and nimdow-wl exits.

## Settings

All of these go into the `[settings]` table. Sizes are in logical pixels. Colours are six hex digits with or without `#`:
`"#ff8000"`, but not `"#f80"`.

**Windows and layout**

| Setting | Default | Meaning |
| --- | --- | --- |
| `borderWidth` | `1` | Width of the window borders |
| `borderColorFocused` | `"#50fa7b"` | Border of the focused window |
| `borderColorUnfocused` | `"#282a36"` | Border of the other windows |
| `gapSize` | `12` | Space between tiled windows |
| `outerGap` | `0` | Space between the windows and the screen edge |
| `resizeStep` | `10` | Pixels per step of `increaseMasterWidth` and `decreaseMasterWidth` |
| `floatingWidth`, `floatingHeight` | `50` | Size of a tiled window made floating, in percent of the usable area (10 to 100) |
| `floatingStep` | `40` | Pixels per step when moving or resizing a floating window with keys |
| `columnWidthPresets` | `[ 33, 50, 67 ]` | [Scrolling layout](scrolling.md): widths in percent for `cycleColumnWidth` |
| `centerFocusedColumn` | `false` | Scrolling layout: keep the focused column in the middle |
| `animationDuration` | `150` | Scrolling layout: milliseconds a movement takes, `0` for none |
| `scratchpadWidth`, `scratchpadHeight` | `500`, `300` | Size of a window from the scratchpad |

**Focus and mouse**

| Setting | Default | Meaning |
| --- | --- | --- |
| `focusFollowsMouse` | `false` | Moving the pointer onto a window focuses it. A window that opens under a resting pointer waits for it to move. |
| `modKey` | `"super"` | Modifier held to move and resize windows with the mouse |
| `reverseTagScrolling` | `false` | Reverses the direction when scrolling over the tags of the bar |

**Bar** (see [Status bar and tray](status-bar.md))

| Setting | Default | Meaning |
| --- | --- | --- |
| `barEnabled` | `true` | `false` turns the bar off, see [Using another bar](status-bar.md#using-another-bar) |
| `barHeight` | `20` | Height, at most 500 |
| `barFonts` | monospace, Noto Color Emoji | List of fonts, e.g. `"monospace:size=10"`; also `pixelsize=`, `bold`, `italic` |
| `barForegroundColor` | `"#f8f8f2"` | Text |
| `barBackgroundColor` | `"#282a36"` | Background |
| `barTransparency` | `255` | Opacity of the background, from 0 (transparent) to 255 |
| `barSelectionColor` | `"#50fa7b"` | Viewed tags |
| `barHasWindowsColor` | `"#f5e0dc"` | Tags with windows (the foreground colour if not set) |
| `barShowIndicator` | `false` | Marks tags that have windows |
| `barTagPadding` | `8` | Space on each side of a tag's label |
| `windowTitlePosition` | `"center"` | `"center"` or `"left"` |
| `barPosition` | `"top"` | `"top"` or `"bottom"`, see [Bar layout](#bar-layout) |
| `barMenuCommand` | none | Command of a button at the bar's left |
| `barMenuIcon`, `barMenuLabel` | none, `"Menu"` | PNG icon of that button, or its text without an icon |
| `barWindowList` | `false` | Windows of the viewed tags as buttons instead of the title |
| `barWindowButtonWidth` | `180` | Largest width of such a button, 40 to 1000 |
| `barGlobalMenu` | `false` | The focused window's menus after the tags, see [Global menu](status-bar.md#global-menu) |
| `barLayoutMasterLabel`, `barLayoutScrollingLabel` | `"[]="`, `"\|\|\|"` | Symbol after the tags for the [layout](scrolling.md) of the viewed tag; `""` shows none |
| `barButtonColor`, `barActiveColor` | none | Rounded backgrounds of the buttons, and of the viewed tags and the focused window's button |

**Tray**

| Setting | Default | Meaning |
| --- | --- | --- |
| `trayEnabled` | `true` | Show the tray |
| `trayMonitor` | `1` | Monitor whose bar has the tray; `0` follows the selected monitor |
| `trayIconPadding` | `2` | Space above and below an icon: its size is `barHeight - 2 * trayIconPadding` |
| `trayIconSpacing` | `4` | Space between icons |
| `trayIconTheme` | that of GTK | Icon theme, e.g. `"Adwaita"` |
| `menuBorderColor` | `barSelectionColor` | Border of menus and the key bindings overlay |
| `menuWidthMin` | `150` | Smallest width of a menu |

**Other**

| Setting | Default | Meaning |
| --- | --- | --- |
| `lockCommand` | `"swaylock -f -c 282828"` | What the `lockSession` control runs, see [Screen lock](#screen-lock) |
| `hotkeyOverlayAtStartup` | `false` | Open the [key bindings overlay](#key-bindings-overlay) at the start |
| `loggingEnabled` | `false` | Write a detailed log to `~/.nimdow-wl.log` |

## Key bindings and programs

The `[keys]` table says what a key does. nimdow-wl has [default bindings](controls.md), so only list what you add or
change:

```toml
[keys]
"super+q" = "destroySelectedWindow"          # a control
"super+F1" = "goToTag 1"                     # a control with an argument
"alt+1..9" = "goToTag"                       # nine keys at once, each for its own tag
"super+shift+q" = "none"                     # turns a default off
"super+Return" = { run = "kitty", description = "Terminal" }     # a program
"XF86AudioRaiseVolume" = { run = "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+", repeat = true, whileLocked = true }
```

The key comes last, after any of the modifiers `super`, `shift`, `ctrl` and `alt` (also `mod3` and `mod5`). Keys have
their xkb names, as shown by `wev`; punctuation can be written as it is (`"super+/"`). Case does not matter, and Shift is
always written out: `"super+shift+1"`, not `"super+!"`.

A control is one of those in [Controls](controls.md). To set its `repeat`, write
`{ control = "focusNext", repeat = true }`. A program is run with `sh -c` and can have:

| Key | Meaning |
| --- | --- |
| `run` | The command |
| `description` | Shown in the key bindings overlay instead of the command |
| `repeat` | Run again and again while the key is held, at the keyboard's repeat rate. For controls it is on by default for the master width, `focusLeft`, `focusRight` and for moving and resizing floating windows. |
| `whileLocked` | Also works while the session is locked |

An entry with many options can also be a table of its own:

```toml
[keys."XF86AudioMute"]
run = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"
description = "Mute"
whileLocked = true
```

### The older tables

Configs from before `[keys]` keep working. They bind controls with `[controls.NAME]` and programs with `[[startProcess]]`:

```toml
[controls.toggleFullscreen]
keys = [ "f" ]
modifiers = [ "super" ]

[[startProcess]]
command = "kitty"
keys = [ "Return" ]
modifiers = [ "super" ]
```

`[[startProcess]]` takes the options above too, and is still how [click regions](status-bar.md#click-regions) are set.

**A `[controls]` table is a complete list: with one, there are no default bindings.** To move to the short form, delete
all `[controls]` tables and put the keys you had changed into `[keys]`. If both bind the same key, `[keys]` wins.

**Autostart.** The commands in `[autostart]` run once when nimdow-wl starts, and are ended when you log out. Desktop
files in `~/.config/autostart` are run too, see [Starting a session](installation.md#starting-a-session).

```toml
[autostart]
exec = [
  "mako",
  "swaybg -i ~/wallpaper.jpg -m fill",
]
```

## Status text

The lines printed by this command are shown on the right of the bar:

```toml
[status]
command = "while date '+%a %d %b  %H:%M '; do sleep 5; done"
```

Status programs for i3bar and swaybar work too, see [Status text](status-bar.md#status-text).

## Monitors and tags

Each monitor has nine tags (fewer if built with `-d:tagCount=N`). Their labels and layout are set for all monitors, for one by its position (1 is the first from
the left), or for one by the name of its output:

```toml
[monitors.default.tags]
1.displayString = "web"
2.displayString = "code"
all.defaultMasterWidthPercentage = 60

[monitors.2.tags]
all.numMasterWindows = 2

[monitors.DP-1.tags]
1.displayString = "main"
```

| Key | Default | Meaning |
| --- | --- | --- |
| `displayString` | the number | Label on the bar |
| `numMasterWindows` | `1` | Windows in the master area |
| `defaultMasterWidthPercentage` | `50` | Width of the master area (10 to 90) |
| `layout` | `"master"` | `"master"` or `"scrolling"`, see [Scrolling layout](scrolling.md) |
| `columnWidthPercentage` | `50` | Width of new columns in the scrolling layout (10 to 100) |

`all` stands for every tag of the monitor. A monitor starts from `default` and adds its own settings; settings by name
win over those by position. `nimdow-wl --dumpState | jq '.monitors[].name'` prints the names.

**Unplugging.** When an output goes, its windows move to another monitor. When it returns, it gets its windows, viewed
tags and layout back. Windows you moved to another monitor yourself stay there.

## App rules

A `[[appRule]]` sets the tags, monitor and state of matching windows:

```toml
[[appRule]]
class = "firefox"
title = "Picture-in-Picture"
state = "floating"
width = 640
height = 360

[[appRule]]
class = "discord"
monitor = "DP-2"
tags = [ 9 ]
```

`nimdow-wl --dumpState | jq '.monitors[].clients[] | {app_id, title}'` shows what to match.

**Matching.** A rule applies to a window when its `class`, `instance` and `title` all match; the first matching
rule wins. `class` and `instance` are both compared with the window's `app_id`.

- Matching is exact and case-sensitive.
- A leading and/or trailing `*` matches a suffix, prefix or substring: `"*term"`, `"foot*"`, `"*foo*"`.
- An empty or missing field matches everything, but a rule needs at least one of `class`, `instance` or `title`:
  a rule without any is skipped with a warning (so a typo such as `clas` cannot make it match every window).
- Unknown keys are logged.

**Keys.**

| Key | Meaning |
| --- | --- |
| `monitor` | Output to open on: a number (1 = first) or a name (`"DP-1"`) |
| `tags` | Tags to put the window on |
| `state` | `normal`, `floating` or `fullscreen` |
| `x`, `y`, `width`, `height` | With `state = "floating"`: position and size in pixels. `x`/`y` are relative to the output's top-left corner and kept inside the usable area; without them the window is centered. |

Rules are evaluated when a window is first placed. A window without an `app_id` (or without a title, if a rule
matches on titles) is held back briefly; if the title arrives or changes within 500 ms, the rules are evaluated
again and apply tags and floating/fullscreen state, but never the monitor.

## Input devices

The optional `[input.keyboard]`, `[input.touchpad]` and `[input.mouse]` tables configure input devices through
River's `river_xkb_config_v1`, `river_libinput_config_v1` and `river_input_manager_v1` protocols. Every key is
optional: a key that is not set leaves River's or libinput's default alone, and invalid values are logged and
ignored.

| Table | Keys |
| --- | --- |
| `[input.keyboard]` | `layout`, `variant`, `options`, `model` (the xkb keymap), `repeatRate` (keys per second), `repeatDelay` (ms), `numlock` |
| `[input.touchpad]` | `tap`, `naturalScroll`, `disableWhileTyping`, `accelSpeed` (-1.0 to 1.0), `accelProfile` (`adaptive`, `flat`), `clickMethod` (`clickfinger`, `buttonareas`), `scrollMethod` (`twofinger`, `edge`, `none`) |
| `[input.mouse]` | `naturalScroll`, `accelSpeed`, `accelProfile`, `leftHanded` |

"Touchpad" means libinput devices with tap support; "mouse" means the other libinput pointers. The keymap is
compiled with xkbcommon and sent to every keyboard; if River rejects it, the log says so and River's keymap stays.

When settings apply:

- at startup, when a device appears, and on config reload;
- only to devices that report support for the setting;
- removing a key from the config does not undo it until River restarts.

`nimdow-wl --dumpState` shows the keymap result and what each device reports. The desktop package enables
`[input.touchpad] tap = true`.

## Screen lock

The `lockSession` control (default Super+Escape) runs `lockCommand` from `[settings]` (default
`swaylock -f -c 282828`).

While River reports the session as locked (`ext-session-lock`), nimdow-wl disables all key and pointer bindings, so
window controls do nothing behind the lock screen. A program with `whileLocked = true` stays active,
e.g. for the volume and brightness keys (the desktop package does this). `nimdow-wl --dumpState` shows `locked`.

The desktop package also autostarts swayidle: lock after 10 minutes, suspend after 15, lock before sleep.

## Bar layout

In `[settings]`:

- `barPosition = "bottom"` puts the bar at the bottom of each output (default `"top"`). Tiled and floating windows
  keep clear of it either way; tray menus open upwards when there is no room below.
- `barMenuCommand = "fuzzel"` adds a button at the bar's left that runs the command. It shows the PNG `barMenuIcon`,
  scaled to the bar, or the text `barMenuLabel` (default `Menu`) in the selection colour.
- `barWindowList = true` shows the windows of the selected tags as buttons, in place of the focused window's title.
  The focused one is in the selection colour (on the selected monitor); a left click on a button focuses its window,
  and in the [scrolling layout](scrolling.md) the mouse wheel goes from column to column. A button is at most
  `barWindowButtonWidth` pixels wide (default 180) and narrower when they do not all fit.
- `barButtonColor` and `barActiveColor` (hex) draw rounded backgrounds: the first behind the menu button and the
  window buttons, the second behind the selected tags and the focused window's button. Unset, none is drawn.

- `barGlobalMenu = true` shows the focused window's menus after the tags, where apps registered them with the AppMenu
  registrar; a click opens one. See [Global menu](status-bar.md#global-menu).

The new buttons are not click regions: region 0 stays the title (empty with `barWindowList`), and the status
regions keep their numbers.

## Key bindings overlay

Super+/ (the `toggleHotkeyOverlay` control) lists all key bindings of the loaded config, centred on the focused
output, in sections: Windows, Floating, Tags, Layout, Monitors, Scratchpad, Launch, Media & hardware, Session.

- Close it with Escape, a click on it or Super+/ again. Locking the session also closes it.
- A program can have a `description = "Terminal"`, which the list shows instead of the command.
- With `hotkeyOverlayAtStartup = true` in `[settings]` the list opens when nimdow-wl starts. The desktop package
  sets it, so a new install shows its keys at first login.
- It uses the bar's fonts and colours (`barBackgroundColor`, `barForegroundColor`, `barSelectionColor`,
  `barHasWindowsColor`, `menuBorderColor`, `barTransparency`).

`nimdow-wl --dumpState` shows `overlayVisible`.

## Other programs

nimdow-wl works with any Wayland program. The defaults in `config.default.toml`, and suggestions:

- Launcher: Super+P runs `fuzzel`; any Wayland launcher (wofi, tofi, ...) works.
- Terminal: Super+Return starts `alacritty`.
- Notifications: [mako](https://github.com/emersion/mako) or any layer-shell notification daemon.
- Screenshots: [grim](https://sr.ht/~emersion/grim/) with [slurp](https://github.com/emersion/slurp), e.g.
  `grim -g "$(slurp)" - | wl-copy`.

Layer-shell programs (launchers, notification daemons, wallpapers, other bars) are supported, and their exclusive
zones shrink the tiled area.

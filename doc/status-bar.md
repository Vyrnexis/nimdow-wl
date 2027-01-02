# Status bar and tray

[Back to README](../README.md)

The bar shows the tags on the left, followed by a symbol for the layout of the viewed tag, the focused window's title in the center and the status text and tray icons on
the right. It is rendered at the output's (fractional) scale.

It can also be at the bottom of the screen, have a menu button, and show a button for each window instead of the title:

```toml
[settings]
barPosition = "bottom"
barMenuCommand = "fuzzel"
barWindowList = true
barButtonColor = "#3a3c4e"
barActiveColor = "#44475a"
```

![The bar at the bottom, with a menu button and the window list](screenshot-bar.png)

See [Bar layout](configuration.md#bar-layout) for these settings, and [Settings](configuration.md#settings) for the
height, fonts and colours.

## Status text

nimdow-wl shows what another program prints. Which one is up to you: a one-line shell command, your own script, or a
status program such as i3status.

```toml
[status]
command = "while date '+%a %d %b  %H:%M '; do sleep 5; done"
```

This clock is what a new config starts with. nimdow-wl runs the command with `sh -c`, starts it again when it ends (after
1 second, up to 60 if it keeps ending) and stops it at logout. After a config reload a changed command replaces the
old one. The command can print plain text or use the i3bar protocol.

### Plain text

Each line replaces the text. This script shows the load in green, and the time:

```sh
#!/bin/sh
while true; do
  load=$(cut -d ' ' -f 1 /proc/loadavg)
  printf '\033[32m%s\033[0m  \037  %s\n' "$load" "$(date '+%a %H:%M')"
  sleep 10
done
```

A program written in another language may have to flush its output after each line.

### i3bar protocol

Programs for i3bar and swaybar work as they are:

```toml
[status]
command = "i3status-rs"
```

- Clicks and scrolling on a block are sent to the program, if it asks for them, so its own click actions work. A
  [`clickRegion`](#click-regions) for the same position takes precedence.
- Colours, backgrounds, urgent blocks and separators are shown. Pango markup is removed. Borders, `min_width`, `align`
  and `short_text` are ignored.
- The program has to print the protocol: i3status needs `output_format = "i3bar"` in its config.

### nimdow-wl --status

`nimdow-wl --status "text"` sets the text from anywhere, without a `[status]` command:

```sh
nimdow-wl --status "$(date +%H:%M)"
```

With both, the last one to update wins, so use one or the other.

### nimdow-wl-status

The desktop package shows [nimdow-wl-status](https://github.com/Vyrnexis/nimdow-wl-status), configured in
`~/.config/nimdow-wl/status.toml`:

```toml
[status]
command = "nimdow-wl-status --stdout"
```

nimdow-wl does not need that program. To use another one, change the command and remove the `clickRegion` entries made
for it.

A config from 0.10.0 or older starts it from `[autostart]`, which still works. To change that, remove it from the list,
add the lines above, and log in again.

### Several monitors

The text goes to the bars of all monitors. For a text per monitor, put `NIMDOW_MONITOR_INDEX=N ` before each part, where
0 is the first monitor. Text before the first marker is for the monitors that have no part of their own:

```sh
nimdow-wl --status "$(date +%H:%M) NIMDOW_MONITOR_INDEX=0 main screen, $(date +%c)"
```

### Colours and fonts

Plain text may contain ANSI SGR sequences (`ESC[...m`):

| Code | Effect |
| --- | --- |
| `0` | reset |
| `30-37`, `90-97` | foreground colour |
| `40-47`, `100-107` | background colour |
| `39`, `49` | default foreground / background |
| `38;5;N`, `48;5;N` | 256-colour foreground / background |
| `38;2;R;G;B`, `48;2;R;G;B` | 24-bit foreground / background |
| `11-20` | use the 1st to 10th font of `barFonts` |

### Segments

The byte `0x1F` splits the text into segments, e.g. `nimdow-wl --status "$(printf 'one\037two')"`. Each segment is a
separate click region (see below).

## Click regions

A `[[startProcess]]` with `clickRegion = N` (and no `keys`) runs its command when region N is clicked:

- region 0 is the window title (nothing with `barWindowList`);
- regions 1, 2, ... are the status segments (or i3bar blocks), left to right;
- tags, the layout symbol, the menu button and the buttons of the window list are not regions.

For example, a click on the clock opens a calendar, and scrolling over the volume changes it:

```toml
[[startProcess]]
command = "gnome-calendar"
clickRegion = 2

[[startProcess]]
command = "case %7 in 4) pamixer -i 5 ;; 5) pamixer -d 5 ;; esac"
clickRegion = 1
```

The command can use these placeholders:

| Placeholder | Value |
| --- | --- |
| `%0` | all of the below |
| `%1` | index of the clicked character |
| `%2`, `%3` | the region's x and y |
| `%4`, `%5` | the click's x and y |
| `%6` | the region's width |
| `%7` | the button: 1 left, 2 middle, 3 right, 4 scroll up, 5 scroll down |

## Using another bar

`barEnabled = false` turns the built-in bar off on all monitors, so that a layer-shell bar such as waybar can take its
place:

```toml
[autostart]
exec = ["waybar"]

[settings]
barEnabled = false
```

- The tray is off too, which leaves `org.kde.StatusNotifierWatcher` to the other bar, and the `[status]` command does
  not run. `toggleStatusBar` does nothing.
- Tiled windows keep clear of the space the other bar reserves.
- The other bar does not know nimdow-wl's tags by itself, see below.
- A config reload applies the setting. `[autostart]` commands only run at login, so start the other bar by hand
  the first time. If `nimdow-wl-status` is in the list, remove it: it would run for nothing.

[`nimdow-wl --subscribe`](command-line.md#following-the-state) tells the other bar about tags and windows, and
[commands](command-line.md#running-controls) change them. For example a waybar module with the viewed tags, where the
wheel goes to the tag on the left or right:

```json
"custom/tags": {
  "exec": "nimdow-wl --subscribe | jq --unbuffered -r '.monitors[0].selectedTags | join(\" \")'",
  "restart-interval": 1,
  "on-scroll-up": "nimdow-wl --go-to-left-tag",
  "on-scroll-down": "nimdow-wl --go-to-right-tag"
}
```

## System tray

Tray icons are shown on the right of the bar and use the StatusNotifierItem D-Bus protocol (XEmbed does not exist on
Wayland). It needs the D-Bus session bus.

nimdow-wl tries to own `org.kde.StatusNotifierWatcher`. If another program already owns it (waybar, noctalia, ...),
nimdow-wl acts as a host only and takes over the name if the other watcher goes away.

**Mouse actions.**

- Left click calls `Activate` (or opens the menu for menu-only items).
- Middle click calls `SecondaryActivate`.
- Right click opens the item's context menu.
- Scrolling sends `Scroll`.
- Hovering an icon shows its tooltip.

Items with status `Passive` are hidden.

**Menus** (`com.canonical.dbusmenu`) support submenus, check/radio marks, icons and keyboard navigation: Up/Down,
Right/Enter/Space to open, Left to go back, Escape to close. A menu taller than the screen scrolls with the wheel or the
keys.

**Icons** are looked up in this order:

1. the item's `IconThemePath`;
2. the icon theme (`trayIconTheme`, else `gtk-icon-theme-name` from the GTK 3/4 `settings.ini`, else Adwaita) and its
   `Inherits` chain;
3. hicolor and `/usr/share/pixmaps`;
4. the item's pixmap;
5. a placeholder letter.

The library for D-Bus can be left out, see [Build options](development.md#build-options); there is no tray then.

**Settings** in `[settings]`: `trayEnabled`, `trayMonitor` (`1` = first monitor, `0` = follow the selected one),
`trayIconPadding`, `trayIconSpacing`, `trayIconTheme`, `menuBorderColor`, `menuWidthMin`. The icon size is
`barHeight - 2 * trayIconPadding`.

## Global menu

With `barGlobalMenu = true` the bar that shows the tray also shows the focused window's menus after the tags, as on
macOS: a click opens one below its title, with the tray's menus (submenus, marks, keys); choosing an item runs it in
the app.

Apps export their menu bar as a `com.canonical.dbusmenu` object and register it with
`com.canonical.AppMenu.Registrar`, the protocol of Qt, Electron, JetBrains IDEs and libdbusmenu apps. nimdow-wl does
not serve that name itself: a registrar daemon does, so registrations survive a restart of nimdow-wl (Qt registers
only once, when it starts). [nim-globalmenu](https://github.com/lf-araujo/nim-globalmenu)'s
`nim-globalmenu-registrar` is one; when it is installed as a D-Bus service, nimdow-wl starts it by asking it for the
menus. nimdow-wl follows its `WindowRegistered` and `WindowUnregistered` signals.

Note that a Qt app exports its menu (and hides its own menu bar) only when a registrar is running when it starts, so
turning the global menu on changes how Qt apps started afterwards look.

On Wayland the window ids of the registrations mean nothing, so a menu goes with a window by its process: the pid River
gives for the window (`unreliable_pid`) against the pid of the bus name that registered the menu. Where the compositor
gives no pid, the process's name is compared with the last part of the window's app id. A registration with the
window's app id (nim-globalmenu's `org.nimglobalmenu.AppMenus`) goes by that instead. Of several menus of one app the
newest registered is shown.

It needs the tray (`trayEnabled`, and the D-Bus session bus).

# nimdow-wl

A tiling window manager for Wayland, with its own status bar and system tray. Windows arrange themselves, you switch
between tags with a key, and one TOML file configures everything.

nimdow-wl runs on the [River](https://codeberg.org/river/river) compositor (0.5 or newer): River draws the screen and
reads the input devices, nimdow-wl decides where windows go. It is a Wayland port of
[nimdow](https://github.com/avahe-kellenberger/nimdow) by avahe-kellenberger, written in [Nim](https://nim-lang.org/).

![nimdow-wl with the desktop package: Gruvbox bar, nimdow-wl-status and the Reverie wallpaper](doc/screenshot.jpg)

The bar can also be at the bottom, with a menu button and a button for each window
([Bar layout](doc/configuration.md#bar-layout)):

![Three tiled windows, with the bar at the bottom: menu button, tags, window list and clock](doc/screenshot-bar.png)

## Features

- **Tiling** in the style of dwm: a master area and a stack, nine tags per monitor, floating and fullscreen windows,
  a scratchpad and app rules.
- **Two layouts**, chosen per tag: master and stack, or columns that scroll sideways as in niri.
- **Status bar** with tags, window title and status text from a script or any i3bar status program,
  with colours and click actions.
- **System tray** (StatusNotifierItem) with context menus and tooltips.
- **Several monitors**, set up by number or name. An output that is plugged in again gets its windows and tags back.
- **Scriptable**: every control is also a command, with an exit status and the state as JSON.
- **Forgiving**: mistakes in the config are shown on screen, and after a crash nimdow-wl restarts and picks up the
  open windows.
- Keyboard, touchpad and mouse settings, a list of all key bindings (Super+/), and support for launchers,
  notifications, wallpapers and other layer-shell programs.

## Quick start

On Arch Linux, install the complete desktop from the AUR and start it from a virtual console:

```sh
yay -S nimdow-wl-desktop-git
river -c nimdow-wl
```

For the window manager alone, other distributions and FreeBSD, see [Installation](doc/installation.md).

The keys to begin with:

| Keys | What they do |
| --- | --- |
| Super+/ | Show all key bindings |
| Super+Enter | Open a terminal |
| Super+J, Super+K | Focus the next or previous window |
| Super+1 to 9 | Go to a tag |
| Super+Shift+1 to 9 | Move the window to a tag |
| Super+Shift+R | Reload the config |
| Ctrl+Alt+Delete | Log out |

[Getting started](doc/getting-started.md) explains the rest in five minutes.

## Documentation

**Using it**

- [Getting started](doc/getting-started.md): tags, the layout, floating windows, first changes to the config
- [Installation](doc/installation.md): packages, building from source, FreeBSD, starting a session
- [Configuration](doc/configuration.md): every setting, monitors, app rules, input devices
- [Scrolling layout](doc/scrolling.md): columns on a strip, in the style of niri
- [Controls](doc/controls.md): every control and its default key
- [Status bar and tray](doc/status-bar.md): status text, click actions, tray icons
- [Command line](doc/command-line.md): commands and scripting
- [Troubleshooting](doc/troubleshooting.md): when something does not work
- [Coming from X11 nimdow](doc/coming-from-x11.md): what is different

**Working on it**

- [Development](doc/development.md): building, testing, nested sessions
- [Architecture](doc/architecture.md): how it works inside
- [Changelog](CHANGELOG.md)

Installed systems also have `man nimdow-wl`.

## Known limitations

- Some programs ignore the size they are offered when they open floating. Alacritty is one: a rule's `width` and
  `height` are sent, but it opens at its own default size.
- A program's own maximize button does nothing.
- A click on the empty desktop does not close an open tray menu, because River does not report such clicks. Escape, or
  a click on a window or the bar, does.
- After a crash the windows are kept, but all are on the viewed tag.

## License

GPL-2.0, see [LICENSE](LICENSE).

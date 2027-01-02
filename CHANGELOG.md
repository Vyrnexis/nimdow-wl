# Changelog

## Unreleased

### Added

- A global menu: with `barGlobalMenu = true` the bar shows the focused window's menus after the tags, from apps that
  register them with `com.canonical.AppMenu.Registrar` (served by a registrar daemon such as nim-globalmenu's). Menus
  go with windows by their process (River's `unreliable_pid`), or by the app id. See doc/status-bar.md.

## 0.12.0 (2026-12-29)

### Added

- The bar shows a symbol for the layout of the viewed tag after the tags: `[]=` for master and stack, `|||` for
  scrolling. A click on it switches the layout. `barLayoutMasterLabel` and `barLayoutScrollingLabel` change it.

### Changed

- In the scrolling layout the focus can move on from a fullscreen window. It is in its column meanwhile, and fullscreen
  again when it gets the focus back.

## 0.11.1 (2026-12-28)

### Fixed

- On a busy machine a command could fail with "malformed command", because nimdow-wl waited only 20 ms for it. It now
  receives commands in the background, and a slow client does not hold it up either.

## 0.11.0 (2026-12-28)

### Added

- `barEnabled = false` turns off the bar, its tray and the `[status]` command, to use another bar such as waybar.
- `nimdow-wl --subscribe` prints the state as JSON whenever it changes, for scripts and other bars.

### Changed

- The desktop package runs `nimdow-wl-status` as the `[status]` command instead of from `[autostart]`. Existing configs
  keep working, see [nimdow-wl-status](doc/status-bar.md#nimdow-wl-status) to change yours.

## 0.10.0 (2026-12-28)

### Added

- `barPosition = "bottom"` puts the bar at the bottom of the screen.
- `barMenuCommand` adds a button at the left of the bar that runs a command, e.g. a launcher. It shows the PNG
  `barMenuIcon` or the text `barMenuLabel`.
- `barWindowList = true` shows the windows of the viewed tags as buttons instead of the title. A click focuses a window,
  and in the scrolling layout the mouse wheel goes from column to column. `barWindowButtonWidth` sets their width.
- `barButtonColor` and `barActiveColor` draw rounded backgrounds behind the buttons, the viewed tags and the focused
  window.
- Build option `-d:tagCount=N` for fewer than nine tags.

All of these were contributed by [@lf-araujo](https://github.com/lf-araujo) (#2, #3). The bar settings are off by default.

## 0.9.0 (2026-12-28)

### Added

- A scrolling layout in the style of niri, per tag: `layout = "scrolling"` or Super+T. Columns keep their width and the
  view glides to the focused one.
- `focusLeft`, `focusRight`, `focusUp`, `focusDown` and `moveWindowLeft` etc., in both layouts.
- nimdow-wl restarts itself after a crash and picks up the open windows. `NIMDOW_NO_RESTART=1` turns this off.
- Problems in the config are shown in a panel after a start or reload, and printed by `nimdow-wl --reload-config`.
- Monitors can be named in `[monitors.DP-1.tags]` and in app rules (`monitor = "DP-1"`).
- An output that returns gets its windows, viewed tags and layout back.
- `repeat = true` runs a control or program again and again while its key is held. It is on by default for the master
  width and for moving and resizing floating windows.
- `[keys]`: key bindings in one line each (`"super+q" = "destroySelectedWindow"`), on top of built-in defaults. A key can
  pass an argument (`"super+F1" = "goToTag 1"`). Configs with `[controls]` tables work as before.
- A saved config is applied at once (Linux).
- `nimdow-wl --check-config` prints what is wrong with a config.
- Unknown names in every section of the config are reported, with a suggestion.
- `[status] command` runs a program that prints the status text, and starts it again when it ends. It can print plain
  lines or use the i3bar protocol, so i3status, i3status-rust, i3blocks and others work, with their click actions. New
  configs show a clock this way.
- `focusFollowsMouse` in `[settings]`.
- `nimdow-wl --help`. Commands report errors and their exit status, and `--dumpState` without a file prints the state.
- Tray menus taller than the screen scroll. Long labels and tooltips are cut off with an ellipsis.
- FreeBSD port, and support for systems without systemd. Build options `-d:noTray` and `-d:useBasu`.
- Documentation: getting started, troubleshooting and a reference of all settings.

### Changed

- Programs from `[autostart]` are ended when the session ends.
- The command line client talks to the instance of its own `WAYLAND_DISPLAY`.
- Warnings and errors go to standard error.
- `config.default.toml` and the desktop config list every option, with the defaults commented out.
- A `*` in the middle of an app rule pattern is reported.

### Fixed

- nimdow-wl froze at startup when another program with a tray (e.g. waybar) was already showing icons.
- A very large monitor index in the status text crashed nimdow-wl.
- Control names with dashes, such as `--toggle-floating`, did not work.
- `clickRegion = 0` (the window title) was rejected.
- A floating window moved to a smaller monitor could end up outside of it.
- A tray icon vanished when its program released an unrelated D-Bus name.
- Text such as `CPU < 50%` was cut off in tooltips.
- Oversized values from D-Bus, icon themes and the config (`nan`) could raise errors.

## 0.8.0 (2026-12-09)

First release under the name nimdow-wl. See the git history for the changes before it.

# Coming from X11 nimdow

[Back to README](../README.md)

nimdow-wl keeps nimdow's layout, controls and config format, but some things work differently on Wayland.

## Replaced features

- No `xsetroot`: the bar status is set with `nimdow-wl --status` (see [Status bar and tray](status-bar.md)).
- No XEmbed tray: use the StatusNotifierItem tray.
- Quitting is the `exitSession` control instead of a `pkill nimdow` key binding.
- Default programs are Wayland ones (`fuzzel`, `alacritty`) instead of `dmenu_run` and `st`.
- `[monitors]` can use output names, and an output that is plugged in again gets its windows back.
- No urgency hints. The Java window-manager workarounds from the X11 README do not apply.

## App rules

`class` and `instance` are both compared with the window's `app_id`, as Wayland has only one of them. Most programs report
their title late, so the rules are evaluated when a window is placed and, if its title arrives or changes within 500 ms,
once more. See [App rules](configuration.md#app-rules).

## Floating windows

- Floating windows stay inside the usable area: the screen without the bar and the space other layer-shell programs
  reserve.
- A tiled window made floating (Super+Space) is centered at `floatingWidth` x `floatingHeight` percent of that area the
  first time, and returns to its last floating position afterwards.
- They can be moved, resized and centered with keys, see [Controls](controls.md#floating).

## New settings

`focusFollowsMouse`, `floatingWidth`, `floatingHeight`, `floatingStep`, `barTagPadding`, `lockCommand`,
`hotkeyOverlayAtStartup`, the tray and menu settings and the `[input.*]` tables. All are listed in
[Configuration](configuration.md).

An X11 config file works as a start: unknown settings are reported and ignored. Copy it to
`~/.config/nimdow-wl/config.toml`, replace the X11 programs in it, and run `nimdow-wl --check-config` to see what is
left to fix.

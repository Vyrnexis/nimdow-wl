# Getting started

[Back to README](../README.md)

This page takes you from the first login to a config of your own. It assumes nimdow-wl is
[installed](installation.md) and running. Super is the key with the Windows or Command logo.

Lost? **Super+/** lists all key bindings, **Ctrl+Alt+Delete** logs out.

## Windows arrange themselves

Open a few terminals with Super+Enter. The first window fills the screen. When a second one opens, the screen is
divided:

```
+-----------------+-----------+
|                 |  stack    |
|     master      +-----------+
|                 |  stack    |
+-----------------+-----------+
```

The **master** area on the left holds the window you work in, the **stack** on the right shares the rest.

| Keys | What they do |
| --- | --- |
| Super+J, Super+K | Focus the next or previous window |
| Super+Shift+J, Super+Shift+K | Move the window through the order, e.g. into the master area |
| Super+H, Super+L | Make the master area narrower or wider |
| Super+Z, Super+X | Put one window more or fewer in the master area |
| Super+F | Fullscreen on and off |
| Super+Shift+Q | Close the window (Super+Q with the desktop package) |

## Tags instead of workspaces

Each monitor has nine tags, shown on the left of the bar. They work like workspaces: Super+3 shows tag 3, and
Super+Shift+3 moves the focused window there. Super+W goes back to the tag you came from.

Tags can do a little more. A window may be on several tags (Super+Ctrl+Shift+3 adds or removes one), and you can look at
several tags at once (Super+Ctrl+3).

## Or let them scroll

Super+T gives the tag you are on another layout: windows in columns next to each other, that keep their size and scroll
in and out of view as you move. The bar then shows `|||` after the tags instead of `[]=`. See [Scrolling layout](scrolling.md).

## Floating windows

Super+Space takes a window out of the layout, and puts it back. Dialogs float by themselves.

- With the mouse: hold Super and drag with the left button to move, with the right button to resize.
- With the keyboard: Super+Ctrl+H/J/K/L moves, Super+Ctrl+Shift+H/J/K/L resizes, Super+C centers. Hold the keys to
  keep going.

## The scratchpad

Super+Shift+S puts a window away. Super+S brings the last one back, floating, on whatever tag you are on.

## Your first changes

The config is `~/.config/nimdow-wl/config.toml`. It was created at the first start. Change something in it, for
example under `[settings]`:

```toml
gapSize = 4
borderColorFocused = "#ff8000"
focusFollowsMouse = true
```

Save the file, and the change is there (on FreeBSD press Super+Shift+R). If there is a mistake in the file, a panel says
what is wrong. A file that cannot be read at all is not applied, so you do not lose your key bindings.

To bind a key to a program, add it to the `[keys]` table. The same table changes what the other keys do:

```toml
[keys]
"super+e" = { run = "thunar", description = "File manager" }
"super+q" = "destroySelectedWindow"
```

To start a program at login, add it to the list in `[autostart]`:

```toml
[autostart]
exec = [
  "mako",
]
```

## Where to go next

- [Configuration](configuration.md) for all settings, monitors and app rules
- [Controls](controls.md) for everything a key can do
- [Status bar and tray](status-bar.md) to change what the bar shows
- [Troubleshooting](troubleshooting.md) if something does not work

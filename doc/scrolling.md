# Scrolling layout

[Back to README](../README.md)

Besides the master and stack layout, nimdow-wl has a scrolling one in the style of [niri](https://github.com/YaLTeR/niri).
The windows are in columns, side by side on a strip that can be wider than the screen. A new window never makes the
others smaller: it gets a column next to the focused one, and the view moves along to show it.

```
              +--- screen ----------------+
  +-------+   | +----------+ +----------+ |   +-------+
  |       |   | |          | |          | |   |       |
  |       |   | |          | +----------+ |   |       |
  |       |   | |          | +----------+ |   |       |
  +-------+   | +----------+ +----------+ |   +-------+
              +---------------------------+
```

## Turning it on

**Super+T** switches the viewed tag between the two layouts, until you log out. The symbol after the tags on the bar shows
which one it has: `[]=` for master and stack, `|||` for scrolling. A click on it switches too.

To have a tag start with it, set its `layout`:

```toml
[monitors.default.tags]
3.layout = "scrolling"      # one tag
# all.layout = "scrolling"  # or all of them
```

As for all tag settings, `[monitors.DP-1.tags]` does it for one monitor. Each tag has its own strip.

## Moving around

| Default keys | Control | What it does |
| --- | --- | --- |
| Super+J, Super+K | `focusNext`, `focusPrevious` | Next or previous window along the strip, then the floating ones |
| Super+Ctrl+Left, Right | `focusLeft`, `focusRight` | The column on that side; in it, the window you used last |
| Super+Ctrl+Up, Down | `focusUp`, `focusDown` | The window above or below in the column |
| Super+Ctrl+Shift+Left, Right | `moveWindowLeft`, `moveWindowRight` | Moves the whole column |
| Super+Ctrl+Shift+Up, Down | `moveWindowUp`, `moveWindowDown` | Moves the window within its column |

Scrolling with the mouse wheel over the window title on the bar also goes from column to column, unless there is a
`clickRegion = 0`. With `barWindowList` it does so over the window buttons.

## Columns

| Default keys | Control | What it does |
| --- | --- | --- |
| Super+[, Super+] | `stackWindowLeft`, `stackWindowRight` | Puts the window into the column on that side. A window that shares a column gets one of its own there. |
| Super+V | `cycleColumnWidth` | The next width of `columnWidthPresets` |
| Super+H, Super+L | `decreaseMasterWidth`, `increaseMasterWidth` | Narrower or wider by `resizeStep` |
| Super+M | `toggleColumnFullWidth` | The full width, and back |
| Super+Shift+C | `centerColumn` | Puts the column in the middle of the screen |
| Super+R | `rotateClients` | Moves the last column to the start |

Super+F makes a window fullscreen, above the bar. The focus can still move on to the other columns with the keys above:
the window is then in its column, over the full width, and fullscreen again when you come back to it. New windows and
dialogs stay behind it until then. (In the master and stack layout the focus stays on a fullscreen window.)

Super+right drag resizes the column under the pointer. Super+left drag takes the window out of the strip and makes it
float.

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| `columnWidthPercentage` (of a tag) | `50` | Width of new columns (10 to 100) |
| `columnWidthPresets` in `[settings]` | `[ 33, 50, 67 ]` | What `cycleColumnWidth` goes through |
| `centerFocusedColumn` in `[settings]` | `false` | Always keep the focused column in the middle |
| `animationDuration` in `[settings]` | `150` | How long a movement takes, in milliseconds. `0` turns the animation off. |

`gapSize` and `outerGap` work as in the other layout.

## Differences from niri

- Tags take the place of its vertical workspaces.
- There are no touchpad gestures, as River does not pass them on to window managers.
- The windows of a column always share its height equally, and columns have no tabs.
- After a crash of nimdow-wl every window is in a column of its own again.

If your config has a `[controls]` table, the keys above are not bound, see
[The older tables](configuration.md#the-older-tables).

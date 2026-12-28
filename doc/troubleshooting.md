# Troubleshooting

[Back to README](../README.md)

## Finding out what is wrong

- **The config**: `nimdow-wl --check-config` prints its problems.
- **The state**: `nimdow-wl --dumpState` prints windows, tags, monitors, input devices and more as JSON.
- **The log**: warnings and errors go to standard error, everything else to standard output. When you start from a
  console, `river -c nimdow-wl > ~/river.log 2>&1` keeps both, along with River's messages. With
  `loggingEnabled = true` in `[settings]` nimdow-wl also writes to `~/.nimdow-wl.log`, with more detail.

## Starting

**The screen stays empty after I start River.** River without a window manager shows nothing and reacts to no key. Start
it with `river -c nimdow-wl`, or choose **nimdow-wl** (not "River") in the login manager. Leave a stuck session with
Ctrl+Alt+F2, log in there and run `pkill river`.

**"another window manager is already running".** River accepts one window manager. Look for another
one in `~/.config/river/init`.

**nimdow-wl exits with a config error.** That only happens with `--config FILE`. Without it, a broken file is
replaced by the built-in default for that session, and a panel shows the error.

## Keys and input

**A key binding does nothing.** Press Super+/ to see whether it is in the list. If not, look for its problem with
`nimdow-wl --check-config`: a misspelt modifier or control name is reported there. Key names are those of xkb, as
shown by `wev`: `Return`, `space`, `comma`, `XF86AudioMute`.

**None of the default keys work.** The config has a `[controls]` table, which replaces all of them, see
[The older tables](configuration.md#the-older-tables).

**The keyboard layout is wrong.** Set `layout` in `[input.keyboard]`, e.g. `layout = "de"`. If the keymap cannot be
built, `nimdow-wl --dumpState | jq .input.keymap` says so.

**A touchpad setting has no effect.** Settings are only sent to devices that support them.
`nimdow-wl --dumpState | jq '.input.devices'` lists what each device reports. A setting removed from the config stays
in effect until River restarts.

## Windows

**An app rule does not match.** Compare it with the real values, as matching is exact and case-sensitive:

```sh
nimdow-wl --dumpState | jq '.monitors[].clients[] | {app_id, title}'
```

X11 programs run through Xwayland have the X11 class as their `app_id`.

**A floating window opens at another size than its rule says.** Some programs, such as Alacritty, ignore the size they are
offered.

## Bar and tray

**Icons in the bar are empty boxes.** The fonts in `barFonts` lack the characters. Install a Nerd Font and name it there.

**There is no tray icon.** The program has to support StatusNotifierItem (not only the old XEmbed tray), and the D-Bus
session bus has to run: `echo $DBUS_SESSION_BUS_ADDRESS` must not be empty. Start the session with
`dbus-run-session river -c nimdow-wl` if it is. Icons of programs that report themselves as passive are hidden.

**The tray is on the wrong monitor.** Set `trayMonitor`: 1 is the first monitor, 0 follows the selected one.

## Programs and the session

**File dialogs or links take very long to open.** The portal does not know the display. nimdow-wl exports it at
startup, unless `NIMDOW_NO_SESSION` is set. Check for a warning about `dbus-update-activation-environment` in the log.

**Entries of `~/.config/autostart` are not run.** They need a systemd user session, or
[dex](https://github.com/jceb/dex) without one. The `[autostart]` table of the config always works.

**`nimdow-wl --status` says that no running instance was found.** The command looks for the instance of its
`WAYLAND_DISPLAY`. In tmux or a long-running shell the variable may be from an earlier session; from another console,
unset it.

**The status text is not updated any more after I logged in again.** Run the status script as the
`[status]` command or from `[autostart]`, so that it ends with the session and starts with the next one.

**The bar says "status command failed".** The `[status]` command ended without printing anything. Run it in a terminal to
see why; its error messages go to the output of nimdow-wl.

## Crashes

nimdow-wl restarts itself when it crashes, and the windows stay open. After several crashes in a row it gives up. Please
[report](https://github.com/Vyrnexis/nimdow-wl/issues) crashes, with the output of `nimdow-wl --version`, the last lines
of the log and what you did. A backtrace helps: start with `NIMDOW_NO_RESTART=1` so that a core dump is written, then run
`coredumpctl gdb nimdow-wl` (Linux with systemd).

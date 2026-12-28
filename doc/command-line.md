# Command line

[Back to README](../README.md)

```
nimdow-wl                      start nimdow-wl (as the River window manager client)
nimdow-wl -c, --config <file>  use another config file (exits if it is missing or broken)
nimdow-wl -v, --version        print version information
nimdow-wl -h, --help           list the options and controls
nimdow-wl --check-config [file]   print what is wrong with a config file, without applying it
nimdow-wl --status "text"      set the status text of the running instance
nimdow-wl --dumpState [file]   print the running instance's state as JSON, or write it to a file
nimdow-wl --subscribe          print the state now and whenever it changes, one line of JSON each
```

## Running controls

Every control that can be bound to a key can also be run through the same client, e.g. from scripts or another
program's key bindings. Dashes and underscores are optional and case is ignored, so these all work:

```sh
nimdow-wl --toggle-floating
nimdow-wl togglefloating
nimdow-wl gototag 3
nimdow-wl --lock-session
nimdow-wl --toggle-hotkey-overlay
nimdow-wl --exit-session
```

Everything after the command is passed literally, so a value may start with a dash:
`nimdow-wl --status "-5°C"`. A `--` before the command or its argument is ignored.

**Exit status.** The client waits for the answer of the running instance. It exits with 0 when the command
succeeded, and with 1 when it failed, the command is unknown or no running instance was found. The reason goes to
standard error, e.g. for `nimdow-wl gototag 99`. `nimdow-wl --reload-config` prints what is wrong with the config.

**Several sessions.** A client talks to the instance of its own `WAYLAND_DISPLAY`. Where that variable is not set
(e.g. on a virtual console) it talks to the instance that was started last.

`man nimdow-wl` lists all controls, and [Controls](controls.md) lists them with their default keys.

## Inspecting state

`nimdow-wl --dumpState` prints the running instance's state as JSON, e.g. for
`nimdow-wl --dumpState | jq '.monitors[].name'`. Besides windows and tags it includes the input device report,
`configProblems`, `locked` and `overlayVisible`, which helps when debugging config or input settings.

## Following the state

`nimdow-wl --subscribe` prints the same JSON as `--dumpState`, on one line, and a new line whenever something in it
changed. A script or another bar can follow tags and windows with it, without asking again and again:

```sh
# The viewed tags of the first monitor
nimdow-wl --subscribe | jq --unbuffered -r '.monitors[0].selectedTags | join(" ")'
```

- Changes that follow each other within 50 ms come as one line. A slow reader misses states in between, but always gets
  the newest one.
- Any change gives a line, also one you do not look at (a window title, a position). Filter with
  `jq --unbuffered` and drop repeated lines with `uniq` (`stdbuf -oL uniq` in a pipe).
- It ends with exit status 1 when nimdow-wl does, also when that restarts after a crash: start it again then.

[Using another bar](status-bar.md#using-another-bar) has an example for waybar.

## Examples

```sh
# Go to tag 3 and start the mail program there
nimdow-wl --go-to-tag 3 && thunderbird &

# The title of the focused window
nimdow-wl --dumpState | jq -r '.focused.title'

# Tags with windows on the first monitor
nimdow-wl --dumpState | jq '[.monitors[0].clients[].tags[]] | unique'
```

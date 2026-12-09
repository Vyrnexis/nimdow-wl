# Command line

[Back to README](../README.md)

```
nimdow-wl                      start nimdow-wl (as the River window manager client)
nimdow-wl -c, --config <file>  use another config file (exits if it is missing or broken)
nimdow-wl -v, --version        print version information
nimdow-wl --status "text"      set the status text of the running instance
nimdow-wl --dumpState [file]   write the running instance's state as JSON
                               (default $XDG_RUNTIME_DIR/nimdow-wl-state.json)
```

## Running controls

Every control that can be bound to a key can also be run through the same client, e.g. from scripts or another
program's key bindings. Dashes are optional and case is ignored, so these all work:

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

**Exit status.** The client exits with 0 when the command was sent, and with 1 when no running instance accepted
it, the command is unknown, or `--config` is missing its path. Note that 0 means "sent": a running instance
does not report back whether the command succeeded.

`man nimdow-wl` lists all controls, and [Controls](controls.md) lists them with their default keys.

## Inspecting state

`nimdow-wl --dumpState` writes the running instance's state as JSON. Besides windows and tags it includes the input
device report, `locked` and `overlayVisible`, which helps when debugging config or input settings.

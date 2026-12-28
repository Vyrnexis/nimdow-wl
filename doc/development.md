# Development

[Back to README](../README.md)

For an overview of the code, see [Architecture](architecture.md).

## Nimble tasks

| Task | What it does |
| --- | --- |
| `nimble debug` | debug build to `bin/nimdow-wl` |
| `nimble release` | release build |
| `nimble test` | run the unit tests (needs `nimtest`) |
| `nimble wlgen` | regenerate the Wayland protocol bindings from `protocol/*.xml` |
| `nimble e2e` | build and run the end-to-end tests |
| `nimble nested` | build a debug binary and run it nested (see below) |
| `nimble lint` | run `nimpretty` |

## Nested session

`bash tools/dev-nested.sh` (or `nimble nested`) builds a debug binary and runs it in a River window nested in your
current Wayland session, using `config.default.toml`.

Set `NIMDOW_NO_SESSION=1` to skip the systemd/D-Bus session setup. The nested runs and the end-to-end tests do this,
so they do not touch your real user session.

## Build options

| Option | Effect |
| --- | --- |
| `-d:noTray` | no system tray, and no D-Bus library needed |
| `-d:tagCount=4` | tags per monitor, 1 to 9 (default 9); the default config still binds keys 1 to 9, and a key past the last tag does nothing |
| `-d:useBasu` | [basu](https://sr.ht/~emersion/basu/) instead of libsystemd (the default on FreeBSD) |

`nim c --os:freebsd --compileOnly src/nimdow.nim` checks the FreeBSD code paths from Linux.

nimdow-wl restarts itself after a crash. Set `NIMDOW_NO_RESTART=1` to get a core dump or to debug it instead.

## End-to-end tests

```sh
bash tests/e2e/run.sh [-o outdir] [-b] [-s scenario,...]
```

Runs nimdow-wl in a nested River with `tests/e2e/config.toml`. It needs `river`, `grim`, `alacritty`, `jq`,
`dbus-run-session`, python3 with PyGObject and a running Wayland session.

- Input is injected through the virtual keyboard and pointer protocols by `bin/nimdowinput` (built by `-b` or on
  first use).
- The `outputReturn` scenario turns an output off and on. It needs `wlr-randr` and is skipped without it.
- Results are asserted through `nimdow-wl --dumpState`.
- The nested River runs in a private D-Bus session with `tests/e2e/fake_sni.py` as fake tray items.
- Screenshots, logs and `results.txt` go to the output directory (default `./e2e-out`).

## Fresh install test

```sh
sudo tools/fresh-install-test.sh [--keep]
```

Tests the AUR packages on a clean system: it pacstraps a minimal Arch into a throwaway systemd-nspawn container,
installs `nimdow-wl-desktop-git` with paru as a new user, boots the container and runs the desktop headless. It checks
the first-run config, autostart, session targets, portal and logout. Results go to `/var/tmp/nimdow-wl-test-result`.
It needs about 2 GB of disk and network access.

## Making a release

1. Write the changes in `CHANGELOG.md` under `## X.Y.Z (unreleased)`. They become the release notes.
2. Run the end-to-end tests: `nimble e2e`.
3. Commit and push, then try it with `-n`, which publishes nothing:

```sh
bash tools/release.sh -n X.Y.Z
bash tools/release.sh X.Y.Z
```

The script sets the version, runs the unit tests, builds the Arch packages and checks what they contain. It then asks
before it publishes anything: it pushes `main`, waits for the CI, tags the version, creates the GitHub release and
pushes to the AUR. If it stops halfway, run the same command again.

`bash tools/release.sh aur` only updates the AUR package to the current `main`, e.g. after a packaging change. paru and
yay do not offer an update until this is done.

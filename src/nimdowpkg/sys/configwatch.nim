## Notices when the config file is saved (Linux: inotify). Elsewhere the config
## is only reloaded on request.

import std/[monotimes, times]

when defined(linux):
  import std/[inotify, os, posix]

const settleMs = 100
  ## Editors save in several steps: the file is read once they are done.

type
  ConfigWatch* = object
    path: string
    fd: cint
    ## The directories watched, since many editors replace the file: that of the
    ## config and that of the file it links to.
    watches: seq[tuple[id: cint, name: string]]
    pending: bool
    due: MonoTime

proc fd*(this: ConfigWatch): int = this.fd.int

when defined(linux):
  proc addWatches(this: var ConfigWatch) =
    for watch in this.watches:
      discard inotify_rm_watch(this.fd, watch.id)
    this.watches.setLen 0
    var files = @[this.path]
    try:
      let target = expandFilename(this.path)
      if target != this.path:
        files.add target
    except OSError:
      discard # Not there right now: its directory is watched.
    for file in files:
      let id = inotify_add_watch(this.fd, file.parentDir.cstring,
        IN_CLOSE_WRITE or IN_MOVED_TO or IN_CREATE)
      if id >= 0:
        # (Both files may be in one directory, which then has one ID.)
        this.watches.add (id, file.extractFilename)

proc watchConfig*(path: string): ConfigWatch =
  ## `fd` is -1 when the file cannot be watched.
  result = ConfigWatch(path: path, fd: -1)
  when defined(linux):
    if path.len > 0:
      result.path = absolutePath(path)
      result.fd = inotify_init1(O_NONBLOCK or O_CLOEXEC)
      if result.fd >= 0:
        result.addWatches()

proc read*(this: var ConfigWatch) =
  ## Call when the fd is readable.
  when defined(linux):
    var buffer {.align: 8.}: array[4096, byte]
    var hit = false
    while true:
      let count = read(this.fd, addr buffer, buffer.len)
      if count <= 0:
        break
      for event in inotify_events(addr buffer, count):
        if event.len > 0:
          let name = $cast[cstring](addr event.name)
          for watch in this.watches:
            if watch.id == event.wd and watch.name == name:
              hit = true
    if hit:
      this.pending = true
      this.due = getMonoTime() + initDuration(milliseconds = settleMs)

proc timeoutMs*(this: ConfigWatch): int =
  if this.pending: max(0, (this.due - getMonoTime()).inMilliseconds.int + 1) else: -1

proc changed*(this: var ConfigWatch, loaded: string): bool =
  ## Whether the file was saved and differs from the text `loaded` last.
  if not this.pending or getMonoTime() < this.due:
    return false
  this.pending = false
  when defined(linux):
    # A link may point to another file now.
    this.addWatches()
  try:
    result = readFile(this.path) != loaded
  except IOError:
    discard

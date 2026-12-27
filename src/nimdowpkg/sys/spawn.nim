import posix

## Starting external programs (key bindings, autostart).

const maxSessionPrograms = 64

var
  ## Process groups of the [autostart] programs, ended by `stopSessionPrograms`
  ## (0: free). A fixed array, because the SIGCHLD handler frees the slots.
  sessionPrograms: array[maxSessionPrograms, Pid]

proc reapChildren(sig: cint) {.noconv.} =
  ## Async-signal-safe.
  let savedErrno = errno
  var status: cint
  while true:
    let pid = waitpid(-1.Pid, status, WNOHANG)
    if pid <= 0:
      break
    for slot in sessionPrograms.mitems:
      # Forget a program once its whole group is gone: the ID may be reused.
      if slot == pid and kill(-pid, 0) != 0:
        slot = 0
  errno = savedErrno

proc installChildReaper*() =
  ## Reaps finished children. A handler (rather than SIG_IGN) is used because
  ## ignored signal dispositions are inherited by exec'd programs.
  var sa: Sigaction
  sa.sa_handler = reapChildren
  discard sigemptyset(sa.sa_mask)
  sa.sa_flags = SA_RESTART or SA_NOCLDSTOP
  discard sigaction(SIGCHLD, sa)

proc execShell(command: string) {.noreturn.} =
  ## In a forked child: runs `command` with `sh -c` in its own session (and
  ## process group), detached from the window manager.
  discard setsid()
  var args = allocCStringArray(["sh", "-c", command])
  discard execvp("sh", args)
  posix.exitnow(127)

proc spawnShell*(command: string): bool =
  ## Runs `command` with `sh -c`, detached from the window manager.
  let pid = fork()
  if pid == 0:
    execShell(command)
  return pid > 0

proc trackSessionProgram*(pid: Pid) =
  for slot in sessionPrograms.mitems:
    if slot == 0:
      slot = pid
      return

proc spawnSessionProgram*(command: string): bool =
  ## As `spawnShell`, for a program that belongs to the session: it is ended
  ## with it, even when it does not notice that the display is gone (e.g. a
  ## status script, which would otherwise pile up with every login).
  # SIGCHLD is held back until the program is tracked, so a program that ends
  # at once is not missed.
  var blocked, previous: Sigset
  discard sigemptyset(blocked)
  discard sigaddset(blocked, SIGCHLD)
  discard sigprocmask(SIG_BLOCK, blocked, previous)
  let pid = fork()
  if pid == 0:
    discard sigprocmask(SIG_SETMASK, previous, blocked)
    execShell(command)
  if pid > 0:
    trackSessionProgram(pid)
  discard sigprocmask(SIG_SETMASK, previous, blocked)
  return pid > 0

proc sessionProgramPids*(): seq[int] =
  for pid in sessionPrograms:
    if pid > 0:
      result.add pid.int

proc stopSessionPrograms*() =
  ## Asks the [autostart] programs (and their children) to end.
  for slot in sessionPrograms.mitems:
    if slot > 0:
      discard kill(-slot, SIGTERM)
      slot = 0

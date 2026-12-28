import posix

## Starting external programs (key bindings, autostart).

const maxSessionPrograms = 64

var
  ## Process groups of the [autostart] programs, ended by `stopSessionPrograms`
  ## (0: free). A fixed array, because the SIGCHLD handler frees the slots.
  sessionPrograms: array[maxSessionPrograms, Pid]
  ## Process group of the [status] command (0: none).
  statusProgram: Pid
  ## The one before it, until it is gone (0: none).
  endedStatusProgram: Pid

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
    if statusProgram == pid and kill(-pid, 0) != 0:
      statusProgram = 0
    if endedStatusProgram == pid and kill(-pid, 0) != 0:
      endedStatusProgram = 0
  errno = savedErrno

proc ignoreSignal(sig: cint) {.noconv.} = discard

proc installChildReaper*() =
  ## Reaps finished children. A handler (rather than SIG_IGN) is used because
  ## ignored signal dispositions are inherited by exec'd programs.
  var sa: Sigaction
  sa.sa_handler = reapChildren
  discard sigemptyset(sa.sa_mask)
  sa.sa_flags = SA_RESTART or SA_NOCLDSTOP
  discard sigaction(SIGCHLD, sa)
  # Writing to a status command that just ended must not kill us. (A handler,
  # for the same reason.)
  sa.sa_handler = ignoreSignal
  sa.sa_flags = SA_RESTART
  discard sigaction(SIGPIPE, sa)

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

template forkTracked(inChild, track: untyped): bool =
  ## Forks; the child runs `inChild` (which must not return), and `track` gets
  ## the child's ID as `pid`.
  # SIGCHLD is held back until the program is tracked, so a program that ends
  # at once is not missed.
  var blocked, previous: Sigset
  discard sigemptyset(blocked)
  discard sigaddset(blocked, SIGCHLD)
  discard sigprocmask(SIG_BLOCK, blocked, previous)
  let pid {.inject.} = fork()
  if pid == 0:
    discard sigprocmask(SIG_SETMASK, previous, blocked)
    inChild
  if pid > 0:
    track
  discard sigprocmask(SIG_SETMASK, previous, blocked)
  pid > 0

proc spawnSessionProgram*(command: string): bool =
  ## As `spawnShell`, for a program that belongs to the session: it is ended
  ## with it, even when it does not notice that the display is gone (e.g. a
  ## status script, which would otherwise pile up with every login).
  forkTracked(execShell(command), trackSessionProgram(pid))

proc spawnStatusProgram*(command: string, input, output: cint): bool =
  ## Runs the [status] command with the given standard input and output.
  proc run() {.noreturn.} =
    discard dup2(input, STDIN_FILENO)
    discard dup2(output, STDOUT_FILENO)
    execShell(command)
  forkTracked(run(), (statusProgram = pid))

proc endStatusProgram*() =
  ## Asks the [status] command (and its children) to end. Async-signal-safe.
  if statusProgram > 0:
    let pid = statusProgram
    # In this order: the reaper may run in between.
    endedStatusProgram = pid
    statusProgram = 0
    discard kill(-pid, SIGTERM)

proc killEndedStatusProgram*() =
  ## For one that ignored `endStatusProgram`; call after giving it some time.
  if endedStatusProgram > 0:
    discard kill(-endedStatusProgram, SIGKILL)
    endedStatusProgram = 0

proc sessionProgramPids*(): seq[int] =
  for pid in sessionPrograms:
    if pid > 0:
      result.add pid.int

proc stopSessionPrograms*() =
  ## Asks the [autostart] programs, the [status] command and their children to end.
  endStatusProgram()
  for slot in sessionPrograms.mitems:
    if slot > 0:
      discard kill(-slot, SIGTERM)
      slot = 0

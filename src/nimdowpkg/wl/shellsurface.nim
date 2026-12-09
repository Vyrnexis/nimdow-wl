## A `river_shell_surface_v1` drawn with cairo into a double-buffered wl_shm
## pool, at the compositor's preferred (fractional) scale: the common part of
## the status bar, the hotkey overlay and the tray menu popups.

import
  ./cairo,
  ./shm,
  ./protocols/[wayland, viewporter, fractional_scale_v1, river_window_management_v1]

type
  ShellSurface* = ref object
    scaled*: ScaledSurface
    pool*: ShmPool
    shell*: RiverShellSurfaceV1
    node*: RiverNodeV1

proc newShellSurface*(compositor: WlCompositor, viewporter: WpViewporter,
    fractionalManager: WpFractionalScaleManagerV1, manager: RiverWindowManagerV1,
    shm: WlShm, name: cstring, scale120: int,
    onScale, onRelease: proc() {.closure.}): ShellSurface =
  ## `onScale`: the preferred scale changed. `onRelease`: a buffer was
  ## released while `present` found none free.
  result = ShellSurface()
  result.scaled = newScaledSurface(compositor, viewporter, fractionalManager, scale120, onScale)
  result.pool = newShmPool(shm, name, onRelease)
  result.shell = river_window_manager_v1_get_shell_surface(manager, result.scaled.surface)
  result.node = river_shell_surface_v1_get_node(result.shell)

proc destroy*(s: ShellSurface) =
  ## Releases the Wayland objects; the surface must not be used afterwards.
  s.pool.destroy()
  river_node_v1_destroy(s.node)
  river_shell_surface_v1_destroy(s.shell)
  s.scaled.destroy()

proc present*(s: ShellSurface, width, height: int, draw: proc(cr: Cairo) {.closure.},
    drawWidth = width, drawHeight = height): bool =
  ## Draws a new buffer showing `width` x `height` logical pixels and commits
  ## it (synchronised with the current manage or render sequence). `draw`
  ## works in `drawWidth` x `drawHeight` logical units, scaled to the buffer.
  ## False when nothing was committed:
  ##  * the buffer could not be allocated (logged); the caller tries again on
  ##    its next flush, no manage sequence is requested;
  ##  * both buffers are still held by the compositor; the pool calls
  ##    `onRelease` (asking for a new manage sequence) once one is released.
  if not s.pool.resize(s.scaled.physical(width), s.scaled.physical(height)):
    return false
  let index = s.pool.acquire()
  if index == -1:
    return false
  let
    surface = surfaceForBuffer(
      s.pool.data(index), s.pool.width, s.pool.height, drawWidth, drawHeight
    )
    cr = cairo_create(surface)
  draw(cr)
  cairo_destroy(cr)
  cairo_surface_flush(surface)
  cairo_surface_destroy(surface)
  s.scaled.prepare(width, height)
  river_shell_surface_v1_sync_next_commit(s.shell)
  s.pool.present(index, s.scaled.surface)
  true

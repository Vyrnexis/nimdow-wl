import std/times
import client

## Smooth movement in the scrolling layout. The layout sets where a client
## belongs (`client.area`); this gives where it is drawn on the way there.

const FrameMs* = 7
  ## Time between two steps of a movement.

proc glide*(client: Client, now: MonoTime, durationMs: int): bool =
  ## Updates `client.drawn` for this frame. All clients of a frame have to get
  ## the same `now`, so that they move as one. Returns if it is still moving.
  let target = (x: client.x, y: client.y)
  if not client.wasDrawn or durationMs <= 0:
    # (A window that was not shown appears in place.)
    client.drawn = target
    client.glideTo = target
    client.wasDrawn = true
    return false
  if client.glideTo != target:
    client.glideFrom = client.drawn
    client.glideTo = target
    client.glideStart = now
  if client.drawn == target:
    return false
  let elapsed = (now - client.glideStart).inMicroseconds.float / (durationMs * 1000).float
  if elapsed >= 1:
    client.drawn = target
    return false
  # Fast first, slowing down towards the end.
  let left = (1 - elapsed) * (1 - elapsed) * (1 - elapsed)
  client.drawn = (
    target.x + int((client.glideFrom.x - target.x).float * left),
    target.y + int((client.glideFrom.y - target.y).float * left)
  )
  # Rounding can reach it a little early.
  client.drawn != target

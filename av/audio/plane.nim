from av/plane import Plane
from av/audio/frame import AudioFrame, countPlanes
export Plane

type AudioPlane* {.final.} = ref object of Plane

proc `=cinit`(self: AudioPlane, frame: AudioFrame, index: cint) =
  let nbPlanes = frame.countPlanes()
  if index < 0 or index >= nbPlanes:
    raise ValueError(&"plane index {index} out of range for {nbPlanes} planes")

method bufSize(self: AudioPlane): csize_t =
  # Only the first linesize is ever populated, but it applies to every plane.
  csize_t(self.frame.raw.linesize[0])

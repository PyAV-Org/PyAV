from av/buffer import Buffer
from av/frame import Frame
export Buffer, Frame

type Plane* {.noGcClear.} = ref object of Buffer
  ## Base class for audio and video planes.
  ##
  ## See also :class:`~av.audio.plane.AudioPlane` and :class:`~av.video.plane.VideoPlane`.
  frame*: Frame
    ## Kept through a GC pass: a buffer view released in the same pass
    ## still updates its export count.
  index*: cint

proc `=cinit`(self: Plane, frame: Frame, index: cint) =
  # extended_data is data (8 pointers) unless planar audio has more channels.
  let nbPlanes: cint = (if frame.raw.extended_data == addr frame.raw.data[0]: 8 else: frame.raw.ch_layout.nb_channels)
  if index < 0 or index >= nbPlanes:
    raise ValueError(&"plane index {index} out of range for {nbPlanes} planes")

  self.frame = frame
  self.index = index

proc `=repr`(self: Plane): PyStr =
  &"<av.{self.className} {self.buffer_size} bytes; buffer_ptr=0x{self.buffer_ptr:x}; at 0x{builtins.id(self):x}>"

method bufExported(self: Plane, delta: cint) =
  self.frame.exports += delta   # the frame's data must stay put meanwhile

method bufPtr(self: Plane): pointer =
  self.frame.raw.extended_data[self.index]

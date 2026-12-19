import libav as lib
from av/frame import Frame
from av/sidedata/sidedata import SideData
from libc/stdint import uintptr_t
export Frame, SideData

type MotionVectors* {.final.} = ref object of SideData

proc count(self: MotionVectors): Py_ssize_t =
  self.raw.size div sizeof(lib.AVMotionVector)

proc `=repr`(self: MotionVectors): PyStr =
  &"<av.sidedata.MotionVectors {self.raw.size} bytes of {len(self)} vectors at 0x{cast[uintptr_t](self.raw.data):0x}>"

proc len(self: MotionVectors): int =
  self.count()

proc `[]`(self: MotionVectors, index: Py_ssize_t): MotionVector =
  var index = index
  if index < 0:
    index += self.count()
  if index < 0 or index >= self.count():
    raise IndexError(index)

  result = new(MotionVector)
  result.parent = self
  result.raw = cast[ptr lib.AVMotionVector](self.raw.data) + index

iterator items(self: MotionVectors): PyObject =
  ## Iterate over all motion vectors.
  for i in 0 ..< self.count():
    yield self[i]

proc to_ndarray(self: MotionVectors): PyObject {.def.} =
  ## Convert motion vectors to a NumPy structured array.
  ##
  ## Returns a NumPy array with fields corresponding to the AVMotionVector structure.
  import py/numpy as np
  np.frombuffer(self, dtype = np.dtype([("source", "int32"), ("w", "uint8"), ("h", "uint8"), ("src_x", "int16"), ("src_y", "int16"), ("dst_x", "int16"), ("dst_y", "int16"), ("flags", "uint64"), ("motion_x", "int32"), ("motion_y", "int32"), ("motion_scale", "uint16")], align = true))

type MotionVector* {.final.} = ref object of RootObj
  ## Represents a single motion vector from video frame data.
  ##
  ## Motion vectors describe the motion of a block of pixels between frames.
  parent: MotionVectors
  raw {.exportc: "ptr".}: ptr lib.AVMotionVector

proc `=cinit`(self: MotionVector, args: varargs[PyObject], kwargs: PyKwargs) =
  raise RuntimeError("cannot manually instantiate MotionVector")

proc `=repr`(self: MotionVector): PyStr =
  &"<av.sidedata.MotionVector {self.w}x{self.h} from ({self.src_x},{self.src_y}) to ({self.dst_x},{self.dst_y})>"

proc source(self: MotionVector): int32 {.def, property.} =
  ## Where the macroblock comes from: negative for the past, positive for
  ## the future.
  ##
  ## Wraps :ffmpeg:`AVMotionVector.source`.
  self.raw.source

proc w(self: MotionVector): uint8 {.def, property.} =
  ## Width of the block, in pixels.
  self.raw.w

proc h(self: MotionVector): uint8 {.def, property.} =
  ## Height of the block, in pixels.
  self.raw.h

proc src_x(self: MotionVector): int16 {.def, property.} =
  ## Absolute source X position; may be outside the frame area.
  self.raw.src_x

proc src_y(self: MotionVector): int16 {.def, property.} =
  ## Absolute source Y position; may be outside the frame area.
  self.raw.src_y

proc dst_x(self: MotionVector): int16 {.def, property.} =
  ## Absolute destination X position; may be outside the frame area.
  self.raw.dst_x

proc dst_y(self: MotionVector): int16 {.def, property.} =
  ## Absolute destination Y position; may be outside the frame area.
  self.raw.dst_y

proc motion_x(self: MotionVector): int32 {.def, property.} =
  ## The motion vector's X component, such that
  ## ``src_x = dst_x + motion_x / motion_scale``.
  self.raw.motion_x

proc motion_y(self: MotionVector): int32 {.def, property.} =
  ## The motion vector's Y component, such that
  ## ``src_y = dst_y + motion_y / motion_scale``.
  self.raw.motion_y

proc motion_scale(self: MotionVector): uint16 {.def, property.} =
  ## The divisor for :attr:`motion_x` and :attr:`motion_y`.
  self.raw.motion_scale

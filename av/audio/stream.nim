from av/packet import Packet
from av/codec/context import CodecContext
from av/stream import Stream, assertHasCodecContext, assertOpen, isOpen
from av/audio/frame import AudioFrame
import py/warnings
import libav as lib
export Packet, Stream, AudioFrame

proc warnPassthrough(name: PyObject) {.inline.} =
  warnings.warn(&"AudioStream.{name} is deprecated; use AudioStream.cctx.{name} instead", DeprecationWarning, stacklevel = 1)

# Cython functions have no frames, so 1 is the caller.
type AudioStream* {.final.} = ref object of Stream

proc `=repr`(self: AudioStream): PyStr =
  if not self.isOpen():
    return &"<av.{self.className} (container closed) at 0x{builtins.id(self):x}>"
  if self.cctx == nil:
    return &"<av.AudioStream #{self.index} audio/<nocodec> at 0x{builtins.id(self):x}>"
  let cc = self.cctx
  let form = (if cc.format: cc.format.name else: nil)
  &"<av.AudioStream #{self.index} {self.name} at {self.rate}Hz, {cc.layout.name}, {form} at 0x{builtins.id(self):x}>"

proc `=getattr`(self: AudioStream, name: PyObject): PyObject {.def.} =
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute '{name}'")

  getattr(self.cctx, name)

proc format(self: AudioStream): PyObject {.def, property.} =
  ## The audio sample format of the codec context.
  ##
  ## .. deprecated:: 19.1
  ##     Use ``stream.cctx.format`` instead.
  ##
  ## :type: AudioFormat | None
  warnPassthrough("format")
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute 'format'")

  self.cctx.format

proc `format=`(self: AudioStream, value: PyObject) {.def.} =
  warnPassthrough("format")
  if self.cctx != nil:
    self.cctx.format = value

proc layout(self: AudioStream): PyObject {.def, property.} =
  ## The audio channel layout of the codec context.
  ##
  ## .. deprecated:: 19.1
  ##     Use ``stream.cctx.layout`` instead.
  ##
  ## :type: AudioLayout
  warnPassthrough("layout")
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute 'layout'")

  self.cctx.layout

proc `layout=`(self: AudioStream, value: PyObject) {.def.} =
  warnPassthrough("layout")
  if self.cctx != nil:
    self.cctx.layout = value

method encode(self: AudioStream, frame: OrNone[AudioFrame] = nil): PyListOf[Packet] {.cpdef.} =
  ## Encode an :class:`.AudioFrame` and return a list of :class:`.Packet`.
  ##
  ## After the last frame, call :meth:`drain` (or pass ``None``) for the
  ## packets the encoder is still holding.
  ##
  ## :rtype: list[Packet]
  ##
  ## .. seealso:: This is mostly a passthrough to :meth:`.CodecContext.encode`.
  self.assertOpen()
  self.assertHasCodecContext(lib.AVERROR_ENCODER_NOT_FOUND)
  result = self.cctx.encode(frame)
  for packet in result:
    packet.itsStream = self
    packet.raw.stream_index = self.raw.index

proc drain(self: AudioStream): PyListOf[Packet] {.def.} =
  ## Finish encoding and return the packets the encoder is still holding.
  ##
  ## Call it once, after the last frame, then mux what it returns. The same
  ## as ``encode(None)``.
  ##
  ## :rtype: list[Packet]
  self.encode(nil)

iterator encode_lazy(self: AudioStream, frame: OrNone[AudioFrame] = nil): Packet {.def.} =
  ## Encode an :class:`.AudioFrame` and yield each :class:`.Packet` as it is produced.
  ##
  ## .. seealso:: This is mostly a passthrough to :meth:`.CodecContext.encode_lazy`.
  self.assertOpen()
  self.assertHasCodecContext(lib.AVERROR_ENCODER_NOT_FOUND)
  for packet in self.cctx.encode_lazy(frame):
    packet.raw.stream_index = self.index   # checks it is still open
    packet.itsStream = self
    yield packet

method decode(self: AudioStream, packet: OrNone[Packet] = nil): PyList {.cpdef.} =
  ## Decode a :class:`.Packet` and return a list of :class:`.AudioFrame`.
  ##
  ## :rtype: list[AudioFrame]
  ##
  ## .. seealso:: This is a passthrough to :meth:`.CodecContext.decode`.
  self.assertHasCodecContext()
  self.cctx.decode(packet)

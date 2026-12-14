from av/packet import Packet
from av/stream import Stream, assertHasCodecContext, warnPassthrough
export Packet, Stream

type SubtitleStream* {.final.} = ref object of Stream

proc `=getattr`(self: SubtitleStream, name: PyObject): PyObject {.def.} =
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute '{name}'")

  result = getattr(self.cctx, name)
  self.warnPassthrough(name)

method decode(self: SubtitleStream, packet: OrNone[Packet] = nil): PyList {.cpdef.} =
  ## Decode a :class:`.Packet` and returns a subtitle object.
  ##
  ## :rtype: list[AssSubtitle] | list[BitmapSubtitle]
  ##
  ## .. seealso:: This is a passthrough to :meth:`.CodecContext.decode`.
  self.assertHasCodecContext()
  self.cctx.decode(packet)

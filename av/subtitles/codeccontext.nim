from av/codec/context import CodecContext
from av/packet import Packet, needsPadding, refPadded
import libav as lib
from av/buffer import ByteSource, bytesource
from av/error import err_check
from av/subtitles/subtitle import SubtitleProxy, SubtitleSet
from cpython/bytes import PyBytes_FromStringAndSize
from libc/string import memcpy, memset
export CodecContext, Packet

type SubtitleCodecContext* {.final.} = ref object of CodecContext
  subtitle_header_set: bool

proc subtitle_header(self: SubtitleCodecContext): OrNone[PyBytes] {.def, property.} =
  ## Get the subtitle header data (ASS/SSA format for text subtitles).
  if self.raw.subtitle_header == nil or self.raw.subtitle_header_size <= 0: nil
  else: PyBytes_FromStringAndSize(cast[ptr cchar](self.raw.subtitle_header), self.raw.subtitle_header_size)

proc `subtitle_header=`(self: SubtitleCodecContext, data: OrNone[PyBytes]) {.def.} =
  ## Set the subtitle header data.
  var source: ByteSource
  if data == nil:
    lib.av_freep(addr self.raw.subtitle_header)
    self.raw.subtitle_header_size = 0
  else:
    source = bytesource(data)
    # Realloc into a temporary so a failure keeps the old buffer and size.
    let buf = cast[ptr cuchar](lib.av_realloc(self.raw.subtitle_header, source.length + lib.AV_INPUT_BUFFER_PADDING_SIZE))
    if buf == nil:
      raise MemoryError("Cannot allocate subtitle_header")

    memcpy(buf, source.raw, source.length)
    # FFmpeg requires zeroed padding: bitstream readers read into it, and it
    # NUL-terminates text such as an ASS header.
    memset(buf + source.length, 0, lib.AV_INPUT_BUFFER_PADDING_SIZE)
    self.raw.subtitle_header = buf
    self.raw.subtitle_header_size = cast[cint](source.length)
  self.subtitle_header_set = true

proc `=destroy`(self: SubtitleCodecContext) =
  if self.raw != nil and self.subtitle_header_set:
    lib.av_freep(addr self.raw.subtitle_header)

proc encode_subtitle(self: SubtitleCodecContext, subtitle: SubtitleSet): Packet {.def.} =
  ## Encode a SubtitleSet into a Packet.
  ##
  ## Args:
  ##     subtitle: The SubtitleSet to encode
  ##
  ## Returns:
  ##     A Packet containing the encoded subtitle data
  if self.raw.codec == nil:
    raise ValueError("Cannot encode with unknown codec")
  # avcodec_encode_subtitle() calls a decoder's callback as if it were an
  # encoder's.
  if not self.is_encoder:
    raise ValueError("Cannot encode with a decoder")

  self.open(strict = false)
  let buf = cast[ptr cuchar](lib.av_malloc(1024 * 1024))
  if buf == nil:
    raise MemoryError()

  let ret = lib.avcodec_encode_subtitle(self.raw, buf, 1024 * 1024, addr subtitle.proxy.struct)
  if ret < 0:
    lib.av_free(buf)
    err_check(ret, "avcodec_encode_subtitle()")
  result = Packet(ret)
  memcpy(result.raw.data, buf, csize_t(ret))
  lib.av_free(buf)
  result.raw.pts = subtitle.proxy.struct.pts
  result.raw.dts = subtitle.proxy.struct.pts
  result.raw.duration = int64(subtitle.proxy.struct.end_display_time - subtitle.proxy.struct.start_display_time)

proc decodeSubtitlePacket*(self: SubtitleCodecContext, packet: OrNone[Packet]): PyList =
  ## Decode a subtitle packet, returning a list of :class:`.Subtitle` objects
  ## if a subtitle was decoded, or an empty list otherwise.
  if self.raw.codec == nil:
    raise ValueError("cannot decode unknown codec")

  self.open(strict = false)
  if packet != nil:
    var subtitle: OrNone[SubtitleSet] = decodeOne(self.raw, packet)
    return (if subtitle != nil: PyList(subtitle) else: [])
  # Drain: send empty packets until the decoder stops returning subtitles,
  # as avcodec_decode_subtitle2() documents.
  let drain_packet = Packet()
  var subtitles: PyList = []
  while (var subtitle = decodeOne(self.raw, drain_packet); subtitle != nil):
    subtitles.extend(subtitle)
  subtitles

proc decodeOne(ctx: ptr lib.AVCodecContext, packet: Packet): OrNone[SubtitleSet] =
  var proxy: SubtitleProxy = SubtitleProxy()
  var gotFrame: cint = 0
  var sent: ptr lib.AVPacket = packet.raw
  var padded: ptr lib.AVPacket = nil
  if packet.needsPadding:
    # The decoder may read past the data's end; give it padded data.
    padded = lib.av_packet_alloc()
    if padded == nil:
      raise MemoryError("Could not allocate packet")
    let res = packet.refPadded(padded)
    if res < 0:
      lib.av_packet_free(addr padded)
      err_check(res)
    sent = padded
  let ret = lib.avcodec_decode_subtitle2(ctx, addr proxy.struct, addr gotFrame, sent)
  lib.av_packet_free(addr padded)
  err_check(ret)
  if gotFrame == 0: nil else: SubtitleSet(proxy)

method decode2(self: SubtitleCodecContext, packet: Packet): OrNone[SubtitleSet] {.cpdef.} =
  ## Returns SubtitleSet if you really need it.
  if self.raw.codec == nil:
    raise ValueError("cannot decode unknown codec")

  self.open(strict = false)
  decodeOne(self.raw, packet)

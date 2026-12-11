from av/packet import Packet
from av/codec/context import CodecContext
from av/stream import Stream, assertHasCodecContext, assertOpen, isOpen
from av/video/frame import VideoFrame
import py/warnings
import libav as lib
from av/rational import from_avrational, AVRational
from libc/string import memcpy
export Packet, Stream, VideoFrame

proc warnPassthrough(name: PyObject) {.inline.} =
  warnings.warn(&"VideoStream.{name} is deprecated; use VideoStream.cctx.{name} instead", DeprecationWarning, stacklevel = 1)

# Cython functions have no frames, so 1 is the caller.
type VideoStream* {.final.} = ref object of Stream
  displayMatrix: array[9, int32]
  hasDisplayMatrix: uint8

proc `=repr`(self: VideoStream): PyStr =
  if not self.isOpen():
    return &"<av.{self.className} (container closed) at 0x{builtins.id(self):x}>"
  if self.cctx == nil:
    return &"<av.VideoStream #{self.index} video/<nocodec> at 0x{builtins.id(self):x}>"
  let fmt = self.cctx.format
  &"<av.VideoStream #{self.index} {self.name}, {(if fmt: fmt.name else: nil)} {self.cctx.width}x{self.cctx.height} at 0x{builtins.id(self):x}>"

proc `=getattr`(self: VideoStream, name: PyObject): PyObject {.def.} =
  if name in ("framerate", "rate"):
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute '{name}'")

  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute '{name}'")

  getattr(self.cctx, name)

proc format(self: VideoStream): PyObject {.def, property.} =
  ## The video format of the codec context.
  ##
  ## .. deprecated:: 19.1
  ##     Use ``stream.cctx.format`` instead.
  ##
  ## :type: VideoFormat | None
  warnPassthrough("format")
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute 'format'")

  self.cctx.format

proc `format=`(self: VideoStream, value: PyObject) {.def.} =
  warnPassthrough("format")
  if self.cctx != nil:
    self.cctx.format = value

proc thread_count(self: VideoStream): PyObject {.def, property.} =
  ## The number of threads the codec context uses.
  ##
  ## .. deprecated:: 19.1
  ##     Use ``stream.cctx.thread_count`` instead.
  ##
  ## :type: int
  warnPassthrough("thread_count")
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute 'thread_count'")

  self.cctx.thread_count

proc `thread_count=`(self: VideoStream, value: PyObject) {.def.} =
  warnPassthrough("thread_count")
  if self.cctx != nil:
    self.cctx.thread_count = value

proc thread_type(self: VideoStream): PyObject {.def, property.} =
  ## The threading type of the codec context.
  ##
  ## .. deprecated:: 19.1
  ##     Use ``stream.cctx.thread_type`` instead.
  ##
  ## :type: ThreadType
  warnPassthrough("thread_type")
  if self.cctx == nil:
    raise AttributeError(&"'{builtins.type(self).`=name`}' object has no attribute 'thread_type'")

  self.cctx.thread_type

proc `thread_type=`(self: VideoStream, value: PyObject) {.def.} =
  warnPassthrough("thread_type")
  if self.cctx != nil:
    self.cctx.thread_type = value

method encode(self: VideoStream, frame: OrNone[VideoFrame] = nil): PyListOf[Packet] {.cpdef.} =
  ## Encode an :class:`.VideoFrame` and return a list of :class:`.Packet`.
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

proc drain(self: VideoStream): PyListOf[Packet] {.def.} =
  ## Finish encoding and return the packets the encoder is still holding.
  ##
  ## Call it once, after the last frame, then mux what it returns. The same
  ## as ``encode(None)``.
  ##
  ## :rtype: list[Packet]
  self.encode(nil)

iterator encode_lazy(self: VideoStream, frame: OrNone[VideoFrame] = nil): Packet {.def.} =
  ## Encode an :class:`.VideoFrame` and yield each :class:`.Packet` as it is produced.
  ##
  ## .. seealso:: This is mostly a passthrough to :meth:`.CodecContext.encode_lazy`.
  self.assertOpen()
  self.assertHasCodecContext(lib.AVERROR_ENCODER_NOT_FOUND)
  for packet in self.cctx.encode_lazy(frame):
    packet.raw.stream_index = self.index   # checks it is still open
    packet.itsStream = self
    yield packet

method decode(self: VideoStream, packet: OrNone[Packet] = nil): PyList {.cpdef.} =
  ## Decode a :class:`.Packet` and return a list of :class:`.VideoFrame`.
  ##
  ## :rtype: list[VideoFrame]
  ##
  ## .. seealso:: This is a passthrough to :meth:`.CodecContext.decode`.
  self.assertHasCodecContext()
  self.cctx.decode(packet)

method finalizeForOutput(self: VideoStream) =
  Stream.finalizeForOutput(self)
  if self.cctx != nil:
    self.raw.avg_frame_rate = self.cctx.raw.framerate
  # avcodec_parameters_from_context() overwrites codecpar.coded_side_data,
  # so inject the display matrix after it, before avformat_write_header().
  if self.cctx != nil and self.hasDisplayMatrix != 0:
    self.applyDisplayMatrix()

proc applyDisplayMatrix(self: VideoStream) =
  # Write _display_matrix (9 int32, native-endian) as
  # AV_PKT_DATA_DISPLAYMATRIX coded side data. Only called at mux time
  # when _has_display_matrix is set.
  let n: csize_t = 9 * sizeof(int32)
  let sd: ptr lib.AVPacketSideData = lib.av_packet_side_data_new(addr self.raw.codecpar.coded_side_data, addr self.raw.codecpar.nb_coded_side_data, lib.AV_PKT_DATA_DISPLAYMATRIX, n, 0)
  if sd == nil:
    raise MemoryError("could not allocate display matrix side data")

  memcpy(sd.data, self.displayMatrix, n)

proc set_display_matrix(self: VideoStream, matrix: PyObject) {.def.} =
  ## Set the display matrix written to the container as coded side data.
  ##
  ## ``matrix`` is a sequence of 9 integers in FFmpeg's ``AV_PKT_DATA_DISPLAYMATRIX``
  ## layout, or ``None`` to clear. Must be called before the first frame is
  ## encoded. See :meth:`set_display_rotation` for a higher-level helper.
  if matrix == nil:
    self.hasDisplayMatrix = false
    return
  let vals = [for v in matrix: PyInt(v)]
  if len(vals) != 9:
    raise ValueError("display matrix must have exactly 9 elements")

  for i in 0 ..< 9:
    self.displayMatrix[i] = vals[i]
  self.hasDisplayMatrix = true

proc set_display_rotation(self: VideoStream, degrees: PyObject, hflip, vflip: PyObject = false) {.def.} =
  ## Set the container display matrix from a rotation and optional flips.
  ##
  ## ``degrees`` is a counter-clockwise rotation (matching the value read back
  ## from :attr:`VideoFrame.rotation`); ``hflip`` / ``vflip`` mirror after it.
  ## Together these express all eight EXIF orientations. Must be called before
  ## the first frame is encoded.
  # av_display_rotation_set() takes a clockwise angle; negate so our public
  # `degrees` is counter-clockwise, matching VideoFrame.rotation on read.
  lib.av_display_rotation_set(self.displayMatrix, -PyFloat(degrees))
  lib.av_display_matrix_flip(self.displayMatrix, PyBool(hflip), PyBool(vflip))
  self.hasDisplayMatrix = true

proc average_rate(self: VideoStream): AVRational {.def, property.} =
  ## The average frame rate of this video stream.
  ##
  ## This is calculated when the file is opened by looking at the first
  ## few frames and averaging their rate.
  self.assertOpen()
  from_avrational(self.raw.avg_frame_rate)

proc base_rate(self: VideoStream): AVRational {.def, property.} =
  ## The base frame rate of this stream.
  ##
  ## This is calculated as the lowest framerate at which the timestamps of
  ## frames can be represented accurately. See :ffmpeg:`AVStream.r_frame_rate`
  ## for more.
  self.assertOpen()
  from_avrational(self.raw.r_frame_rate)

proc guessed_rate(self: VideoStream): AVRational {.def, property.} =
  ## The guessed frame rate of this stream.
  ##
  ## This is a wrapper around :ffmpeg:`av_guess_frame_rate`, and uses multiple
  ## heuristics to decide what is "the" frame rate.
  self.assertOpen()
  let val: lib.AVRational = lib.av_guess_frame_rate(nil, self.raw, nil)
  from_avrational(val)

proc codec_rate(self: VideoStream): AVRational {.def, property.} =
  ## The frame rate stored in the codec bitstream, such as H.264 VUI
  ## timing info.
  ##
  ## Is falsy if the bitstream does not say.
  ##
  ## Wraps :ffmpeg:`AVCodecParameters.framerate`.
  self.assertOpen()
  from_avrational(self.raw.codecpar.framerate)

proc video_delay(self: VideoStream): cint {.def, property.} =
  ## The number of frames the decoder holds back before output, due to
  ## frame reordering.
  ##
  ## Wraps :ffmpeg:`AVCodecParameters.video_delay`.
  self.assertOpen()
  self.raw.codecpar.video_delay

proc sample_aspect_ratio(self: VideoStream): AVRational {.def, property.} =
  ## The guessed sample aspect ratio (SAR) of this stream.
  ##
  ## This is a wrapper around :ffmpeg:`av_guess_sample_aspect_ratio`, and uses multiple
  ## heuristics to decide what is "the" sample aspect ratio.
  self.assertOpen()
  let sar: lib.AVRational = lib.av_guess_sample_aspect_ratio(self.container.raw, self.raw, nil)
  from_avrational(sar)

proc display_aspect_ratio(self: VideoStream): AVRational {.def, property.} =
  ## The guessed display aspect ratio (DAR) of this stream.
  ##
  ## This is calculated from :meth:`.VideoStream.guessed_sample_aspect_ratio`.
  var dar: lib.AVRational
  discard lib.av_reduce(addr dar.num, addr dar.den, self.cctx.format.width * self.sample_aspect_ratio.num, self.cctx.format.height * self.sample_aspect_ratio.den, 1024 * 1024)
  from_avrational(dar)

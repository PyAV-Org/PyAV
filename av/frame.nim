import libav as lib
from av/packet import Packet
from py/`enum` import IntFlag
from av/error import err_check
from av/opaque import opaque_container, add, get
from av/rational import AVRational, from_avrational
from av/utils import avdict_to_dict, to_avrational
from py/av/sidedata/sidedata import SideDataContainer
export Packet

type DecodeError {.pyclass.} = ref object of IntFlag
  invalid_bitstream = lib.FF_DECODE_ERROR_INVALID_BITSTREAM
  missing_reference = lib.FF_DECODE_ERROR_MISSING_REFERENCE
  concealment_active = lib.FF_DECODE_ERROR_CONCEALMENT_ACTIVE
  decode_slices = lib.FF_DECODE_ERROR_DECODE_SLICES

type Frame* = ref object of RootObj
  ## Base class for audio and video frames.
  ##
  ## See also :class:`~av.audio.frame.AudioFrame` and :class:`~av.video.frame.VideoFrame`.
  raw*: ptr lib.AVFrame
  exports*: cint   ## buffer views of its planes, which pin its data
  readonly*: bool

proc `=cinit`(self: Frame) =
  self.raw = lib.av_frame_alloc()

proc `=destroy`(self: Frame) =
  lib.av_frame_free(addr self.raw)

proc `=repr`(self: Frame): PyStr =
  &"<av.{self.className} pts={self.pts} at 0x{builtins.id(self):x}>"

proc copyInternalAttributes*(self, source: Frame, data_layout: bool = true) =
  # Mimic another frame
  discard lib.av_frame_copy_props(self.raw, source.raw)
  if data_layout:
    # TODO: Assert we don't have any data yet.
    self.raw.format = source.raw.format
    self.raw.width = source.raw.width
    self.raw.height = source.raw.height
    err_check(lib.av_channel_layout_copy(addr self.raw.ch_layout, addr source.raw.ch_layout))

method initUserAttributes(self: Frame) =
  discard  # Dummy to match the API of the others.

proc rebaseTime*(self: Frame, dst: lib.AVRational) =
  if dst.num == 0:
    raise ValueError("Cannot rebase to zero time.")

  if self.raw.time_base.num == 0:
    self.raw.time_base = dst
    return
  if self.raw.time_base.num == dst.num and self.raw.time_base.den == dst.den:
    return
  if self.raw.pts != lib.AV_NOPTS_VALUE:
    self.raw.pts = lib.av_rescale_q(self.raw.pts, self.raw.time_base, dst)
  if self.raw.duration != 0:
    self.raw.duration = lib.av_rescale_q(self.raw.duration, self.raw.time_base, dst)
  self.raw.time_base = dst

proc dts(self: Frame): OrNone[PyInt] {.def, property.} =
  ## The decoding timestamp copied from the :class:`~av.packet.Packet` that triggered returning this frame in :attr:`time_base` units.
  ##
  ## (if frame threading isn't used) This is also the Presentation time of this frame calculated from only :attr:`.Packet.dts` values without pts values.
  if self.raw.pkt_dts == lib.AV_NOPTS_VALUE: nil else: self.raw.pkt_dts

proc `dts=`(self: Frame, value: PyObject) {.def.} =
  if value == nil: self.raw.pkt_dts = lib.AV_NOPTS_VALUE
  else: self.raw.pkt_dts = value

proc pts(self: Frame): OrNone[PyInt] {.def, property.} =
  ## The presentation timestamp in :attr:`time_base` units for this frame.
  ##
  ## This is the time at which the frame should be shown to the user.
  if self.raw.pts == lib.AV_NOPTS_VALUE: nil else: self.raw.pts

proc `pts=`(self: Frame, value: PyObject) {.def.} =
  if value == nil: self.raw.pts = lib.AV_NOPTS_VALUE
  else: self.raw.pts = value

proc best_effort_timestamp(self: Frame): OrNone[PyInt] {.def, property.} =
  ## The presentation timestamp estimated by the decoder, in :attr:`time_base` units.
  ##
  ## This is the timestamp FFmpeg's own tools use. It is :attr:`pts`, unless the
  ## PTS values have been missing or out of order more often than the DTS
  ## values, in which case it is :attr:`dts`. Prefer it over :attr:`pts` for
  ## inputs that store only DTS, such as AVI, whose generated PTS can go
  ## backwards when the video has B-frames.
  if self.raw.best_effort_timestamp == lib.AV_NOPTS_VALUE: nil
  else: self.raw.best_effort_timestamp

proc duration(self: Frame): int64 {.def, property.} =
  ## The duration of the frame in :attr:`time_base` units
  self.raw.duration

proc `duration=`(self: Frame, value: PyObject) {.def.} =
  self.raw.duration = value

proc time(self: Frame): OrNone[PyFloat] {.def, property.} =
  ## The presentation time in seconds for this frame.
  ##
  ## This is the time at which the frame should be shown to the user.
  if self.raw.pts == lib.AV_NOPTS_VALUE: nil
  elif self.raw.time_base.den == 0: NaN   # no time base
  else: PyFloat(self.raw.pts) * self.raw.time_base.num / self.raw.time_base.den

proc time_base(self: Frame): AVRational {.def, property.} =
  ## The unit of time (in fractional seconds) in which timestamps are expressed.
  ##
  ## ``AVRational(0, 1)`` if unset.
  if self.raw.time_base.num == 0: AVRational(0, 1)
  else: from_avrational(self.raw.time_base)

proc `time_base=`(self: Frame, value: PyObject) {.def.} =
  to_avrational(value, self.raw.time_base)

proc is_corrupt(self: Frame): bool {.def, property.} =
  ## Is this frame corrupt?
  self.raw.decode_error_flags != 0 or PyBool(self.raw.flags and lib.AV_FRAME_FLAG_CORRUPT)

proc decode_error_flags(self: Frame): DecodeError {.def, property.} =
  ## What went wrong while decoding this frame, if anything.
  ##
  ## The decoder still produced the frame, but it may contain artifacts.
  ## Empty for frames that decoded cleanly.
  ##
  ## Wraps :ffmpeg:`AVFrame.decode_error_flags`.
  DecodeError(self.raw.decode_error_flags)

proc key_frame(self: Frame): PyBool {.def, property.} =
  ## Is this frame a key frame?
  ##
  ## Reads the ``AV_FRAME_FLAG_KEY`` bit of :ffmpeg:`AVFrame.flags`. FFmpeg
  ## removed the ``AVFrame.key_frame`` field this used to wrap.
  PyBool(self.raw.flags and lib.AV_FRAME_FLAG_KEY)

proc `key_frame=`(self: Frame, v: PyObject) {.def.} =
  # PyAV makes no guarantees this does anything.
  if v:
    self.raw.flags = self.raw.flags or lib.AV_FRAME_FLAG_KEY
  else:
    self.raw.flags = self.raw.flags and not lib.AV_FRAME_FLAG_KEY

proc side_data(self: Frame): SideDataContainer {.def, property.} =
  ## A mapping of this frame's side data, keyed by :class:`Type` (its name,
  ## or an integer index or slice also work).
  SideDataContainer(self)

proc metadata(self: Frame): PyDict {.def, property.} =
  ## Metadata attached to the frame by FFmpeg.
  avdict_to_dict(self.raw.metadata)

proc make_writable(self: Frame) {.def.} =
  ## Ensures that the frame data is writable. Copy the data to new buffer if it is not.
  ## This is a wrapper around :ffmpeg:`av_frame_make_writable`.
  if self.exports > 0 and lib.av_frame_is_writable(self.raw) == 0:
    # Copying would move the data out from under those views.
    raise BufferError("the frame's planes have buffer views (e.g. NumPy arrays); release them first")
  let copied = lib.av_frame_is_writable(self.raw) == 0
  err_check(lib.av_frame_make_writable(self.raw))
  if copied:
    self.readonly = false   # the data is now the frame's own

proc copy_props_from(self: Frame, source: Frame, side_data: bool = true) {.def.} =
  ## Copy the properties of ``source`` onto this frame, leaving this frame's
  ## data, format, and dimensions (or samples and layout) as they are.
  ##
  ## The timestamps and time base, color properties, picture type, flags,
  ## crop, sample aspect ratio, sample rate, :attr:`opaque`, and
  ## :attr:`metadata` are copied. This frame's metadata is replaced.
  ##
  ## :param Frame source: The frame to copy from.
  ## :param bool side_data: Replace this frame's :attr:`side_data` with a
  ##     copy of the source's. When false, this frame keeps its own side
  ##     data, e.g. to drop HDR metadata after tone mapping.
  ##
  ## This is a wrapper around :ffmpeg:`av_frame_copy_props`.
  if self.raw == source.raw:
    return
  var kept: ptr ptr lib.AVFrameSideData = nil
  var keptCount: cint = 0
  if side_data:
    lib.av_frame_side_data_free(addr self.raw.side_data, addr self.raw.nb_side_data)
  else:
    # FFmpeg copies the source's; set this frame's aside until it has.
    kept = self.raw.side_data
    keptCount = self.raw.nb_side_data
    self.raw.side_data = nil
    self.raw.nb_side_data = 0
  lib.av_dict_free(addr self.raw.metadata)
  let res = lib.av_frame_copy_props(self.raw, source.raw)
  if not side_data:
    lib.av_frame_side_data_free(addr self.raw.side_data, addr self.raw.nb_side_data)
    self.raw.side_data = kept
    self.raw.nb_side_data = keptCount
  err_check(res)

proc opaque(self: Frame): PyObject {.def, property.} =
  ## Arbitrary user data attached to this frame, or ``None``.
  ##
  ## Carried through encoding and decoding when
  ## :attr:`CodecContext.copy_opaque` is set.
  if self.raw.opaque_ref isnot nil:
    opaque_container.get(cast[ptr cchar](self.raw.opaque_ref.data))
  else:
    nil

proc `opaque=`(self: Frame, v: PyObject) {.def.} =
  lib.av_buffer_unref(addr self.raw.opaque_ref)
  if v != nil:
    self.raw.opaque_ref = opaque_container.add(v)

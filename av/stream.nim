import libav as lib
from av/codec/context import CodecContext
from av/container/core import Container
from av/frame import Frame
from av/packet import Packet
from py/`enum` import IntEnum, IntFlag
from av/error import err_check
from av/index import wrap_index_entries, IndexEntries
from av/rational import from_avrational, AVRational
from av/utils import avdict_to_dict, to_avrational
import py/warnings
export CodecContext, Container, Frame, Packet

type Disposition {.pyclass.} = ref object of IntFlag
  default = 1 shl 0
  dub = 1 shl 1
  original = 1 shl 2
  comment = 1 shl 3
  lyrics = 1 shl 4
  karaoke = 1 shl 5
  forced = 1 shl 6
  hearing_impaired = 1 shl 7
  visual_impaired = 1 shl 8
  clean_effects = 1 shl 9
  attached_pic = 1 shl 10
  timed_thumbnails = 1 shl 11
  non_diegetic = 1 shl 12
  captions = 1 shl 16
  descriptions = 1 shl 17
  metadata = 1 shl 18
  dependent = 1 shl 19
  still_image = 1 shl 20
  multilayer = 1 shl 21

type Discard {.pyclass.} = ref object of IntEnum
  none = lib.AVDISCARD_NONE
  default = lib.AVDISCARD_DEFAULT
  nonref = lib.AVDISCARD_NONREF
  bidir = lib.AVDISCARD_BIDIR
  nonintra = lib.AVDISCARD_NONINTRA
  nonkey = lib.AVDISCARD_NONKEY
  all = lib.AVDISCARD_ALL

var cinitBypassSentinel: PyObject = PyObject()
proc wrap_stream*(container: Container, c_stream: ptr lib.AVStream, codec_context: CodecContext): Stream =
  ## Build an av.Stream for an existing AVStream.
  ##
  ## The AVStream MUST be fully constructed and ready for use before this is called.
  # This better be the right one...
  assert container.raw.streams[c_stream.index] == c_stream
  from py/av/audio/stream import AudioStream
  from py/av/subtitles/stream import SubtitleStream
  from py/av/video/stream import VideoStream
  if c_stream.codecpar.codec_type == lib.AVMEDIA_TYPE_VIDEO:
    result = VideoStream.`=new`(VideoStream, cinitBypassSentinel)
  elif c_stream.codecpar.codec_type == lib.AVMEDIA_TYPE_AUDIO:
    result = AudioStream.`=new`(AudioStream, cinitBypassSentinel)
  elif c_stream.codecpar.codec_type == lib.AVMEDIA_TYPE_SUBTITLE:
    result = SubtitleStream.`=new`(SubtitleStream, cinitBypassSentinel)
  elif c_stream.codecpar.codec_type == lib.AVMEDIA_TYPE_ATTACHMENT:
    result = AttachmentStream.`=new`(AttachmentStream, cinitBypassSentinel)
  elif c_stream.codecpar.codec_type == lib.AVMEDIA_TYPE_DATA:
    result = DataStream.`=new`(DataStream, cinitBypassSentinel)
  else:
    result = Stream.`=new`(Stream, cinitBypassSentinel)
  result.container = container
  result.raw = c_stream
  result.cctx = codec_context
  result.metadata = avdict_to_dict(c_stream.metadata)

type Stream* = ref object of RootObj
  ## A single stream of audio, video or subtitles within a :class:`.Container`.
  ##
  ## ::
  ##
  ##     >>> fh = av.open(video_path)
  ##     >>> stream = fh.streams.video[0]
  ##     >>> stream
  ##     <av.VideoStream #0 h264, yuv420p 1280x720 at 0x...>
  ##
  ## This encapsulates a :class:`.CodecContext`, located at :attr:`Stream.cctx`.
  ##
  ## .. deprecated:: 19.1
  ##     Attributes missing on the stream are passed through to that context,
  ##     with a :class:`DeprecationWarning`: use ``stream.cctx.width``, not
  ##     ``stream.width``. A name that ``AVStream`` has a field for, such as
  ##     ``sample_aspect_ratio``, gives a :class:`FutureWarning` instead: it
  ##     will come to mean the stream's field.
  raw* {.exportc: "ptr".}: ptr lib.AVStream
  container* {.readonly.}: Container
  metadata* {.readonly.}: PyDict
  cctx* {.readonly.}: CodecContext

proc `=cinit`(self: Stream, name: PyObject) =
  if name is cinitBypassSentinel:
    return
  raise RuntimeError("cannot manually instantiate Stream")

proc isOpen*(self: Stream): bool {.raises: [].} =
  self.container != nil and self.container.raw != nil

proc assertOpen*(self: Stream) =
  if self.container == nil or self.container.raw == nil:
    raise AssertionError("Container is not open")

proc assertHasCodecContext*(self: Stream, err: cint = lib.AVERROR_DECODER_NOT_FOUND) =
  if self.cctx == nil:
    err_check(err)

proc encodeFrame*(self: Stream, frame: OrNone[Frame]): PyListOf[Packet] =
  self.assertOpen()
  self.assertHasCodecContext(lib.AVERROR_ENCODER_NOT_FOUND)
  result = self.cctx.encode(frame)
  for packet in result:
    packet.itsStream = self
    packet.raw.stream_index = self.raw.index

proc drain(self: Stream): PyListOf[Packet] {.def.} =
  ## Finish encoding and return the packets the encoder is still holding.
  ##
  ## Call it once, after the last frame, then mux what it returns. The same
  ## as ``encode(None)``.
  ##
  ## :rtype: list[Packet]
  self.encodeFrame(nil)

proc warnPassthrough*(self: Stream, name: PyObject) =
  # Cython functions have no frames, so 1 is the caller.
  let cls = builtins.type(self).`=name`
  if name in ("index", "id", "codecpar", "time_base", "start_time", "duration", "nb_frames", "disposition", "discard", "sample_aspect_ratio", "metadata", "avg_frame_rate", "attached_pic", "event_flags", "r_frame_rate", "pts_wrap_bits"):
    # AVStream has a field of this name, which the stream will come to mean.
    warnings.warn(&"{cls}.{name} will use AVStream.{name} instead of AVCodecContext.{name}; use {cls}.cctx.{name} for the codec context's", FutureWarning, stacklevel = 1)
    return
  warnings.warn(&"{cls}.{name} is deprecated; use {cls}.cctx.{name} instead", DeprecationWarning, stacklevel = 1)

proc `=repr`(self: Stream): PyStr =
  if not self.isOpen(): &"<av.{self.className} (container closed) at 0x{builtins.id(self):x}>"
  else: &"<av.{self.className} #{self.index} {self.`type` or \"<notype>\"}/{self.name or \"<nocodec>\"} at 0x{builtins.id(self):x}>"

proc `=setattr`(self: Stream, name, value: PyObject) {.def.} =
  if name in ("id", "disposition", "discard", "time_base"):
    self.assertOpen()
  if name == "id":
    self.setId(value)
    return
  if name == "disposition":
    self.raw.disposition = value
    return
  if name == "discard":
    self.raw.`discard` = lib.AVDiscard(cint(Discard(value)))
    return
  if name == "time_base":
    to_avrational(value, addr self.raw.time_base)
    return
  if name in ("format", "layout", "thread_count", "thread_type"):
    let prop = getattr(builtins.type(self), name, nil)
    if prop != nil:
      prop.`=set`(self, value)
      return
  # Deprecated setter for codec context properties.
  if self.cctx != nil:
    setattr(self.cctx, name, value)
    self.warnPassthrough(name)

proc index_entries(self: Stream): IndexEntries {.def, property.} =
  ## A sequence-like view of this stream's index entries, as provided by
  ## the demuxer.
  ##
  ## See :class:`.IndexEntries`.
  wrap_index_entries(self)

proc id(self: Stream): cint {.def, property.} =
  ## The format-specific ID of this stream.
  self.assertOpen()
  self.raw.id

proc setId(self: Stream, value: PyObject) =
  if value == nil:
    self.raw.id = 0
  else:
    self.raw.id = value

proc codec_context(self: Stream): OrNone[CodecContext] {.def, property.} =
  ## Alias of :attr:`cctx`.
  self.cctx

proc profiles(self: Stream): PyListOf[PyStr] {.def, property.} =
  ## List the available profiles for this stream.
  if self.cctx != nil: self.cctx.profiles else: []

proc profile(self: Stream): OrNone[PyStr] {.def, property.} =
  ## The profile of this stream.
  if self.cctx != nil: self.cctx.profile else: nil

proc index(self: Stream): cint {.def, property.} =
  ## The index of this stream in its :class:`.Container`.
  self.assertOpen()
  self.raw.index

proc time_base(self: Stream): AVRational {.def, property.} =
  ## The unit of time (in fractional seconds) in which timestamps are expressed.
  self.assertOpen()
  from_avrational(self.raw.time_base)

proc start_time(self: Stream): OrNone[PyInt] {.def, property.} =
  ## The presentation timestamp in :attr:`time_base` units of the first
  ## frame in this stream.
  self.assertOpen()
  if self.raw.start_time != lib.AV_NOPTS_VALUE: self.raw.start_time
  else: nil

proc duration(self: Stream): OrNone[PyInt] {.def, property.} =
  ## The duration of this stream in :attr:`time_base` units.
  self.assertOpen()
  if self.raw.duration != lib.AV_NOPTS_VALUE: self.raw.duration
  else: nil

proc frames(self: Stream): int64 {.def, property.} =
  ## The number of frames this stream contains.
  ##
  ## Returns ``0`` if it is not known.
  self.assertOpen()
  self.raw.nb_frames

proc language(self: Stream): OrNone[PyStr] {.def, property.} =
  ## The language of the stream.
  self.metadata.get("language")

proc disposition(self: Stream): Disposition {.def, property.} =
  ## Bitmask of :class:`Disposition` flags describing this stream's role,
  ## e.g. whether it is the default, forced, or an attached picture.
  self.assertOpen()
  Disposition(self.raw.disposition)

proc `discard`(self: Stream): Discard {.def, property.} =
  ## Controls which packets of this stream are discarded by the demuxer.
  ##
  ## Set this to e.g. :attr:`Discard.all` on streams you don't need so that
  ## :meth:`.Container.demux` and :meth:`.Container.seek` skip them, avoiding
  ## the cost of synchronizing streams you never read.
  self.assertOpen()
  Discard(self.raw.`discard`)

method streamName(self: Stream): OrNone[PyStr] =
  if self.cctx != nil:
    return self.cctx.name
  self.assertOpen()
  let desc: ptr Const[lib.AVCodecDescriptor] = lib.avcodec_descriptor_get(self.raw.codecpar.codec_id)
  if desc == nil: nil else: desc.name

proc name(self: Stream): OrNone[PyStr] {.def, property.} =
  ## The name of the stream's codec context, or the codec descriptor's name
  ## when the stream has no codec context. For an :class:`AttachmentStream`,
  ## the attachment's file name.
  self.streamName()

proc `type`(self: Stream): PyStr {.def, property.} =
  ## The type of the stream.
  ##
  ## :type: Literal["audio", "video", "subtitle", "data", "attachment"]
  self.assertOpen()
  let mediaType = lib.av_get_media_type_string(self.raw.codecpar.codec_type)
  if mediaType == nil: "unknown" else: mediaType

type DataStream* {.final.} = ref object of Stream

proc `=repr`(self: DataStream): PyStr =
  if self.isOpen():
    &"<av.{self.className} #{self.index} data/{self.name or \"<nocodec>\"} at 0x{builtins.id(self):x}>"
  else:
    &"<av.{self.className} (container closed) at 0x{builtins.id(self):x}>"

type AttachmentStream* {.final.} = ref object of Stream
  ## An :class:`AttachmentStream` represents a stream of attachment data within a media container.
  ## Typically used to attach font files that are referenced in ASS/SSA Subtitle Streams.

method streamName(self: AttachmentStream): OrNone[PyStr] =
  self.metadata.get("filename")

proc mimetype(self: AttachmentStream): OrNone[PyStr] {.def, property.} =
  ## Returns the MIME type of the attachment.
  self.metadata.get("mimetype")

proc data(self: AttachmentStream): PyBytes {.def, property.} =
  ## Return the raw attachment payload as bytes.
  self.assertOpen()
  let extradata: ptr cuchar = self.raw.codecpar.extradata
  let size: Py_ssize_t = self.raw.codecpar.extradata_size
  if extradata == nil or size <= 0:
    return b""
  let payload = bytearray(size)
  for i in 0 ..< size:
    payload[i] = extradata[i]
  PyBytes(payload)

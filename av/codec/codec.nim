import std/algorithm
import libav as lib
from av/codec/hwaccel import HWConfig, wrap_hwconfig
from py/`enum` import Flag, IntEnum, IntFlag
from av/audio/format import get_audio_format
from av/rational import from_avrational
from av/video/format import VideoFormat, get_pix_fmt, get_video_format
from libc/stdlib import free, malloc
export HWConfig

proc wrap_codec*(raw: ptr Const[lib.AVCodec]): Codec =
  result = new(Codec)
  result.raw = raw
  result.setup()

type Properties {.pyclass.} = ref object of Flag
  NONE = 0
  INTRA_ONLY = lib.AV_CODEC_PROP_INTRA_ONLY
  LOSSY = lib.AV_CODEC_PROP_LOSSY
  LOSSLESS = lib.AV_CODEC_PROP_LOSSLESS
  REORDER = lib.AV_CODEC_PROP_REORDER
  FIELDS = lib.AV_CODEC_PROP_FIELDS
  ENHANCEMENT = lib.AV_CODEC_PROP_ENHANCEMENT
  BITMAP_SUB = lib.AV_CODEC_PROP_BITMAP_SUB
  TEXT_SUB = lib.AV_CODEC_PROP_TEXT_SUB

type Capabilities {.pyclass.} = ref object of IntEnum
  none = 0
  draw_horiz_band = lib.AV_CODEC_CAP_DRAW_HORIZ_BAND
  dr1 = lib.AV_CODEC_CAP_DR1
  delay = lib.AV_CODEC_CAP_DELAY
  small_last_frame = lib.AV_CODEC_CAP_SMALL_LAST_FRAME
  experimental = lib.AV_CODEC_CAP_EXPERIMENTAL
  channel_conf = lib.AV_CODEC_CAP_CHANNEL_CONF
  frame_threads = lib.AV_CODEC_CAP_FRAME_THREADS
  slice_threads = lib.AV_CODEC_CAP_SLICE_THREADS
  param_change = lib.AV_CODEC_CAP_PARAM_CHANGE
  auto_threads = lib.AV_CODEC_CAP_OTHER_THREADS
  variable_frame_size = lib.AV_CODEC_CAP_VARIABLE_FRAME_SIZE
  avoid_probing = lib.AV_CODEC_CAP_AVOID_PROBING
  hardware = lib.AV_CODEC_CAP_HARDWARE
  hybrid = lib.AV_CODEC_CAP_HYBRID
  encoder_reordered_opaque = lib.AV_CODEC_CAP_ENCODER_REORDERED_OPAQUE
  encoder_flush = lib.AV_CODEC_CAP_ENCODER_FLUSH
  encoder_recon_frame = lib.AV_CODEC_CAP_ENCODER_RECON_FRAME

type PixFmtLoss {.pyclass.} = ref object of IntFlag
  ## Flags describing what is lost when converting between pixel formats.
  ##
  ## Returned by :func:`find_best_pix_fmt_of_list`. Mirrors FFmpeg's
  ## ``FF_LOSS_*`` flags.
  NONE = 0
  RESOLUTION = 1  # loss due to resolution change
  DEPTH = 2  # loss due to color depth change
  COLORSPACE = 4  # loss due to color space conversion
  ALPHA = 8  # loss of alpha bit
  COLORQUANT = 16  # loss due to color quantization
  CHROMA = 32  # loss of chroma (e.g. RGB to gray conversion)
  EXCESS_RESOLUTION = 64  # loss due to unneeded extra resolution
  EXCESS_DEPTH = 128  # loss due to unneeded extra color depth

type UnknownCodecError {.pyclass.} = ref object of ValueError

type Codec* {.final.} = ref object of RootObj
  ## Codec(name, mode='r')
  ##
  ## :param str name: The codec name.
  ## :param str mode: ``'r'`` for decoding or ``'w'`` for encoding.
  ##
  ## This object exposes information about an available codec, and an avenue to
  ## create a :class:`.CodecContext` to encode/decode directly.
  ##
  ## ::
  ##
  ##     >>> codec = Codec('mpeg4', 'r')
  ##     >>> codec.name
  ##     'mpeg4'
  ##     >>> codec.type
  ##     'video'
  ##     >>> codec.is_encoder
  ##     False
  raw* {.exportc: "ptr".}: ptr Const[lib.AVCodec]
  desc: ptr Const[lib.AVCodecDescriptor]
  itsHardwareConfigs: PyTupleOf[HWConfig]

proc `=cinit`(self: Codec, name: PyObject, mode: PyObject = "r") =
  if mode == "w":
    self.raw = lib.avcodec_find_encoder_by_name(name)
    if self.raw == nil:
      self.desc = lib.avcodec_descriptor_get_by_name(name)
      if self.desc != nil:
        self.raw = lib.avcodec_find_encoder(self.desc.id)
  elif mode == "r":
    self.raw = lib.avcodec_find_decoder_by_name(name)
    if self.raw == nil:
      self.desc = lib.avcodec_descriptor_get_by_name(name)
      if self.desc != nil:
        self.raw = lib.avcodec_find_decoder(self.desc.id)
  else:
    raise ValueError("Invalid mode; must be \"r\" or \"w\".", mode)

  self.setup(name)
  # Sanity check.
  if (mode == "w") != self.is_encoder:
    raise RuntimeError("Found codec does not match mode.", name, mode)

proc setup(self: Codec, name: PyObject = nil) =
  if self.raw == nil:
    raise UnknownCodecError(name)

  if self.desc == nil:
    self.desc = lib.avcodec_descriptor_get(self.raw.id)
    if self.desc == nil:
      raise RuntimeError(&"No codec descriptor for {name!r}.")

  # Sanity check.
  if self.is_encoder and lib.av_codec_is_decoder(self.raw) != 0:
    raise RuntimeError("%s is both encoder and decoder.")

proc `=repr`(self: Codec): PyStr =
  let mode = self.mode
  &"<av.{self.className} {self.name} mode={mode!r}>"

proc create(self: Codec, kind: PyObject = nil): PyObject {.def.} =
  ## Create a :class:`.CodecContext` for this codec.
  ##
  ## :param str kind: Gives a hint to static type checkers for what exact CodecContext is used.
  from py/av/codec/context import CodecContext
  CodecContext.create(self)

proc is_encoder(self: Codec): PyBool {.def, property.} =
  ## Whether this codec can encode.
  PyBool(lib.av_codec_is_encoder(self.raw))

proc mode(self: Codec): PyStr {.def, property.} =
  ## ``'w'`` if this codec is an encoder, or ``'r'`` if it is a decoder.
  if self.is_encoder: "w" else: "r"

proc is_decoder(self: Codec): bool {.def, property.} =
  ## Whether this codec can decode.
  not self.is_encoder

proc name(self: Codec): PyStr {.def, property.} =
  ## The name of this specific codec implementation, e.g. ``'libx264'``.
  ##
  ## See :attr:`canonical_name` for the general codec name.
  self.raw.name or ""

proc canonical_name(self: Codec): PyStr {.def, property.} =
  ## Returns the name of the codec, not a specific encoder.
  lib.avcodec_get_name(self.raw.id)

proc long_name(self: Codec): PyStr {.def, property.} =
  ## A more descriptive name for the codec.
  ##
  ## Wraps :ffmpeg:`AVCodec.long_name`.
  self.raw.long_name or ""

proc wrapper_name(self: Codec): OrNone[PyStr] {.def, property.} =
  ## The name of the external library or hardware API this codec wraps, or
  ## ``None`` for codecs native to FFmpeg.
  ##
  ## E.g: ``'at'`` for ``aac_at``, which wraps AudioToolbox. Not every
  ## wrapper sets this; FFmpeg 9.0 added it to more of them, such as
  ## ``h264_videotoolbox`` and ``libx264``.
  ##
  ## Wraps :ffmpeg:`AVCodec.wrapper_name`.
  ##
  ## :rtype: str | None
  if self.raw.wrapper_name != nil: self.raw.wrapper_name else: nil

proc max_lowres(self: Codec): uint8 {.def, property.} =
  ## The highest ``lowres`` option value this decoder supports, or ``0`` if it
  ## cannot decode at reduced resolution.
  ##
  ## Wraps :ffmpeg:`AVCodec.max_lowres`.
  ##
  ## :rtype: int
  self.raw.max_lowres

proc `type`(self: Codec): PyStr {.def, property.} =
  ## The media type of this codec.
  ##
  ## E.g: ``'audio'``, ``'video'``, ``'subtitle'``.
  let media_type = lib.av_get_media_type_string(self.raw.`type`)
  if media_type == nil: "unknown" else: media_type

proc id(self: Codec): lib.AVCodecID {.def, property.} =
  ## The FFmpeg codec ID.
  ##
  ## Wraps :ffmpeg:`AVCodec.id`.
  self.raw.id

proc frame_rates(self: Codec): OrNone[PyList] {.def, property.} =
  ## A list of supported frame rates (:class:`av.AVRational`), or ``None``.
  var `out`: ptr Const[void] = nil
  var num: cint = 0
  discard lib.avcodec_get_supported_config(nil, self.raw, lib.AV_CODEC_CONFIG_FRAME_RATE, 0, addr `out`, addr num)
  if `out` == nil:
    return
  let rates = cast[ptr lib.AVRational](`out`)
  result = PyList()
  for i in 0 ..< num:
    result.add from_avrational(rates[i])

proc audio_rates(self: Codec): OrNone[PyList] {.def, property.} =
  ## A list of supported audio sample rates (``int``), or ``None``.
  var `out`: ptr Const[void] = nil
  var num: cint = 0
  discard lib.avcodec_get_supported_config(nil, self.raw, lib.AV_CODEC_CONFIG_SAMPLE_RATE, 0, addr `out`, addr num)
  if `out` == nil:
    return
  let rates = cast[ptr cint](`out`)
  result = PyList()
  for i in 0 ..< num:
    result.add rates[i]

proc video_formats(self: Codec): OrNone[PyList] {.def, property.} =
  ## A list of supported :class:`.VideoFormat`, or ``None``.
  var `out`: ptr Const[void] = nil
  var num: cint = 0
  discard lib.avcodec_get_supported_config(nil, self.raw, lib.AV_CODEC_CONFIG_PIX_FORMAT, 0, addr `out`, addr num)
  if `out` == nil:
    return
  let fmts = cast[ptr lib.AVPixelFormat](`out`)
  result = PyList()
  for i in 0 ..< num:
    result.add get_video_format(fmts[i], 0, 0)

proc audio_formats(self: Codec): OrNone[PyList] {.def, property.} =
  ## A list of supported :class:`.AudioFormat`, or ``None``.
  var `out`: ptr Const[void] = nil
  var num: cint = 0
  discard lib.avcodec_get_supported_config(nil, self.raw, lib.AV_CODEC_CONFIG_SAMPLE_FORMAT, 0, addr `out`, addr num)
  if `out` == nil:
    return
  let fmts = cast[ptr lib.AVSampleFormat](`out`)
  result = PyList()
  for i in 0 ..< num:
    result.add get_audio_format(fmts[i])

proc hardware_configs(self: Codec): PyTupleOf[HWConfig] {.def, property.} =
  ## A ``tuple`` of :class:`.HWConfig` listing the hardware acceleration
  ## configurations this codec supports.
  if self.itsHardwareConfigs:
    return self.itsHardwareConfigs
  var ret: PyListOf[HWConfig] = []
  var i: cint = 0
  var raw: ptr Const[lib.AVCodecHWConfig]
  while true:
    raw = lib.avcodec_get_hw_config(self.raw, i)
    if raw == nil:
      break
    ret.append(wrap_hwconfig(raw))
    i += 1
  self.itsHardwareConfigs = PyTuple(ret)
  self.itsHardwareConfigs

proc properties(self: Codec): cint {.def, property.} =
  ## Bitmask of :class:`Properties` flags describing this codec.
  ##
  ## Wraps :ffmpeg:`AVCodecDescriptor.props`.
  self.desc.props

proc intra_only(self: Codec): PyBool {.def, property.} =
  ## Whether this codec only uses intra compression (no inter-frame prediction).
  PyBool(self.desc.props and lib.AV_CODEC_PROP_INTRA_ONLY)

proc lossy(self: Codec): PyBool {.def, property.} =
  ## Whether encoding with this codec can lose information.
  PyBool(self.desc.props and lib.AV_CODEC_PROP_LOSSY)

proc lossless(self: Codec): PyBool {.def, property.} =
  ## Whether this codec supports lossless encoding.
  PyBool(self.desc.props and lib.AV_CODEC_PROP_LOSSLESS)

proc reorder(self: Codec): PyBool {.def, property.} =
  ## Whether decoded frames may need reordering from decode order to
  ## presentation order.
  PyBool(self.desc.props and lib.AV_CODEC_PROP_REORDER)

proc bitmap_sub(self: Codec): PyBool {.def, property.} =
  ## Whether this subtitle codec is bitmap-based.
  PyBool(self.desc.props and lib.AV_CODEC_PROP_BITMAP_SUB)

proc text_sub(self: Codec): PyBool {.def, property.} =
  ## Whether this subtitle codec is text-based.
  PyBool(self.desc.props and lib.AV_CODEC_PROP_TEXT_SUB)

proc capabilities(self: Codec): cint {.def, property.} =
  ## Get the capabilities bitmask of the codec.
  ##
  ## This method returns an integer representing the codec capabilities bitmask,
  ## which can be used to check specific codec features by performing bitwise
  ## operations with the Capabilities enum values.
  ##
  ## :example:
  ##
  ## .. code-block:: python
  ##
  ##     from av.codec import Codec, Capabilities
  ##
  ##     codec = Codec("h264", "w")
  ##
  ##     # Check if the codec can be fed a final frame with a smaller size.
  ##     # This can be used to prevent truncation of the last audio samples.
  ##     small_last_frame = bool(codec.capabilities & Capabilities.small_last_frame)
  ##
  ## :rtype: int
  self.raw.capabilities

proc experimental(self: Codec): PyBool {.def, property.} =
  ## Check if codec is experimental and is thus avoided in favor of non experimental encoders.
  ##
  ## :rtype: bool
  PyBool(self.raw.capabilities and lib.AV_CODEC_CAP_EXPERIMENTAL)

proc delay(self: Codec): PyBool {.def, property.} =
  ## If true, encoder or decoder requires draining with `None` at the end in order to give the complete and correct output.
  ##
  ## :rtype: bool
  PyBool(self.raw.capabilities and lib.AV_CODEC_CAP_DELAY)

proc get_codec_names(): PySet =
  var raw: ptr Const[lib.AVCodec]
  var opaque: pointer = nil
  while true:
    raw = lib.av_codec_iterate(addr opaque)
    if raw != nil:
      result.add(raw.name)
    else:
      break

proc get_media_type_name(media_type: lib.AVMediaType): PyStr =
  let name = lib.av_get_media_type_string(media_type)
  if name == nil: "unknown" else: name

proc summaryRow(long_name: PyStr, media_type: lib.AVMediaType, props: cint, decoder, encoder: bool): PyList =
  ## A codec's summary row: [long name, media type, props, decoder?, encoder?].
  @[long_name.toPy, get_media_type_name(media_type).toPy, props.toPy, decoder.toPy, encoder.toPy]

proc get_codec_summaries(): PyDict =
  var desc: ptr Const[lib.AVCodecDescriptor] = nil
  while true:
    desc = lib.avcodec_descriptor_next(desc)
    if desc == nil:
      break
    result[desc.name] = summaryRow(desc.long_name or "", desc.`type`, desc.props, lib.avcodec_find_decoder(desc.id) != nil, lib.avcodec_find_encoder(desc.id) != nil)
  let canonical_names = PySet(result)
  var raw: ptr Const[lib.AVCodec]
  var opaque: pointer = nil
  while true:
    raw = lib.av_codec_iterate(addr opaque)
    if raw == nil:
      break
    if raw.name notin canonical_names:
      desc = lib.avcodec_descriptor_get(raw.id)
      let summary = result.setdefault(raw.name, summaryRow(raw.long_name or "", raw.`type`, (if desc != nil: desc.props else: 0), false, false))
      summary[(if lib.av_codec_is_decoder(raw): 3 else: 4)] = true

let codecs_available = get_codec_names()
proc dump_codecs() {.def.} =
  ## Print information about available codecs.
  proc typeChar(media_type: PyStr): PyStr {.def.} =
    if media_type == "attachment": "T" else: $chr(ord(media_type[0]) - 32)

  echo "Codecs:\n",
    " D..... = Decoding supported\n",
    " .E.... = Encoding supported\n",
    " ..V... = Video codec\n",
    " ..A... = Audio codec\n",
    " ..S... = Subtitle codec\n",
    " ..D... = Data codec\n",
    " ..T... = Attachment codec\n",
    " ...I.. = Intra frame-only codec\n",
    " ....L. = Lossy compression\n",
    " .....S = Lossless compression\n",
    " ------"
  for name, (long_name, media_type, props, can_decode, can_encode) in sorted(get_codec_summaries().items()):
    echo(
      &" {\".D\"[can_decode]}{\".E\"[can_encode]}{typeChar(media_type)}{\".I\"[PyBool(cint(props) and cint(lib.AV_CODEC_PROP_INTRA_ONLY))]}{\".L\"[PyBool(cint(props) and cint(lib.AV_CODEC_PROP_LOSSY))]}{\".S\"[PyBool(cint(props) and cint(lib.AV_CODEC_PROP_LOSSLESS))]} {name:<18} {long_name}"
    )

proc dump_hwconfigs() {.def.} =
  echo "Hardware configs:"
  for name in sorted(codecs_available):
    var codec: OrNone[Codec] = nil
    try:
      codec = Codec(name, "r")
    except ValueError:
      discard
    if codec != nil and codec.hardware_configs:
      echo "    ", codec.name
      for config in codec.hardware_configs:
        echo "        ", config

proc find_best_pix_fmt_of_list(pix_fmts, src_pix_fmt: PyObject, has_alpha: PyObject = false): PyTuple {.def.} =
  ## Find the best pixel format to convert to given a source format.
  ##
  ## Wraps :ffmpeg:`avcodec_find_best_pix_fmt_of_list`.
  ##
  ## :param pix_fmts: Iterable of pixel formats to choose from (str or VideoFormat).
  ## :param src_pix_fmt: Source pixel format (str or VideoFormat).
  ## :param bool has_alpha: Whether the source alpha channel is used.
  ## :return: (best_format, loss)
  ## :rtype: (VideoFormat | None, PixFmtLoss)
  var pix_fmts = pix_fmts
  var src, best: lib.AVPixelFormat
  var cList: ptr lib.AVPixelFormat = nil
  var n: Py_ssize_t
  var item: PyObject
  var cLoss: cint
  if pix_fmts == nil:
    raise TypeError("pix_fmts must not be None")

  pix_fmts = PyTuple(pix_fmts)
  if not pix_fmts:
    return (nil, PixFmtLoss.NONE)
  if src_pix_fmt of VideoFormat:
    src = cast[VideoFormat](src_pix_fmt).pix_fmt
  else:
    src = get_pix_fmt(cast[PyStr](src_pix_fmt))
  n = len(pix_fmts)
  cList = cast[ptr lib.AVPixelFormat](malloc((n + 1) * sizeof(lib.AVPixelFormat)))
  if cList == nil:
    raise MemoryError()

  try:
    for i in 0 ..< n:
      item = pix_fmts[i]
      if item of VideoFormat:
        cList[i] = cast[VideoFormat](item).pix_fmt
      else:
        cList[i] = get_pix_fmt(cast[PyStr](item))
    cList[n] = lib.AV_PIX_FMT_NONE
    cLoss = 0
    best = lib.avcodec_find_best_pix_fmt_of_list(cList, src, (if has_alpha: 1 else: 0), addr cLoss)
    return (get_video_format(best, 0, 0), PixFmtLoss(cLoss))
  finally:
    if cList != nil:
      free(cList)

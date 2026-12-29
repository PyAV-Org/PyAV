import libav as lib

from libc/errno import EAGAIN
from libc/string import memcpy, memset, strcmp

from cpython/bytes import PyBytes_FromString, PyBytes_FromStringAndSize

from py/`enum` import Flag, IntEnum, IntFlag
from py/av/dictionary import warn_unused_options
from py/av/error import InvalidDataError
from py/av/packet import packet_sidedata_type_to_literal

from av/buffer import ByteSource, bytesource
from av/codec/codec import Codec, wrap_codec
from av/codec/hwaccel import HWAccel
from av/frame import Frame, rebaseTime
from av/packet import Packet, needsPadding, refPadded
from av/dictionary import Dictionary
from av/error import err_check
from av/rational import from_avrational, AVRational
from av/utils import to_avrational
from av/subtitles/codeccontext import SubtitleCodecContext, decodeSubtitlePacket
from av/video/codeccontext import VideoCodecContext, setupHwaccel, transferHwframe
from av/audio/codeccontext import AudioCodecContext
from av/video/frame import VideoFrame
from av/audio/frame import AudioFrame

export ByteSource, Codec, HWAccel, Frame, Packet

proc toPyBytes(data: ptr uint8, size: csize_t): PyBytes =
  PyBytes_FromStringAndSize(cast[ptr cchar](data), Py_ssize_t(size))

proc wrap_codec_context*(c_ctx: ptr lib.AVCodecContext, c_codec: ptr Const[lib.AVCodec], hwaccel: HWAccel): CodecContext =
  ## Build an bv.CodecContext for an existing AVCodecContext.
  if c_ctx.codec_type == lib.AVMEDIA_TYPE_VIDEO:
    let vctx = VideoCodecContext(options: {:})
    vctx.setup(c_ctx, c_codec)
    vctx.setupHwaccel(hwaccel)
    return vctx
  if c_ctx.codec_type == lib.AVMEDIA_TYPE_AUDIO:
    result = new(AudioCodecContext)
  elif c_ctx.codec_type == lib.AVMEDIA_TYPE_SUBTITLE:
    result = new(SubtitleCodecContext)
  else:
    result = new(CodecContext)
  result.options = {:}
  result.setup(c_ctx, c_codec)

type ThreadType {.pyclass.} = ref object of Flag
  NONE = 0
  FRAME {.annotation: "Decode more than one frame at once".} = lib.FF_THREAD_FRAME
  SLICE {.annotation: "Decode more than one part of a single frame at once".} = lib.FF_THREAD_SLICE
  AUTO {.annotation: "Decode using both FRAME and SLICE methods.".} = lib.FF_THREAD_SLICE or lib.FF_THREAD_FRAME

type Flags {.pyclass.} = ref object of IntEnum
  unaligned = lib.AV_CODEC_FLAG_UNALIGNED
  qscale = lib.AV_CODEC_FLAG_QSCALE
  four_mv = lib.AV_CODEC_FLAG_4MV
  output_corrupt = lib.AV_CODEC_FLAG_OUTPUT_CORRUPT
  qpel = lib.AV_CODEC_FLAG_QPEL
  recon_frame = lib.AV_CODEC_FLAG_RECON_FRAME
  copy_opaque = lib.AV_CODEC_FLAG_COPY_OPAQUE
  frame_duration = lib.AV_CODEC_FLAG_FRAME_DURATION
  pass1 = lib.AV_CODEC_FLAG_PASS1
  pass2 = lib.AV_CODEC_FLAG_PASS2
  loop_filter = lib.AV_CODEC_FLAG_LOOP_FILTER
  gray = lib.AV_CODEC_FLAG_GRAY
  psnr = lib.AV_CODEC_FLAG_PSNR
  interlaced_dct = lib.AV_CODEC_FLAG_INTERLACED_DCT
  low_delay = lib.AV_CODEC_FLAG_LOW_DELAY
  global_header = lib.AV_CODEC_FLAG_GLOBAL_HEADER
  bitexact = lib.AV_CODEC_FLAG_BITEXACT
  ac_pred = lib.AV_CODEC_FLAG_AC_PRED
  interlaced_me = lib.AV_CODEC_FLAG_INTERLACED_ME
  closed_gop = lib.AV_CODEC_FLAG_CLOSED_GOP

type Flags2 {.pyclass.} = ref object of IntEnum
  fast = lib.AV_CODEC_FLAG2_FAST
  no_output = lib.AV_CODEC_FLAG2_NO_OUTPUT
  local_header = lib.AV_CODEC_FLAG2_LOCAL_HEADER
  chunks = lib.AV_CODEC_FLAG2_CHUNKS
  ignore_crop = lib.AV_CODEC_FLAG2_IGNORE_CROP
  show_all = lib.AV_CODEC_FLAG2_SHOW_ALL
  export_mvs = lib.AV_CODEC_FLAG2_EXPORT_MVS
  skip_manual = lib.AV_CODEC_FLAG2_SKIP_MANUAL
  ro_flush_noop = lib.AV_CODEC_FLAG2_RO_FLUSH_NOOP
  icc_profiles = lib.AV_CODEC_FLAG2_ICC_PROFILES

type OptionType {.pyclass.} = ref object of IntEnum
  FLAGS = lib.AV_OPT_TYPE_FLAGS
  INT = lib.AV_OPT_TYPE_INT
  INT64 = lib.AV_OPT_TYPE_INT64
  DOUBLE = lib.AV_OPT_TYPE_DOUBLE
  FLOAT = lib.AV_OPT_TYPE_FLOAT
  STRING = lib.AV_OPT_TYPE_STRING
  RATIONAL = lib.AV_OPT_TYPE_RATIONAL
  BINARY = lib.AV_OPT_TYPE_BINARY
  DICT = lib.AV_OPT_TYPE_DICT
  UINT64 = lib.AV_OPT_TYPE_UINT64
  CONST = lib.AV_OPT_TYPE_CONST
  IMAGE_SIZE = lib.AV_OPT_TYPE_IMAGE_SIZE
  PIXEL_FMT = lib.AV_OPT_TYPE_PIXEL_FMT
  SAMPLE_FMT = lib.AV_OPT_TYPE_SAMPLE_FMT
  VIDEO_RATE = lib.AV_OPT_TYPE_VIDEO_RATE
  DURATION = lib.AV_OPT_TYPE_DURATION
  COLOR = lib.AV_OPT_TYPE_COLOR
  CHANNEL_LAYOUT = lib.AV_OPT_TYPE_CHLAYOUT
  BOOL = lib.AV_OPT_TYPE_BOOL
  UINT = lib.AV_OPT_TYPE_UINT

type OptionFlags {.pyclass.} = ref object of IntFlag
  ENCODING_PARAM = lib.AV_OPT_FLAG_ENCODING_PARAM
  DECODING_PARAM = lib.AV_OPT_FLAG_DECODING_PARAM
  AUDIO_PARAM = lib.AV_OPT_FLAG_AUDIO_PARAM
  VIDEO_PARAM = lib.AV_OPT_FLAG_VIDEO_PARAM
  SUBTITLE_PARAM = lib.AV_OPT_FLAG_SUBTITLE_PARAM
  EXPORT = lib.AV_OPT_FLAG_EXPORT
  READONLY = lib.AV_OPT_FLAG_READONLY
  BITSTREAM_FILTER_PARAM = lib.AV_OPT_FLAG_BSF_PARAM
  RUNTIME_PARAM = lib.AV_OPT_FLAG_RUNTIME_PARAM
  FILTERING_PARAM = lib.AV_OPT_FLAG_FILTERING_PARAM
  DEPRECATED = lib.AV_OPT_FLAG_DEPRECATED
  CHILD_CONSTS = lib.AV_OPT_FLAG_CHILD_CONSTS

# The option classes below are immutable records: equal, and hashed alike,
# when their fields are.

type CodecOptionChoice {.final.} = ref object
  ## A named value accepted by a codec option.
  name {.readonly.}: PyStr
  help {.readonly.}: PyStr

proc `=init`(self: CodecOptionChoice, name, help: PyStr) =
  self.name = name
  self.help = help

proc fields(self: CodecOptionChoice): PyTuple =
  (self.name, self.help)

proc `=repr`(self: CodecOptionChoice): PyStr =
  &"CodecOptionChoice(name={self.name!r}, help={self.help!r})"

proc `=eq`(self: CodecOptionChoice, other: PyObject): PyObject =
  if not (other of CodecOptionChoice):
    return NotImplemented
  self.fields == cast[CodecOptionChoice](other).fields

proc `=hash`(self: CodecOptionChoice): PyObject =
  hash(self.fields)

proc `=reduce`(self: CodecOptionChoice): PyTuple =
  (CodecOptionChoice, self.fields)

type CodecOption {.final.} = ref object
  ## Description of a generic or codec-specific option.
  name {.readonly.}: PyStr
  help {.readonly.}: PyStr
  `type` {.readonly.}: PyUnion[OptionType, PyInt]
  is_array {.readonly.}: PyBool
  default {.readonly.}: OrNone[PyStr]
  min {.readonly.}: PyFloat
  max {.readonly.}: PyFloat
  flags {.readonly.}: OptionFlags
  choices {.readonly.}: PyTupleOf[CodecOptionChoice]

proc `=init`(self: CodecOption, name, help: PyStr, `type`: PyUnion[OptionType, PyInt], is_array: PyBool, default: OrNone[PyStr], min, max: PyFloat, flags: OptionFlags, choices: PyTupleOf[CodecOptionChoice]) =
  self.name = name
  self.help = help
  self.`type` = `type`
  self.is_array = is_array
  self.default = default
  self.min = min
  self.max = max
  self.flags = flags
  self.choices = choices

proc fields(self: CodecOption): PyTuple =
  (self.name, self.help, self.`type`, self.is_array, self.default, self.min, self.max, self.flags, self.choices)

proc `=repr`(self: CodecOption): PyStr =
  &"CodecOption(name={self.name!r}, help={self.help!r}, type={self.`type`!r}, is_array={self.is_array!r}, default={self.default!r}, min={self.min!r}, max={self.max!r}, flags={self.flags!r}, choices={self.choices!r})"

proc `=eq`(self: CodecOption, other: PyObject): PyObject =
  if not (other of CodecOption):
    return NotImplemented
  self.fields == cast[CodecOption](other).fields

proc `=hash`(self: CodecOption): PyObject =
  hash(self.fields)

proc `=reduce`(self: CodecOption): PyTuple =
  (CodecOption, self.fields)

type CodecOptionSet {.final.} = ref object
  ## Generic and codec-specific options supported by a codec context.
  generic {.readonly.}: PyTupleOf[CodecOption]
  private {.readonly.}: PyTupleOf[CodecOption]

proc `=init`(self: CodecOptionSet, generic, private: PyTupleOf[CodecOption]) =
  self.generic = generic
  self.private = private

proc fields(self: CodecOptionSet): PyTuple =
  (self.generic, self.private)

proc `=repr`(self: CodecOptionSet): PyStr =
  &"CodecOptionSet(generic={self.generic!r}, private={self.private!r})"

proc `=eq`(self: CodecOptionSet, other: PyObject): PyObject =
  if not (other of CodecOptionSet):
    return NotImplemented
  self.fields == cast[CodecOptionSet](other).fields

proc `=hash`(self: CodecOptionSet): PyObject =
  hash(self.fields)

proc `=reduce`(self: CodecOptionSet): PyTuple =
  (CodecOptionSet, self.fields)

proc getOptionDefault(obj: pointer, name: ptr Const[cchar]): PyObject =
  var value: ptr uint8 = nil
  if lib.av_opt_get(obj, name, 0, addr value) < 0:
    return nil
  try:
    return (if value != nil: cast[ptr cchar](value) else: nil)
  finally:
    lib.av_free(value)

proc getSupportedOptions(obj: pointer): PyTuple =
  var options: PyListOf[CodecOption] = []
  var raw: ptr Const[lib.AVOption] = lib.av_opt_next(obj, nil)
  var choicePtr: ptr Const[lib.AVOption]
  var option_type: PyObject
  while raw != nil:
    if raw.`type` != lib.AV_OPT_TYPE_CONST:
      var choices: PyListOf[CodecOptionChoice] = []
      if raw.unit != nil:
        choicePtr = lib.av_opt_next(obj, nil)
        while choicePtr != nil:
          if choicePtr.`type` == lib.AV_OPT_TYPE_CONST and choicePtr.unit != nil and strcmp(choicePtr.unit, raw.unit) == 0:
            choices.append(CodecOptionChoice(choicePtr.name, (if choicePtr.help != nil: choicePtr.help else: "")))
          choicePtr = lib.av_opt_next(obj, choicePtr)
      var raw_type = cast[cint](raw.`type`)
      let is_array = PyBool(raw_type and lib.AV_OPT_TYPE_FLAG_ARRAY)
      raw_type = raw_type and not lib.AV_OPT_TYPE_FLAG_ARRAY
      try:
        option_type = OptionType(raw_type)
      except ValueError:
        option_type = raw_type
      options.append(CodecOption(raw.name, (if raw.help != nil: raw.help else: ""), option_type, is_array, getOptionDefault(obj, raw.name), raw.min, raw.max, OptionFlags(raw.flags), PyTuple(choices)))
    raw = lib.av_opt_next(obj, raw)
  PyTuple(options)

type CtxFlag* = enum
  templateInitialized
    ## Set up from a template stream: `start_encoding()` skips
    ## `avcodec_open2()`, and `encode()` or `decode()` open the codec lazily.

type CodecContext* {.noPythonNew.} = ref object of RootObj
  raw* {.exportc: "ptr".}: ptr lib.AVCodecContext
  parser: ptr lib.AVCodecParserContext
  options* {.public.}: PyDict
  sharedOptions*: PyObject
  hwaccel_ctx*: OrNone[HWAccel]
  nextFrame: OrNone[Frame]
  nextPacket: OrNone[Packet]
  itsStatsIn: PyBytes
  itsStatsOut: PyBytes   # pass-one stats of the current encode() call
  ctxFlags*: set[CtxFlag]
  busy*: cint
    ## libavcodec calls in flight; `enter()` refuses another while nonzero.

proc create(_: typedesc[CodecContext], codec: PyObject, mode: PyObject = nil, hwaccel: OrNone[HWAccel] = nil): CodecContext {.def.} =
  ## Create a new codec context, choosing the appropriate subclass (e.g.
  ## :class:`~av.video.codeccontext.VideoCodecContext`) for the codec's media type.
  ##
  ## :param codec: A :class:`.Codec`, or a codec name passed to it along with `mode`.
  ## :param str mode: ``'r'`` for decoding or ``'w'`` for encoding; only used when
  ##     `codec` is a name.
  ## :param HWAccel hwaccel: Optional hardware acceleration settings.
  let cy_codec: Codec = (if codec of Codec: codec else: Codec(codec, mode))
  let cCtx: ptr lib.AVCodecContext = lib.avcodec_alloc_context3(cy_codec.raw)
  if cCtx == nil:
    raise MemoryError("Could not allocate codec context")

  wrap_codec_context(cCtx, cy_codec.raw, hwaccel)

proc supported_options(self: CodecContext): CodecOptionSet {.def, property.} =
  ## Options supported by this codec context.
  ##
  ## ``generic`` contains options provided by :ffmpeg:`AVCodecContext`, while
  ## ``private`` contains options provided by the selected codec. Values are
  ## descriptors only; set options through :attr:`options`.
  var ctx: ptr lib.AVCodecContext = lib.avcodec_alloc_context3(self.raw.codec)
  var child: pointer
  var private: PyListOf[CodecOption] = []
  if ctx == nil:
    raise MemoryError("Cannot allocate codec context")

  try:
    let generic = getSupportedOptions(ctx)
    child = lib.av_opt_child_next(ctx, nil)
    while child != nil:
      private.extend(getSupportedOptions(child))
      child = lib.av_opt_child_next(ctx, child)
    return CodecOptionSet(generic, PyTuple(private))
  finally:
    lib.avcodec_free_context(addr ctx)

proc setup(self: CodecContext, raw: ptr lib.AVCodecContext, codec: ptr Const[lib.AVCodec]) =
  self.raw = raw
  if self.raw.codec != nil and codec != nil and self.raw.codec != codec:
    raise RuntimeError("Wrapping CodecContext with mismatched codec.")

  # Set reasonable threading defaults.
  self.raw.thread_count = 0  # use as many threads as there are CPUs.
  self.raw.thread_type = 2  # thread within a frame. Does not change the API.

proc enter*(self: CodecContext) =
  ## Before a libavcodec call that works on the context; `busy` is counted
  ## down again after it. A logging handler or another thread may get here
  ## while one is running, and libavcodec cannot be entered twice.
  if self.busy != 0:
    raise RuntimeError("Cannot use a CodecContext while it is already encoding or decoding")
  self.busy += 1

proc assertNotOpen*(self: CodecContext, name: PyObject) =
  if lib.avcodec_is_open(self.raw) != 0:
    raise RuntimeError(&"Cannot change {name} after codec is open.")

proc assertNotOpenEncoder(self: CodecContext, name: PyObject) =
  # An open encoder has set itself up from these.
  if lib.avcodec_is_open(self.raw) != 0 and lib.av_codec_is_encoder(self.raw.codec) != 0:
    raise RuntimeError(&"Cannot change {name} after an encoder is open.")

proc flags(self: CodecContext): cint {.def, property.} =
  ## Get and set the flags bitmask of CodecContext.
  ##
  ## :rtype: int
  self.raw.flags

proc `flags=`(self: CodecContext, value: cint) {.def.} =
  if value != self.raw.flags:
    self.assertNotOpenEncoder("flags")

  self.raw.flags = value

proc qscale(self: CodecContext): PyBool {.def, property.} =
  ## Use fixed qscale.
  ##
  ## :rtype: bool
  PyBool(self.raw.flags and lib.AV_CODEC_FLAG_QSCALE)

proc `qscale=`(self: CodecContext, value: PyObject) {.def.} =
  if value:
    self.raw.flags = self.raw.flags or lib.AV_CODEC_FLAG_QSCALE
  else:
    self.raw.flags = self.raw.flags and not lib.AV_CODEC_FLAG_QSCALE

proc copy_opaque(self: CodecContext): PyBool {.def, property.} =
  ## Copy ``opaque`` from packets to the frames decoded from them, and from
  ## frames to the packets encoded from them.
  ##
  ## Wraps :ffmpeg:`AV_CODEC_FLAG_COPY_OPAQUE`.
  PyBool(self.raw.flags and lib.AV_CODEC_FLAG_COPY_OPAQUE)

proc `copy_opaque=`(self: CodecContext, value: PyObject) {.def.} =
  if value:
    self.raw.flags = self.raw.flags or lib.AV_CODEC_FLAG_COPY_OPAQUE
  else:
    self.raw.flags = self.raw.flags and not lib.AV_CODEC_FLAG_COPY_OPAQUE

proc flags2(self: CodecContext): cint {.def, property.} =
  ## Get and set the flags2 bitmask of CodecContext.
  ##
  ## :rtype: int
  self.raw.flags2

proc `flags2=`(self: CodecContext, value: cint) {.def.} =
  self.raw.flags2 = value

proc extradata(self: CodecContext): OrNone[PyBytes] {.def, property.} =
  ## Codec-specific initialization data, or ``None`` if empty.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.extradata`.
  if self.raw is nil:
    return nil
  if self.raw.extradata_size > 0:
    cast[PyBytes](cast[ptr uint8](self.raw.extradata)[0..<self.raw.extradata_size])
  else:
    nil

proc `extradata=`(self: CodecContext, data: PyObject) {.def.} =
  self.assertNotOpenEncoder("extradata")
  if data == nil:
    lib.av_freep(addr self.raw.extradata)
    self.raw.extradata_size = 0
  else:
    let source = bytesource(data)
    # Realloc into a temporary so a failure keeps the old buffer and size.
    let buf = cast[ptr uint8](lib.av_realloc(self.raw.extradata, source.length + lib.AV_INPUT_BUFFER_PADDING_SIZE))
    if buf == nil:
      raise MemoryError("Cannot allocate extradata")

    memcpy(buf, source.raw, source.length)
    # FFmpeg requires zeroed padding: bitstream readers read into it, and it
    # NUL-terminates text such as an ASS header.
    memset(buf + source.length, 0, lib.AV_INPUT_BUFFER_PADDING_SIZE)
    self.raw.extradata = buf
    self.raw.extradata_size = cast[cint](source.length)

proc extradata_size(self: CodecContext): cint {.def, property.} =
  self.raw.extradata_size

proc is_encoder(self: CodecContext): bool {.def, property.} =
  ## Whether this context is set up to encode (rather than decode).
  if self.raw is nil: false
  else: PyBool(lib.av_codec_is_encoder(self.raw.codec))

proc is_decoder(self: CodecContext): bool {.def, property.} =
  ## Whether this context is set up to decode (rather than encode).
  if self.raw is nil: false
  else: PyBool(lib.av_codec_is_decoder(self.raw.codec))

proc codec(self: CodecContext): Codec {.def, property.} =
  ## The :class:`.Codec` this context was created for.
  wrap_codec(self.raw.codec)

proc is_open(self: CodecContext): bool {.def, property.} =
  if self.raw is nil: false
  else: PyBool(lib.avcodec_is_open(self.raw))

method open(self: CodecContext, strict: bool = true) {.cpdef.} =
  ## open(strict=True)
  ##
  ## Open the codec, readying the context to encode or decode.
  ##
  ## The selected codec is preserved if opening fails, so the context stays
  ## inspectable and can be retried after fixing the offending parameters.
  ## FFmpeg's failed-open cleanup still resets other fields, though (notably
  ## ``layout`` drops to 0 channels), so a retry must re-apply the parameters
  ## that were set before the failed attempt.
  if lib.avcodec_is_open(self.raw) != 0:
    if strict:
      raise ValueError("CodecContext is already open.")

    return
  var options: Dictionary = Dictionary()
  options.update(self.options or {:})
  # The default below is derived from fields a retry may change, so a failed
  # open must not leave it behind.
  let savedTimeBase = self.raw.time_base
  if self.raw.time_base.num == 0 and self.is_encoder:
    if self.raw.codec_type == lib.AVMEDIA_TYPE_VIDEO:
      self.raw.time_base.num = pyOr(self.raw.framerate.den, 1)
      self.raw.time_base.den = pyOr(self.raw.framerate.num, lib.AV_TIME_BASE)
    elif self.raw.codec_type == lib.AVMEDIA_TYPE_AUDIO:
      self.raw.time_base = lib.AVRational(num: 1, den: self.raw.sample_rate)
    else:
      self.raw.time_base = lib.AVRational(num: 1, den: lib.AV_TIME_BASE)
  try:
    self.setupEncodeHwframes()
  except Exception:
    self.raw.time_base = savedTimeBase
    raise
  # AVCodec structs are static globals, so holding the pointer across the
  # call is safe.
  let codec: ptr Const[lib.AVCodec] = self.raw.codec
  var ctx: ptr lib.AVCodecContext = self.raw
  let optionsPtr = addr options.raw
  var ret: cint
  # Hardware encoders can take seconds to open, so let other threads run.
  self.enter()
  try:
    releaseGil:
      ret = lib.avcodec_open2(ctx, codec, optionsPtr)
  finally:
    self.busy -= 1

  if ret < 0:
    self.raw.codec = codec
    self.raw.time_base = savedTimeBase
  err_check(ret, &"avcodec_open2(\"{codec.name}\", {self.options})")
  # Options an output container copied in from its own: it reports
  # those itself, across all their users.
  let shared = self.sharedOptions or ()
  let unused = PyDict()
  for k, v in (self.options or {:}).items():
    if k in options and k notin shared:
      unused[k] = v

  let ende = if self.is_encoder: "en" else: "de"
  warn_unused_options(&"The {codec.name} {ende}coder", unused)
  self.options = PyDict(options)

proc `=destroy`(self: CodecContext) =
  if self.raw != nil:
    lib.av_freep(addr self.raw.extradata)
    # Release the GIL: freeing a frame-threaded decoder waits for its worker
    # threads, which may be blocked in log_callback waiting for the GIL.
    releaseGil:
      lib.avcodec_free_context(addr self.raw)

  lib.av_parser_close(self.parser)

proc `=repr`(self: CodecContext): PyStr =
  let typeName = self.`type` or "<notype>"
  let name = self.name or "<nocodec>"
  &"<av.{self.className} {typeName}/{name} at 0x{builtins.id(self):x}>"

proc parse(self: CodecContext, raw_input: PyObject = nil): PyListOf[Packet] {.def.} =
  ## Split up a byte stream into list of :class:`.Packet`.
  ##
  ## This is only effectively splitting up a byte stream, and does no
  ## actual interpretation of the data.
  ##
  ## It will return all packets that are fully contained within the given
  ## input, and will buffer partial packets until they are complete.
  ##
  ## Any timing information the parser is able to infer (``pts``, ``dts``,
  ## ``duration``, ``pos`` and the keyframe flag) is assigned onto the
  ## returned packets. Fields the parser cannot determine are left unset.
  ##
  ## :param ByteSource raw_input: A chunk of a byte-stream to process.
  ##     Anything that can be turned into a :class:`.ByteSource` is fine.
  ##     ``None`` or empty inputs drain the parser's buffers.
  ##
  ## :return: ``list`` of :class:`.Packet` newly available.
  if self.parser == nil:
    self.parser = lib.av_parser_init(self.raw.codec.id)
    if self.parser == nil:
      raise ValueError(&"No parser for {self.raw.codec.name}")

  let source: ByteSource = bytesource(raw_input, allow_none = true)
  if source != nil and source.length > csize_t(high(cint) - lib.AV_INPUT_BUFFER_PADDING_SIZE):
    raise OverflowError("parser input is too large")
  var inSize: cint = (if source != nil: cast[cint](source.length) else: 0)
  # The parser may read past the input's end, so it gets a padded copy.
  var padded: ptr cuchar = nil
  if inSize > 0:
    padded = cast[ptr cuchar](lib.av_malloc(cast[csize_t](inSize) + lib.AV_INPUT_BUFFER_PADDING_SIZE))
    if padded == nil:
      raise MemoryError("Could not allocate parser input")
    memcpy(padded, source.raw, cast[csize_t](inSize))
    memset(padded + inSize, 0, lib.AV_INPUT_BUFFER_PADDING_SIZE)
  var inData: ptr cuchar = padded
  try:
    var outData: ptr cuchar
    var outSize: cint
    var consumed: cint
    while true:
      self.enter()
      try:
        releaseGil:
          consumed = lib.av_parser_parse2(self.parser, self.raw, addr outData, addr outSize, inData, inSize, lib.AV_NOPTS_VALUE, lib.AV_NOPTS_VALUE, 0)
      finally:
        self.busy -= 1

      err_check(consumed)
      if outSize != 0:
        # We copy the data immediately, as we have yet to figure out
        # the expected lifetime of the buffer we get back. All of the
        # examples decode it immediately.
        #
        # We've also tried:
        #   packet = Packet()
        #   packet.data = out_data
        #   packet.size = out_size
        #   packet.source = source
        #
        # ... but this results in corruption.
        let packet = Packet(outSize)
        memcpy(packet.raw.data, outData, csize_t(outSize))
        # Propagate the timing information the parser inferred for
        # this frame onto the packet (mirrors FFmpeg's parse_packet).
        packet.raw.pts = self.parser.pts
        packet.raw.dts = self.parser.dts
        packet.raw.pos = self.parser.pos
        if self.parser.duration != 0:
          packet.raw.duration = self.parser.duration
        if self.parser.key_frame == 1:
          packet.raw.flags = packet.raw.flags or lib.AV_PKT_FLAG_KEY
        result.append(packet)
      if inSize == 0:
        # This was a drain. Only one packet should ever be returned.
        break
      inData += consumed
      inSize -= consumed
      if inSize == 0:
        break
  finally:
    lib.av_free(padded)

proc is_hwaccel(self: CodecContext): bool {.def, property.} =
  ## Returns ``True`` if this codec context is hardware accelerated, ``False`` otherwise.
  self.hwaccel_ctx != nil

# The generic send/recv API. Nothing can be sent without receiving, because
# prepareFramesForEncode() may expand a frame into several (e.g. when
# resampling audio to a higher rate with a fixed frame size), and the
# send/recv buffer may hold only one frame. So it is emptied as often as
# possible.
proc sendFrame(self: CodecContext, frame: OrNone[Frame]) =
  var res: cint
  self.enter()
  try:
    releaseGil:
      res = lib.avcodec_send_frame(self.raw, (if frame != nil: frame.raw else: nil))
  finally:
    self.busy -= 1

  err_check(res, "avcodec_send_frame()")

iterator `_ send_frame_and_recv`(self: CodecContext, frame: OrNone[Frame]): Packet {.def.} =
  self.sendFrame(frame)
  var packet = self.recvPacket()
  while packet != nil:
    yield packet
    packet = self.recvPacket()

proc setupEncodeHwframes(self: CodecContext) =
  # Build the hardware frames context for hardware-accelerated encoding.
  #
  # Unlike the device context (attached at construction time), the frames
  # context depends on the final width/height/pixel format, which the user
  # sets after add_stream(). We therefore defer it until just before the
  # codec is opened.
  if self.hwaccel_ctx == nil or not self.is_encoder:
    return
  if self.raw.hw_frames_ctx != nil:
    return  # Already set up.
  let hwFormat: lib.AVPixelFormat = self.hwaccel_ctx.config.raw.pix_fmt
  var swFormat: lib.AVPixelFormat = cast[lib.AVPixelFormat](self.raw.sw_pix_fmt)
  # The codec context's sw_pix_fmt holds the software format the user
  # wants the hardware frames context to use. Fall back to pix_fmt to
  # preserve the existing stream.pix_fmt configuration path.
  if swFormat == lib.AV_PIX_FMT_NONE:
    swFormat = cast[lib.AVPixelFormat](self.raw.pix_fmt)
  # If they left it as the hardware format (or unset), pick a sane default.
  if swFormat == hwFormat or swFormat == lib.AV_PIX_FMT_NONE:
    swFormat = lib.av_get_pix_fmt("nv12")
  var framesRef: ptr lib.AVBufferRef = lib.av_hwframe_ctx_alloc(self.hwaccel_ctx.raw)
  if framesRef == nil:
    raise MemoryError("av_hwframe_ctx_alloc() failed")

  var ret: cint
  try:
    let framesCtx = cast[ptr lib.AVHWFramesContext](framesRef.data)
    framesCtx.format = hwFormat
    framesCtx.sw_format = swFormat
    framesCtx.width = self.raw.width
    framesCtx.height = self.raw.height
    # A fixed D3D11 pool is one texture array, and AMD drivers refuse that
    # without the decoder bind flag. With no initial size, FFmpeg makes one
    # texture per frame.
    if self.hwaccel_ctx.config.raw.device_type != lib.AV_HWDEVICE_TYPE_D3D11VA:
      framesCtx.initial_pool_size = 32
    releaseGil:
      ret = lib.av_hwframe_ctx_init(framesRef)

    err_check(ret)
  except Exception:
    lib.av_buffer_unref(addr framesRef)
    raise

  # Ownership of frames_ref transfers to the codec context.
  self.raw.hw_frames_ctx = framesRef
  self.raw.sw_pix_fmt = swFormat
  self.raw.pix_fmt = hwFormat

method prepareFramesForEncode(self: CodecContext, frame: OrNone[Frame]): PyListOf[OrNone[Frame]] =
  [frame]

proc refFrame(self: CodecContext, frame: Frame, isVideo: bool): Frame =
  ## A new frame sharing `frame`'s data, for the encoder to stamp with its
  ## own times in place of the caller's frame.
  let raw = lib.av_frame_alloc()
  result = (if isVideo: VideoFrame(raw: raw) else: AudioFrame(raw: raw))
  err_check(lib.av_frame_ref(result.raw, frame.raw))

proc recvFrame(self: CodecContext): OrNone[Frame] =
  if self.nextFrame == nil:
    self.nextFrame = (if self.raw.codec_type == lib.AVMEDIA_TYPE_VIDEO: VideoFrame(raw: lib.av_frame_alloc())
                      else: AudioFrame(raw: lib.av_frame_alloc()))
  var frame: Frame = self.nextFrame
  var res: cint
  self.enter()
  try:
    releaseGil:
      res = lib.avcodec_receive_frame(self.raw, frame.raw)
  finally:
    self.busy -= 1

  if res == -EAGAIN or res == lib.AVERROR_EOF:
    return nil
  else:
    err_check(res, "avcodec_receive_frame()")
    self.nextFrame = nil
    return (if self of VideoCodecContext: self.transferHwframe(frame) else: frame)

proc recvPacket(self: CodecContext): OrNone[Packet] =
  if self.nextPacket == nil:
    self.nextPacket = Packet.`=new`(Packet)
  let packet = self.nextPacket
  var res: cint
  self.enter()
  try:
    releaseGil:
      res = lib.avcodec_receive_packet(self.raw, packet.raw)
  finally:
    self.busy -= 1

  # libavcodec empties stats_out at the start of every receive call, so the
  # call that reports EAGAIN would wipe what the ones before it wrote.
  if self.itsStatsOut != nil and self.raw.stats_out != nil and (res == 0 or res == lib.AVERROR_EOF):
    self.itsStatsOut = self.itsStatsOut & PyBytes_FromString(self.raw.stats_out)
  if res == -EAGAIN or res == lib.AVERROR_EOF:
    return
  err_check(res, "avcodec_receive_packet()")
  self.nextPacket = nil
  packet

proc prepareAndTimeRebaseFramesForEncode(self: CodecContext, frame: Frame): PyListOf[OrNone[Frame]] =
  if self.raw.codec_type notin [lib.AVMEDIA_TYPE_VIDEO, lib.AVMEDIA_TYPE_AUDIO]:
    raise NotImplementedError("Encoding is only supported for audio and video.")

  # A hardware frame (e.g. a CUDA frame from DLPack) carries its own frames
  # context. Encoders like h264_nvenc require hw_frames_ctx to be set before
  # avcodec_open2, so adopt the frame's if we don't already have one.
  if lib.avcodec_is_open(self.raw) == 0 and frame != nil and frame.raw.hw_frames_ctx != nil and self.raw.hw_frames_ctx == nil:
    self.raw.hw_frames_ctx = lib.av_buffer_ref(frame.raw.hw_frames_ctx)
  self.open(strict = false)
  if self.raw.codec_type == lib.AVMEDIA_TYPE_VIDEO and (self.raw.flags and lib.AV_CODEC_FLAG_PASS1) != 0:
    self.itsStatsOut = PyBytes("")
  else:
    self.itsStatsOut = nil
  result = self.prepareFramesForEncode(frame)
  # Assert the frames are in our time base.
  for i in 0 ..< len(result):
    var prepared = result[i]
    if prepared != nil:
      let tb = prepared.raw.time_base
      if prepared is frame and (tb.num != self.raw.time_base.num or tb.den != self.raw.time_base.den):
        # Rebase a reference, not the caller's frame.
        prepared = self.refFrame(prepared, self.raw.codec_type == lib.AVMEDIA_TYPE_VIDEO)
        result[i] = prepared
      prepared.rebaseTime(self.raw.time_base)

method encode(self: CodecContext, frame: OrNone[Frame] = nil): PyListOf[Packet] {.cpdef.} =
  ## Encode a list of :class:`.Packet` from the given :class:`.Frame`.
  ##
  ## If the frame is None, the encoder is drained: it returns the packets it
  ## is still holding. Call it once, after the last frame.
  for frame in self.prepareAndTimeRebaseFramesForEncode(frame):
    self.sendFrame(frame)
    var packet = self.recvPacket()
    while packet != nil:
      self.setupEncodedPacket(packet)
      result.append(packet)
      packet = self.recvPacket()

iterator encode_lazy(self: CodecContext, frame: OrNone[Frame] = nil): Packet {.def.} =
  for frame in self.prepareAndTimeRebaseFramesForEncode(frame):
    for packet in self.`_ send_frame_and_recv`(frame):
      self.setupEncodedPacket(packet)
      yield packet

proc setupEncodedPacket(self: CodecContext, packet: Packet) {.raises: [].} =
  # We coerced the frame's time_base into the CodecContext's during encoding,
  # and FFmpeg copied the frame's pts/dts to the packet, so keep track of
  # this time_base in case the frame needs to be muxed to a container with
  # a different time_base.
  #
  # NOTE: if the CodecContext's time_base is altered during encoding, all bets
  # are off!
  packet.raw.time_base = self.raw.time_base

method decode(self: CodecContext, packet: OrNone[Packet] = nil): PyList {.cpdef.} =
  ## Decode a list of :class:`.Frame` from the given :class:`.Packet`.
  ##
  ## If the packet is None, the decoder is drained: it returns the frames it
  ## is still holding. Call it once, after the last packet.
  ##
  ## .. warning::
  ##
  ##     This method is **not thread-safe**. Calling :meth:`decode` concurrently
  ##     from multiple threads on the same :class:`CodecContext` will corrupt
  ##     internal FFmpeg state and likely cause a crash (segfault). FFmpeg 8.1
  ##     enforces this more strictly than earlier releases. If you need to decode
  ##     from multiple threads, give each thread its own :class:`CodecContext`.
  if self of SubtitleCodecContext:
    return self.decodeSubtitlePacket(packet)
  self.decodePacket(packet)

proc decodePacket(self: CodecContext, packet: OrNone[Packet]): PyList =
  if self.raw.codec == nil:
    raise ValueError("cannot decode unknown codec")

  self.open(strict = false)
  var res: cint
  var sent: ptr lib.AVPacket = (if packet != nil: packet.raw else: nil)
  var padded: ptr lib.AVPacket = nil
  if packet != nil and packet.needsPadding:
    # The decoder may read past the data's end; give it padded data.
    padded = lib.av_packet_alloc()
    if padded == nil:
      raise MemoryError("Could not allocate packet")
    res = packet.refPadded(padded)
    if res < 0:
      lib.av_packet_free(addr padded)
      err_check(res)
    sent = padded
  try:
    self.enter()
    try:
      releaseGil:
        res = lib.avcodec_send_packet(self.raw, sent)
    finally:
      self.busy -= 1
  finally:
    lib.av_packet_free(addr padded)

  err_check(res, "avcodec_send_packet()")
  var `out`: PyListOf[Frame] = []
  while true:
    var frame: OrNone[Frame]
    try:
      frame = self.recvFrame()
    except InvalidDataError:
      if `out`:
        break
      raise

    if frame == nil:
      break
    self.setupDecodedFrame(frame, packet)
    `out`.append(frame)
  `out`

method flush_buffers(self: CodecContext) {.cpdef.} =
  ## Reset the internal codec state.
  ##
  ## Should be called before you start decoding from a new position e.g.
  ## when seeking or when switching to a different stream. A decoder
  ## discards the frames it is still holding; to get them instead, drain it
  ## by passing ``None`` to :meth:`decode`.
  ##
  ## An encoder is only reset if ``Capabilities.encoder_flush`` is in its
  ## codec's :attr:`~.Codec.capabilities`, and otherwise this does nothing.
  ## What happens to the packets it holds depends on the encoder, so drain
  ## it with :meth:`encode` first if you need them.
  if lib.avcodec_is_open(self.raw) != 0:
    self.enter()
    try:
      releaseGil:
        lib.avcodec_flush_buffers(self.raw)
    finally:
      self.busy -= 1

method setupDecodedFrame(self: CodecContext, frame: Frame, packet: OrNone[Packet]) =
  # Propagate our manual times.
  # While decoding, frame times are in stream time_base, which PyAV
  # is carrying around. `packet` is None when draining directly with
  # `decode()`, so fall back to the time base the container set on the
  # context; `demux()`'s drain packets carry it themselves.
  if packet != nil:
    frame.raw.time_base = packet.raw.time_base
  else:
    frame.raw.time_base = self.raw.pkt_timebase

proc name(self: CodecContext): PyStr {.def, property.} =
  ## The name of the underlying codec, e.g. ``'h264'``.
  self.raw.codec.name or ""

proc `type`(self: CodecContext): PyStr {.def, property.} =
  ## The media type of the codec.
  ##
  ## E.g: ``'audio'``, ``'video'``, ``'subtitle'``.
  self.codec.`type`

proc profiles(self: CodecContext): PyListOf[PyStr] {.def, property.} =
  ## List the available profiles for this stream.
  let desc: ptr Const[lib.AVCodecDescriptor] = lib.avcodec_descriptor_get(self.raw.codec_id)
  if self.raw.codec == nil or desc == nil or desc.profiles == nil:
    return
  var i: cint = 0
  while desc.profiles[i].profile != lib.AV_PROFILE_UNKNOWN:
    result.append(desc.profiles[i].name)
    i += 1

proc profile(self: CodecContext): OrNone[PyStr] {.def, property.} =
  ## The name of the codec profile currently set (e.g. ``'High'`` for H.264),
  ## or ``None`` if unset or unrecognized.
  ##
  ## See :attr:`profiles` for the profiles this codec supports.
  let desc: ptr Const[lib.AVCodecDescriptor] = lib.avcodec_descriptor_get(self.raw.codec_id)
  if self.raw.codec == nil or desc == nil or desc.profiles == nil:
    return
  var i: cint = 0
  while desc.profiles[i].profile != lib.AV_PROFILE_UNKNOWN:
    if desc.profiles[i].profile == self.raw.profile:
      return desc.profiles[i].name
    i += 1

proc `profile=`(self: CodecContext, value: PyObject) {.def.} =
  if value == nil:
    self.raw.profile = lib.AV_PROFILE_UNKNOWN
    return
  let desc: ptr Const[lib.AVCodecDescriptor] = lib.avcodec_descriptor_get(self.raw.codec_id)
  if self.raw.codec != nil and desc != nil and desc.profiles != nil:
    var i: cint = 0
    while desc.profiles[i].profile != lib.AV_PROFILE_UNKNOWN:
      if desc.profiles[i].name == value:
        self.raw.profile = desc.profiles[i].profile
        return
      i += 1
  raise ValueError(&"{value!r} is not a profile of this codec; see `profiles`")

proc level(self: CodecContext): cint {.def, property.} =
  ## Codec level.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.level`.
  self.raw.level

proc `level=`(self: CodecContext, value: cint) {.def.} =
  self.raw.level = value

proc time_base(self: CodecContext): AVRational {.def, property.} =
  ## The unit of time (in fractional seconds) in which timestamps are expressed.
  ##
  ## Only meaningful for an encoder; raises :exc:`RuntimeError` for a decoder
  ## context (use the stream's :attr:`~.Stream.time_base` there instead).
  if self.is_decoder:
    raise RuntimeError("Cannot access 'time_base' as a decoder")

  from_avrational(self.raw.time_base)

proc `time_base=`(self: CodecContext, value: PyObject) {.def.} =
  if self.is_decoder:
    raise RuntimeError("Cannot access 'time_base' as a decoder")

  to_avrational(value, self.raw.time_base)

proc codec_tag(self: CodecContext): PyStr {.def, property.} =
  ## The four-byte codec tag (FourCC), e.g. ``"avc1"``.
  ##
  ## Each byte is one Latin-1 character, so a tag that isn't ASCII (such as
  ## WAV's ``0x00FF`` for AAC, ``"\xff\x00\x00\x00"``) can be read and set
  ## back as is. It can also be set from 4 ``bytes``.
  ##
  ## .. version-changed:: 19.1
  ##     Accepts ``bytes``.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.codec_tag`.
  self.raw.codec_tag.to_bytes(4, byteorder = "little", signed = false).decode(encoding = "latin-1")

proc `codec_tag=`(self: CodecContext, value: PyObject) {.def.} =
  var tag: PyObject
  if isinstance(value, (PyBytes, bytearray)) and len(value) == 4:
    tag = PyBytes(value)
  elif isinstance(value, PyStr) and len(value) == 4:
    try:
      tag = value.encode(encoding = "latin-1")
    except UnicodeEncodeError:
      raise ValueError("Codec tag characters must be in U+0000..U+00FF.")
  else:
    raise ValueError("Codec tag should be a 4 character string or 4 bytes.")

  self.raw.codec_tag = PyInt.from_bytes(tag, byteorder = "little", signed = false)

proc global_quality(self: CodecContext): cint {.def, property.} =
  ## Global quality for codecs which cannot change it per frame.
  ##
  ## Stored internally in lambda units; this property converts to/from
  ## QP units using ``FF_QP2LAMBDA``.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.global_quality`.
  self.raw.global_quality div lib.FF_QP2LAMBDA

proc `global_quality=`(self: CodecContext, value: cint) {.def.} =
  let scaled = int64(value) * int64(lib.FF_QP2LAMBDA)
  if scaled < int64(low(cint)) or scaled > int64(high(cint)):
    raise OverflowError("global_quality is too large")

  self.raw.global_quality = cint(scaled)

proc bit_rate(self: CodecContext): OrNone[PyInt] {.def, property.} =
  ## Bit rate of the encoded data, in bits per second, or ``None`` if unset.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.bit_rate`.
  if self.raw.bit_rate > 0: self.raw.bit_rate else: nil

proc `bit_rate=`(self: CodecContext, value: clonglong) {.def.} =
  self.raw.bit_rate = value

proc max_bit_rate(self: CodecContext): OrNone[PyInt] {.def, property.} =
  ## Maximum bitrate, or ``None`` if unset.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.rc_max_rate`.
  if self.raw.rc_max_rate > 0:
    self.raw.rc_max_rate
  else:
    nil

proc `max_bit_rate=`(self: CodecContext, value: clonglong) {.def.} =
  self.raw.rc_max_rate = value

proc min_bit_rate(self: CodecContext): OrNone[PyInt] {.def, property.} =
  ## Minimum bitrate, or ``None`` if unset.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.rc_min_rate`.
  if self.raw.rc_min_rate > 0:
    self.raw.rc_min_rate
  else:
    nil

proc `min_bit_rate=`(self: CodecContext, value: clonglong) {.def.} =
  self.raw.rc_min_rate = value

proc rc_buffer_size(self: CodecContext): cint {.def, property.} =
  ## Decoder bitstream buffer size (VBV), in bits.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.rc_buffer_size`.
  self.raw.rc_buffer_size

proc `rc_buffer_size=`(self: CodecContext, value: cint) {.def.} =
  self.assertNotOpenEncoder("rc_buffer_size")
  self.raw.rc_buffer_size = value

proc compression_level(self: CodecContext): cint {.def, property.} =
  ## Codec-defined compression level; ``-1`` means default.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.compression_level`.
  self.raw.compression_level

proc `compression_level=`(self: CodecContext, value: cint) {.def.} =
  self.raw.compression_level = value

proc bit_rate_tolerance(self: CodecContext): cint {.def, property.} =
  ## Number of bits the bitstream is allowed to diverge from :attr:`bit_rate`.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.bit_rate_tolerance`.
  self.raw.bit_rate_tolerance

proc `bit_rate_tolerance=`(self: CodecContext, value: cint) {.def.} =
  self.assertNotOpenEncoder("bit_rate_tolerance")
  self.raw.bit_rate_tolerance = value

proc thread_count(self: CodecContext): cint {.def, property.} =
  ## How many threads to use; 0 means auto.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.thread_count`.
  self.raw.thread_count

proc `thread_count=`(self: CodecContext, value: cint) {.def.} =
  if lib.avcodec_is_open(self.raw) != 0:
    raise RuntimeError("Cannot change thread_count after codec is open.")

  self.raw.thread_count = value

proc thread_type(self: CodecContext): ThreadType {.def, property.} =
  ## One of :class:`.ThreadType`.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.thread_type`.
  ThreadType(self.raw.thread_type)

proc `thread_type=`(self: CodecContext, value: PyObject) {.def.} =
  if lib.avcodec_is_open(self.raw) != 0:
    raise RuntimeError("Cannot change thread_type after codec is open.")

  if builtins.type(value) is PyInt:
    self.raw.thread_type = value
  elif builtins.type(value) is PyStr:
    self.raw.thread_type = ThreadType[value].value
  else:
    self.raw.thread_type = value.value

proc active_thread_type(self: CodecContext): ThreadType {.def, property.} =
  ## The threading actually in use, which may differ from
  ## :attr:`thread_type` once the codec is open.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.active_thread_type`.
  ThreadType(self.raw.active_thread_type)

proc skip_frame(self: CodecContext): PyStr {.def, property.} =
  ## Returns one of the following str literals:
  ##
  ## "NONE" Discard nothing
  ## "DEFAULT" Discard useless packets like 0 size packets in AVI
  ## "NONREF" Discard all non reference
  ## "BIDIR" Discard all bidirectional frames
  ## "NONINTRA" Discard all non intra frames
  ## "NONKEY Discard all frames except keyframes
  ## "ALL" Discard all
  ##
  ## Wraps :ffmpeg:`AVCodecContext.skip_frame`.
  let value = self.raw.skip_frame
  if value == lib.AVDISCARD_NONE:
    return "NONE"
  if value == lib.AVDISCARD_DEFAULT:
    return "DEFAULT"
  if value == lib.AVDISCARD_NONREF:
    return "NONREF"
  if value == lib.AVDISCARD_BIDIR:
    return "BIDIR"
  if value == lib.AVDISCARD_NONINTRA:
    return "NONINTRA"
  if value == lib.AVDISCARD_NONKEY:
    return "NONKEY"
  if value == lib.AVDISCARD_ALL: "ALL" else: &"{value}"

proc `skip_frame=`(self: CodecContext, value: PyObject) {.def.} =
  if value == "NONE":
    self.raw.skip_frame = lib.AVDISCARD_NONE
  elif value == "DEFAULT":
    self.raw.skip_frame = lib.AVDISCARD_DEFAULT
  elif value == "NONREF":
    self.raw.skip_frame = lib.AVDISCARD_NONREF
  elif value == "BIDIR":
    self.raw.skip_frame = lib.AVDISCARD_BIDIR
  elif value == "NONINTRA":
    self.raw.skip_frame = lib.AVDISCARD_NONINTRA
  elif value == "NONKEY":
    self.raw.skip_frame = lib.AVDISCARD_NONKEY
  elif value == "ALL":
    self.raw.skip_frame = lib.AVDISCARD_ALL
  else:
    raise ValueError("Invalid skip_frame type")

proc delay(self: CodecContext): cint {.def, property.} =
  ## Codec delay.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.delay`.
  self.raw.delay

proc pkt_timebase(self: CodecContext): AVRational {.def, property.} =
  ## Timebase of the packets fed to this context.
  ##
  ## Decoders use it to set :attr:`.Frame.time_base`. Containers set it for
  ## you; set it yourself when driving a bare CodecContext.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.pkt_timebase`.
  from_avrational(self.raw.pkt_timebase)

proc `pkt_timebase=`(self: CodecContext, value: PyObject) {.def.} =
  to_avrational(value, self.raw.pkt_timebase)

proc frame_num(self: CodecContext): int64 {.def, property.} =
  ## Number of frames passed to/from this context so far.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.frame_num`.
  self.raw.frame_num

proc bits_per_raw_sample(self: CodecContext): cint {.def, property.} =
  ## Bit depth of the samples/components before encoding, e.g. ``10`` for
  ## 10-bit video. ``0`` when unknown.
  ##
  ## This is the real bit depth; :attr:`.VideoCodecContext.bits_per_coded_sample`
  ## is how many bits the bitstream spends on it.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.bits_per_raw_sample`.
  self.raw.bits_per_raw_sample

proc `bits_per_raw_sample=`(self: CodecContext, value: cint) {.def.} =
  self.raw.bits_per_raw_sample = value

proc initial_padding(self: CodecContext): cint {.def, property.} =
  ## Audio only. Priming samples the encoder inserted at the start of the
  ## stream, which must be discarded to recover the original audio. Needed
  ## for gapless playback.
  ##
  ## Set by libavcodec when encoding, and taken from the stream parameters
  ## when decoding. When remuxing, set it on the output stream's context to
  ## change what the container records, e.g. ``0`` for a segment that does
  ## not start with the priming samples.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.initial_padding`.
  self.raw.initial_padding

proc `initial_padding=`(self: CodecContext, value: cint) {.def.} =
  self.raw.initial_padding = value

proc trailing_padding(self: CodecContext): cint {.def, property.} =
  ## Audio only. Padding samples appended by the encoder, which must be
  ## discarded from the end of the stream to recover the original audio.
  ##
  ## libavcodec neither sets nor acts on this; it only travels between the
  ## context and the container's stream parameters.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.trailing_padding`.
  self.raw.trailing_padding

proc `trailing_padding=`(self: CodecContext, value: cint) {.def.} =
  self.raw.trailing_padding = value

proc seek_preroll(self: CodecContext): cint {.def, property.} =
  ## Audio only. Number of samples to skip after a discontinuity, such as
  ## a seek, before the decoded output is correct.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.seek_preroll`.
  self.raw.seek_preroll

proc stats_out(self: CodecContext): OrNone[PyStr] {.def, property.} =
  ## Pass-one statistics produced by the encoder, or ``None``.
  ##
  ## Concatenate this after every :meth:`encode` call of the first pass and
  ## feed the result back as :attr:`stats_in` on the second. During a first
  ## pass it holds the statistics of every packet the last :meth:`encode` or
  ## :meth:`encode_lazy` call has produced so far.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.stats_out`.
  if self.itsStatsOut != nil: self.itsStatsOut.decode("utf-8", "replace")
  elif self.raw.stats_out == nil: nil
  else: PyBytes_FromString(self.raw.stats_out).decode("utf-8", "replace")

proc stats_in(self: CodecContext): OrNone[PyStr] {.def, property.} =
  ## Pass-one statistics to feed the second pass of a two-pass encode.
  ##
  ## Must be set before :meth:`open`.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.stats_in`.
  if self.raw.stats_in == nil: nil
  else: PyBytes_FromString(self.raw.stats_in).decode("utf-8", "replace")

proc `stats_in=`(self: CodecContext, value: PyObject) {.def.} =
  var value = value
  self.assertNotOpen("stats_in")
  if value == nil:
    self.itsStatsIn = nil
    self.raw.stats_in = nil
    return
  if builtins.type(value) is PyStr:
    value = value.encode("utf-8")
  elif not isinstance(value, (PyBytes, bytearray)):
    raise TypeError("stats_in must be str, bytes, or None")

  # libavcodec never frees stats_in, so we keep the bytes alive ourselves.
  self.itsStatsIn = PyBytes(value)
  self.raw.stats_in = self.itsStatsIn

proc coded_side_data(self: CodecContext): PyDict {.def, property.} =
  ## Global side data attached to the coded bitstream, as a
  ## ``dict`` of packet side data name to ``bytes``.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.coded_side_data`.
  let `out` = {:}
  for i in 0 ..< self.raw.nb_coded_side_data:
    var key: PyObject = nil
    try:
      key = packet_sidedata_type_to_literal(self.raw.coded_side_data[i].`type`)
    except IndexError:
      discard  # A side data type newer than PyAV knows of.
    if key != nil:
      `out`[key] = toPyBytes(self.raw.coded_side_data[i].data, self.raw.coded_side_data[i].size)
  `out`

proc decoded_side_data(self: CodecContext): PyDict {.def, property.} =
  ## Global side data produced by the decoder, as a ``dict`` of
  ## :class:`av.sidedata.sidedata.Type` to ``bytes``.
  ##
  ## This is where stream-wide HDR metadata (mastering display, content
  ## light level) shows up after the first frame is decoded.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.decoded_side_data`.
  from py/av/sidedata/sidedata import Type
  let `out` = {:}
  for i in 0 ..< self.raw.nb_decoded_side_data:
    `out`[Type(self.raw.decoded_side_data[i].`type`)] = toPyBytes(self.raw.decoded_side_data[i].data, self.raw.decoded_side_data[i].size)
  `out`

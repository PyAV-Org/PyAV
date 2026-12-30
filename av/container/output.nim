import libav as lib
from av/container/core import Container, ContainerFlag, assertIdle, assertOpen, checkError, closeAllHeld, set_timeout, start_timeout
from av/packet import Packet, rebaseTime, refPadded
from av/stream import Stream, assertOpen, wrap_stream
from av/bitstream import BitStreamFilterContext
from av/codec/codec import Codec
from py/av/codec/codec import UnknownCodecError
from av/codec/context import CodecContext, CtxFlag, wrap_codec_context
from av/codec/hwaccel import HWAccel
from av/container/streams import StreamContainer, add_stream
from av/dictionary import Dictionary
from av/error import err_check
from av/utils import dict_to_avdict, to_avrational
from av/video/stream import VideoStream, applyDisplayMatrix
from libc/string import memcpy, memset
from py/av/dictionary import warn_unused_options
export Container, Packet, Stream

proc setCodecparExtradata(stream: ptr lib.AVStream, data: ptr uint8, size: cint) =
  let buf = cast[ptr cuchar](lib.av_malloc(size + lib.AV_INPUT_BUFFER_PADDING_SIZE))
  if buf == nil:
    raise MemoryError("Could not allocate extradata")

  memcpy(buf, data, csize_t(size))
  memset(buf + size, 0, lib.AV_INPUT_BUFFER_PADDING_SIZE)
  lib.av_freep(addr stream.codecpar.extradata)
  stream.codecpar.extradata = buf
  stream.codecpar.extradata_size = size

proc checkStreamAttrs(kwargs: PyDict) =
  ## Raises what setting the stream's own attributes would, while there is
  ## no stream yet: FFmpeg cannot remove one again.
  from py/av/stream import Discard  # here, as av.stream imports this module

  var number: cint
  var rational: lib.AVRational
  for k, v in kwargs:
    if k == "id":
      if v != nil:
        number = v
    elif k == "disposition":
      number = v
    elif k == "discard":
      number = cint(Discard(v))
    elif k == "time_base":
      to_avrational(v, rational)

proc setCodecAttrs(ctx: CodecContext, kwargs: PyDict) =
  # Everything but the stream's own attributes goes straight to the codec
  # context, since the stream passthroughs are deprecated.
  for k, v in kwargs:
    if k notin ("id", "disposition", "discard", "time_base"):
      setattr(ctx, k, v)
  checkStreamAttrs(kwargs)

proc setStreamAttrs(stream: Stream, kwargs: PyDict) =
  for k, v in kwargs:
    if k in ("id", "disposition", "discard", "time_base"):
      setattr(stream, k, v)

proc arm_write_timeout(selfArg: OutputContainer) =
  ## Start the write deadline, unless the output is a seekable file.
  ##
  ## FFmpeg checks the interrupt callback before every write, local files
  ## included, and a file's write time scales with its size: with
  ## ``movflags=faststart`` the trailer rewrites the whole thing. A deadline
  ## sized for a stalled peer would abandon a large file part-written rather
  ## than protect it, so only unseekable outputs, which are the ones that can
  ## stall indefinitely, get one.
  if selfArg.raw.pb == nil or (selfArg.raw.pb.seekable and lib.AVIO_SEEKABLE_NORMAL) != 0:
    return
  selfArg.set_timeout(selfArg.read_timeout)
  selfArg.start_timeout()

proc shareOptions(selfArg: OutputContainer, ctx: CodecContext) =
  ## Give a new stream's codec the container's `options`.
  ##
  ## Done when the stream is added, as encode() opens the codec on the first
  ## frame, before the header is written. The codec does not report which of
  ## them it leaves unused: start_encoding() does, across all their users.
  for k, v in selfArg.options:
    ctx.options.setdefault(k, v)
  ctx.sharedOptions = PySet(selfArg.options)

proc close_output(selfArg: OutputContainer) =
  if selfArg.raw == nil:
    return  # Already closed.
  var heldRes: cint = 0
  var entered = false
  try:
    # Muxing counts its own calls, and refuses while one is running.
    if selfArg.packetPtr != nil and selfArg.bufferedPackets:
      selfArg.flushBuffered()
    selfArg.blockingDepth += 1
    entered = true
    if cfStarted in selfArg.containerFlags and cfDone notin selfArg.containerFlags:
      # If the underlying Python IO file was already closed (e.g. during
      # GC finalization where cycle ordering is undefined), skip the
      # trailer.
      if selfArg.file != nil and getattr(selfArg.file.file, "closed", false):
        selfArg.containerFlags.incl cfDone
        return
      # We must only ever call av_write_trailer *once*, otherwise we get a
      # segmentation fault. Therefore no matter whether it succeeds or not
      # we must absolutely set enum.done.
      var ret: cint
      try:
        arm_write_timeout(selfArg)
        releaseGil:
          ret = lib.av_write_trailer(selfArg.raw)

        selfArg.checkError(ret)
      finally:
        if selfArg.file == nil and (selfArg.raw.oformat.flags and lib.AVFMT_NOFILE) == 0:
          # No fresh deadline: the trailer and this flush share one,
          # so closing cannot outlast the timeout. The point here is
          # to stop the flush hanging, not to report on it, so its
          # return goes unchecked as it always has.
          releaseGil:
            discard lib.avio_closep(addr selfArg.raw.pb)

        selfArg.set_timeout(nil)
        selfArg.containerFlags.incl cfDone
  finally:
    selfArg.streams = StreamContainer()
    # Drop the context so a closed output reports itself as closed:
    # Container._assert_open() tests for a NULL ptr, which demuxing gets
    # for free from avformat_close_input(). Muxing has no such call, and
    # without this every accessor kept working on a finished file.
    releaseGil:
      lib.avformat_free_context(selfArg.raw)
      selfArg.raw = nil

    # Files io_open made that the muxer left open (e.g. after a failed
    # trailer).
    heldRes = selfArg.closeAllHeld()
    if entered:
      selfArg.blockingDepth -= 1
  if heldRes < 0:
    selfArg.checkError(heldRes)

type OutputContainer* {.final.} = ref object of Container
  packetPtr: ptr lib.AVPacket
  extradataBsfs: PyDict
  bufferedPackets: PyListOf[Packet]

proc openOutput*(self: OutputContainer) =
  ## The rest of av.open() for writing, once Container's part is done.
  self.extradataBsfs = {:}
  self.bufferedPackets = []
  releaseGil:
    self.packetPtr = lib.av_packet_alloc()

  if self.packetPtr == nil:
    raise MemoryError("Could not allocate packet")

proc `=destroy`(self: OutputContainer) =
  releaseGil:
    lib.av_packet_free(addr self.packetPtr)

proc assertCanAddStream(self: OutputContainer) =
  self.assertOpen()
  # The header lists the streams, and the muxer has set itself up for them.
  if cfStarted in self.containerFlags:
    raise ValueError("Cannot add a stream after the header is written")

proc add_stream(self: OutputContainer, codec_name: PyObject, rate: PyObject = nil, options: OrNone[PyDict] = nil, hwaccel: OrNone[HWAccel] = nil, kwargs: PyKwargs): Stream {.def.} =
  ## add_stream(codec_name, rate=None, *, hwaccel=None)
  ##
  ## Creates a new stream from a codec name and returns it.
  ## Supports video, audio, and subtitle streams.
  ##
  ## :param codec_name: The name of a codec.
  ## :type codec_name: str
  ## :param dict options: Stream options.
  ## :param HWAccel hwaccel: Optional settings for hardware-accelerated encoding.
  ##     Only applies to video streams (e.g. ``h264_vaapi``); software frames
  ##     passed to :meth:`~av.codec.context.CodecContext.encode` are uploaded to
  ##     the device automatically.
  ## :param \**kwargs: Set attributes for the stream.
  ## :rtype: The new :class:`~av.stream.Stream`.
  ##
  ## .. warning::
  ##
  ##     Configure every output stream before muxing the first packet. Writing
  ##     the file header opens all stream codec contexts, after which structural
  ##     properties such as format, dimensions, layout, and rate cannot change.
  self.assertCanAddStream()
  let codec_obj = Codec(codec_name, "w")
  let codec = codec_obj.raw
  # Assert that this format supports the requested codec.
  if lib.avformat_query_codec(self.raw.oformat, codec.id, lib.FF_COMPLIANCE_NORMAL) == 0:
    raise ValueError(&"{self.format.name!r} format does not support {codec_obj.name!r} codec")

  var cTimeBase: lib.AVRational
  var cFramerate: lib.AVRational
  let hasTimeBase = "time_base" in kwargs
  if hasTimeBase:
    to_avrational(kwargs.pop("time_base"), cTimeBase)
  var cWidth: cint = 0
  var cHeight: cint = 0
  var cBitRate: int64 = 0
  var cBitRateTolerance: cint = 0
  var cSampleRate: cint = 48000
  if codec.`type` == lib.AVMEDIA_TYPE_VIDEO:
    to_avrational(pyOr(rate, 24), cFramerate)
    cWidth = kwargs.pop("width", 640)
    cHeight = kwargs.pop("height", 480)
    cBitRate = kwargs.pop("bit_rate", 0)
    cBitRateTolerance = kwargs.pop("bit_rate_tolerance", 128000)
  elif codec.`type` == lib.AVMEDIA_TYPE_AUDIO:
    if not (rate == nil or builtins.type(rate) is PyInt):
      raise TypeError("audio stream `rate` must be: int | None")

    cBitRate = kwargs.pop("bit_rate", 0)
    cBitRateTolerance = kwargs.pop("bit_rate_tolerance", 32000)
    if rate != nil:
      cSampleRate = rate
  # Set AVCodecContext values. The stream comes last, once nothing can
  # raise: FFmpeg cannot remove one again.
  var ctx: ptr lib.AVCodecContext = lib.avcodec_alloc_context3(codec)
  if ctx == nil:
    raise MemoryError("Could not allocate codec context")

  if hasTimeBase:
    ctx.time_base = cTimeBase
  # Now let's set some more sane video defaults
  if codec.`type` == lib.AVMEDIA_TYPE_VIDEO:
    ctx.pix_fmt = lib.AV_PIX_FMT_YUV420P
    ctx.width = cWidth
    ctx.height = cHeight
    ctx.bit_rate = cBitRate
    ctx.bit_rate_tolerance = cBitRateTolerance
    ctx.framerate = cFramerate
  # Some sane audio defaults
  elif codec.`type` == lib.AVMEDIA_TYPE_AUDIO:
    var `out`: ptr Const[void] = nil
    discard lib.avcodec_get_supported_config(nil, codec, lib.AV_CODEC_CONFIG_SAMPLE_FORMAT, 0, addr `out`, nil)
    if `out` != nil:
      ctx.sample_fmt = cast[ptr lib.AVSampleFormat](`out`)[0]
    ctx.bit_rate = cBitRate
    ctx.bit_rate_tolerance = cBitRateTolerance
    ctx.sample_rate = cSampleRate
    lib.av_channel_layout_default(addr ctx.ch_layout, 2)
  # Some formats want stream headers to be separate
  if (self.raw.oformat.flags and lib.AVFMT_GLOBALHEADER) != 0:
    ctx.flags = ctx.flags or lib.AV_CODEC_FLAG_GLOBAL_HEADER
  let streamTimeBase = ctx.time_base
  # The user-land context takes ownership of ctx.
  let py_codec_context = wrap_codec_context(ctx, codec, hwaccel)
  if options:
    py_codec_context.options.update(options)
  shareOptions(self, py_codec_context)
  setCodecAttrs(py_codec_context, kwargs)
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, codec)
  if stream == nil:
    raise MemoryError("Could not allocate stream")

  if codec.`type` == lib.AVMEDIA_TYPE_VIDEO:
    stream.avg_frame_rate = cFramerate
    stream.time_base = streamTimeBase
  elif codec.`type` == lib.AVMEDIA_TYPE_AUDIO:
    stream.time_base = streamTimeBase
  # Initialise stream codec parameters to populate the codec type.
  #
  # Subsequent changes to the codec context will be applied just before
  # encoding starts in `start_encoding()`.
  err_check(lib.avcodec_parameters_from_context(stream.codecpar, ctx))
  result = wrap_stream(self, stream, py_codec_context)
  self.streams.add_stream(result)
  setStreamAttrs(result, kwargs)

proc add_mux_stream(self: OutputContainer, codec_name: PyStr, rate: PyObject = nil, kwargs: PyKwargs): Stream {.def.} =
  ## add_mux_stream(codec_name, rate=None)
  ##
  ## Creates a new stream for muxing pre-encoded data without creating a
  ## :class:`.CodecContext`. Use this when you want to mux packets that were
  ## already encoded externally and no encoding/decoding is needed.
  ##
  ## :param codec_name: The name of a codec.
  ## :type codec_name: str
  ## :param \**kwargs: Set attributes for the stream (e.g. ``width``, ``height``,
  ##     ``time_base``).
  ## :rtype: The new :class:`~av.stream.Stream`.
  self.assertCanAddStream()
  # Find the codec to get its id and type (try encoder first, then decoder).
  let cCodecName: ptr cchar = codec_name
  var codec: ptr Const[lib.AVCodec] = lib.avcodec_find_encoder_by_name(cCodecName)
  var codecDescriptor: ptr Const[lib.AVCodecDescriptor] = nil
  if codec == nil:
    codec = lib.avcodec_find_decoder_by_name(cCodecName)
  if codec == nil:
    codecDescriptor = lib.avcodec_descriptor_get_by_name(cCodecName)
    if codecDescriptor == nil:
      raise ValueError(&"Unknown codec: {codec_name!r}")

  var codecId: lib.AVCodecID
  var codecType: lib.AVMediaType
  if codec != nil:
    codecId = codec.id
    codecType = codec.`type`
  else:
    codecId = codecDescriptor.id
    codecType = codecDescriptor.`type`
  # Assert that this format supports the requested codec.
  if lib.avformat_query_codec(self.raw.oformat, codecId, lib.FF_COMPLIANCE_NORMAL) == 0:
    raise ValueError(&"{self.format.name!r} format does not support {codec_name!r} codec")

  var cRate: lib.AVRational
  var cWidth: cint = 0
  var cHeight: cint = 0
  var cSampleRate: cint = 0
  if codecType == lib.AVMEDIA_TYPE_VIDEO:
    if rate != nil:
      to_avrational(rate, cRate)
    cWidth = kwargs.pop("width", 0)
    cHeight = kwargs.pop("height", 0)
  elif codecType == lib.AVMEDIA_TYPE_AUDIO:
    if rate != nil and builtins.type(rate) isnot PyInt:
      raise TypeError("audio stream `rate` must be: int | None")

    if rate != nil:
      cSampleRate = rate
  # A stream cannot be removed again, so these raise before there is one.
  checkStreamAttrs(kwargs)
  # Create stream with no codec context.
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, nil)
  if stream == nil:
    raise MemoryError("Could not allocate stream")

  stream.codecpar.codec_id = codecId
  stream.codecpar.codec_type = codecType
  if codecType == lib.AVMEDIA_TYPE_VIDEO:
    stream.codecpar.width = cWidth
    stream.codecpar.height = cHeight
    if rate != nil:
      stream.avg_frame_rate = cRate
  elif codecType == lib.AVMEDIA_TYPE_AUDIO and rate != nil:
    stream.codecpar.sample_rate = cSampleRate
  # Construct the user-land stream (no codec context).
  result = wrap_stream(self, stream, nil)
  self.streams.add_stream(result)
  for k, v in kwargs:
    setattr(result, k, v)

proc add_stream_from_template(self: OutputContainer, `template`: Stream, opaque: OrNone[PyBool] = nil, kwargs: PyKwargs): Stream {.def.} =
  ## Creates a new stream from a template. Supports video, audio, subtitle, data and attachment streams.
  ##
  ## :param template: Copy codec from another :class:`~av.stream.Stream` instance.
  ## :param opaque: If True, copy opaque data from the template's codec context.
  ## :param \**kwargs: Set attributes for the stream.
  ## :rtype: The new :class:`~av.stream.Stream`.
  self.assertCanAddStream()
  var opaque = opaque
  self.assertOpen()
  `template`.container.assertOpen()
  if opaque == nil:
    opaque = `template`.`type` != "video"
  if `template`.cctx == nil:
    return self.`_ add_stream_without_codec_from_template`(`template`, **kwargs)
  var codec_obj: Codec
  if opaque:
    # Copy ctx from template.
    codec_obj = `template`.cctx.codec
  else:
    # Construct new codec object. A decoder's name may not be an encoder's,
    # such as libdav1d, so then look for an encoder of the codec itself. With
    # none, keep the decoder, which is enough to remux.
    codec_obj = `template`.cctx.codec
    try:
      codec_obj = Codec(codec_obj.name, "w")
    except UnknownCodecError:
      try:
        codec_obj = Codec(codec_obj.canonical_name, "w")
      except UnknownCodecError:
        discard
  var codec: ptr Const[lib.AVCodec] = codec_obj.raw
  # Assert that this format supports the requested codec.
  if lib.avformat_query_codec(self.raw.oformat, codec.id, lib.FF_COMPLIANCE_NORMAL) == 0:
    raise ValueError(&"{self.format.name!r} format does not support {codec_obj.name!r} codec")

  # Set AVCodecContext values. The stream comes last, once nothing can
  # raise: FFmpeg cannot remove one again.
  var ctx: ptr lib.AVCodecContext = lib.avcodec_alloc_context3(codec)
  if ctx == nil:
    raise MemoryError("Could not allocate codec context")

  try:
    err_check(lib.avcodec_parameters_to_context(ctx, `template`.raw.codecpar))
    # Reset the codec tag assuming we are remuxing.
    ctx.codec_tag = 0
    # Copy the template's stream time_base
    ctx.time_base = `template`.raw.time_base
    # Some formats want stream headers to be separate
    if (self.raw.oformat.flags and lib.AVFMT_GLOBALHEADER) != 0:
      ctx.flags = ctx.flags or lib.AV_CODEC_FLAG_GLOBAL_HEADER
    # Copy flags If we're creating a new codec object. This fixes some
    # muxing issues. Overwriting the flag set just above is intentional.
    if not opaque:
      ctx.flags = `template`.cctx.flags
  except Exception:
    # Nothing owns ctx until wrap_codec_context() below.
    lib.avcodec_free_context(addr ctx)
    raise

  # The user-land context takes ownership of ctx.
  let py_codec_context = wrap_codec_context(ctx, codec, nil)
  py_codec_context.ctxFlags.incl templateInitialized
  setCodecAttrs(py_codec_context, kwargs)
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, codec)
  if stream == nil:
    raise MemoryError("Could not allocate stream")

  stream.time_base = `template`.raw.time_base
  stream.sample_aspect_ratio = `template`.raw.sample_aspect_ratio
  stream.avg_frame_rate = `template`.raw.avg_frame_rate
  stream.disposition = `template`.raw.disposition
  # Initialize stream codec parameters to populate the codec type.
  # Subsequent changes to the codec context will be applied just
  # before encoding starts in `start_encoding()`.
  err_check(lib.avcodec_parameters_from_context(stream.codecpar, ctx))
  result = wrap_stream(self, stream, py_codec_context)
  self.streams.add_stream(result)
  setStreamAttrs(result, kwargs)

proc `_ add_stream_without_codec_from_template`(self: OutputContainer, `template`: Stream, kwargs: PyKwargs): Stream {.def.} =
  self.assertCanAddStream()
  `template`.assertOpen()
  let codecType = `template`.raw.codecpar.codec_type
  if codecType notin {lib.AVMEDIA_TYPE_ATTACHMENT, lib.AVMEDIA_TYPE_DATA}:
    raise ValueError(&"template stream of type {`template`.`type`} has no codec context")

  checkStreamAttrs(kwargs)
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, nil)
  if stream == nil:
    raise MemoryError("Could not allocate stream")

  err_check(lib.avcodec_parameters_copy(stream.codecpar, `template`.raw.codecpar))
  # Drop a codec tag the output format maps to another codec, as the ffmpeg
  # CLI does when stream copying: the muxer would reject it.
  let tags = self.raw.oformat.codec_tag
  var formatTag: cuint
  if tags != nil and lib.av_codec_get_id(tags, stream.codecpar.codec_tag) != stream.codecpar.codec_id and lib.av_codec_get_tag2(tags, stream.codecpar.codec_id, formatTag) != 0:
    stream.codecpar.codec_tag = 0
  # Mirror basic properties that are not derived from a codec context.
  stream.time_base = `template`.raw.time_base
  # mov's tmcd track needs it.
  stream.avg_frame_rate = `template`.raw.avg_frame_rate
  stream.start_time = `template`.raw.start_time
  stream.duration = `template`.raw.duration
  stream.disposition = `template`.raw.disposition
  result = wrap_stream(self, stream, nil)
  self.streams.add_stream(result)
  result.metadata = PyDict(`template`.metadata)
  for k, v in kwargs:
    setattr(result, k, v)

proc add_attachment(self: OutputContainer, name, mimetype: PyStr, data: PyBytes): Stream {.def.} =
  ## Create an attachment stream and embed its payload into the container header.
  ##
  ## - Only supported by formats that support attachments (e.g. Matroska).
  ## - No per-packet muxing is required; attachments are written at header time.
  self.assertCanAddStream()
  # Encoded before there is a stream, which cannot be removed again.
  let cName: PyBytes = name.encode()
  let cMimetype: PyBytes = mimetype.encode()
  if len(data) > high(cint) - lib.AV_INPUT_BUFFER_PADDING_SIZE:
    raise OverflowError("Attachment data is too large")

  # Create stream with no codec (attachments are codec-less).
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, nil)
  if stream == nil:
    raise MemoryError("Could not allocate stream")

  stream.codecpar.codec_type = lib.AVMEDIA_TYPE_ATTACHMENT
  stream.codecpar.codec_id = lib.AV_CODEC_ID_NONE
  # The payload is stored as codecpar.extradata, with FFmpeg's zeroed padding.
  if data:
    setCodecparExtradata(stream, cast[ptr uint8](cast[ptr cchar](data)), cast[cint](len(data)))
  # Wrap as user-land stream.
  let meta_ptr = addr stream.metadata
  err_check(lib.av_dict_set(meta_ptr, "filename", cName, 0))
  err_check(lib.av_dict_set(meta_ptr, "mimetype", cMimetype, 0))
  result = wrap_stream(self, stream, nil)
  self.streams.add_stream(result)

proc add_data_stream(self: OutputContainer, codec_name: PyObject = nil, options: OrNone[PyDict] = nil): Stream {.def.} =
  ## add_data_stream(codec_name=None)
  ##
  ## Creates a new data stream and returns it.
  ##
  ## :param codec_name: Optional name of the data codec (e.g. 'klv')
  ## :type codec_name: str | None
  ## :param dict options: Stream options.
  ## :rtype: The new :class:`~av.data.stream.DataStream`.
  self.assertCanAddStream()
  var codec: ptr Const[lib.AVCodec] = nil
  var codecDescriptor: ptr Const[lib.AVCodecDescriptor] = nil
  if codec_name != nil:
    let cCodecName: ptr cchar = codec_name
    codec = lib.avcodec_find_encoder_by_name(cCodecName)
    if codec == nil:
      codec = lib.avcodec_find_decoder_by_name(cCodecName)
    if codec == nil:
      codecDescriptor = lib.avcodec_descriptor_get_by_name(cCodecName)
      if codecDescriptor == nil:
        raise ValueError(&"Unknown data codec: {codec_name}")

    # Verify format supports this codec
    let codec_id = (if codec != nil: codec.id else: codecDescriptor.id)
    if lib.avformat_query_codec(self.raw.oformat, codec_id, lib.FF_COMPLIANCE_NORMAL) == 0:
      raise ValueError(&"{self.format.name!r} format does not support {codec_name!r} codec")

  if options and codec == nil:
    raise ValueError("a data stream without a codec context takes no options")

  # The context first, so a failure here does not orphan a stream.
  var ctx: ptr lib.AVCodecContext = nil
  if codec != nil:
    ctx = lib.avcodec_alloc_context3(codec)
    if ctx == nil:
      raise MemoryError("Could not allocate codec context")

  # Create new stream in the AVFormatContext
  var stream: ptr lib.AVStream = lib.avformat_new_stream(self.raw, codec)
  if stream == nil:
    lib.avcodec_free_context(addr ctx)
    raise MemoryError("Could not allocate stream")

  if codec != nil:
    # Some formats want stream headers to be separate
    if (self.raw.oformat.flags and lib.AVFMT_GLOBALHEADER) != 0:
      ctx.flags = ctx.flags or lib.AV_CODEC_FLAG_GLOBAL_HEADER
    # Initialize stream codec parameters
    try:
      err_check(lib.avcodec_parameters_from_context(stream.codecpar, ctx))
    except Exception:
      # Nothing owns ctx until wrap_codec_context() below.
      lib.avcodec_free_context(addr ctx)
      raise
  else:
    # No codec available - set basic parameters for data stream
    stream.codecpar.codec_type = lib.AVMEDIA_TYPE_DATA
    if codecDescriptor != nil:
      stream.codecpar.codec_id = codecDescriptor.id
  # Construct the user-land stream
  var py_codec_context: OrNone[CodecContext] = nil
  if ctx != nil:
    py_codec_context = wrap_codec_context(ctx, codec, nil)
  result = wrap_stream(self, stream, py_codec_context)
  self.streams.add_stream(result)
  if py_codec_context != nil:
    if options:
      py_codec_context.options.update(options)
    shareOptions(self, py_codec_context)

proc finalizeForOutput(stream: Stream) =
  dict_to_avdict(addr stream.raw.metadata, stream.metadata)
  if stream.cctx == nil:
    return
  if stream.raw.time_base.num == 0:
    stream.raw.time_base = stream.cctx.raw.time_base
  # It prefers if we pass it parameters via this other object. Let's just copy what we want.
  err_check(lib.avcodec_parameters_from_context(stream.raw.codecpar, stream.cctx.raw))
  if stream of VideoStream:
    # A stream from a template has neither in its codec context when the
    # container kept them (mov's pasp), and keeps the template's.
    if stream.cctx.raw.framerate.num != 0:
      stream.raw.avg_frame_rate = stream.cctx.raw.framerate
    # Muxers that do not write the bitstream's read the stream's.
    if stream.cctx.raw.sample_aspect_ratio.num != 0:
      stream.raw.sample_aspect_ratio = stream.cctx.raw.sample_aspect_ratio
    # avcodec_parameters_from_context() overwrites codecpar.coded_side_data,
    # so inject the display matrix after it, before avformat_write_header().
    if stream.hasDisplayMatrix:
      stream.applyDisplayMatrix()

method start_encoding(self: OutputContainer) {.cpdef.} =
  ## Write the file header! Called automatically.
  self.assertOpen()
  if cfStarted in self.containerFlags:
    return
  self.assertIdle()
  if cfHeaderFailed in self.containerFlags:
    # The muxer has set itself up once; FFmpeg cannot do that again.
    raise RuntimeError("Cannot write the header again after it failed")

  # TODO: This does NOT handle options coming from 3 sources.
  # This is only a rough approximation of what would be cool to do.
  let used_options: PySetOf[PyStr] = PySet()
  # Finalize and open all streams.
  for stream in self.streams:
    let ctx = stream.cctx
    if ctx != nil and templateInitialized notin ctx.ctxFlags:
      # encode() may have opened it already; either way, what it
      # left in its options it did not use.
      ctx.open(strict = false)
      for k in self.options:
        if k notin ctx.options:
          used_options.add(k)
    stream.finalizeForOutput()
  # Open the output file, if needed.
  let name = self.raw.url
  var ret: cint
  var openedPb: bool = false
  var all_options: Dictionary
  var options: Dictionary
  var optionsPtr: ptr ptr lib.AVDictionary
  self.set_timeout(self.open_timeout)
  self.start_timeout()
  self.blockingDepth += 1
  try:
    all_options = Dictionary(self.options, self.container_options)
    options = all_options.copy()
    optionsPtr = addr options.raw
    if self.raw.pb == nil and (self.raw.oformat.flags and lib.AVFMT_NOFILE) == 0:
      # avio_open() would pass the protocol a NULL interrupt
      # callback, so a stalled connect could never be timed out.
      releaseGil:
        ret = lib.avio_open2(addr self.raw.pb, name, lib.AVIO_FLAG_WRITE, addr self.raw.interrupt_callback, optionsPtr)

      self.checkError(ret)
      openedPb = true
    # Copy the metadata dict.
    dict_to_avdict(addr self.raw.metadata, self.metadata)
    releaseGil:
      ret = lib.avformat_write_header(self.raw, optionsPtr)

    try:
      self.checkError(ret)
    except Exception:
      self.containerFlags.incl cfHeaderFailed
      # started is never set, so close_output() will not close pb.
      # Nothing else will either, and a stalled header write is an
      # expected path now that it can time out.
      if openedPb:
        releaseGil:
          discard lib.avio_closep(addr self.raw.pb)

      raise
  finally:
    self.blockingDepth -= 1
    self.set_timeout(nil)
  # Track option usage...
  for k in all_options:
    if k notin options:
      used_options.add(k)
  # ... and warn if any weren't used.
  let unused = PyDict()
  for k, v in self.options:
    if k notin used_options:
      unused[k] = v
  warn_unused_options("No encoder or the muxer", unused)
  let unusedByMuxer = PyDict()
  for k, v in self.container_options:
    if k in options:
      unusedByMuxer[k] = v
  warn_unused_options("The muxer", unusedByMuxer)
  self.containerFlags.incl cfStarted

proc supported_codecs(self: OutputContainer): PySetOf[PyStr] {.def, property.} =
  ## Returns a set of all codecs this format supports.
  self.assertOpen()
  var codec: ptr Const[lib.AVCodec] = nil
  var opaque: pointer = nil
  while true:
    codec = lib.av_codec_iterate(addr opaque)
    if codec == nil:
      break
    if lib.avformat_query_codec(self.raw.oformat, codec.id, lib.FF_COMPLIANCE_NORMAL) == 1:
      result.add(codec.name)

proc default_video_codec(self: OutputContainer): PyStr {.def, property.} =
  ## Returns the default video codec this container recommends.
  lib.avcodec_get_name(self.format.optr.video_codec)

proc default_audio_codec(self: OutputContainer): PyStr {.def, property.} =
  ## Returns the default audio codec this container recommends.
  lib.avcodec_get_name(self.format.optr.audio_codec)

proc default_subtitle_codec(self: OutputContainer): PyStr {.def, property.} =
  ## Returns the default subtitle codec this container recommends.
  lib.avcodec_get_name(self.format.optr.subtitle_codec)

method close(self: OutputContainer) {.cpdef.} =
  ## Write the trailer (if encoding was started) and close the output,
  ## releasing the underlying resources.
  ##
  ## :raises RuntimeError: If called while another thread is writing to it.
  if self.blockingDepth != 0:
    # _blocking_depth counts the libav calls in flight without the GIL.
    # Another thread is inside one, so freeing the context here would
    # be a use-after-free. Pass ``timeout`` to :func:`av.open` to give
    # up on an open that never connects.
    raise RuntimeError("Cannot close an OutputContainer while another thread is writing to it")

  close_output(self)

proc mux(self: OutputContainer, packets: PyObject) {.def.} =
  # We accept either a Packet, or a sequence of packets. This should smooth out
  # the transition to the new encode API which returns a sequence of packets.
  if packets of Packet:
    self.mux_one(packets)
  else:
    for packet in packets:
      if not (packet of Packet):
        raise TypeError(&"mux() takes packets, not {builtins.type(packet).`=name`}")

      self.mux_one(packet)

proc mux_one(self: OutputContainer, packet: Packet) {.def.} =
  ## Mux a single :class:`.Packet` into the output.
  ##
  ## Usually called via :meth:`mux` instead.
  self.assertOpen()
  # Packets still held after a failed flush go out first, to keep the order.
  if cfStarted notin self.containerFlags or self.bufferedPackets:
    # Checked now: a buffered packet would only fail once it is flushed.
    if packet.raw.stream_index < 0 or cast[cuint](packet.raw.stream_index) >= self.raw.nb_streams:
      raise ValueError("Bad Packet stream_index.")

    if self.bufferForExtradata(packet):
      return
  self.muxPacket(packet)

proc muxPacket(self: OutputContainer, packet: Packet) =
  self.assertIdle()
  self.start_encoding()
  # Assert the packet is in stream time.
  if packet.raw.stream_index < 0 or cast[cuint](packet.raw.stream_index) >= self.raw.nb_streams:
    raise ValueError("Bad Packet stream_index.")

  var stream: ptr lib.AVStream = self.raw.streams[packet.raw.stream_index]
  packet.rebaseTime(stream.time_base)
  # Make another reference to the packet, as `av_interleaved_write_frame()`
  # takes ownership of the reference.
  self.checkError(packet.refPadded(self.packetPtr))
  var ret: cint
  arm_write_timeout(self)
  self.blockingDepth += 1
  try:
    releaseGil:
      ret = lib.av_interleaved_write_frame(self.raw, self.packetPtr)
  finally:
    self.blockingDepth -= 1
    self.set_timeout(nil)
  self.checkError(ret)

proc bufferForExtradata(self: OutputContainer, packet: Packet): bool =
  ## Buffer ``packet`` until extradata is known for all mux streams that
  ## need it. Returns True if the packet was buffered (caller should stop).
  if cfExtradataPlanned notin self.containerFlags:
    self.containerFlags.incl cfExtradataPlanned
    if (self.raw.oformat.flags and lib.AVFMT_GLOBALHEADER) != 0:
      for stream in self.streams:
        if stream.cctx == nil and stream.raw.codecpar.extradata == nil:
          try:
            self.extradataBsfs[stream.raw.index] =
              BitStreamFilterContext("extract_extradata", in_stream = stream)
          except Exception:
            discard  # Codec does not support extradata extraction.
  if not self.extradataBsfs and not self.bufferedPackets:
    return false  # Nothing to wait for; mux normally.
  self.tryExtractExtradata(packet)
  # Hold our own reference: the caller is free to reuse its packet.
  let held = Packet()
  self.checkError(packet.refPadded(held.raw))
  held.itsStream = packet.itsStream
  self.bufferedPackets.append(held)
  if self.extradataBsfs:
    return true  # Still waiting on some stream's extradata.
  # All extradata is resolved: write the header and mux the held packets.
  self.flushBuffered()
  true

proc flushBuffered(self: OutputContainer) =
  # The header first, and one packet at a time, so that a failure only
  # drops the packet that failed. Without a header, none can be written.
  var started = false
  try:
    self.start_encoding()
    started = true
  finally:
    if not started:
      self.bufferedPackets = []
  while len(self.bufferedPackets) > 0:
    let packet: Packet = self.bufferedPackets.pop(0)
    self.muxPacket(packet)

proc tryExtractExtradata(self: OutputContainer, packet: Packet) =
  let idx: cint = packet.raw.stream_index
  if idx notin self.extradataBsfs:
    return
  let bsf_wrapper: BitStreamFilterContext = self.extradataBsfs[idx]
  let bsf: ptr lib.AVBSFContext = bsf_wrapper.raw
  var tmp: ptr lib.AVPacket = lib.av_packet_alloc()
  if tmp == nil:
    raise MemoryError("Could not allocate packet")

  var size: csize_t = 0
  var sd: ptr uint8
  try:
    # Clone the packet so the filter does not consume the caller's data.
    if packet.refPadded(tmp) < 0:
      return
    if lib.av_bsf_send_packet(bsf, tmp) < 0:
      lib.av_packet_unref(tmp)  # send failed; we still own the ref
      return
    # The filter rejects packets that are already length-prefixed rather
    # than annex-b, returning an error here; treat that and EOF/EAGAIN
    # alike as "no in-band extradata".
    while lib.av_bsf_receive_packet(bsf, tmp) == 0:
      sd = lib.av_packet_get_side_data(tmp, lib.AV_PKT_DATA_NEW_EXTRADATA, addr size)
      if sd != nil and size > 0:
        setCodecparExtradata(self.raw.streams[idx], sd, cast[cint](size))
        lib.av_packet_unref(tmp)
        break
      lib.av_packet_unref(tmp)
  finally:
    lib.av_packet_free(addr tmp)
    # A stream's first packet is the only reliable place to find in-band
    # parameter sets, so stop waiting on this stream regardless of the
    # result, falling back to the muxer's default behavior.
    discard self.extradataBsfs.pop(idx)

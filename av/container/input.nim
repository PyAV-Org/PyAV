import libav as lib
from av/container/core import Container, ContainerFlag, assertOpen, checkError, closeAllHeld, set_timeout, start_timeout
from av/stream import Stream, wrap_stream
from av/codec/context import CodecContext, wrap_codec_context
from av/codec/hwaccel import HWAccel
from av/container/pyio import PyIOFile
from av/container/streams import StreamContainer, add_stream
from av/dictionary import Dictionary
from av/packet import Packet
from av/utils import avdict_to_dict
from libc/stdlib import free, malloc
from py/av/stream import Discard
export Container, Stream

var cinitBypassSentinel: PyObject = PyObject()
proc supportsDeviceType(codec: ptr Const[lib.AVCodec], device_type: cint): bool {.raises: [].} =
  var config: ptr Const[lib.AVCodecHWConfig]
  var i: cint = 0
  while true:
    config = lib.avcodec_get_hw_config(codec, i)
    if config == nil:
      return false
    if (config.methods and lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX) != 0 and cint(config.device_type) == device_type:
      return true
    i += 1

proc findDecoder(codec_id: lib.AVCodecID, hwaccel: OrNone[HWAccel]): ptr Const[lib.AVCodec] {.raises: [].} =
  # avcodec_find_decoder() returns the first decoder registered for the codec,
  # which is not always one that can use the requested device: for AV1 it is
  # libdav1d when FFmpeg is built with it, while the hwaccels belong to the
  # native decoder. Prefer the default, and only look further when it cannot
  # use the device and software decoding is not allowed: a decoder like the
  # native AV1 one cannot decode at all on a device without support for the
  # codec, so with fallback allowed the default decoder is the safe choice.
  let codec: ptr Const[lib.AVCodec] = lib.avcodec_find_decoder(codec_id)
  if hwaccel == nil or hwaccel.allow_software_fallback or codec == nil or supportsDeviceType(codec, hwaccel.itsDeviceType):
    return codec
  var other: ptr Const[lib.AVCodec]
  var opaque: pointer = nil
  while true:
    other = lib.av_codec_iterate(addr opaque)
    if other == nil:
      return codec
    if other.id == codec_id and lib.av_codec_is_decoder(other) != 0 and supportsDeviceType(other, hwaccel.itsDeviceType):
      return other

proc close_input(selfArg: InputContainer): cint =
  selfArg.streams = StreamContainer()
  # ptr can be NULL here: loudnorm.stats() takes the context over.
  if cfInputWasOpened notin selfArg.containerFlags or selfArg.raw == nil:
    selfArg.containerFlags.excl cfInputWasOpened
    return 0
  releaseGil:
    # This causes `self.ptr` to be set to NULL.
    lib.avformat_close_input(addr selfArg.raw)

  selfArg.containerFlags.excl cfInputWasOpened
  # With io_open, AVFMT_FLAG_CUSTOM_IO stops avformat_close_input() from
  # avio_close()ing the main input, which would crash on our AVIOContext, so
  # close it, and any other file FFmpeg left open, the way io_close2 would.
  selfArg.closeAllHeld()

type InputContainer* {.final.} = ref object of Container

proc `=cinit`(self: InputContainer, args: varargs[PyObject], kwargs: PyKwargs) =
  var py_codec_context: CodecContext
  var stream: ptr lib.AVStream
  var codec: ptr Const[lib.AVCodec]
  var codecContext: ptr lib.AVCodecContext
  var ret: cint
  # Hand `options` to every stream that is already known. Only allocate
  # c_options when they are: some formats (e.g. MPEG) do not expose their
  # streams until avformat_find_stream_info has run.
  var cOptions: ptr ptr lib.AVDictionary = nil
  var base_dict: Dictionary
  let nbStreamsBefore = self.raw.nb_streams
  if self.options and nbStreamsBefore > 0:
    base_dict = Dictionary(self.options)
    cOptions = cast[ptr ptr lib.AVDictionary](malloc(nbStreamsBefore * sizeof(pointer)))
    if cOptions == nil:
      raise MemoryError()

    for i in 0 ..< nbStreamsBefore:
      cOptions[i] = nil
      discard lib.av_dict_copy(addr cOptions[i], base_dict.raw, 0)
  self.set_timeout(self.open_timeout)
  self.start_timeout()
  releaseGil:
    ret = lib.avformat_find_stream_info(self.raw, cOptions)

  self.set_timeout(nil)
  if cOptions != nil:
    for i in 0 ..< nbStreamsBefore:
      lib.av_dict_free(addr cOptions[i])
    free(cOptions)
  self.checkError(ret)
  var at_least_one_accelerated_context = false
  self.streams = StreamContainer()
  for i in 0 ..< self.raw.nb_streams:
    stream = self.raw.streams[i]
    codec = findDecoder(stream.codecpar.codec_id, self.hwaccel)
    if codec != nil:
      codecContext = lib.avcodec_alloc_context3(codec)
      if codecContext == nil:
        raise MemoryError()

      ret = lib.avcodec_parameters_to_context(codecContext, stream.codecpar)
      if ret < 0:
        lib.avcodec_free_context(addr codecContext)
        self.checkError(ret)
      codecContext.pkt_timebase = stream.time_base
      py_codec_context = wrap_codec_context(codecContext, codec, self.hwaccel)
      if py_codec_context.is_hwaccel:
        at_least_one_accelerated_context = true
    else:
      # no decoder is available
      py_codec_context = nil
    self.streams.add_stream(wrap_stream(self, stream, py_codec_context))
  if self.hwaccel != nil and not self.hwaccel.allow_software_fallback and not at_least_one_accelerated_context:
    raise RuntimeError("Hardware accelerated decode requested but no stream is compatible")

  self.itsMetadata = avdict_to_dict(self.raw.metadata)

proc `=destroy`(self: InputContainer) =
  if close_input(self) < 0:
    try:
      self.checkError(-1)
    except Exception:
      discard  # Nowhere to raise to; don't leave the exception stashed.

proc start_time(self: InputContainer): OrNone[PyInt] {.def, property.} =
  ## Position of the first frame, in ``AV_TIME_BASE`` fractional seconds, or
  ## ``None`` if unknown.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.start_time`.
  self.assertOpen()
  if self.raw.start_time != lib.AV_NOPTS_VALUE: self.raw.start_time
  else: nil

proc start_time_realtime(self: InputContainer): OrNone[PyInt] {.def, property.} =
  ## Start time of the stream in real world time, in microseconds since the
  ## Unix epoch, or ``None`` if unknown.
  ##
  ## Only a few demuxers know this; RTSP computes it from RTCP sender reports,
  ## which is what makes it useful for aligning analytics with a camera's clock.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.start_time_realtime`.
  self.assertOpen()
  if self.raw.start_time_realtime != lib.AV_NOPTS_VALUE: self.raw.start_time_realtime
  else: nil

proc duration(self: InputContainer): OrNone[PyInt] {.def, property.} =
  ## Duration of the container, in ``AV_TIME_BASE`` fractional seconds, or
  ## ``None`` if unknown.
  ##
  ## See :attr:`duration_estimation_method` for how this was computed.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.duration`.
  self.assertOpen()
  if self.raw.duration != lib.AV_NOPTS_VALUE: self.raw.duration
  else: nil

proc bit_rate(self: InputContainer): int64 {.def, property.} =
  ## Total stream bit rate, in bits per second, or ``0`` if unavailable.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.bit_rate`.
  self.assertOpen()
  self.raw.bit_rate

proc size(self: InputContainer): OrNone[PyInt] {.def, property.} =
  ## Size of the input in bytes, or ``None`` if it cannot be determined.
  ##
  ## A non-seekable input, such as a pipe or a file-like object without
  ## ``seek``, has no size to report.
  ##
  ## Wraps :ffmpeg:`avio_size`.
  self.assertOpen()
  let size = lib.avio_size(self.raw.pb)
  if size >= 0: size else: nil

proc programs(self: InputContainer): PyTuple {.def, property.} =
  ## The programs in this container, such as the channels of an MPEG-TS
  ## broadcast. Empty for formats without programs.
  ##
  ## :type: tuple[Program, ...]
  self.assertOpen()
  var programs = PyList()
  for i in 0 ..< self.raw.nb_programs:
    programs.add wrap_program(self, cint(i))
  PyTuple(programs)

proc probe_score(self: InputContainer): cint {.def, property.} =
  ## How confident FFmpeg was when it detected the input format, from 0 to 100.
  ##
  ## Low scores mean the format was a guess. It is 0 when ``format=`` was
  ## given, since no probing happens.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.probe_score`.
  self.assertOpen()
  self.raw.probe_score

proc duration_estimation_method(self: InputContainer): OrNone[PyStr] {.def, property.} =
  ## How FFmpeg worked out :attr:`duration`, or ``None`` if it is unknown.
  ##
  ## - ``"pts"``: from the timestamps of the packets, which is accurate.
  ## - ``"stream"``: from a stream with a known duration.
  ## - ``"bitrate"``: from the file size and bitrate, which can be far off,
  ##   especially for variable bitrate files.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.duration_estimation_method`.
  ##
  ## :type: Literal["pts", "stream", "bitrate"] | None
  self.assertOpen()
  if self.raw.duration == lib.AV_NOPTS_VALUE:
    return nil
  let `method` = self.raw.duration_estimation_method
  if `method` == lib.AVFMT_DURATION_FROM_PTS:
    return "pts"
  if `method` == lib.AVFMT_DURATION_FROM_STREAM: "stream"
  else: "bitrate"

method close(self: InputContainer) {.cpdef.} =
  ## Close the input, releasing the underlying resources.
  ##
  ## :raises RuntimeError: If called while a blocking read is in progress
  ##     (e.g. on another thread).
  if self.blockingDepth:
    # Another thread, or this container's own file object, is inside a
    # libav read: freeing the context here would be a use-after-free.
    raise RuntimeError("Cannot close an InputContainer while it is reading")

  let res = close_input(self)
  if res < 0:
    self.checkError(res)

iterator demux(self: InputContainer, args: varargs[PyObject], kwargs: PyKwargs): PyObject {.def.} =
  ## demux(streams=None, video=None, audio=None, subtitles=None, data=None)
  ##
  ## Yields a series of :class:`.Packet` from the given set of :class:`.Stream`::
  ##
  ##     for packet in container.demux():
  ##         # Do something with `packet`, often:
  ##         for frame in packet.decode():
  ##             # Do something with `frame`.
  ##
  ## .. seealso:: :meth:`.StreamContainer.get` for the interpretation of
  ##     the arguments.
  ##
  ## .. note:: The last packets are dummy packets that when decoded will drain the decoders.
  self.assertOpen()
  let streams: PyListOf[Stream] = self.streams.get(*args, **kwargs)
  let nbStreams = self.raw.nb_streams
  if nbStreams == 0:
    return
  let includeStream = cast[ptr uint8](malloc(nbStreams * sizeof(uint8)))
  if includeStream == nil:
    raise MemoryError()

  var i: cuint
  var packet: Packet
  var readPacket: ptr lib.AVPacket
  var ret: cint
  self.set_timeout(self.read_timeout)
  try:
    for i in 0 ..< nbStreams:
      includeStream[i] = 0
    for stream in streams:
      i = cuint(stream.index)
      if i >= nbStreams:
        raise ValueError(&"stream index {i} out of range")

      includeStream[i] = 1
    # Pre-allocate a AVPacket that is reused as the read buffer.
    releaseGil:
      readPacket = lib.av_packet_alloc()

    if readPacket == nil:
      raise MemoryError("Could not allocate packet")

    while true:
      # The container may have been closed while this generator was
      # suspended at a yield.
      self.assertOpen()
      # Reset the read buffer
      lib.av_packet_unref(readPacket)

      try:
        self.start_timeout()
        self.blockingDepth += 1
        try:
          releaseGil:
            ret = lib.av_read_frame(self.raw, readPacket)
        finally:
          self.blockingDepth -= 1

        self.checkError(ret)
      except EOFError:
        break
      # If AVFMTCTX_NOHEADER is set in ctx_flags, then new streams
      # may also appear in av_read_frame(). They are past the end of
      # include_stream, and nothing selected them anyway.
      # http://ffmpeg.org/doxygen/trunk/structAVFormatContext.html
      if cuint(readPacket.stream_index) < nbStreams and includeStream[readPacket.stream_index] != 0:
        if readPacket.stream_index < len(self.streams.streams):
          # Move the encoded data out of the read buffer into a
          # fresh Packet for the caller.
          packet = Packet.`=new`(Packet)
          lib.av_packet_move_ref(packet.raw, readPacket)

          packet.itsStream = cast[Stream](self.streams.streams[packet.raw.stream_index])
          # Keep track of this so that remuxing is easier.
          packet.raw.time_base = packet.itsStream.raw.time_base
          yield packet
    # Drain!
    for i in 0 ..< nbStreams:
      self.assertOpen()
      if includeStream[i]:
        packet = Packet()
        packet.itsStream = self.streams.streams[i]
        packet.raw.time_base = packet.itsStream.raw.time_base
        yield packet
  finally:
    self.set_timeout(nil)
    free(includeStream)
    if readPacket != nil:
      lib.av_packet_free(addr readPacket)

iterator decode(self: InputContainer, args: varargs[PyObject], kwargs: PyKwargs): PyObject {.def.} =
  ## decode(streams=None, video=None, audio=None, subtitles=None, data=None)
  ##
  ## Yields a series of :class:`.Frame`, or subtitles for subtitle streams,
  ## from the given set of streams::
  ##
  ##     for frame in container.decode():
  ##         # Do something with `frame`.
  ##
  ## .. seealso:: :meth:`.StreamContainer.get` for the interpretation of
  ##     the arguments.
  self.assertOpen()
  for packet in self.demux(*args, **kwargs):
    for frame in packet.decode():
      yield frame

proc seek(self: InputContainer, offset: PyObject, _: KwOnly, backward: bool = true, any_frame: bool = false, stream: OrNone[Stream] = nil, unsupported_frame_offset, unsupported_byte_offset: bool = false) {.def.} =
  ## seek(offset, *, backward=True, any_frame=False, stream=None)
  ##
  ## Seek to a (key)frame nearest to the given timestamp.
  ##
  ## :param int offset: Time to seek to, expressed in``stream.time_base`` if ``stream``
  ##     is given, otherwise in :data:`av.time_base`.
  ## :param bool backward: If there is not a (key)frame at the given offset,
  ##     look backwards for it.
  ## :param bool any_frame: Seek to any frame, not just a keyframe.
  ## :param Stream stream: The stream who's ``time_base`` the ``offset`` is in.
  ##
  ## :param bool unsupported_frame_offset: ``offset`` is a frame
  ##     index instead of a time; not supported by any known format.
  ## :param bool unsupported_byte_offset: ``offset`` is a byte
  ##     location in the file; not supported by any known format.
  ##
  ## After seeking, packets that you demux should correspond (roughly) to
  ## the position you requested.
  ##
  ## In most cases, the defaults of ``backwards = True`` and ``any_frame = False``
  ## are the best course of action, followed by you demuxing/decoding to
  ## the position that you want. This is because to properly decode video frames
  ## you need to start from the previous keyframe.
  ##
  ## .. seealso:: :ffmpeg:`avformat_seek_file` for discussion of the flags.
  self.assertOpen()
  if not (offset of PyInt):
    raise TypeError("Container.seek only accepts integer offset.", builtins.type(offset))

  let cOffset: int64 = offset
  var flags: cint = 0
  var ret: cint
  if backward:
    flags = flags or lib.AVSEEK_FLAG_BACKWARD
  if any_frame:
    flags = flags or lib.AVSEEK_FLAG_ANY
  # If someone really wants (and to experiment), expose these.
  if unsupported_frame_offset:
    flags = flags or lib.AVSEEK_FLAG_FRAME
  if unsupported_byte_offset:
    flags = flags or lib.AVSEEK_FLAG_BYTE
  let streamIndex: cint = (if stream != nil: stream.index else: -1)
  self.blockingDepth += 1
  try:
    releaseGil:
      ret = lib.av_seek_frame(self.raw, streamIndex, cOffset, flags)
  finally:
    self.blockingDepth -= 1

  self.checkError(ret)
  self.flush_buffers()

proc flush_buffers(self: InputContainer) =
  self.assertOpen()
  var codec_context: CodecContext
  for stream in self.streams:
    codec_context = stream.cctx
    if codec_context != nil:
      codec_context.flush_buffers()

proc wrap_program*(container: InputContainer, index: cint): Program =
  result = Program(cinitBypassSentinel)
  result.container = container
  result.index = index

type Program* {.final.} = ref object of RootObj
  ## A program in a container: a group of streams that play together.
  ##
  ## MPEG-TS carries several programs (TV channels, in broadcast) in one stream.
  ## Other formats, such as HLS, use programs for their variants.
  ##
  ## Wraps :ffmpeg:`AVProgram`. Get one from :attr:`.InputContainer.programs`.
  container: InputContainer
  index* {.readonly.}: cint

proc `=cinit`(self: Program, sentinel: PyObject) =
  if sentinel isnot cinitBypassSentinel:
    raise RuntimeError("cannot manually instantiate Program")

proc programPtr(self: Program): ptr lib.AVProgram =
  self.container.assertOpen()
  self.container.raw.programs[self.index]

proc `=repr`(self: Program): PyStr =
  if self.container.raw == nil:
    &"<av.Program #{self.index} (container closed) at 0x{builtins.id(self):x}>"
  else:
    &"<av.Program #{self.index} id={self.id}, {len(self.streams)} streams at 0x{builtins.id(self):x}>"

proc id(self: Program): cint {.def, property.} =
  ## The format-specific ID of this program. In MPEG-TS, this is the
  ## program number (service ID).
  self.programPtr().id

proc program_num(self: Program): cint {.def, property.} =
  ## The MPEG-TS program number, or 0 for other formats.
  self.programPtr().program_num

proc pmt_pid(self: Program): cint {.def, property.} =
  ## The PID of this program's Program Map Table in MPEG-TS.
  self.programPtr().pmt_pid

proc pcr_pid(self: Program): cint {.def, property.} =
  ## The PID carrying this program's clock reference in MPEG-TS.
  self.programPtr().pcr_pid

proc metadata(self: Program): PyDict {.def, property.} =
  ## Metadata for this program, such as ``service_name`` and
  ## ``service_provider`` in MPEG-TS.
  ##
  ## :type: dict[str, str]
  avdict_to_dict(self.programPtr().metadata)

proc streams(self: Program): PyTuple {.def, property.} =
  ## The streams that belong to this program.
  ##
  ## A stream can belong to more than one program.
  ##
  ## :type: tuple[Stream, ...]
  let raw = self.programPtr()
  let by_index = PyDict()
  for stream in self.container.streams:
    by_index[stream.index] = stream
  var resultValue = []
  for i in 0 ..< raw.nb_stream_indexes:
    var stream = by_index.get(raw.stream_index[i])
    if stream != nil:
      resultValue.append(stream)
  PyTuple(resultValue)

proc `discard`(self: Program): Discard {.def, property.} =
  ## Controls whether the demuxer reads this program's packets.
  ##
  ## Set to :attr:`.Discard.all` to skip a program entirely. In MPEG-TS, a
  ## stream's packets are only dropped once every program it belongs to is
  ## discarded.
  ##
  ## :type: Discard
  Discard(self.programPtr().`discard`)

proc `discard=`(self: Program, value: PyObject) {.def.} =
  self.programPtr().`discard` = lib.AVDiscard(cint(Discard(value)))

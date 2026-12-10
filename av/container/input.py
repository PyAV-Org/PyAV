import cython
from cython.cimports.av.codec.context import CodecContext, wrap_codec_context
from cython.cimports.av.codec.hwaccel import HWAccel
from cython.cimports.av.container.pyio import PyIOFile, close_held, held_pyio
from cython.cimports.av.container.streams import StreamContainer
from cython.cimports.av.dictionary import Dictionary
from cython.cimports.av.packet import Packet
from cython.cimports.av.stream import Stream, wrap_stream
from cython.cimports.av.utils import avdict_to_dict
from cython.cimports.libc.stdint import int64_t, uint8_t
from cython.cimports.libc.stdlib import free, malloc

from av.stream import Discard

_cinit_bypass_sentinel = cython.declare(object, object())


@cython.cfunc
def _supports_device_type(
    codec: cython.pointer[cython.const[lib.AVCodec]], device_type: cython.int
) -> cython.bint:
    config: cython.pointer[cython.const[lib.AVCodecHWConfig]]
    i: cython.int = 0
    while True:
        config = lib.avcodec_get_hw_config(codec, i)
        if config == cython.NULL:
            return False
        if (
            config.methods & lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX
            and config.device_type == device_type
        ):
            return True
        i += 1


@cython.cfunc
def _find_decoder(
    codec_id: lib.AVCodecID, hwaccel: HWAccel | None
) -> cython.pointer[cython.const[lib.AVCodec]]:
    # avcodec_find_decoder() returns the first decoder registered for the codec,
    # which is not always one that can use the requested device: for AV1 it is
    # libdav1d when FFmpeg is built with it, while the hwaccels belong to the
    # native decoder. Prefer the default, and only look further when it cannot
    # use the device and software decoding is not allowed: a decoder like the
    # native AV1 one cannot decode at all on a device without support for the
    # codec, so with fallback allowed the default decoder is the safe choice.
    codec: cython.pointer[cython.const[lib.AVCodec]] = lib.avcodec_find_decoder(
        codec_id
    )
    if (
        hwaccel is None
        or hwaccel.allow_software_fallback
        or codec == cython.NULL
        or _supports_device_type(codec, hwaccel._device_type)
    ):
        return codec

    other: cython.pointer[cython.const[lib.AVCodec]]
    opaque: cython.p_void = cython.NULL
    while True:
        other = lib.av_codec_iterate(cython.address(opaque))
        if other == cython.NULL:
            return codec
        if (
            other.id == codec_id
            and lib.av_codec_is_decoder(other)
            and _supports_device_type(other, hwaccel._device_type)
        ):
            return other


@cython.cfunc
def close_input(self: InputContainer) -> cython.int:
    self.streams = StreamContainer()
    # ptr can be NULL here: loudnorm.stats() takes the context over.
    if not self._myflag & 2 or self.ptr == cython.NULL:
        self._myflag &= ~2  # enum.input_was_opened = False
        return 0

    # With io_open, AVFMT_FLAG_CUSTOM_IO stops avformat_close_input() from
    # avio_close()ing the main input, which would crash on our AVIOContext, so
    # close it the way io_close2 would. FFmpeg's reference to its PyIOFile
    # keeps pb alive until then. (Ask before closing: a pb FFmpeg made, it
    # frees.)
    pb: cython.pointer[lib.AVIOContext] = self.ptr.pb
    main_file: PyIOFile = held_pyio(pb)
    if main_file is not None and self.open_files is not None:
        self.open_files.pop(cython.cast(int64_t, pb.opaque), None)

    with cython.nogil:
        # This causes `self.ptr` to be set to NULL.
        lib.avformat_close_input(cython.address(self.ptr))
    self._myflag &= ~2  # enum.input_was_opened = False

    if main_file is not None:
        return close_held(main_file, pb)
    return 0


@cython.final
@cython.cclass
class InputContainer(Container):
    def __cinit__(self, *args, **kwargs):
        py_codec_context: CodecContext
        i: cython.uint
        stream: cython.pointer[lib.AVStream]
        codec: cython.pointer[cython.const[lib.AVCodec]]
        codec_context: cython.pointer[lib.AVCodecContext]
        ret: cython.int

        # Hand `options` to every stream that is already known. Only allocate
        # c_options when they are: some formats (e.g. MPEG) do not expose their
        # streams until avformat_find_stream_info has run.
        c_options: cython.pointer[cython.pointer[lib.AVDictionary]] = cython.NULL
        base_dict: Dictionary
        nb_streams_before: cython.uint = self.ptr.nb_streams
        if self.options and nb_streams_before > 0:
            base_dict = Dictionary(self.options)
            c_options = cython.cast(
                cython.pointer[cython.pointer[lib.AVDictionary]],
                malloc(nb_streams_before * cython.sizeof(cython.p_void)),
            )
            if c_options == cython.NULL:
                raise MemoryError()
            for i in range(nb_streams_before):
                c_options[i] = cython.NULL
                lib.av_dict_copy(cython.address(c_options[i]), base_dict.ptr, 0)

        self.set_timeout(self.open_timeout)
        self.start_timeout()
        with cython.nogil:
            ret = lib.avformat_find_stream_info(self.ptr, c_options)
        self.set_timeout(None)

        if c_options:
            for i in range(nb_streams_before):
                lib.av_dict_free(cython.address(c_options[i]))
            free(c_options)

        self.err_check(ret)

        at_least_one_accelerated_context = False

        self.streams = StreamContainer()
        for i in range(self.ptr.nb_streams):
            stream = self.ptr.streams[i]
            codec = _find_decoder(stream.codecpar.codec_id, self.hwaccel)
            if codec:
                codec_context = lib.avcodec_alloc_context3(codec)
                if codec_context == cython.NULL:
                    raise MemoryError()
                ret = lib.avcodec_parameters_to_context(codec_context, stream.codecpar)
                if ret < 0:
                    lib.avcodec_free_context(cython.address(codec_context))
                    self.err_check(ret)
                codec_context.pkt_timebase = stream.time_base
                py_codec_context = wrap_codec_context(
                    codec_context, codec, self.hwaccel
                )
                if py_codec_context.is_hwaccel:
                    at_least_one_accelerated_context = True
            else:
                # no decoder is available
                py_codec_context = None
            self.streams.add_stream(wrap_stream(self, stream, py_codec_context))

        if (
            self.hwaccel
            and not self.hwaccel.allow_software_fallback
            and not at_least_one_accelerated_context
        ):
            raise RuntimeError(
                "Hardware accelerated decode requested but no stream is compatible"
            )

        self._metadata = avdict_to_dict(self.ptr.metadata)

    def __dealloc__(self):
        if close_input(self) < 0:
            try:
                self.err_check(-1)
            except Exception:
                pass  # Nowhere to raise to; don't leave the exception stashed.

    @property
    def start_time(self):
        self._assert_open()
        if self.ptr.start_time != lib.AV_NOPTS_VALUE:
            return self.ptr.start_time

    @property
    def start_time_realtime(self):
        """Start time of the stream in real world time, in microseconds since the
        Unix epoch, or ``None`` if unknown.

        Only a few demuxers know this; RTSP computes it from RTCP sender reports,
        which is what makes it useful for aligning analytics with a camera's clock.

        Wraps :ffmpeg:`AVFormatContext.start_time_realtime`.
        """
        self._assert_open()
        if self.ptr.start_time_realtime != lib.AV_NOPTS_VALUE:
            return self.ptr.start_time_realtime

    @property
    def duration(self):
        self._assert_open()
        if self.ptr.duration != lib.AV_NOPTS_VALUE:
            return self.ptr.duration

    @property
    def bit_rate(self):
        self._assert_open()
        return self.ptr.bit_rate

    @property
    def size(self):
        """Size of the input in bytes, or ``None`` if it cannot be determined.

        A non-seekable input, such as a pipe or a file-like object without
        ``seek``, has no size to report.

        Wraps :ffmpeg:`avio_size`.
        """
        self._assert_open()
        size: int64_t = lib.avio_size(self.ptr.pb)
        if size >= 0:
            return size

    @property
    def programs(self):
        """The programs in this container, such as the channels of an MPEG-TS
        broadcast. Empty for formats without programs.

        :type: tuple[Program, ...]
        """
        self._assert_open()
        i: cython.uint
        return tuple(wrap_program(self, i) for i in range(self.ptr.nb_programs))

    @property
    def probe_score(self):
        """How confident FFmpeg was when it detected the input format, from 0 to 100.

        Low scores mean the format was a guess. It is 0 when ``format=`` was
        given, since no probing happens.

        Wraps :ffmpeg:`AVFormatContext.probe_score`.

        :type: int
        """
        self._assert_open()
        return self.ptr.probe_score

    @property
    def duration_estimation_method(self):
        """How FFmpeg worked out :attr:`duration`, or ``None`` if it is unknown.

        - ``"pts"``: from the timestamps of the packets, which is accurate.
        - ``"stream"``: from a stream with a known duration.
        - ``"bitrate"``: from the file size and bitrate, which can be far off,
          especially for variable bitrate files.

        Wraps :ffmpeg:`AVFormatContext.duration_estimation_method`.

        :type: Literal["pts", "stream", "bitrate"] | None
        """
        self._assert_open()
        if self.ptr.duration == lib.AV_NOPTS_VALUE:
            return None
        method = self.ptr.duration_estimation_method
        if method == lib.AVFMT_DURATION_FROM_PTS:
            return "pts"
        if method == lib.AVFMT_DURATION_FROM_STREAM:
            return "stream"
        return "bitrate"

    def close(self):
        res: cython.int = close_input(self)
        if res < 0:
            self.err_check(res)

    def demux(self, *args, **kwargs):
        """demux(streams=None, video=None, audio=None, subtitles=None, data=None)

        Yields a series of :class:`.Packet` from the given set of :class:`.Stream`::

            for packet in container.demux():
                # Do something with `packet`, often:
                for frame in packet.decode():
                    # Do something with `frame`.

        .. seealso:: :meth:`.StreamContainer.get` for the interpretation of
            the arguments.

        .. note:: The last packets are dummy packets that when decoded will drain the decoders.

        """
        self._assert_open()

        streams: list[Stream] = self.streams.get(*args, **kwargs)
        nb_streams: cython.uint = self.ptr.nb_streams
        if nb_streams == 0:
            return
        include_stream: cython.pointer[uint8_t] = cython.cast(
            cython.pointer[uint8_t],
            malloc(nb_streams * cython.sizeof(uint8_t)),
        )
        if include_stream == cython.NULL:
            raise MemoryError()

        i: cython.uint
        packet: Packet
        read_packet: cython.pointer[lib.AVPacket]
        ret: cython.int

        self.set_timeout(self.read_timeout)
        try:
            for i in range(nb_streams):
                include_stream[i] = 0
            for stream in streams:
                i = stream.index
                if i >= nb_streams:
                    raise ValueError(f"stream index {i} out of range")
                include_stream[i] = 1

            # Pre-allocate a AVPacket that is reused as the read buffer.
            with cython.nogil:
                read_packet = lib.av_packet_alloc()
            if read_packet == cython.NULL:
                raise MemoryError("Could not allocate packet")

            while True:
                # The container may have been closed while this generator was
                # suspended at a yield.
                self._assert_open()

                # Reset the read buffer
                with cython.nogil:
                    lib.av_packet_unref(read_packet)
                try:
                    self.start_timeout()
                    with cython.nogil:
                        ret = lib.av_read_frame(self.ptr, read_packet)
                    self.err_check(ret)
                except EOFError:
                    break

                # If AVFMTCTX_NOHEADER is set in ctx_flags, then new streams
                # may also appear in av_read_frame(). They are past the end of
                # include_stream, and nothing selected them anyway.
                # http://ffmpeg.org/doxygen/trunk/structAVFormatContext.html
                if (
                    read_packet.stream_index < nb_streams
                    and include_stream[read_packet.stream_index]
                ):
                    if read_packet.stream_index < len(self.streams):
                        # Move the encoded data out of the read buffer into a
                        # fresh Packet for the caller.
                        packet = Packet()
                        with cython.nogil:
                            lib.av_packet_move_ref(packet.ptr, read_packet)
                        packet._stream = self.streams[packet.ptr.stream_index]
                        # Keep track of this so that remuxing is easier.
                        packet.ptr.time_base = packet._stream.ptr.time_base
                        yield packet

            # Drain!
            for i in range(nb_streams):
                self._assert_open()
                if include_stream[i]:
                    packet = Packet()
                    packet._stream = self.streams[i]
                    packet.ptr.time_base = packet._stream.ptr.time_base
                    yield packet

        finally:
            self.set_timeout(None)
            free(include_stream)
            if read_packet != cython.NULL:
                lib.av_packet_free(cython.address(read_packet))

    def decode(self, *args, **kwargs):
        """decode(streams=None, video=None, audio=None, subtitles=None, data=None)

        Yields a series of :class:`.Frame`, or subtitles for subtitle streams,
        from the given set of streams::

            for frame in container.decode():
                # Do something with `frame`.

        .. seealso:: :meth:`.StreamContainer.get` for the interpretation of
            the arguments.

        """
        self._assert_open()
        for packet in self.demux(*args, **kwargs):
            yield from packet.decode()

    def seek(
        self,
        offset,
        *,
        backward: cython.bint = True,
        any_frame: cython.bint = False,
        stream: Stream | None = None,
        unsupported_frame_offset: cython.bint = False,
        unsupported_byte_offset: cython.bint = False,
    ):
        """seek(offset, *, backward=True, any_frame=False, stream=None)

        Seek to a (key)frame nearest to the given timestamp.

        :param int offset: Time to seek to, expressed in``stream.time_base`` if ``stream``
            is given, otherwise in :data:`av.time_base`.
        :param bool backward: If there is not a (key)frame at the given offset,
            look backwards for it.
        :param bool any_frame: Seek to any frame, not just a keyframe.
        :param Stream stream: The stream who's ``time_base`` the ``offset`` is in.

        :param bool unsupported_frame_offset: ``offset`` is a frame
            index instead of a time; not supported by any known format.
        :param bool unsupported_byte_offset: ``offset`` is a byte
            location in the file; not supported by any known format.

        After seeking, packets that you demux should correspond (roughly) to
        the position you requested.

        In most cases, the defaults of ``backwards = True`` and ``any_frame = False``
        are the best course of action, followed by you demuxing/decoding to
        the position that you want. This is because to properly decode video frames
        you need to start from the previous keyframe.

        .. seealso:: :ffmpeg:`avformat_seek_file` for discussion of the flags.

        """
        self._assert_open()

        if not isinstance(offset, int):
            raise TypeError("Container.seek only accepts integer offset.", type(offset))

        c_offset: int64_t = offset
        flags: cython.int = 0
        ret: cython.int

        if backward:
            flags |= lib.AVSEEK_FLAG_BACKWARD
        if any_frame:
            flags |= lib.AVSEEK_FLAG_ANY

        # If someone really wants (and to experiment), expose these.
        if unsupported_frame_offset:
            flags |= lib.AVSEEK_FLAG_FRAME
        if unsupported_byte_offset:
            flags |= lib.AVSEEK_FLAG_BYTE

        stream_index: cython.int = stream.index if stream else -1
        with cython.nogil:
            ret = lib.av_seek_frame(self.ptr, stream_index, c_offset, flags)
        self.err_check(ret)

        self.flush_buffers()

    @cython.cfunc
    def flush_buffers(self) -> cython.void:
        self._assert_open()

        stream: Stream
        codec_context: CodecContext

        for stream in self.streams:
            codec_context = stream.cctx
            if codec_context:
                codec_context.flush_buffers()


@cython.cfunc
def wrap_program(container: InputContainer, index: cython.int) -> Program:
    obj: Program = Program(_cinit_bypass_sentinel)
    obj.container = container
    obj.index = index
    return obj


@cython.final
@cython.cclass
class Program:
    """A program in a container: a group of streams that play together.

    MPEG-TS carries several programs (TV channels, in broadcast) in one stream.
    Other formats, such as HLS, use programs for their variants.

    Wraps :ffmpeg:`AVProgram`. Get one from :attr:`.InputContainer.programs`.
    """

    def __cinit__(self, sentinel):
        if sentinel is not _cinit_bypass_sentinel:
            raise RuntimeError("cannot manually instantiate Program")

    @cython.cfunc
    def _ptr(self) -> cython.pointer[lib.AVProgram]:
        self.container._assert_open()
        return self.container.ptr.programs[self.index]

    def __repr__(self):
        if self.container.ptr == cython.NULL:
            return f"<av.Program #{self.index} (container closed) at 0x{id(self):x}>"
        return (
            f"<av.Program #{self.index} id={self.id}, "
            f"{len(self.streams)} streams at 0x{id(self):x}>"
        )

    @property
    def id(self):
        """The format-specific ID of this program. In MPEG-TS, this is the
        program number (service ID).

        :type: int
        """
        return self._ptr().id

    @property
    def program_num(self):
        """The MPEG-TS program number, or 0 for other formats.

        :type: int
        """
        return self._ptr().program_num

    @property
    def pmt_pid(self):
        """The PID of this program's Program Map Table in MPEG-TS.

        :type: int
        """
        return self._ptr().pmt_pid

    @property
    def pcr_pid(self):
        """The PID carrying this program's clock reference in MPEG-TS.

        :type: int
        """
        return self._ptr().pcr_pid

    @property
    def metadata(self):
        """Metadata for this program, such as ``service_name`` and
        ``service_provider`` in MPEG-TS.

        :type: dict[str, str]
        """
        return avdict_to_dict(self._ptr().metadata)

    @property
    def streams(self):
        """The streams that belong to this program.

        A stream can belong to more than one program.

        :type: tuple[Stream, ...]
        """
        ptr: cython.pointer[lib.AVProgram] = self._ptr()
        by_index = {stream.index: stream for stream in self.container.streams}
        result = []
        i: cython.uint
        for i in range(ptr.nb_stream_indexes):
            stream = by_index.get(ptr.stream_index[i])
            if stream is not None:
                result.append(stream)
        return tuple(result)

    @property
    def discard(self):
        """Controls whether the demuxer reads this program's packets.

        Set to :attr:`.Discard.all` to skip a program entirely. In MPEG-TS, a
        stream's packets are only dropped once every program it belongs to is
        discarded.

        :type: Discard
        """
        return Discard(self._ptr().discard)

    @discard.setter
    def discard(self, value):
        self._ptr().discard = Discard(value).value

Changelog
=========

We are operating with `semantic versioning <https://semver.org>`_.

..
    Update this file in your commit that makes a change (besides maintenance).

    To make merging/rebasing easier, don't manually break lines in here when they are too long.
    To make tracking easier, please add either ``closes #123`` or ``fixes #123`` to the first line of the commit message, when closing/fixing a GitHub issue.
    Changelog entries will be limited to the latest major version and (next) to prevent exponential growth in file storage.
    Use the Oxford comma.

    Entries look like this:

    v21.67.42
    ---------
    Major:

    - Breaking changes (MAJOR) go here, including for binary wheels.

    Features:

    - Features (MINOR) changes go here.

    Fixes:

    - Bug fixes (PATCH) go here. 
    - $CHANGE by :gh-user:`mikeboers` in (:pr:`1`).

v19.1.1 (Unreleased)
--------------------

Fixes:

-

v19.1.0
-------

Features:

- Add ``VideoFrame.solid()`` to create a frame filled with one color, in any non-paletted pixel format.
- Add ``InputContainer.probe_score``, ``InputContainer.duration_estimation_method``, ``VideoStream.codec_rate``, ``VideoStream.video_delay``, ``Codec.wrapper_name``, and ``Codec.max_lowres``.
- Add ``VideoFrame.crop_top``, ``crop_bottom``, ``crop_left``, ``crop_right``, and ``VideoFrame.apply_cropping()``.
- Add ``InputContainer.programs``, exposing FFmpeg programs such as MPEG-TS channels, with their streams, metadata, and a settable ``discard``.
- Add ``Frame.decode_error_flags`` as a ``DecodeError`` flag and ``VideoFrame.repeat_pict``.
- Add ``Stream.cctx`` as the name for a stream's codec context; ``Stream.codec_context`` remains as an alias.
- Build riscv64 Linux wheels again. They are attached to the GitHub release, not uploaded to PyPI (:issue:`2443`).
- ``CodecContext.initial_padding`` is now writable, so a remuxed segment can clear the priming copied by ``add_stream_from_template()`` (:issue:`2509`).
- Deprecate reading and setting codec context attributes through a stream, such as ``stream.width``, ``stream.pix_fmt``, ``stream.format``, ``stream.codec``, ``stream.options``, and ``SubtitleStream.decode2()``; use ``stream.cctx.width`` and so on instead. Setting ``stream.profile`` is deprecated too. Attributes the stream defines itself, such as ``name``, ``type``, ``profile``, and ``time_base``, and keyword arguments to ``add_stream()`` are not deprecated. Setting ``VideoStream.sample_aspect_ratio`` gives a ``FutureWarning`` instead: it will come to set the stream's own ``AVStream.sample_aspect_ratio`` rather than the codec context's.
- ``CodecContext.codec_tag`` can now be set from 4 ``bytes``.
- Add ``VideoStream.drain()`` and ``AudioStream.drain()``, which end the encoder's input and return the packets it held back.
- Add a ``copy`` argument to ``VideoFrame.to_ndarray()`` and ``AudioFrame.to_ndarray()``: ``copy=False`` returns a view of the frame or raises ``ValueError`` when the data must be converted, and ``copy=True`` always returns a new array.
- Option dictionaries now accept ``int``, ``float``, ``bool``, ``Fraction``, and ``AVRational`` values, not only ``str``.
- Options that no encoder, decoder, muxer, or demuxer used now raise ``av.UnusedOptionWarning``, with a hint at the PyAV equivalent when the name is an ``ffmpeg`` command-line flag.
- A container's ``timeout`` running out now raises ``av.ContainerTimeoutError``, a ``TimeoutError`` that is still an ``ExitError``.
- Add ``Frame.best_effort_timestamp``, FFmpeg's estimate that falls back to DTS when PTS is unreliable (:issue:`2477`).
- Add ``VideoStream.encode_lazy()`` and ``AudioStream.encode_lazy()``.
- Bundle FFmpeg 9.1 in the binary wheels.
- Binary wheels are smaller: release builds use ``-Os`` and LTO, and Linux extensions are stripped. The macOS arm64 abi3 binary goes from 3.2 MB to 1.7 MB.

Performance:

- Demuxing takes about 30% less time, because the GIL is no longer released for FFmpeg calls that cannot block.
- ``VideoFrame.to_ndarray()`` is faster for planar RGB and channel-first ``yuv444p``, and ``from_ndarray()`` and ``to_image()`` make fewer copies.
- Release the GIL while initializing filters, configuring filter graphs, listing devices, and creating the CUDA device and frame pool used by ``VideoFrame.from_dlpack()``, so a slow setup no longer stops other Python threads.
- :meth:`.CodecContext.open` releases the GIL while the codec opens, as do creating a hardware device and its encoder frame pool, so other Python threads keep running while a hardware encoder takes seconds to start (:issue:`2517`).

Fixes:

- Support slicing ``Container.streams``, which raised ``TypeError`` despite being typed.
- ``av.open()`` now opens a ``Path`` as the file it names: a name with a colon, such as ``a:b.mp4``, is no longer taken for a protocol, and on input ``%d`` is no longer read as an image sequence.
- Hardware decoding now works for AV1 when FFmpeg also provides libdav1d: with ``allow_software_fallback=False``, ``av.open(..., hwaccel=...)`` picks a decoder that supports the requested device. The hardware pixel format is also no longer set before the decoder is opened.
- ``AssSubtitle.dialogue`` now strips override tags such as ``{\b1}``, turns ``\n`` and ``\h`` into spaces, and keeps a ``{`` with no closing ``}`` instead of dropping the rest of the line.
- ``HWConfig.methods`` no longer raises ``ValueError`` for configs that support several methods; ``HWConfigMethod`` is now an ``IntFlag``.
- ``CodecContext.is_encoder``, ``CodecContext.is_decoder``, ``Container.input_was_opened``, and ``VideoFormatComponent.is_chroma`` now return ``bool`` instead of ``int``.
- ``Frame.time_base`` returns ``AVRational(0, 1)`` instead of ``None`` when unset, like other ``AVRational`` properties.
- Type stubs now pass ``mypy --strict`` and have been corrected throughout to match runtime behavior, including attributes on the wrong class, values that may be ``None``, missing return types, and mismatched parameter names.
- ``FilterContext.link_to`` raises ``ValueError`` when linking filters from different graphs instead of aborting the process.
- Filters added or linked after ``Graph.configure()`` are now configured on the next push or pull instead of segfaulting.
- ``SubtitleCodecContext.decode(None)`` flushes the decoder instead of raising ``RuntimeError``, so delayed decoders such as EIA-608 closed captions return their final subtitle.
- ``AudioFrame.planes`` no longer counts one plane too many for 8-channel planar audio (e.g. ``fltp`` with ``7.1``), which made ``planes``, ``to_ndarray()``, and ``from_ndarray()`` raise ``ValueError``, and no longer reads past the end of ``extended_data`` for more channels. By :gh-user:`ChandraChaan` in (:pr:`2502`).
- ``AudioFifo.write()`` now raises ``ValueError`` for a frame whose channel layout differs from the first frame's, instead of reading the wrong number of channels and scrambling or over-reading the samples. By :gh-user:`ChandraChaan` in (:pr:`2505`).
- A failed ``CodecContext.open()`` no longer clears the selected codec, so ``codec``, ``name``, ``is_encoder``, and ``is_decoder`` keep working and the context can be reused after fixing the offending parameters.
- :class:`.BitStreamFilterContext` now passes ``in_stream``'s time base to the filter, so filters that read it, such as ``setts`` with ``TB`` and ``pcm_rechunk``, no longer return ``None`` timestamps. By :gh-user:`NotAFlightRisk`.
- ``FilterContext.push(None)`` on a filter that isn't a buffer source now flushes through its input instead of segfaulting.
- ``VideoFrame.from_numpy_buffer()`` raises ``ValueError`` when ``width`` is wider than the array's rows, instead of reading past the end of the buffer.
- ``VideoFrame.from_numpy_buffer()`` with a ``gbrp`` or ``gbrap`` format no longer garbles input whose rows are padded, or reads past the end of its copy.
- Memory borrowed from read-only Python objects is no longer exported as writable: a :class:`.Packet` made from ``bytes`` or ``str``, a frame from ``VideoFrame.from_numpy_buffer()`` on a read-only array, and side data now give read-only ``memoryview`` objects and refuse ``update()``.
- Writing to a Python file object whose ``write()`` accepts only part of each buffer, such as a socket or pipe, no longer silently drops the rest.
- Closing an input container opened with ``io_open`` now closes the file ``io_open`` returned for the main input, instead of leaving it open.
- ``Container.set_chapters()`` no longer leaks memory or drops the existing chapters when given an invalid entry.
- ``AVRational(x)`` now converts a float, ``Decimal`` or ``Fraction`` exactly instead of truncating it to an integer, and ``AVRational(num, den)`` raises ``TypeError`` unless both are integers.
- ``VideoFrame.reformat()`` no longer changes a ``bt470bg`` frame's colorspace to ``smpte170m`` when ``dst_colorspace`` isn't given.
- ``HWAccel`` now raises ``ValueError`` for an unknown device type name instead of falling back to the codec's first hardware config.
- ``frame.side_data.get()`` and ``in`` no longer raise ``IndexError`` for an out-of-range integer key.
- Side data taken from a frame, such as ``MotionVectors``, stays valid after ``Frame.make_writable()`` copies the frame, instead of reading freed memory. By :gh-user:`marco8154` in (:pr:`2553`).
- ``CodecContext.codec_tag`` no longer raises ``UnicodeDecodeError`` for a tag that isn't ASCII, such as AAC in WAV; it now reads and sets each byte as one Latin-1 character.
- A failed ``VideoFrame.reformat()`` no longer leaves the source frame's ``color_trc`` and ``color_primaries`` changed to unspecified.
- Setting ``CodecContext.extradata`` or ``SubtitleCodecContext.subtitle_header`` now zeroes the padding FFmpeg reads past the data, so an ASS header no longer reads past the end of its buffer.
- ``VideoFrame.from_numpy_buffer()`` with ``yuv420p``, ``yuvj420p``, or ``nv12`` now gets the right height when it isn't a multiple of 4.
- ``container.streams.best()`` raises an error on a closed container instead of segfaulting.
- ``OutputContainer.add_attachment()`` now pads its data with the zeroed bytes FFmpeg requires after it.
- Calling ``Packet.__init__()`` again, or moving side data with ``Packet.set_sidedata(..., move=True)``, now raises ``BufferError`` while a ``memoryview`` of the data exists, instead of freeing the data under it. By :gh-user:`marco8154` in (:pr:`2552`).
- Reading ``Frame.side_data`` no longer double-frees an entry's metadata dictionary, which crashed on any PNG with an ICC profile (:issue:`2526`).
- ``VideoFrame.reformat()`` no longer corrupts the first row of each slice for high bit depth formats when threaded on x86 (:issue:`2431`).
- ``stream.encode_lazy()`` packets now have their stream set; they were previously all muxed into stream 0.
- ``Packet("né")`` and ``CodecContext.extradata = "né"`` no longer drop the last bytes of non-ASCII ``str`` input.
- ``demux()`` and ``decode()`` generators resumed after the container closed now raise instead of reading freed memory.
- A Python file whose ``read(n)`` returns more than ``n`` bytes raises ``ValueError`` instead of overflowing FFmpeg's I/O buffer.
- ``Packet(bytearray)`` now copies the data, so resizing the bytearray no longer leaves the packet reading freed memory.
- Iterating a ``Dictionary`` while inserting into it no longer reads an invalidated entry.
- Packets that borrow a Python object's memory are copied into padded buffers before decoding, bitstream filtering, and muxing, and ``parse()`` copies its input, so FFmpeg no longer reads past the end.
- ``InputContainer.close()`` raises instead of freeing the context while another thread, or the container's own file object, is inside a read or seek.
- Using a stream whose container is closed now raises instead of crashing in the ``Packet.stream`` setter, ``streams.best(related=)``, ``BitStreamFilterContext``, ``encode()``, and ``encode_lazy()``.
- A container that is never closed now has its files closed and collected, including ``io_open`` files left after a failed open; a file that referred back to its container was never collected.
- ``Frame.make_writable()`` raises ``BufferError`` while a plane has a ``memoryview``, and collecting a plane together with its ``memoryview`` no longer corrupts memory.
- ``FilterContext.process_command()`` on an unconfigured graph configures it first instead of crashing.
- ``CodecContext.create()`` and ``Packet()`` raise ``MemoryError`` when FFmpeg's allocation fails instead of using a NULL pointer.
- Reading a decoder's ``delay`` works on FFmpeg 9.1, which no longer copies ``initial_padding`` into it.

v19.0.2
-------

Fixes:

- Audio encoding now correctly passes the codec's ``thread_count`` to its internal :class:`.AudioResampler`, which takes a new ``threads`` argument, as video encoding does for its reformatter. Audio codecs without threading (e.g. MP3) resolve ``thread_count`` to ``1``, but the resampler ignored it and started an idle thread per CPU. By :gh-user:`tonyay163`.
- Output containers now pass their options to ``avio_open2()`` before ``avformat_write_header()``, as the ``ffmpeg`` program does, so protocol options are used by the protocol. By :gh-user:`ANDYwyLEE`.
- Fix memory corruption bug when decoding audio with custom channel layouts: :class:`.AudioLayout`, :class:`.AudioFrame`, and :class:`.AudioCodecContext` shallow-copied channel layouts, so custom-order layouts (e.g. ``"FR+FL"``) were double freed. Fixes (:issue:`2444`) by :gh-user:`WyattBlue`.


v19.0.1
-------

Fixes:

- Reading :attr:`.Frame.side_data` no longer holds the frame in a reference cycle, which kept its picture buffer alive until gc ran. By :gh-user:`WyattBlue`.
- :class:`.MotionVectors` no longer memoizes the vectors it hands out, a cache that never evicted and put every one of them in a reference cycle with the side data, retaining 1640 objects for a single 640x360 frame. By :gh-user:`WyattBlue`.
- :attr:`.Stream.index_entries` is now a view built on access rather than an object allocated for every stream whether or not anything reads it, which also takes the stream out of a reference cycle with it. Fixes (:issue:`2425`) by :gh-user:`WyattBlue`.
- :class:`.Filter` and :class:`.FilterContext` pads are now built on access rather than cached, which takes a filter out of a reference cycle with its pads and makes a pad compare equal by what it denotes. By :gh-user:`WyattBlue`.


v19.0.0
-------

Major:

- Drop support for Python 3.11. Binary wheels are now built for Python 3.12 and later.
- Remove the undocumented ``CodecContext.hwaccel`` attribute. It held the ``HWAccel`` settings object passed in, not the live device context; use ``CodecContext.is_hwaccel`` to check whether hardware acceleration is in use.
- Rational attributes (``time_base``, ``average_rate``, ``base_rate``, ``guessed_rate``, ``framerate``, ``rate``, ``sample_aspect_ratio``, and ``display_aspect_ratio``) now return :class:`av.AVRational` rather than ``fractions.Fraction``, and are never ``None``: an unset value is the falsy ``AVRational(0, 1)``. Test them with ``if not stream.time_base:`` instead of ``is None``. Setters still accept a ``fractions.Fraction``.
- Closing an :class:`.OutputContainer` now frees its context, so using one afterwards raises ``Container is not open`` instead of continuing against a finished file. Muxing has no ``avformat_close_input()`` to do this for it, so ``add_stream()``, ``mux()``, ``start_encoding()`` and the rest kept working after ``close()``, and streams held from it stayed readable.
- Remove ``Capabilities.hwaccel``, ``Capabilities.hwaccel_vdpau``, and ``Capabilities.neg_linesizes``, none of which FFmpeg defines any more.
- Remove the ``metadata_encoding`` and ``metadata_errors`` arguments to :func:`av.open`, and the matching attributes. Metadata is now always read and written as UTF-8 with ``surrogateescape``, which is byte exact: a tag in another encoding survives as surrogates and is recovered per key with ``value.encode("utf-8", "surrogateescape").decode("cp1251")``. Previously one encoding had to be chosen for a whole container, so a file mixing encodings across tags could not be represented at all.
- Remove the ``stream_options`` argument to :func:`av.open` and the matching attribute. They only ever reached ``avformat_find_stream_info()``, and only for formats that expose their streams before it runs, so they raised for MPEG and friends; output containers rejected them outright. Pass ``options`` for every stream, set ``stream.codec_context.options`` for one, and ``Container.add_stream(..., options={})`` when writing.

Features:

- ``av.dump_codecs()`` now lists every codec FFmpeg knows of rather than only those with an encoder or a decoder, so data and attachment codecs appear, matching ``ffmpeg -codecs``. Its legend gains the ``..D...`` and ``..T...`` media types.
- ``ContainerFormat.fixed_framesize`` reports whether a format wants fixed size audio frames.
- :class:`.CodecContext` exposes more of ``AVCodecContext``: ``pkt_timebase``, ``frame_num``, ``active_thread_type``, ``bits_per_raw_sample``, ``compression_level``, ``rc_buffer_size``, ``min_bit_rate``, a setter for ``max_bit_rate``, the audio ``initial_padding``, ``trailing_padding``, and ``seek_preroll``, and ``stats_in``/``stats_out`` for two-pass encoding. ``VideoCodecContext`` gains ``chroma_sample_location``, ``refs``, and ``mb_decision``; ``AudioCodecContext`` gains ``block_align``.
- ``CodecContext.coded_side_data`` and ``CodecContext.decoded_side_data`` expose the context's global side data as dicts of ``bytes``, keyed by packet side data name and :class:`~av.sidedata.sidedata.Type` respectively. Stream wide HDR metadata, such as mastering display and content light level, arrives in ``decoded_side_data`` once a frame has been decoded.
- ``VideoFrame.chroma_location`` exposes ``AVFrame.chroma_location``, the position of the chroma samples relative to the luma samples, and the new ``ChromaLocation`` enum names its values. Only the codec context side of the field was wrapped, as ``VideoCodecContext.chroma_sample_location``, so the siting a decoder actually reported per frame could not be read at all. Each property mirrors its C field name, which FFmpeg spells differently on the two structs.
- Enums gained the members FFmpeg has since added: ``Properties.FIELDS``, ``Properties.ENHANCEMENT``, ``PixFmtLoss.EXCESS_RESOLUTION``, ``PixFmtLoss.EXCESS_DEPTH``, ``Flags2.icc_profiles``, ``format.Flags.experimental``, ``Interpolation.STRICT``, ``Interpolation.UNSTABLE``, ``ColorTrc.V_LOG``, ``ColorPrimaries.V_GAMUT``, the ``LCEVC``, ``VIEW_ID``, ``THREE_D_REFERENCE_DISPLAYS``, and ``EXIF`` members of ``sidedata.Type``, and the ``exif``, ``dynamic_hdr_smpte_2094_app5``, and ``hevc_conf`` packet side data names.

Fixes:

- ``Frame.side_data`` and ``PacketSideData.data_type`` no longer raise on side data types FFmpeg has added since PyAV last listed them. The packet side data names were missing three, so reading, say, the ``AV_PKT_DATA_HEVC_CONF`` an HEVC stream in MP4 or Matroska carries raised ``IndexError``. A frame side data type that no ``sidedata.Type`` member names, which is anything a newer FFmpeg than PyAV was built against added, now becomes an ``UNKNOWN_<value>`` member rather than raising ``ValueError``.
- ``CodecContext.bit_rate_tolerance`` returns its value instead of always ``None``; the getter was missing its ``return``.
- A rejected ``add_stream()`` or ``add_mux_stream()`` no longer breaks the container.
- ``InputContainer.size`` returns ``None`` when the size cannot be determined rather than the negative ``AVERROR`` it was passing through, which read as a plausible byte count. A non-seekable input, such as a pipe, reported ``-78``.
- ``av.dump_codecs()`` no longer drops the canonical names ``h264``, ``hevc``, ``av1``, ``dirac``, and ``ilbc``, each of which was overwritten by the row of whichever encoder it resolved to.
- ``FilterLink.input`` and ``FilterLink.output`` now follow the filters the graph auto-inserts while configuring. They cached the pad they first resolved, so reading one before ``Graph.configure()`` reported the filter the link no longer pointed at.
- Fix a segfault when a ``FilterLink`` outlives its ``Graph``. It held the graph by weak reference and dereferenced ``AVFilterLink`` before consulting it, so ``link.input`` and ``link.output`` read freed memory. It now holds the graph, as a ``FilterContext`` already did.
- Reading a :class:`.Stream` or its :attr:`~av.stream.Stream.index_entries` after the container is closed now raises instead of reading freed memory, since ``avformat_close_input()`` frees the underlying ``AVStream``. Holding an ``index_entries`` also keeps its container alive, and an :class:`.IndexEntry` is a copy, so it stays readable after the close and is unaffected by the demuxer reallocating the index.
- Attaching one object to the ``opaque`` of more than one frame or packet no longer loses it. The objects were keyed by ``id()``, so every holder shared an entry and whichever was freed first took it away from the rest.
- ``Frame.side_data`` now satisfies the ``Mapping`` protocol it advertises: iteration yields :class:`~av.sidedata.sidedata.Type` keys, so ``items()``, ``keys()``, and ``values()`` work instead of raising ``KeyError``. Values remain reachable positionally by an integer or, for the first time, a slice. Its type stub was a ``TypedDict`` with a single literal key, and is now ``SideDataContainer``.
- Fix crashes from indexes that were turned into C pointer arithmetic without being range checked. ``MotionVectors[i]`` only checked the upper bound, so a negative index read off the front of the buffer (``mvs[-1]`` now returns the last vector, as with any sequence); ``VideoFormatComponent`` and ``AudioPlane`` accepted any index at all; and ``BitmapSubtitlePlane`` and ``VideoBlockParams`` were missing their lower bounds.
- Frames returned by flushing a codec context directly (``CodecContext.decode()`` with no packet) now carry the stream's ``time_base`` instead of ``None``.
- ``VideoFrame.reformat()`` (and so ``to_ndarray(format=...)``, ``to_rgb()``, ``to_image()``) now shares one ``SwsContext`` per thread instead of allocating one per frame. FFmpeg 8's swscale retains megabytes of graph state per context, which showed up as large RSS growth when many frames were alive at once.
- Writing to a network URL no longer blocks every other Python thread, and ``timeout`` now applies to opening an output container. ``avio_open()``, ``avformat_write_header()``, ``av_write_trailer()``, and ``avio_closep()`` held the GIL, so an unreachable RTMP server froze the whole process, and the interrupt callback was only installed for demuxing, so nothing could end the wait. :meth:`.OutputContainer.close` now raises rather than freeing a context another thread is still muxing or closing. By :gh-user:`adrianrfreedman` in (:pr:`2412`).
- ``timeout`` now applies to muxing and closing an output container, not just to opening it. Only opening armed the interrupt callback, so a peer that accepted the connection and then stopped reading left ``av_interleaved_write_frame()`` and ``av_write_trailer()`` blocked forever. Each mux gets the full timeout, and a close shares one across writing the trailer and flushing, so neither can outlast it. Only unseekable outputs are covered: writing a seekable file takes as long as the file is big, so a deadline meant for a peer would abandon it part-written. By :gh-user:`adrianrfreedman` in (:pr:`2414`).
- :meth:`.HWAccel.create` now passes ``flags`` on to the context it creates. They were dropped, so ``av_hwdevice_ctx_create()`` always got ``0`` and CUDA's ``AV_CUDA_USE_PRIMARY_CONTEXT`` could not be requested through them.


18.X and Below
--------------
..
  or see older git commits

`18.X Changelog <https://pyav.basswood.io/docs/18.1/development/changelog.html>`

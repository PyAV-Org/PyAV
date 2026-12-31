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

v19.2.0 (Unreleased)
--------------------

Features:

- Add ``VideoFrame.reformat_to()`` and ``VideoReformatter.reformat_to()`` to convert into an existing frame, e.g. one from ``VideoFrame.from_numpy_buffer()``, by :gh-user:`yyyar` in (:pr:`2580`).
- Every stream type has ``drain()``; a stream that can't encode raises, as its ``encode()`` does, by :gh-user:`WyattBlue` in (:pr:`2576`).
- ``VideoFrame.planes`` maps a VideoToolbox frame to read-only planes in system memory, without a copy.
- Build abi3t wheels for Python 3.15 and later: one binary that every CPython from 3.15 on loads, with or without the GIL (PEP 803), by :gh-user:`WyattBlue` in (:pr:`2582`, :pr:`2586`).
- Cython is no longer a build requirement, and the sdist is less than half the size, by :gh-user:`WyattBlue` in (:pr:`2604`).
- Support Python 3.11 again, by :gh-user:`WyattBlue` in (:pr:`2623`), closes :issue:`2501`.

Performance:

- ``VideoFrame.from_ndarray()`` is 13-33x faster, and 6-11x faster, for planar RGB (``gbrp``, ``gbrap``, ``gbrp10le``, ``gbrp16le``, and ``gbrpf32le``); a ``gbrp`` frame takes 0.3 ms instead of 8.8 ms, and 2.2 ms instead of 19.7 ms, by :gh-user:`WyattBlue` in (:pr:`2598`, :pr:`2599`, :pr:`2600`).
- ``VideoFrame.to_ndarray()`` is 2.1-6.3x faster for ``gbrp10le``, and 2.6 and 2.2x faster for ``gbrpf32le``; ``gbrp``, ``gbrap``, and ``gbrp16le`` take the same time as before, by :gh-user:`WyattBlue` in (:pr:`2599`, :pr:`2600`, :pr:`2619`).
- ``to_ndarray()`` and ``from_ndarray()`` are 5-15x faster, and 2.1-3.7x faster, for ``yuv444p16le``, ``yuva444p16le``, and ``yuv444p`` with ``channel_last=True``, by :gh-user:`WyattBlue` in (:pr:`2600`, :pr:`2619`).
- ``to_ndarray()`` and ``from_ndarray()`` are 5-12x faster, and 2.0-3.2x faster, for the big-endian ``gray16be`` and ``rgb48be``, by :gh-user:`WyattBlue` in (:pr:`2599`).
- For ``yuv420p``, ``from_ndarray()`` is 1.6-1.8x faster, and ``to_ndarray()`` 1.06-1.12x faster, by :gh-user:`WyattBlue` in (:pr:`2576`, :pr:`2594`, :pr:`2619`).
- ``VideoFrame.to_image()`` is 1.8-2.4x faster on macOS; it takes the same time as before on Linux, by :gh-user:`WyattBlue` in (:pr:`2599`, :pr:`2619`).
- ``AudioFrame.to_ndarray()`` is 4.7-7.4x faster, and 6.3-7.6x faster, and ``AudioFrame.from_ndarray()`` 2.5-3.2x faster, for frames of 1024 ``fltp`` samples, by :gh-user:`WyattBlue` in (:pr:`2598`).
- Small frames cost less-make: ``from_ndarray()`` on a 64×64 array is 3.9-5.7x faster for ``rgb24``, and 21-17x faster for ``gbrp``. ``container.streams[0]`` is 8.6-12x faster, by :gh-user:`WyattBlue` in (:pr:`2598`, :pr:`2599`).
- Whole jobs that go through NumPy gain accordingly. Resampling a minute of 48 kHz stereo-16 kHz mono arrays is 1.4-2.4x faster, writing 1280×720 ``gbrp10le`` arrays as DNxHR 444 is 1.4-1.8x faster, writing ``gbrpf32le`` arrays as raw video is 1.9-2.6x faster, and decoding H.264-``gbrpf32le`` arrays is 1.15-1.23x faster.
- ``import av`` is 1.4x faster, loads 63 fewer standard-library modules and allocates 66% less memory, by :gh-user:`WyattBlue`.

Fixes:

- Encoding with a ``d3d11va`` hwaccel, such as ``h264_amf`` on AMD GPUs, no longer fails with "Could not create the texture": the encoder's frame pool now makes one D3D11 texture per frame instead of a fixed texture array, by :gh-user:`Kruk2` in (:pr:`2608`).
- ``loudnorm.stats()`` no longer leaves FFmpeg's log callback installed when it fails, and raises when the decoder can't be set up, by :gh-user:`WyattBlue` in (:pr:`2575`).
- ``Packet(size)`` raises ``OverflowError`` for a size over ``INT_MAX`` instead of wrapping it, by :gh-user:`WyattBlue` in (:pr:`2575`).
- A rational of ``-2**31/n`` read from FFmpeg is no longer off by one, by :gh-user:`WyattBlue` in (:pr:`2575`).
- ``SubtitleStream.decode()`` drains the decoder fully, and a subtitle stream without a codec context raises ``AttributeError`` for unknown attributes, by :gh-user:`WyattBlue` in (:pr:`2575`).
- Reading from a Python file object checks its allocations, by :gh-user:`WyattBlue` in (:pr:`2575`).
- A ``Graph``, and every ``AudioResampler``, is freed as soon as it is dropped, without waiting for the cycle collector, by :gh-user:`WyattBlue` in (:pr:`2579`).
- ``FilterContext.process_command()`` without an argument no longer crashes, by :gh-user:`WyattBlue` in (:pr:`2579`).
- ``VideoPlane.__dlpack__()`` and ``__dlpack_device__()`` no longer raise ``AttributeError`` on CUDA frames, by :gh-user:`WyattBlue` in (:pr:`2592`), fixes :issue:`2590`.
- ``src_color_range`` is no longer ignored for ``yuvj420p`` and the other J formats, which swscale always took for full range, by :gh-user:`WyattBlue` in (:pr:`2620`), fixes :issue:`2618`.
- ``container.decode()`` works on a file that has a data stream: a stream that can't be decoded has a ``decode()`` that gives no frames. ``Packet.decode()`` raises ``ValueError`` for a packet without a stream, by :gh-user:`WyattBlue` in (:pr:`2616`).
- The type stubs check under Python 3.11 and 3.12: ``Buffer``, ``override``, and ``CapsuleType`` are imported from ``typing_extensions``, by :gh-user:`WyattBlue` in (:pr:`2623`).
- Compute ``AudioFifo`` timestamps without floating-point rounding errors.
- ``VideoFrame.reformat()`` no longer aborts the process when resizing a hardware frame without naming a format, and raises ``ValueError`` when asked to convert to a hardware pixel format, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``encode_subtitle()`` on a subtitle decoder raises ``ValueError`` instead of crashing, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``OutputContainer.add_data_stream()`` raises ``ValueError`` when given ``options`` without a codec, instead of crashing, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``PacketSideData`` raises ``ValueError`` for an unknown type instead of crashing in ``data_desc``, and knows the ``gain_map_params`` type of FFmpeg 9, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``loudnorm.stats()`` raises ``ValueError`` for a stream of an output container instead of crashing, accepts an empty argument string, and no longer replaces FFmpeg's default log callback once ``restore_default_callback()`` has been called, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``Plane(frame, index)`` raises ``ValueError`` for an index that is out of range, instead of reading past the frame, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoPlane.update()`` and ``VideoFrame.set_image()`` write the right rows of a frame with a negative line size, such as one from the ``vflip`` filter; ``update()`` wrote past the end of the plane, and ``set_image()`` stored the image upside down, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoFrame.from_numpy_buffer()`` no longer exposes memory past the end of an array that is a view, such as a column crop, and raises ``ValueError`` when the frame would not fit in the array, by :gh-user:`WyattBlue` in (:pr:`2633`).
- A frame made by ``VideoFrame.from_dlpack()`` from the planes of a read-only frame is read-only too, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``reformat()`` and filter graphs no longer read past the end of the array behind a ``from_numpy_buffer()`` frame that is less than 16 pixels wide, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoPlane.__dlpack__()`` exports float16 planes as float16 instead of uint16, and no longer drops the last chroma row and column of an ``nv12`` or ``p010le`` frame with an odd size, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoFrame.from_ndarray()`` and ``to_ndarray()`` give an empty frame, and an empty array of the usual shape, for a size of zero instead of raising or returning an array with no channels, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``Frame.make_writable()`` makes the planes of a frame over a read-only array writable, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoFrame.set_image()`` raises ``ValueError`` for a frame that is not ``rgb24`` or an image of another size, instead of writing RGB bytes into it, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``VideoFrame(width, height)`` raises ``OverflowError`` for a size over ``INT_MAX`` instead of wrapping it, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``CodecContext.stats_out`` holds the first-pass statistics after ``encode()``, where it was always empty, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``encode()`` no longer writes its timestamps into the frame it is given, so the same frame can be encoded more than once, by :gh-user:`WyattBlue` in (:pr:`2633`).
- A ``CodecContext.open()`` that fails no longer leaves ``time_base`` at 1/1000000, by :gh-user:`WyattBlue` in (:pr:`2633`).
- Setting ``flags``, ``extradata``, ``rc_buffer_size``, or ``bit_rate_tolerance`` on an open encoder raises ``RuntimeError`` instead of crashing the next ``encode()``, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``global_quality`` raises ``OverflowError`` instead of wrapping, by :gh-user:`WyattBlue` in (:pr:`2633`).
- An ``add_stream()``, ``add_mux_stream()``, ``add_stream_from_template()``, or ``add_attachment()`` call that raises no longer leaves a stream behind or the container unable to add another, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``mux()`` keeps its own reference to a packet it holds until a stream's extradata is known, so the packet can be reused; a packet with a bad stream index raises at once instead of at ``close()``, where it also dropped the packets after it, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``InputContainer.seek()`` gets its own read deadline, so it no longer fails when the ``timeout`` has run out since the last read, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``InputContainer.size`` raises the exception of the file object's ``seek()`` instead of leaving it for a later, unrelated call, by :gh-user:`WyattBlue` in (:pr:`2633`).
- Adding a stream to an output whose header is written raises ``ValueError`` instead of crashing ``mux()`` or ``close()``, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``mux()`` raises ``RuntimeError`` after the header could not be written, instead of crashing when it writes the header again, by :gh-user:`WyattBlue` in (:pr:`2633`).
- Assigning ``Container.flags`` no longer clears ``custom_io`` on a container opened from a file object, which crashed ``close()``, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``Packet.iter_sidedata()`` no longer crashes when the packet changes while it is suspended, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``av.open()`` accepts a file object whose ``mode`` is not a string, such as a ``GzipFile`` before Python 3.13, by :gh-user:`WyattBlue` in (:pr:`2633`).
- An ``AudioResampler`` can be used again after its first ``resample()`` fails, and raises ``ValueError`` for a frame that differs from the first when it is passing frames through, by :gh-user:`WyattBlue` in (:pr:`2633`).
- A ``Graph`` can still be configured after an ``add()`` or ``add_buffer()`` that fails, and the name of the filter that failed can be used again; ``add_abuffer()`` accepts an ``AudioFrame`` as its template, by :gh-user:`WyattBlue` in (:pr:`2633`).
- Frames read from an ``AudioFifo`` have their own ``duration``, and no longer the ``dts`` and ``opaque`` of the first frame written, by :gh-user:`WyattBlue` in (:pr:`2633`).
- A ``time_base`` assignment that fails leaves the old value whole, and ``AVRational(-2**63, n)`` reduces or raises ``OverflowError`` instead of giving 0, by :gh-user:`WyattBlue` in (:pr:`2633`).
- ``AudioLayout.name`` is no longer cut off at 128 characters, by :gh-user:`WyattBlue` in (:pr:`2633`).
- A repeated log message is given to the ``logging.Capture`` it was logged in, not to the next one, by :gh-user:`WyattBlue` in (:pr:`2633`).
- The flush packets ``demux()`` yields at the end have the ``stream_index`` of their stream instead of 0, by :gh-user:`WyattBlue`.
- ``VideoFrame.reformat()`` no longer scales the two fields of an interlaced frame apart, which gave different pixels from FFmpeg's ``scale`` filter and failed for some heights, by :gh-user:`WyattBlue`.
- The sample aspect ratio of an encoder reaches containers that store it themselves, such as Matroska and NUT, and ``add_stream_from_template()`` keeps the template's sample aspect ratio, average frame rate, and disposition, by :gh-user:`WyattBlue`.
- ``av.filter.loudnorm.stats()`` raises the exception of a file object's ``read()`` instead of returning partial statistics and leaving it for a later, unrelated call, by :gh-user:`WyattBlue`.
- ``CodecContext.profile = None`` unsets the profile, and an unknown profile name raises ``ValueError`` instead of being ignored, by :gh-user:`WyattBlue`.
- ``av.open()`` raises ``ValueError`` for a ``buffer_size`` below 1, instead of hanging on the first write to a file object when it is 0, by :gh-user:`WyattBlue`.
- Using a container from inside its own file object's ``read()`` or ``write()``, or a ``CodecContext`` from a logging handler while it is decoding or encoding, raises ``RuntimeError`` instead of crashing, by :gh-user:`WyattBlue`.
- ``add_stream_from_template()`` copies the average frame rate of a data stream, so remuxing a .mov with a timecode track no longer fails at ``close()`` with "avg_frame_rate not set for tmcd track", by :gh-user:`leocarboo`.
- Packets from ``BitStreamFilterContext.filter()`` have the time base the filter puts them in, and packets given to it are rescaled to the time base of ``in_stream``, so remuxing through ``setts=time_base=...`` no longer changes the speed, by :gh-user:`c4p0`.
- ``OutputContainer.close()`` closes the output file when the header could not be started or a held packet could not be written, instead of leaking its file descriptor and losing the data not yet written, by :gh-user:`WyattBlue`.

19.X and Below
--------------
..
  or see older git commits

`19.X Changelog <https://pyav.basswood.io/docs/19.1/development/changelog.html>`

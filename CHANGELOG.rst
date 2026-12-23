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
- Build abi3t wheels for Python 3.15 and later: one binary that every CPython from 3.15 on loads, with or without the GIL (PEP 803), by :gh-user:`WyattBlue` in (:pr:`2582`, :pr:`2586`).
- Cython is no longer a build requirement, and the sdist is less than half the size, by :gh-user:`WyattBlue` in (:pr:`2604`).

Performance:

-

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
- ``src_color_range`` is no longer ignored for ``yuvj420p`` and the other J formats, which swscale always took for full range, by :gh-user:`WyattBlue`, fixes :issue:`2618`.
- ``Graph.add_buffer()`` with a template frame on a hardware device gives the frame's hardware frames context to the buffer source, so hardware filters after it, such as ``hwdownload`` or ``scale_vaapi``, can be configured, by :gh-user:`fr0styx`.


19.X and Below
--------------
..
  or see older git commits

`19.X Changelog <https://pyav.basswood.io/docs/19.1/development/changelog.html>`

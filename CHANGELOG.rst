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

v20.0.0 (Unreleased)
--------------------

Major:

-

Features:

- Add ``VideoFrame.reformat_to()`` and ``VideoReformatter.reformat_to()`` to convert into an existing frame, e.g. one from ``VideoFrame.from_numpy_buffer()``.

Performance:

-

Fixes:

- Encoding with a ``d3d11va`` hwaccel, such as ``h264_amf`` on AMD GPUs, no longer fails with "Could not create the texture": the encoder's frame pool now makes one D3D11 texture per frame instead of a fixed texture array. By :gh-user:`Kruk2`.


19.X and Below
--------------
..
  or see older git commits

`19.X Changelog <https://pyav.basswood.io/docs/19.1/development/changelog.html>`

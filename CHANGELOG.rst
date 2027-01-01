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

v19.2.1 (Unreleased)
--------------------

Features:

- Add ``Frame.copy_props_from()`` to copy the timestamps, color properties, metadata, and side data of another frame onto one that keeps its own data, format, and size; ``side_data=False`` leaves the side data out, by :gh-user:`WyattBlue`, closes :issue:`2659`.
- Add ``Frame.side_data.remove()`` to remove the side data of a type from a frame, by :gh-user:`WyattBlue`.

Performance:

-

Fixes:

-

19.X and Below
--------------
..
  or see older git commits

`19.X Changelog <https://pyav.basswood.io/docs/19.1/development/changelog.html>`

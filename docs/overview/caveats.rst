Caveats
=======

.. _authority_of_docs:

Authority of Documentation
--------------------------

FFmpeg_ is extremely complex, and the PyAV developers have not been successful in making it 100% clear to themselves in all aspects. Our understanding of how it works and how to work with it is via reading the docs, digging through the source, performing experiments, and hearing from users where PyAV isn't doing the right thing.

Only where this documentation is about the mechanics of PyAV can it be considered authoritative. Anywhere that we discuss something that is about the underlying FFmpeg libraries comes with the caveat that we can not be 100% sure on it. It is, unfortunately, often on the user to understand and deal with edge cases. We encourage you to bring them to our attention via GitHub_ so that we can try to make PyAV deal with it.


Unsupported Features
--------------------

Our goal is to provide all of the features that make sense for the contexts that PyAV would be used in. If there is something missing, please reach out on GitHub_ or open a feature request (or even better a pull request). Your request will be more likely to be addressed if you can point to the relevant `FFmpeg API documentation <https://ffmpeg.org/doxygen/trunk/index.html>`__.


Sub-Interpreters
----------------

PyAV can enable Cython's per-interpreter module state as experimental groundwork, but it still cannot be imported by CPython sub-interpreters with their own GIL. Cython extension types continue to share internal vtable state between interpreters; repeated or concurrent interpreter creation can crash the process (`Cython issue #6445 <https://github.com/cython/cython/issues/6445>`__). PyAV will not declare compatibility with own-GIL sub-interpreters until Cython supports extension types safely across interpreters.

.. _garbage_collection:

Garbage Collection
------------------

An unclosed container is in a reference cycle with its streams, so it is only freed when Python's cyclic garbage collector runs, not when its last reference goes. In a loop that opens many containers, dozens to hundreds can build up first, each keeping its file open.

An output container is never closed by the garbage collector: one dropped without :meth:`.Container.close` is freed without its trailer, leaving an incomplete file.

Until we resolve this issue, you should explicitly call :meth:`.Container.close` or use the container as a context manager::

    with av.open(path) as container:
        # Do stuff with it.


.. _FFmpeg: https://ffmpeg.org/
.. _GitHub: https://github.com/PyAV-Org/PyAV

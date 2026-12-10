import doctest
import pkgutil
import re
import types
import unittest
from unittest import TestCase

import av
import av._bundle
import av.datasets

VIDEO_PATH = av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")


def register_doctests(mod: str | types.ModuleType) -> None:
    if isinstance(mod, str):
        mod = __import__(mod, fromlist=[""])

    try:
        suite = doctest.DocTestSuite(
            mod,
            extraglobs={"av": av, "video_path": VIDEO_PATH},
            optionflags=doctest.IGNORE_EXCEPTION_DETAIL
            | doctest.ELLIPSIS
            | doctest.NORMALIZE_WHITESPACE,
        )
    except ValueError:
        return

    cls_name = "Test" + "".join(x.title() for x in mod.__name__.split("."))
    cls = type(cls_name, (TestCase,), {})

    for test in suite:
        assert isinstance(test, doctest.DocTestCase)

        def func(self: TestCase, test: doctest.DocTestCase = test) -> None:
            # Go through run(); since Python 3.15, runTest() reports to the
            # result that only run() sets.
            result = unittest.TestResult()
            test.run(result)
            if problems := result.errors + result.failures:
                self.fail("\n".join(tb for _, tb in problems))
            if any(t is test for t, _ in result.skipped):
                self.skipTest("all examples were skipped")

        name = str("test_" + re.sub("[^a-zA-Z0-9]+", "_", test.id()).strip("_"))
        func.__name__ = name
        setattr(cls, name, func)

    globals()[cls_name] = cls


# The compiled modules have no file in the package (their sources are
# generated elsewhere, see scripts/nimtocy.sh): the bundle lists them.
module_names = set(av._bundle.names())
for importer, mod_name, ispkg in pkgutil.walk_packages(
    path=av.__path__, prefix=av.__name__ + ".", onerror=lambda x: None
):
    module_names.add(mod_name)
for mod_name in sorted(module_names):
    register_doctests(mod_name)

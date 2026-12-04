import numbers
import warnings
from fractions import Fraction

import cython
from cython.cimports.av.error import err_check

from av.error import UnusedOptionWarning
from av.rational import AVRational

# What an option value may be. Anything but a str is converted to one.
OptionValue = str | bool | int | float | Fraction | AVRational

# ffmpeg command-line flags that are not FFmpeg options, and what to use in
# PyAV instead.
_QUANTIZER = "for a fixed quantizer, set qmin and qmax"
_CLI_HINTS = {
    "q": _QUANTIZER,
    "qscale": _QUANTIZER,
    "c": "choose the codec with add_stream()",
    "codec": "choose the codec with add_stream()",
    "vcodec": "choose the codec with add_stream()",
    "acodec": "choose the codec with add_stream()",
    "r": "set the frame rate with add_stream(rate=...)",
    "s": "set the stream's width and height",
    "pix_fmt": "set the stream's pix_fmt",
    "f": "choose the format with av.open(format=...)",
    "vf": "filter frames with av.filter.Graph",
    "af": "filter frames with av.filter.Graph",
    "filter_complex": "filter frames with av.filter.Graph",
    "ss": "seek with container.seek()",
    "map": "choose streams with container.streams",
    "loglevel": "set the level with av.logging.set_level()",
}


def _option_hint(key: str) -> str | None:
    base, _, specifier = key.partition(":")
    if base in _CLI_HINTS:
        return f"{key!r} is an ffmpeg command-line flag: {_CLI_HINTS[base]}"
    if specifier:
        # e.g. "b:v": options given to a stream are for that stream already.
        return f"{key!r} has an ffmpeg stream specifier; drop it and use {base!r}"
    return None


def warn_unused_options(user: str, unused: dict) -> None:
    """Warn that `user` (e.g. "The muxer") left the `unused` options."""
    if unused:
        message = f"{user} did not use these options: {unused}"
        hints = [hint for key in unused if (hint := _option_hint(key)) is not None]
        if hints:
            message += ". " + ". ".join(hints)
        # Cython adds no frames of its own, so this points at the caller's line.
        warnings.warn(message, UnusedOptionWarning)


@cython.cfunc
def value_to_str(value) -> str:
    """The string FFmpeg's option parser reads for `value`."""
    if isinstance(value, str):
        return value
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, numbers.Integral):
        return str(int(value))
    if isinstance(value, numbers.Rational):  # Fraction, AVRational
        return f"{value.numerator}/{value.denominator}"
    if isinstance(value, numbers.Real):
        return repr(float(value))
    raise TypeError(
        "values must be str, bool, int, float, or a fraction, "
        f"not {type(value).__name__}"
    )


@cython.final
@cython.cclass
class Dictionary:
    def __cinit__(self, *args, **kwargs):
        for arg in args:
            self.update(arg)
        if kwargs:
            self.update(kwargs)

    def __dealloc__(self):
        if self.ptr != cython.NULL:
            lib.av_dict_free(cython.address(self.ptr))

    def __getitem__(self, key: cython.str):
        element: cython.pointer[lib.AVDictionaryEntry] = lib.av_dict_get(
            self.ptr, key, cython.NULL, 0
        )
        if element == cython.NULL:
            raise KeyError(key)
        return element.value

    def __setitem__(self, key: cython.str, value):
        """Set `key`. A number or bool `value` is converted to the string FFmpeg
        would read for it."""
        err_check(
            lib.av_dict_set(cython.address(self.ptr), key, value_to_str(value), 0)
        )

    def __delitem__(self, key: cython.str):
        err_check(lib.av_dict_set(cython.address(self.ptr), key, cython.NULL, 0))

    def __len__(self):
        return err_check(lib.av_dict_count(self.ptr))

    def __iter__(self):
        # Collect the keys up front: setting or deleting an item while a lazy
        # iterator holds an entry pointer would leave it dangling.
        keys: list = []
        element: cython.pointer[lib.AVDictionaryEntry] = cython.NULL
        while True:
            element = lib.av_dict_get(self.ptr, "", element, lib.AV_DICT_IGNORE_SUFFIX)
            if element == cython.NULL:
                break
            keys.append(element.key)
        return iter(keys)

    def __repr__(self):
        return f"av.Dictionary({dict(self)!r})"

    def keys(self):
        return list(self)

    def copy(self):
        other: Dictionary = Dictionary()
        lib.av_dict_copy(cython.address(other.ptr), self.ptr, 0)
        return other

    def pop(self, key: str):
        value = self[key]
        del self[key]
        return value

    def update(self, other=(), /, **kwds):
        if isinstance(other, Dictionary):
            lib.av_dict_copy(
                cython.address(self.ptr), cython.cast(Dictionary, other).ptr, 0
            )
        elif hasattr(other, "keys"):
            for key in other.keys():
                self[key] = other[key]
        else:
            for key, value in other:
                self[key] = value
        for key, value in kwds.items():
            self[key] = value

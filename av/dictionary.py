import numbers
import warnings

import cython
from cython.cimports.av.error import err_check

from av.error import UnusedOptionWarning


def warn_unused_options(user: str, unused: dict) -> None:
    """Warn that `user` (e.g. "The muxer") left the `unused` options."""
    if unused:
        # Cython adds no frames of its own, so this points at the caller's line.
        warnings.warn(
            f"{user} did not use these options: {unused}", UnusedOptionWarning
        )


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

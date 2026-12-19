import libav as lib
import py/numbers
import py/warnings
from py/fractions import Fraction
from av/error import err_check
from py/av/error import UnusedOptionWarning
from py/av/rational import AVRational

type OptionValue* = PyStr | PyBool | PyInt | PyFloat | Fraction | AVRational
  ## What an option value may be. Anything but a str is converted to one.

# ffmpeg command-line flags that are not FFmpeg options, and what to use in
# PyAV instead.
let `_ QUANTIZER` = "for a fixed quantizer, set qmin and qmax"
let `_ CLI_HINTS` = {"q": `_ QUANTIZER`, "qscale": `_ QUANTIZER`, "c": "choose the codec with add_stream()", "codec": "choose the codec with add_stream()", "vcodec": "choose the codec with add_stream()", "acodec": "choose the codec with add_stream()", "r": "set the frame rate with add_stream(rate=...)", "s": "set the stream's width and height", "pix_fmt": "set the stream's pix_fmt", "f": "choose the format with av.open(format=...)", "vf": "filter frames with av.filter.Graph", "af": "filter frames with av.filter.Graph", "filter_complex": "filter frames with av.filter.Graph", "ss": "seek with container.seek()", "map": "choose streams with container.streams", "loglevel": "set the level with av.logging.set_level()"}
proc `_ option_hint`(key: PyStr): OrNone[PyStr] {.def.} =
  let (base, `_`, specifier) = key.partition(":")
  if base in `_ CLI_HINTS`:
    return &"{key!r} is an ffmpeg command-line flag: {`_ CLI_HINTS`[base]}"
  if specifier:
    # e.g. "b:v": options given to a stream are for that stream already.
    &"{key!r} has an ffmpeg stream specifier; drop it and use {base!r}"
  else:
    nil

proc warn_unused_options(user: PyStr, unused: PyDict) {.def.} =
  ## Warn that `user` (e.g. "The muxer") left the `unused` options.
  if unused:
    var message = &"{user} did not use these options: {unused}"
    var hints = PyList()
    for key in unused:
      let hint = `_ option_hint`(key)
      if hint != nil:
        hints.add hint
    if hints:
      message &= ". " & ". ".join(hints)
    # Compiled code adds no frames of its own, so this points at the caller's line.
    warnings.warn(message, UnusedOptionWarning)

proc value_to_str*(value: PyObject): PyStr =
  ## The string FFmpeg's option parser reads for `value`.
  if isinstance(value, PyStr):
    value
  elif value of PyBool:
    (if value: "1" else: "0")
  elif isinstance(value, numbers.Integral):
    PyStr(PyInt(value))
  elif isinstance(value, numbers.Rational):
    &"{value.numerator}/{value.denominator}"
  elif isinstance(value, numbers.Real):
    repr(PyFloat(value))
  else:
    raise TypeError(
      &"values must be str, bool, int, float, or a fraction, not {builtins.type(value).`=name`}"
    )

type Dictionary* {.final.} = ref object of RootObj
  raw* {.exportc: "ptr".}: ptr lib.AVDictionary

proc `=cinit`(self: Dictionary, args: varargs[PyObject], kwargs: PyKwargs) =
  for arg in args:
    self.update(arg)
  if kwargs:
    self.update(kwargs)

proc `=destroy`(self: Dictionary) =
  lib.av_dict_free(addr self.raw)

proc `[]`(self: Dictionary, key: PyStr): PyStr =
  let element: ptr lib.AVDictionaryEntry = lib.av_dict_get(self.raw, key, nil, 0)
  if element == nil:
    raise KeyError(key)

  element.value

proc `[]=`(self: Dictionary, key: PyStr, value: PyObject) =
  ## Set `key`. A number or bool `value` is converted to the string FFmpeg
  ## would read for it.
  err_check(lib.av_dict_set(addr self.raw, key, value_to_str(value), 0))

proc `=del`(self: Dictionary, key: PyStr) =
  err_check(lib.av_dict_set(addr self.raw, key, nil, 0))

proc len(self: Dictionary): cint =
  err_check(lib.av_dict_count(self.raw))

iterator items(self: Dictionary): PyObject =
  # Collect the keys up front: setting or deleting an item while a lazy
  # iterator holds an entry pointer would leave it dangling.
  var keys: PyList = []
  var element: ptr lib.AVDictionaryEntry = nil
  while true:
    element = lib.av_dict_get(self.raw, "", element, lib.AV_DICT_IGNORE_SUFFIX)
    if element == nil:
      break
    keys.append(element.key)
  for key in keys:
    yield key

proc `=repr`(self: Dictionary): PyStr =
  &"av.Dictionary({PyDict(self)!r})"

proc keys(self: Dictionary): PyList {.def.} =
  ## The dictionary's keys, as a ``list`` (unlike :meth:`dict.keys`, not a view).
  PyList(self)

method copy(self: Dictionary): Dictionary {.cpdef.} =
  ## Return a shallow copy of this dictionary.
  result = Dictionary()
  discard lib.av_dict_copy(addr result.raw, self.raw, 0)

proc pop(self: Dictionary, key: PyStr): PyObject {.def.} =
  ## Remove and return the value for `key`.
  ##
  ## :raises KeyError: If `key` is not present.
  result = self[key]
  err_check(lib.av_dict_set(addr self.raw, key, nil, 0))

proc update(self: Dictionary, other: PyObject = (), _: PosOnly, kwds: PyKwargs) {.def.} =
  ## Update with key/value pairs from `other` and `kwds`, overwriting
  ## existing keys. Mirrors :meth:`dict.update`.
  if other of Dictionary:
    discard lib.av_dict_copy(addr self.raw, cast[Dictionary](other).raw, 0)
  elif hasattr(other, "keys"):
    for key in other.keys():
      self[key] = other[key]
  else:
    for key, value in other:
      self[key] = value
  for key, value in kwds:
    self[key] = value

import libav as lib
from av/error import err_check
from cpython/unicode import PyUnicode_DecodeUTF8
from libc/string import strlen

# type: ignore
proc decodeCString(s: ptr cchar): PyStr =
  PyUnicode_DecodeUTF8(s, Py_ssize_t(strlen(s)), "surrogateescape")

proc avdict_to_dict*(input: ptr lib.AVDictionary): PyDict =
  var element: ptr lib.AVDictionaryEntry = nil
  while true:
    element = lib.av_dict_get(input, "", element, lib.AV_DICT_IGNORE_SUFFIX)
    if element == nil:
      break
    result[decodeCString(element.key)] = decodeCString(element.value)

proc dict_to_avdict*(dst: ptr ptr lib.AVDictionary, src: PyDict) =
  lib.av_dict_free(dst)
  for key, value in src:
    err_check(lib.av_dict_set(dst, key.encode("utf-8", "surrogateescape"), value.encode("utf-8", "surrogateescape"), 0))

proc to_avrational*(frac: PyObject, input: var lib.AVRational) =
  # Both convert before either is stored: a failure leaves `input` as it was.
  let num: cint = frac.numerator
  let den: cint = frac.denominator
  input.num = num
  input.den = den

proc check_ndarray*(array, dtype: PyObject, ndim: cint) =
  ## Check a numpy array has the expected data type and number of dimensions.
  if array.dtype != dtype:
    raise ValueError(&"Expected numpy array with dtype `{dtype}` but got `{array.dtype}`")

  if array.ndim != ndim:
    raise ValueError(&"Expected numpy array with ndim `{ndim}` but got `{array.ndim}`")

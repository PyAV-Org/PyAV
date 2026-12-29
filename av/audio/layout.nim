import libav as lib
from av/error import err_check
from cpython/bytes import PyBytes_FromStringAndSize

type AudioChannel {.pyclass.} = ref object
  name: PyStr
  description: PyStr

proc `=repr`(self: AudioChannel): PyStr =
  &"<av.AudioChannel '{self.name}' ({self.description})>"

proc `=eq`(self: AudioChannel, other: PyObject): PyObject =
  ## Two channels are equal when their name and description are.
  ##
  ## Channels are built on access rather than cached, so this compares what
  ## they describe rather than the objects.
  if not (other of AudioChannel):
    return NotImplemented
  self.name == other.name and self.description == other.description

proc `=hash`(self: AudioChannel): PyObject =
  hash((self.name, self.description))

proc get_audio_layout*(c_layout: lib.AVChannelLayout): AudioLayout =
  ## Get an AudioLayout from C.
  result = new(AudioLayout)
  err_check(lib.av_channel_layout_copy(addr result.layout, addr c_layout))

type AudioLayout* {.final.} = ref object of RootObj
  layout*: lib.AVChannelLayout

proc `=destroy`(self: AudioLayout) =
  lib.av_channel_layout_uninit(addr self.layout)

proc toChannelLayout*(layout: PyObject, dst: var lib.AVChannelLayout) =
  ## Set `dst` to the layout `layout` (a str or an AudioLayout) names,
  ## without making an AudioLayout. `dst` must be uninitialized after.
  if builtins.type(layout) is PyStr:
    let ret = lib.av_channel_layout_from_string(addr dst, layout)
    if ret != 0:
      raise ValueError(&"Invalid layout: {layout}")
  elif layout of AudioLayout:
    err_check(lib.av_channel_layout_copy(addr dst, addr cast[AudioLayout](layout).layout))
  else:
    raise TypeError(&"layout must be of type: string | av.AudioLayout, got {builtins.type(layout)}")

proc `=cinit`(self: AudioLayout, layout: PyObject) =
  toChannelLayout(layout, self.layout)

proc `=repr`(self: AudioLayout): PyStr =
  &"<av.{self.className} {self.name!r}>"

proc `=eq`(self: AudioLayout, other: PyObject): bool =
  if not (other of AudioLayout):
    return false
  var cOther: lib.AVChannelLayout = cast[AudioLayout](other).layout
  lib.av_channel_layout_compare(addr self.layout, addr cOther) == 0

proc nb_channels(self: AudioLayout): cint {.def, property.} =
  self.layout.nb_channels

proc channels(self: AudioLayout): PyTuple {.def, property.} =
  ## A ``tuple`` of :class:`AudioChannel`, one for each channel in the layout, in order.
  var buf: array[16, cchar]
  var buf2: array[128, cchar]
  var results: PyListOf[AudioChannel] = []
  for index in 0 ..< self.layout.nb_channels:
    let size = lib.av_channel_name(buf, csize_t(sizeof(buf)), lib.av_channel_layout_channel_from_index(addr self.layout, cuint(index)))
    let size2 = lib.av_channel_description(buf2, csize_t(sizeof(buf2)), lib.av_channel_layout_channel_from_index(addr self.layout, cuint(index)))
    results.append(AudioChannel(PyBytes_FromStringAndSize(buf, size - 1).decode("utf-8"), PyBytes_FromStringAndSize(buf2, size2 - 1).decode("utf-8")))
  PyTuple(results)

proc name(self: AudioLayout): PyStr {.def, property.} =
  ## The canonical name of the audio layout.
  var layoutName: array[129, cchar]
  let ret = lib.av_channel_layout_describe(addr self.layout, layoutName, csize_t(sizeof(layoutName)))
  if ret < 0:
    raise RuntimeError(&"Failed to get layout name: {ret}")

  if ret <= sizeof(layoutName):
    return layoutName
  # It was cut short: ret is the size the whole name needs.
  var longName = newString(ret)
  let longPtr = cast[ptr cchar](cstring(longName))
  if lib.av_channel_layout_describe(addr self.layout, longPtr, csize_t(ret)) < 0:
    raise RuntimeError("Failed to get layout name")
  longPtr

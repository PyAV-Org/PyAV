import libav as lib
from av/audio/format import AudioFormat, get_audio_format, toSampleFmt
from av/audio/layout import AudioLayout, get_audio_layout, toChannelLayout
from av/frame import Frame
from av/audio/plane import AudioPlane
from av/error import err_check
from av/utils import check_ndarray
from cpython/buffer import Py_buffer, PyBUF_SIMPLE, PyBUF_WRITABLE, PyBuffer_Release, PyObject_GetBuffer
from libc/string import memcpy
export AudioFormat, AudioLayout, Frame

proc alloc_audio_frame*(): AudioFrame =
  result = new(AudioFrame)
  result.raw = lib.av_frame_alloc()  # as Frame's =cinit does

let format_dtypes = {"dbl": "f8", "dblp": "f8", "flt": "f4", "fltp": "f4", "s16": "i2", "s16p": "i2", "s32": "i4", "s32p": "i4", "u8": "u1", "u8p": "u1"}
type AudioFrame* {.final.} = ref object of Frame
  ## A frame of audio.
  buffer: ptr uint8
  bufSize: csize_t
  layout* {.readonly.}: AudioLayout
    ## The audio channel layout.
    ##
    ## :type: AudioLayout
  format* {.readonly.}: AudioFormat
    ## The audio sample format.
    ##
    ## :type: AudioFormat

proc `=cinit`(self: AudioFrame, format: PyObject = "s16", layout: PyObject = "stereo", samples: PyObject = 0, align: PyObject = 1) =
  let sampleFmt = toSampleFmt(format)
  var cLayout: lib.AVChannelLayout
  toChannelLayout(layout, cLayout)
  try:
    self.setup(sampleFmt, cLayout, samples, align)
  finally:
    lib.av_channel_layout_uninit(addr cLayout)

proc setup*(self: AudioFrame, format: lib.AVSampleFormat, layout: lib.AVChannelLayout, nb_samples, align: cuint) =
  self.raw.nb_samples = cint(nb_samples)
  self.raw.format = format
  err_check(lib.av_channel_layout_copy(addr self.raw.ch_layout, addr layout))
  # Sometimes this is called twice. Oh well.
  self.initUserAttributes()
  if self.layout.nb_channels != 0 and nb_samples != 0:
    # Cleanup the old buffer.
    lib.av_freep(addr self.buffer)
    # Get a new one.
    self.bufSize = csize_t(err_check(lib.av_samples_get_buffer_size(nil, self.layout.nb_channels, cint(nb_samples), format, cint(align))))
    # Raw storage for the frame's data. Nothing else may touch it.
    self.buffer = cast[ptr uint8](lib.av_malloc(self.bufSize))
    if self.buffer == nil:
      raise MemoryError("cannot allocate AudioFrame buffer")

    # Connect the data pointers to the buffer.
    err_check(lib.avcodec_fill_audio_frame(self.raw, self.layout.nb_channels, cast[lib.AVSampleFormat](self.raw.format), self.buffer, cast[cint](self.bufSize), cint(align)))

proc `=destroy`(self: AudioFrame) =
  lib.av_freep(addr self.buffer)

method initUserAttributes(self: AudioFrame) =
  self.layout = get_audio_layout(self.raw.ch_layout)
  self.format = get_audio_format(cast[lib.AVSampleFormat](self.raw.format))

proc `=repr`(self: AudioFrame): PyStr =
  &"<av.{self.className} pts={self.pts}, {self.samples} samples at {self.rate}Hz, {self.layout.name}, {self.format.name} at 0x{builtins.id(self):x}>"

proc from_ndarray(_: typedesc[AudioFrame], array: PyObject, format: PyObject = "s16", layout: PyObject = "stereo"): AudioFrame {.def.} =
  ## Construct a frame from a numpy array.
  import py/numpy as np
  # The C values, not AudioFormat and AudioLayout objects: the frame makes
  # its own.
  let sampleFmt = toSampleFmt(format)
  var cLayout: lib.AVChannelLayout
  toChannelLayout(layout, cLayout)
  try:
    let name: PyStr = lib.av_get_sample_fmt_name(sampleFmt)
    # map avcodec type to numpy type
    var dtype: PyObject
    try:
      dtype = np.dtype(format_dtypes[name])
    except KeyError:
      raise ValueError(&"Conversion from numpy array with format `{name}` is not yet supported")

    # check input format
    let nb_channels = cLayout.nb_channels
    check_ndarray(array, dtype, 2)
    var samples: PyObject
    if lib.av_sample_fmt_is_planar(sampleFmt) != 0:
      if array.shape[0] != nb_channels:
        raise ValueError(&"Expected planar `array.shape[0]` to equal `{nb_channels}` but got `{array.shape[0]}`")

      samples = array.shape[1]
    else:
      if array.shape[0] != 1:
        raise ValueError(&"Expected packed `array.shape[0]` to equal `1` but got `{array.shape[0]}`")

      samples = array.shape[1] div nb_channels
    result = alloc_audio_frame()
    result.setup(sampleFmt, cLayout, samples, 1)
  finally:
    lib.av_channel_layout_uninit(addr cLayout)
  # A contiguous array holds its rows one after another, as the frame's buffer
  # holds its planes, so one copy fills them all.
  if result.bufSize != 0 and array.flags.c_contiguous:
    var view: Py_buffer
    PyObject_GetBuffer(array, addr view, PyBUF_SIMPLE)
    let fits = csize_t(view.len) == result.bufSize
    if fits:
      memcpy(result.buffer, view.buf, result.bufSize)
    PyBuffer_Release(addr view)
    if fits:
      return
  for i, plane in result.planes:
    plane.update(array[i, 0..^1])

proc countPlanes*(self: AudioFrame): cint =
  if self.format.is_planar: self.layout.nb_channels else: 1

proc countFilledPlanes(self: AudioFrame): cint =
  ## The planes that have data.
  let nbPlanes = self.countPlanes()
  while result < nbPlanes and self.raw.extended_data[result] != nil:
    result += 1

proc planes(self: AudioFrame): PyTuple {.def, property.} =
  ## A tuple of :class:`~av.audio.plane.AudioPlane`.
  var planes = PyList()
  for i in 0 ..< self.countFilledPlanes():
    planes.add AudioPlane(self, i)
  PyTuple(planes)

proc samples(self: AudioFrame): cint {.def, property.} =
  ## Number of audio samples (per channel).
  self.raw.nb_samples

proc sample_rate(self: AudioFrame): cint {.def, property.} =
  ## Sample rate of the audio data, in samples per second.
  self.raw.sample_rate

proc `sample_rate=`(self: AudioFrame, value: PyObject) {.def.} =
  self.raw.sample_rate = value

proc rate(self: AudioFrame): cint {.def, property.} =
  ## Another name for :attr:`sample_rate`.
  self.raw.sample_rate

proc `rate=`(self: AudioFrame, value: PyObject) {.def.} =
  self.raw.sample_rate = value

proc to_ndarray(self: AudioFrame, copy: PyObject = nil): PyObject {.def.} =
  ## Get a numpy array of this frame.
  ##
  ## :param copy: Whether the array may share memory with this frame, as for
  ##     :func:`numpy.asarray`. ``None`` (the default) and ``True`` return an
  ##     array of its own. ``False`` returns a view, which needs all samples
  ##     in one plane: packed audio, or planar audio with one channel. It
  ##     raises :class:`ValueError` otherwise.
  ##
  ## .. note:: Numpy must be installed.
  import py/numpy as np
  var dtype: PyObject
  try:
    dtype = np.dtype(format_dtypes[self.format.name])
  except KeyError:
    raise ValueError(&"Conversion from {self.format.name!r} format to numpy array is not supported.")

  let count = (if self.format.is_planar: self.samples else: self.samples * self.layout.nb_channels)
  if copy is false:
    let planes = self.planes
    if len(planes) != 1:
      raise ValueError(&"Cannot view {len(planes)} planes of {self.format.name} audio as one array; pass copy=None or copy=True")

    return np.frombuffer(planes[0], dtype = dtype, count = count).reshape(1, -1)
  # Each plane is copied into its row of one array, instead of numpy stacking
  # an array per plane.
  let nbPlanes = self.countFilledPlanes()
  if nbPlanes == 0:
    raise ValueError("Cannot convert a frame without samples to a numpy array")

  let rowSize = csize_t(count) * csize_t(lib.av_get_bytes_per_sample(self.format.sample_fmt))
  if rowSize > csize_t(self.raw.linesize[0]):
    raise ValueError(&"{count} samples need {rowSize} bytes per plane, but the frame's planes are {self.raw.linesize[0]} bytes")

  result = np.empty((nbPlanes, count), dtype = dtype)
  var view: Py_buffer
  PyObject_GetBuffer(result, addr view, PyBUF_WRITABLE)
  let dst = cast[ptr uint8](view.buf)
  for i in 0 ..< nbPlanes:
    memcpy(dst + csize_t(i) * rowSize, self.raw.extended_data[i], rowSize)
  PyBuffer_Release(addr view)

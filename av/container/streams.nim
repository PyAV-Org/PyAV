import libav as lib
from av/stream import Stream, assertOpen
from av/container/core import assertOpen
from py/collections/abc import Iterator
export Stream

proc getMediaTypeEnum(`type`: PyStr): lib.AVMediaType =
  if `type` == "video":
    lib.AVMEDIA_TYPE_VIDEO
  elif `type` == "audio":
    lib.AVMEDIA_TYPE_AUDIO
  elif `type` == "subtitle":
    lib.AVMEDIA_TYPE_SUBTITLE
  elif `type` == "attachment":
    lib.AVMEDIA_TYPE_ATTACHMENT
  elif `type` == "data":
    lib.AVMEDIA_TYPE_DATA
  else:
    raise ValueError(&"Invalid stream type: {`type`}")

proc getBestStreamIndex(fmtctx: ptr lib.AVFormatContext, enumtype: lib.AVMediaType, related: OrNone[Stream]): cint {.raises: [].} =
  if related == nil:
    result = lib.av_find_best_stream(fmtctx, enumtype, -1, -1, nil, 0)
  else:
    result = lib.av_find_best_stream(fmtctx, enumtype, -1, related.raw.index, nil, 0)

type StreamContainer* {.final.} = ref object of RootObj
  ## A tuple-like container of :class:`Stream`.
  ##
  ## ::
  ##
  ##     # There are a few ways to pulling out streams.
  ##     first = container.streams[0]
  ##     video = container.streams.video[0]
  ##     audio = container.streams.get(audio=(0, 1))
  streams*: PyListOf[Stream]

proc `=cinit`(self: StreamContainer) =
  self.streams = []

proc add_stream*(self: StreamContainer, stream: Stream) =
  assert stream.raw.index == len(self.streams)
  self.streams.append(stream)

# Basic tuple interface.
proc len(self: StreamContainer): int =
  len(self.streams)

iterator items(self: StreamContainer): Stream =
  for stream in self.streams:
    yield stream

proc `[]`(self: StreamContainer, index: PyObject): PyObject =
  if index of PyInt:
    self.get(index)[0]
  elif isinstance(index, slice):
    cast[PyList](self.streams)[index]
  else:
    self.get(index)

proc video(self: StreamContainer): PyTuple {.def, property.} =
  ## A ``tuple`` of this container's video :class:`.Stream`.
  PyTuple((for s in self.streams: (if s.`type` == "video": s)))

proc audio(self: StreamContainer): PyTuple {.def, property.} =
  ## A ``tuple`` of this container's audio :class:`.Stream`.
  PyTuple((for s in self.streams: (if s.`type` == "audio": s)))

proc subtitles(self: StreamContainer): PyTuple {.def, property.} =
  ## A ``tuple`` of this container's subtitle :class:`.Stream`.
  PyTuple((for s in self.streams: (if s.`type` == "subtitle": s)))

proc data(self: StreamContainer): PyTuple {.def, property.} =
  ## A ``tuple`` of this container's data :class:`.Stream`.
  PyTuple((for s in self.streams: (if s.`type` == "data": s)))

proc attachments(self: StreamContainer): PyTuple {.def, property.} =
  ## A ``tuple`` of this container's attachment :class:`.Stream`.
  PyTuple((for s in self.streams: (if s.`type` == "attachment": s)))

iterator `_ get_streams`(self: StreamContainer, x: PyObject): Iterator[Stream] {.def.} =
  if x == nil:
    discard
  elif x of Stream:
    yield x
  elif x of PyInt:
    yield self.streams[x]
  elif x of PyTuple or x of PyList:
    for item in x:
      yieldFrom self.`_ get_streams`(item)
  elif x of PyDict:
    for type_2, indices in x.items():
      # For compatibility with the pseudo signature
      let streams = (if type_2 == "streams": self.streams else: getattr(self, type_2))
      let picked = (if indices of PyTuple or indices of PyList: indices else: [indices])
      for i in picked:
        yield streams[i]
  else:
    raise TypeError("Argument must be Stream or int.", builtins.type(x))

proc get(self: StreamContainer, args: varargs[PyObject], kwargs: PyKwargs): PyList {.def.} =
  ## get(streams=None, video=None, audio=None, subtitles=None, data=None)
  ##
  ## Get a selection of :class:`.Stream` as a ``list``.
  ##
  ## Positional arguments may be ``int`` (which is an index into the streams),
  ## or ``list`` or ``tuple`` of those::
  ##
  ##     # Get the first channel.
  ##     streams.get(0)
  ##
  ##     # Get the first two audio channels.
  ##     streams.get(audio=(0, 1))
  ##
  ## Keyword arguments (or dicts as positional arguments) as interpreted
  ## as ``(stream_type, index_value_or_set)`` pairs::
  ##
  ##     # Get the first video channel.
  ##     streams.get(video=0)
  ##     # or
  ##     streams.get({'video': 0})
  ##
  ## :class:`.Stream` objects are passed through untouched.
  ##
  ## If nothing is selected, then all streams are returned.
  var selection: PyList = PyList(self.`_ get_streams`(args))
  if kwargs:
    selection.extend(self.`_ get_streams`(kwargs))
  selection or self.streams[0..^1]

proc best(self: StreamContainer, `type`: PyStr, _: PosOnly, related: OrNone[Stream] = nil): PyObject {.def.} =
  ## best(type: Literal["video", "audio", "subtitle", "attachment", "data"], /, related: Stream | None)
  ## Finds the "best" stream in the file. Wraps :ffmpeg:`av_find_best_stream`. Example::
  ##
  ##     stream = container.streams.best("video")
  ##
  ## :param type: The type of stream to find
  ## :param related: A related stream to use as a reference (optional)
  ## :return: The best stream of the specified type
  ## :rtype: Stream | None
  if len(self.streams) == 0:
    return nil
  let first_stream = cast[Stream](self.streams[0])
  first_stream.container.assertOpen()
  if related != nil:
    related.assertOpen()
  let streamIndex = getBestStreamIndex(first_stream.container.raw, getMediaTypeEnum(`type`), related)
  if streamIndex < 0: nil else: self.streams[streamIndex]

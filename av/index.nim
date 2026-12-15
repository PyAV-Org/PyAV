import libav as lib
from av/stream import Stream, assertOpen, isOpen
export Stream

var cinitBypassSentinel: PyObject = PyObject()
proc wrap_index_entry(raw: ptr Const[lib.AVIndexEntry]): IndexEntry =
  result = IndexEntry(cinitBypassSentinel)
  result.entry = raw[0]  # Copied, not referenced

type IndexEntry* {.final.} = ref object of RootObj
  ## A single entry from a stream's index.
  ##
  ## This is a thin wrapper around FFmpeg's ``AVIndexEntry``.
  ##
  ## The exact meaning of the fields depends on the container/demuxer.
  entry: lib.AVIndexEntry

proc `=cinit`(self: IndexEntry, sentinel: PyObject) =
  if sentinel isnot cinitBypassSentinel:
    raise RuntimeError("cannot manually instantiate IndexEntry")

proc `=repr`(self: IndexEntry): PyStr =
  &"<av.IndexEntry pos={self.pos} timestamp={self.timestamp} flags={self.flags} size={self.size} min_distance={self.min_distance}>"

proc pos(self: IndexEntry): int64 {.def, property.} =
  ## Byte offset of this entry in the file.
  ##
  ## Wraps :ffmpeg:`AVIndexEntry.pos`.
  self.entry.pos

proc timestamp(self: IndexEntry): int64 {.def, property.} =
  ## Timestamp of this entry, in the stream's :attr:`~.Stream.time_base`.
  ##
  ## Preferably the PTS of the first correctly-decodable frame when seeking
  ## to this entry, but demuxers may store a different timestamp.
  ##
  ## Wraps :ffmpeg:`AVIndexEntry.timestamp`.
  self.entry.timestamp

proc flags(self: IndexEntry): cint {.def, property.} =
  ## Raw flags bitmask; see :attr:`is_keyframe` and :attr:`is_discard`.
  self.entry.flags

proc is_keyframe(self: IndexEntry): PyBool {.def, property.} =
  ## Whether correctly decoded frames are available from this entry
  ## (typically true for keyframe-based formats).
  PyBool(self.entry.flags and lib.AVINDEX_KEYFRAME)

proc is_discard(self: IndexEntry): PyBool {.def, property.} =
  ## Whether the frame at this entry should be discarded after decoding.
  PyBool(self.entry.flags and lib.AVINDEX_DISCARD_FRAME)

proc size(self: IndexEntry): cint {.def, property.} =
  ## Size of this entry's packet, in bytes.
  self.entry.size

proc min_distance(self: IndexEntry): cint {.def, property.} =
  ## Minimum distance to the previous keyframe entry, used to avoid
  ## unneeded searching.
  self.entry.min_distance

proc wrap_index_entries*(stream: Stream): IndexEntries =
  result = IndexEntries(cinitBypassSentinel)
  result.stream = stream

type IndexEntries* {.final.} = ref object of RootObj
  ## A sequence-like view of FFmpeg's per-stream index entries.
  ##
  ## Exposed as :attr:`~av.stream.Stream.index_entries`.
  ##
  ## The index is provided by the demuxer and may be empty or incomplete depending
  ## on the container format. This is useful for fast multi-seek loops (e.g., decoding
  ## at a lower-than-native framerate).
  stream: Stream

proc `=cinit`(self: IndexEntries, sentinel: PyObject) =
  if sentinel is cinitBypassSentinel:
    return
  raise RuntimeError("cannot manually instantiate IndexEntries")

proc `=repr`(self: IndexEntries): PyStr =
  if not self.stream.isOpen(): "<av.IndexEntries (container closed)>"
  else: &"<av.IndexEntries[{len(self)}]>"

proc len(self: IndexEntries): PyInt =
  self.stream.assertOpen()
  releaseGil:
    return lib.avformat_index_get_entries_count(self.stream.raw)

iterator items(self: IndexEntries): PyObject =
  for i in 0 ..< len(self):
    yield self[i]

proc `[]`(self: IndexEntries, index: PyObject): PyObject =
  var index = index
  self.stream.assertOpen()
  if index of PyInt:
    let n = len(self)
    if index < 0:
      index += n
    if index < 0 or index >= n:
      raise IndexError(&"Index entries {index} out of bounds for size {n}")

    let cIdx: cint = cint(index)
    var entry: ptr Const[lib.AVIndexEntry]
    releaseGil:
      entry = lib.avformat_index_get_entry(self.stream.raw, cIdx)

    if entry == nil:
      raise IndexError("index entry not found")

    wrap_index_entry(entry)
  elif isinstance(index, slice):
    let (start, stop, step) = index.indices(len(self))
    var entries = PyList()
    for i in range(start, stop, step):
      entries.add self[i]
    entries
  else:
    raise TypeError("Index must be an integer or a slice")

proc search_timestamp(self: IndexEntries, timestamp: PyObject, _: KwOnly, backward: PyBool = true, any_frame: PyBool = false): cint {.def.} =
  ## Search the underlying index for ``timestamp``.
  ##
  ## This wraps FFmpeg's ``av_index_search_timestamp``.
  ##
  ## Returns an index into this object, or ``-1`` if no match is found.
  self.stream.assertOpen()
  let cTimestamp: int64 = timestamp
  var flags: cint = 0
  if backward:
    flags = flags or lib.AVSEEK_FLAG_BACKWARD
  if any_frame:
    flags = flags or lib.AVSEEK_FLAG_ANY
  releaseGil:
    result = lib.av_index_search_timestamp(self.stream.raw, cTimestamp, flags)

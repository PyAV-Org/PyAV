import libav as lib
from py/`enum` import Flag

var cinitBypassSentinel: PyObject = PyObject()
proc build_container_format*(iptr: ptr Const[lib.AVInputFormat], optr: ptr Const[lib.AVOutputFormat]): ContainerFormat =
  if iptr == nil and optr == nil:
    raise ValueError("needs input format or output format")

  result = ContainerFormat.`=new`(ContainerFormat, cinitBypassSentinel)
  result.iptr = iptr
  result.optr = optr
  result.name = (if optr != nil: optr.name else: iptr.name)

# fmt: off
type Flags {.pyclass.} = ref object of Flag
  no_file = lib.AVFMT_NOFILE
  need_number {.annotation: "Needs '%d' in filename.".} = lib.AVFMT_NEEDNUMBER
  experimental {.annotation: "Format is not selected automatically, it must be requested by name.".} = lib.AVFMT_EXPERIMENTAL
  show_ids {.annotation: "Show format stream IDs numbers.".} = lib.AVFMT_SHOW_IDS
  global_header {.annotation: "Format wants global header.".} = lib.AVFMT_GLOBALHEADER
  no_timestamps {.annotation: "Format does not need / have any timestamps.".} = lib.AVFMT_NOTIMESTAMPS
  generic_index {.annotation: "Use generic index building code.".} = lib.AVFMT_GENERIC_INDEX
  ts_discont {.annotation: "Format allows timestamp discontinuities".} = lib.AVFMT_TS_DISCONT
  variable_fps {.annotation: "Format allows variable fps.".} = lib.AVFMT_VARIABLE_FPS
  no_dimensions {.annotation: "Format does not need width/height".} = lib.AVFMT_NODIMENSIONS
  no_streams {.annotation: "Format does not require any streams".} = lib.AVFMT_NOSTREAMS
  no_bin_search {.annotation: "Format does not allow to fall back on binary search via read_timestamp".} = lib.AVFMT_NOBINSEARCH
  no_gen_search {.annotation: "Format does not allow to fall back on generic search".} = lib.AVFMT_NOGENSEARCH
  no_byte_seek {.annotation: "Format does not allow seeking by bytes".} = lib.AVFMT_NO_BYTE_SEEK
  ts_nonstrict {.annotation: "Format does not require strictly increasing timestamps, but they must still be monotonic.".} = lib.AVFMT_TS_NONSTRICT
  ts_negative {.annotation: "Format allows muxing negative timestamps.".} = lib.AVFMT_TS_NEGATIVE
  # If not set the timestamp will be shifted in `av_write_frame()` and `av_interleaved_write_frame()`
  # so they start from 0. The user or muxer can override this through AVFormatContext.avoid_negative_ts
  seek_to_pts {.annotation: "Seeking is based on PTS".} = lib.AVFMT_SEEK_TO_PTS

# fmt: on
type ContainerFormat* {.final.} = ref object of RootObj
  ## Descriptor of a container format.
  ##
  ## :param str name: The name of the format.
  ## :param str mode: ``'r'`` or ``'w'`` for input and output formats; defaults
  ##     to None which will grab either.
  name* {.readonly.}: PyStr
  iptr*: ptr Const[lib.AVInputFormat]
  optr*: ptr Const[lib.AVOutputFormat]

proc `=cinit`(self: ContainerFormat, name: PyObject, mode: PyObject = nil) =
  if name is cinitBypassSentinel:
    return
  # We need to hold onto the original name because AVInputFormat.name is
  # actually comma-separated, and so we need to remember which one this was.
  self.name = name
  # Searches comma-separated names.
  if mode == nil or mode == "r":
    self.iptr = lib.av_find_input_format(name)
  if mode == nil or mode == "w":
    self.optr = lib.av_guess_format(name, nil, nil)
  if self.iptr == nil and self.optr == nil:
    raise ValueError(&"no container format {name!r}")

proc `=repr`(self: ContainerFormat): PyStr =
  &"<av.{self.className} {self.name!r}>"

proc input(self: ContainerFormat): OrNone[ContainerFormat] {.def, property.} =
  ## An input-only view of this format.
  if self.iptr == nil:
    nil
  elif self.optr == nil:
    self
  else:
    build_container_format(self.iptr, nil)

proc output(self: ContainerFormat): OrNone[ContainerFormat] {.def, property.} =
  ## An output-only view of this format.
  if self.optr == nil:
    nil
  elif self.iptr == nil:
    self
  else:
    build_container_format(nil, self.optr)

proc is_input(self: ContainerFormat): bool {.def, property.} =
  ## Whether this format can be used for demuxing.
  self.iptr != nil

proc is_output(self: ContainerFormat): bool {.def, property.} =
  ## Whether this format can be used for muxing.
  self.optr != nil

proc long_name(self: ContainerFormat): PyStr {.def, property.} =
  # We prefer the output names since the inputs may represent
  # multiple formats.
  if self.optr != nil: self.optr.long_name else: self.iptr.long_name

proc extensions(self: ContainerFormat): PySetOf[PyStr] {.def, property.} =
  ## A set of file extensions (without the leading dot) commonly used for
  ## this format.
  if self.iptr != nil and self.iptr.extensions != nil:
    result.update(self.iptr.extensions.split(","))
  if self.optr != nil and self.optr.extensions != nil:
    result.update(self.optr.extensions.split(","))

proc flags(self: ContainerFormat): cint {.def, property.} =
  ## Get the flags bitmask for the format.
  ##
  ## :rtype: int
  (if self.iptr != nil: self.iptr.flags else: 0) or (if self.optr != nil: self.optr.flags else: 0)

proc no_file(self: ContainerFormat): PyBool {.def, property.} =
  ## Whether this format manages its own I/O, such as a capture device, and
  ## so does not open a regular file.
  PyBool(self.flags and lib.AVFMT_NOFILE)

proc fixed_framesize(self: ContainerFormat): PyBool {.def, property.} =
  ## Whether the format wants fixed size audio frames. FFmpeg 9 and up.
  PyBool(self.flags and lib.AVFMT_FIXED_FRAMESIZE)

proc get_output_format_names(): PySetOf[PyStr] =
  var raw: ptr Const[lib.AVOutputFormat]
  var opaque: pointer = nil
  while true:
    raw = lib.av_muxer_iterate(addr opaque)
    if raw != nil:
      result.add(raw.name)
    else:
      break

proc get_input_format_names(): PySetOf[PyStr] =
  var raw: ptr Const[lib.AVInputFormat]
  var opaque: pointer = nil
  while true:
    raw = lib.av_demuxer_iterate(addr opaque)
    if raw != nil:
      result.add(raw.name)
    else:
      break

let formats_available = get_output_format_names()
formats_available.update(get_input_format_names())

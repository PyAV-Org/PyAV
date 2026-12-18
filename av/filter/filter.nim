import libav as lib
from av/filter/link import FilterPad, alloc_filter_pads

var bypassSentinel: PyObject = PyObject()
proc wrap_filter*(raw: ptr Const[lib.AVFilter]): Filter =
  var `filter _`: Filter = Filter(bypassSentinel)
  `filter _`.raw = raw
  `filter _`

type Filter* {.final.} = ref object of RootObj
  raw* {.exportc: "ptr".}: ptr Const[lib.AVFilter]

proc `=cinit`(self: Filter, name: PyObject) =
  if name is bypassSentinel:
    return
  if not isinstance(name, PyStr):
    raise TypeError("takes a filter name as a string")

  self.raw = lib.avfilter_get_by_name(name)
  if self.raw == nil:
    raise ValueError(&"no filter {name}")

proc name(self: Filter): PyStr {.def, property.} =
  ## The name of this filter, e.g. ``'scale'``.
  self.raw.name

proc description(self: Filter): PyStr {.def, property.} =
  ## A human-readable description of what this filter does.
  self.raw.description

proc flags(self: Filter): cint {.def, property.} =
  ## Bitmask of flags describing this filter.
  ##
  ## Wraps :ffmpeg:`AVFilter.flags`.
  self.raw.flags

proc inputs(self: Filter): PyTupleOf[FilterPad] {.def, property.} =
  ## A ``tuple`` of this filter's input :class:`.FilterPad`.
  alloc_filter_pads(self, self.raw.inputs, true)

proc outputs(self: Filter): PyTupleOf[FilterPad] {.def, property.} =
  ## A ``tuple`` of this filter's output :class:`.FilterPad`.
  alloc_filter_pads(self, self.raw.outputs, false)

proc get_filter_names(): PySetOf[PyStr] =
  var raw: ptr Const[lib.AVFilter]
  var opaque: pointer = nil
  while true:
    raw = lib.av_filter_iterate(addr opaque)
    if raw != nil:
      result.add(raw.name)
    else:
      break

let filters_available = get_filter_names()

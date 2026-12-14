import libav as lib
from av/filter/context import FilterContext
from av/filter/filter import Filter
from av/filter/graph import Graph
from libc/stdint import uintptr_t
export FilterContext, Filter, Graph

var cinitSentinel: PyObject = PyObject()
type FilterLink* {.final.} = ref object of RootObj
  graph* {.readonly.}: Graph
  raw {.exportc: "ptr".}: ptr lib.AVFilterLink

proc `=cinit`(self: FilterLink, sentinel: PyObject) =
  if sentinel isnot cinitSentinel:
    raise RuntimeError("cannot instantiate FilterLink")

proc input(self: FilterLink): PyObject {.def, property.} =
  ## The :class:`FilterPad` that feeds this link: the output pad of the
  ## upstream :class:`.FilterContext`.
  let cctx: ptr lib.AVFilterContext = self.raw.src
  var index: Py_ssize_t
  var found = false
  for i in 0 ..< cctx.nb_outputs:
    if self.raw == cctx.outputs[i]:
      index = Py_ssize_t(i)
      found = true
      break
  if not found:
    raise RuntimeError("could not find link in context")

  self.graph.contextByPtr[cast[csize_t](cctx)].outputs[index]

proc output(self: FilterLink): PyObject {.def, property.} =
  ## The :class:`FilterPad` this link feeds into: the input pad of the
  ## downstream :class:`.FilterContext`.
  let cctx: ptr lib.AVFilterContext = self.raw.dst
  var index: Py_ssize_t
  var found = false
  for i in 0 ..< cctx.nb_inputs:
    if self.raw == cctx.inputs[i]:
      index = Py_ssize_t(i)
      found = true
      break
  if not found:
    raise RuntimeError("could not find link in context")

  var ctx: PyObject
  try:
    let graph = self.graph
    ctx = graph.contextByPtr[cast[csize_t](cctx)]
  except KeyError:
    raise RuntimeError("could not find context in graph", (cctx.name, cctx.filter.name))

  ctx.inputs[index]

proc wrap_filter_link*(graph: Graph, raw: ptr lib.AVFilterLink): FilterLink =
  result = FilterLink(cinitSentinel)
  result.graph = graph
  result.raw = raw

type FilterPad* = ref object of RootObj
  filter* {.readonly.}: Filter
  context* {.readonly.}: FilterContext
  base_ptr: ptr Const[lib.AVFilterPad]
  is_input* {.readonly.}: bool
  index* {.readonly.}: cint

proc `=cinit`(self: FilterPad, sentinel: PyObject) =
  if sentinel isnot cinitSentinel:
    raise RuntimeError("cannot construct FilterPad")

proc `=repr`(self: FilterPad): PyStr =
  let filterName = self.filter.name
  let direction = (if self.is_input: "inputs" else: "outputs")
  &"<av.FilterPad {filterName}.{direction}[{self.index}]: {self.name} ({self.`type`})>"

proc `=eq`(self: FilterPad, other: PyObject): PyObject =
  ## Two pads are equal when they denote the same pad.
  ##
  ## Pads are built on access rather than cached, so ``is`` compares the
  ## wrappers while this compares what they point at.
  if not (other of FilterPad):
    return NotImplemented
  let o = cast[FilterPad](other)
  if self.base_ptr != o.base_ptr or self.index != o.index:
    return false
  if self.is_input != o.is_input:
    return false
  if (self.context == nil) != (o.context == nil): false
  else: self.context == nil or self.context.raw == o.context.raw

proc `=hash`(self: FilterPad): PyObject =
  hash((cast[uintptr_t](self.base_ptr), self.index, self.is_input, (if self.context != nil: cast[uintptr_t](self.context.raw) else: 0)))

proc is_output(self: FilterPad): bool {.def, property.} =
  ## Whether this is an output pad; the inverse of :attr:`is_input`.
  not self.is_input

proc name(self: FilterPad): PyStr {.def, property.} =
  ## The name of this pad, as defined by the filter.
  lib.avfilter_pad_get_name(self.base_ptr, self.index)

proc `type`(self: FilterPad): PyStr {.def, property.} =
  ## The media type of this pad, e.g. ``'video'`` or ``'audio'``.
  let media_type = lib.av_get_media_type_string(lib.avfilter_pad_get_type(self.base_ptr, self.index))
  if media_type == nil: "unknown" else: media_type

type FilterContextPad* {.final.} = ref object of FilterPad
  itsLink: FilterLink

proc `=repr`(self: FilterContextPad): PyStr =
  let filterName = self.filter.name
  let direction = (if self.is_input: "inputs" else: "outputs")
  let context = self.context.name
  &"<av.FilterContextPad {filterName}.{direction}[{self.index}] of {context}: {self.name} ({self.`type`})>"

proc link(self: FilterContextPad): OrNone[FilterLink] {.def, property.} =
  ## The :class:`FilterLink` connected to this pad, or ``None`` if unconnected.
  if self.itsLink != nil:
    return self.itsLink
  let links: ptr ptr lib.AVFilterLink = (if self.is_input: self.context.raw.inputs else: self.context.raw.outputs)
  let link: ptr lib.AVFilterLink = links[self.index]
  if link == nil:
    return
  self.itsLink = wrap_filter_link(self.context.graph, link)
  self.itsLink

proc linked(self: FilterContextPad): PyObject {.def, property.} =
  ## The :class:`FilterPad` on the other end of :attr:`link`, or ``None`` if
  ## unconnected.
  let link: FilterLink = self.link
  if link == nil: nil
  elif self.is_input: link.input
  else: link.output

proc alloc_filter_pads*(filter: Filter, raw: ptr Const[lib.AVFilterPad], is_input: bool, context: OrNone[FilterContext] = nil): PyTupleOf[FilterPad] =
  if raw == nil:
    return ()
  let pads: PyListOf[FilterPad] = []
  # We need to be careful and check our bounds if we know what they are,
  # since the arrays on a AVFilterContext are not NULL terminated.
  var i: cint = 0
  let count = cint(if context == nil: lib.avfilter_filter_pad_count(filter.raw, cint(not is_input))
    elif is_input: context.raw.nb_inputs else: context.raw.nb_outputs)
  var pad: FilterPad
  while i < count:
    pad = (if context == nil: FilterPad(cinitSentinel) else: FilterContextPad(cinitSentinel))
    pads.append(pad)
    pad.filter = filter
    pad.context = context
    pad.is_input = is_input
    pad.base_ptr = raw
    pad.index = i
    i += 1
  PyTuple(pads)

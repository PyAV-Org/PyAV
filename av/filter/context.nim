import libav as lib
from av/filter/filter import Filter
from av/filter/graph import Graph
from av/audio/frame import alloc_audio_frame
from av/dictionary import Dictionary
from av/error import err_check
from av/filter/link import FilterPad, alloc_filter_pads
from av/frame import Frame
from av/rational import from_avrational
from av/video/frame import alloc_video_frame
from libc/errno import EAGAIN
export Filter, Graph

var cinitSentinel: PyObject = PyObject()
var kindOther: cuchar = 0
var kindSource: cuchar = 1  # buffer / abuffer
var kindVideoSink: cuchar = 2  # buffersink
var kindAudioSink: cuchar = 3  # abuffersink
proc wrap_filter_context*(graph: Graph, filter: Filter, raw: ptr lib.AVFilterContext): FilterContext =
  let self = FilterContext(cinitSentinel)
  self.graph = graph
  self.filter = filter
  self.raw = raw
  let name = filter.name
  if name == "buffer" or name == "abuffer":
    self.kind = kindSource
  elif name == "buffersink":
    self.kind = kindVideoSink
  elif name == "abuffersink":
    self.kind = kindAudioSink
  else:
    self.kind = kindOther
  self

type FilterContext* {.final.} = ref object of RootObj
  raw* {.exportc: "ptr".}: ptr lib.AVFilterContext
  graph* {.readonly.}: Graph
  filter* {.readonly.}: Filter
  inited: bool
  kind: cuchar
  spare: Frame  # an unused frame from receiveFrame, kept for its next call

proc `=cinit`(self: FilterContext, sentinel: PyObject) =
  if sentinel isnot cinitSentinel:
    raise RuntimeError("cannot construct FilterContext")

proc `=repr`(self: FilterContext): PyStr =
  var name: PyStr
  if self.raw != nil:
    name = (if self.raw.name != nil: repr(self.raw.name) else: "<NULL>")
  else:
    name = "None"
  let parent = (if self.filter != nil and self.filter.raw != nil: self.filter.raw.name else: nil)
  &"<av.FilterContext {name} of {parent!r} at 0x{builtins.id(self):x}>"

proc name(self: FilterContext): OrNone[PyStr] {.def, property.} =
  ## The name of this filter instance within its :class:`.Graph`, or ``None``.
  if self.raw.name != nil: self.raw.name else: nil

proc inputs(self: FilterContext): PyTupleOf[FilterPad] {.def, property.} =
  ## A ``tuple`` of this filter's input :class:`.FilterPad`.
  alloc_filter_pads(self.filter, self.raw.input_pads, true, self)

proc outputs(self: FilterContext): PyTupleOf[FilterPad] {.def, property.} =
  ## A ``tuple`` of this filter's output :class:`.FilterPad`.
  alloc_filter_pads(self.filter, self.raw.output_pads, false, self)

proc init(self: FilterContext, args: PyObject = nil, kwargs: PyKwargs) {.def.} =
  ## Initialize the filter with its options, given either as a single
  ## command-line-style string or as keyword arguments, but not both.
  ##
  ## :raises ValueError: If already inited, if both `args` and keyword
  ##     options are given, or if keyword options are left unused.
  if self.inited:
    raise ValueError("already inited")

  if args and kwargs:
    raise ValueError("cannot init from args and kwargs")

  var `dict _`: Dictionary = nil
  var cArgs: ptr cchar = nil
  let ctx = self.raw
  var ret: cint
  if args or not kwargs:
    if args:
      cArgs = args
    releaseGil:
      ret = lib.avfilter_init_str(ctx, cArgs)
  else:
    `dict _` = Dictionary(kwargs)
    let dictPtr = addr `dict _`.raw
    releaseGil:
      ret = lib.avfilter_init_dict(ctx, dictPtr)

  err_check(ret)
  self.inited = true
  if `dict _` != nil and len(`dict _`) > 0:
    raise ValueError(&"unused config: {\", \".join(sorted(`dict _`))}")

proc link_to(self, `input _`: FilterContext, output_idx, input_idx: cint = 0) {.def.} =
  # avfilter_link() aborts the process on a cross-graph link.
  if `input _`.graph isnot self.graph:
    raise ValueError("cannot link filters from different graphs")

  err_check(lib.avfilter_link(self.raw, cuint(output_idx), `input _`.raw, cuint(input_idx)))
  self.graph.configured = false

proc push(self: FilterContext, frame: OrNone[Frame]) {.def.} =
  ## Push a frame into this filter, or delegate to its single linked input
  ## if this is not a source filter.
  ##
  ## :param frame: The frame to push, or ``None`` to signal EOF.
  var res: cint
  if self.kind == kindSource:
    # av_buffersrc_write_frame() dereferences graph internals that only
    # exist after configuration; pushing first would segfault.
    self.graph.configure()
    let framePtr: ptr lib.AVFrame = (if frame == nil: nil else: frame.raw)
    releaseGil:
      res = lib.av_buffersrc_write_frame(self.raw, framePtr)

    err_check(res)
    return
  # Delegate to the input.
  let inputs = self.inputs
  if len(inputs) != 1:
    raise ValueError(&"cannot delegate push without single input; found {len(inputs)}")

  if inputs[0].link == nil:
    raise ValueError("cannot delegate push without linked input")

  inputs[0].linked.context.push(frame)

proc getFrame(self: FilterContext, frame: Frame): cint =
  # Fill frame from this sink and return FFmpeg's result.
  self.graph.configure()
  var res: cint
  releaseGil:
    res = lib.av_buffersink_get_frame(self.raw, frame.raw)
  if res >= 0:
    frame.initUserAttributes()
    frame.time_base = from_avrational(self.raw.inputs[0].time_base)
  res

proc receiveFrame*(self: FilterContext): OrNone[Frame] =
  # The next frame from this sink, or nil when it needs more input
  # (EAGAIN) or has no more frames (EOF). Unlike pull(), it does not
  # raise for those, which is far cheaper in a loop.
  var frame = self.spare
  self.spare = nil
  if frame == nil:
    frame = (if self.kind == kindVideoSink: alloc_video_frame() else: alloc_audio_frame())
  let res = self.getFrame(frame)
  if res == -EAGAIN or res == lib.AVERROR_EOF:
    # A failed get leaves the frame empty, so it can be used next time.
    self.spare = frame
    return nil
  err_check(res)
  frame

proc pull(self: FilterContext): Frame {.def.} =
  ## Pull a frame out of this filter, or delegate to its single linked
  ## output if this is not a sink filter.
  ##
  ## :raises EOFError: When there are no more frames.
  ## :raises BlockingIOError: When more input must be pushed before a
  ##     frame is available.
  if self.kind == kindVideoSink:
    result = alloc_video_frame()
  elif self.kind == kindAudioSink:
    result = alloc_audio_frame()
  else:
    # Delegate to the output.
    let outputs = self.outputs
    if len(outputs) != 1:
      raise ValueError(&"cannot delegate pull without single output; found {len(outputs)}")

    if outputs[0].link == nil:
      raise ValueError("cannot delegate pull without linked output")

    return outputs[0].linked.context.pull()
  err_check(self.getFrame(result))

proc process_command(self: FilterContext, cmd: PyObject, arg: PyObject = nil, res_len: cint = 1024, flags: cint = 0): OrNone[PyStr] {.def.} =
  ## Send a runtime command to this filter.
  ##
  ## Wraps :ffmpeg:`avfilter_process_command`.
  ##
  ## :param cmd: The command name.
  ## :param arg: The command's argument, if any.
  ## :param int res_len: Size of the buffer allocated for the response.
  ## :return: The filter's response, or ``None``.
  if not cmd:
    raise ValueError("Invalid cmd")
  # Filters read their link state, which only exists after configuration.
  self.graph.configure()

  var cArg: ptr cchar = nil
  let cCmd: ptr cchar = cmd
  if arg != nil:
    cArg = arg
  var cRes: ptr cchar = nil
  var ret: cint
  var res_buf: OrNone[bytearray] = nil
  var view: MemoryView[cuchar]
  var b: PyBytes
  var nul: Py_ssize_t
  if res_len > 0:
    res_buf = bytearray(res_len)
    view = res_buf
    cRes = cast[ptr cchar](addr view[0])
  releaseGil:
    ret = lib.avfilter_process_command(self.raw, cCmd, cArg, cRes, res_len, flags)

  err_check(ret)
  if res_buf != nil:
    b = PyBytes(res_buf)
    nul = b.find(b"\x00")
    if nul >= 0:
      b = b[0..<nul]
    if b:
      return b.decode("utf-8", "strict")
  nil

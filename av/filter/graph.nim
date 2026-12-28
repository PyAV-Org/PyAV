import std/tables
import libav as lib
from av/codec/hwaccel import HWDevice
from av/filter/context import FilterContext, wrap_filter_context
import py/warnings
import py/weakref
from av/audio/format import AudioFormat
from av/audio/frame import AudioFrame, alloc_audio_frame
from av/audio/layout import AudioLayout
from av/error import err_check
from av/filter/filter import Filter
from libc/string import strcmp
from av/frame import Frame, rebaseTime
from av/rational import AVRational, from_avrational
from av/video/format import VideoFormat
from av/video/frame import VideoFrame, alloc_video_frame, needsPadding, paddedCopy
export HWDevice, FilterContext

proc templateCtx(`template`: PyObject): PyObject =
  # A stream's passthroughs to its codec context are deprecated, so read
  # from the context. Frames and codec contexts are used directly.
  getattr(`template`, "cctx", `template`)

type Graph* {.final.} = ref object of RootObj
  ## Graph(hw_device=None)
  ##
  ## A graph of audio and/or video filters.
  ##
  ## :param HWDevice hw_device: An optional hardware device for filters such as
  ##     ``hwupload``. A reference is attached to every filter which declares
  ##     ``AVFILTER_FLAG_HWDEVICE`` before that filter is initialized.
  `=weakref`: PyObject
  raw {.exportc: "ptr".}: ptr lib.AVFilterGraph
  itsHWDevice: OrNone[HWDevice]
  nameCounts: Table[PyStr, int]
  lastName: PyStr   ## the name getUniqueName() last counted
  # Weak references to the wrappers of the graph's filter contexts, by
  # pointer. Weak, as each holds the graph: contextFor() wraps a dropped
  # one again.
  contexts: PyDictOf[csize_t, PyObject]
  configured* {.readonly.}: bool

proc `=cinit`(self: Graph, hw_device: PyObject = nil) =
  self.raw = lib.avfilter_graph_alloc()
  if self.raw == nil:
    raise MemoryError("Could not allocate AVFilterGraph")

  if hw_device of HWDevice:
    self.itsHWDevice = hw_device
  elif hw_device != nil:
    raise TypeError("hw_device must be an HWDevice or None")

  self.configured = false
  self.contexts = {:}

proc `=destroy`(self: Graph) =
  if self.raw != nil:
    # This frees the graph, filter contexts, links, etc..
    lib.avfilter_graph_free(addr self.raw)

proc hw_device(self: Graph): HWDevice {.def, property.} =
  ## The hardware device supplied when this graph was created.
  self.itsHWDevice

proc threads(self: Graph): cint {.def, property.} =
  ## Maximum number of threads used by filters in this graph.
  ##
  ## Set to 0 for automatic thread count. Must be set before adding any
  ## filters to the graph.
  ##
  ## Wraps :ffmpeg:`AVFilterGraph.nb_threads`.
  self.raw.nb_threads

proc `threads=`(self: Graph, value: cint) {.def.} =
  if self.raw.nb_filters != 0:
    raise RuntimeError("Cannot change threads after filters have been added.")

  self.raw.nb_threads = value

proc getUniqueName(self: Graph, name: PyStr): PyStr =
  let count = self.nameCounts.getOrDefault(name)
  self.nameCounts[name] = count + 1
  self.lastName = name
  if count == 0:
    name
  else:
    &"{name}_{count}"

proc contextFor*(self: Graph, cCtx: ptr lib.AVFilterContext): FilterContext =
  # The wrapper of one of this graph's filter contexts.
  let key = cast[csize_t](cCtx)
  let held = self.contexts.get(key)
  if held != nil:
    let ctx = held()
    if ctx != nil:
      return ctx
  # The graph made this context itself, or its wrapper was dropped.
  result = wrap_filter_context(self, Filter(raw: cCtx.filter), cCtx, inited = true)
  self.contexts[key] = weakref.ref(result)

proc writeFrame*(self: Graph, cCtx: ptr lib.AVFilterContext, frame: OrNone[Frame]) =
  # Push a frame, or None for EOF, into one of this graph's sources.
  # av_buffersrc_write_frame() dereferences graph internals that only
  # exist after configuration; pushing first would segfault.
  self.configure()
  var src = frame
  if frame of VideoFrame and cast[VideoFrame](frame).needsPadding():
    src = cast[VideoFrame](frame).paddedCopy()   # for a scale filter
    src.itsTimeBase = frame.itsTimeBase
  # A source takes every timestamp to be in its own time base.
  let dst = cCtx.outputs[0].time_base
  if frame != nil and frame.itsTimeBase.num != 0 and dst.num != 0 and (frame.itsTimeBase.num != dst.num or frame.itsTimeBase.den != dst.den):
    if src is frame:
      # Rebase a reference, not the caller's frame.
      src = (if frame of VideoFrame: Frame(alloc_video_frame()) else: Frame(alloc_audio_frame()))
      err_check(lib.av_frame_ref(src.raw, frame.raw))
      src.itsTimeBase = frame.itsTimeBase
    src.rebaseTime(dst)
  let framePtr: ptr lib.AVFrame = (if src == nil: nil else: src.raw)
  var res: cint
  releaseGil:
    res = lib.av_buffersrc_write_frame(cCtx, framePtr)
  err_check(res)

proc readFrame*(self: Graph, cCtx: ptr lib.AVFilterContext, frame: Frame): cint =
  # Fill frame from one of this graph's sinks and return FFmpeg's result.
  self.configure()
  var res: cint
  releaseGil:
    res = lib.av_buffersink_get_frame(cCtx, frame.raw)
  if res >= 0:
    frame.initUserAttributes()
    frame.time_base = from_avrational(cCtx.inputs[0].time_base)
  res

proc pushToSources(self: Graph, frame: OrNone[Frame], at: cint, video, audio: bool) =
  # Push into the video and/or audio sources, or only the at-th of them.
  var count: cint = 0
  for pass in 0 ..< 2:
    if (pass == 0 and video) or (pass == 1 and audio):
      let name: ptr Const[cchar] = (if pass == 0: "buffer" else: "abuffer")
      for i in 0 ..< self.raw.nb_filters:
        let cCtx = self.raw.filters[i]
        if strcmp(cCtx.filter.name, name) == 0:
          if at < 0 or count == at:
            self.writeFrame(cCtx, frame)
          count += 1
  if at >= count:
    raise IndexError(&"buffer source index {at} out of range; found {count}")

proc pullFromSink(self: Graph, video, audio: bool): Frame =
  # Pull a frame from the graph's only video and/or audio sink.
  var sink: ptr lib.AVFilterContext = nil
  var isVideo = false
  var count: cint = 0
  for i in 0 ..< self.raw.nb_filters:
    let cCtx = self.raw.filters[i]
    if video and strcmp(cCtx.filter.name, "buffersink") == 0:
      sink = cCtx
      isVideo = true
      count += 1
    elif audio and strcmp(cCtx.filter.name, "abuffersink") == 0:
      sink = cCtx
      isVideo = false
      count += 1
  if count != 1:
    raise ValueError(&"can only auto-pull with single sink; found {count}")
  result = (if isVideo: alloc_video_frame() else: alloc_audio_frame())
  err_check(self.readFrame(sink, result))

method configure(self: Graph, auto_buffer: bool = true, force: bool = false) {.cpdef.} =
  ## Finalize the graph, allocating buffers and validating that every link
  ## is compatible.
  ##
  ## Called automatically before pushing or pulling frames; rarely needed
  ## directly.
  ##
  ## :param bool force: Reconfigure even if already configured.
  if self.configured and not force:
    return
  let graph = self.raw
  var ret: cint
  releaseGil:
    ret = lib.avfilter_graph_config(graph, nil)

  err_check(ret)
  self.configured = true

proc link_nodes(self: Graph, nodes: varargs[PyObject]): Graph {.def.} =
  ## Links nodes together for simple filter graphs.
  for i in 0 ..< nodes.high:
    nodes[i].link_to(nodes[i + 1])
  self

proc allocContext(self: Graph, filter, name: PyObject): FilterContext =
  # A new context of filter in this graph, not yet inited.
  var cy_filter: Filter
  if isinstance(filter, PyStr):
    cy_filter = Filter(filter)
  elif filter of Filter:
    cy_filter = filter
  else:
    raise TypeError("filter must be a string or Filter")

  let uniqueName: PyStr = self.getUniqueName(name or cy_filter.name)
  let raw: ptr lib.AVFilterContext = lib.avfilter_graph_alloc_filter(self.raw, cy_filter.raw, uniqueName)
  if raw == nil:
    raise RuntimeError("Could not allocate AVFilterContext")

  if self.itsHWDevice != nil and (cy_filter.raw.flags and lib.AVFILTER_FLAG_HWDEVICE) != 0:
    raw.hw_device_ctx = lib.av_buffer_ref(self.itsHWDevice.raw)
    if raw.hw_device_ctx == nil:
      raise MemoryError("Could not reference graph hardware device")

  # Manually construct this context (so we can return it).
  result = wrap_filter_context(self, cy_filter, raw)
  self.contexts[cast[csize_t](raw)] = weakref.ref(result)

proc dropContext(self: Graph, ctx: FilterContext) =
  # Free a context whose init failed: left in the graph, unlinked, it would
  # fail every later configure(). Its name is free again.
  self.nameCounts[self.lastName] -= 1
  discard self.contexts.pop(cast[csize_t](ctx.raw), nil)
  lib.avfilter_free(ctx.raw)
  ctx.raw = nil

proc add(self: Graph, filter: PyObject, args: PyObject = nil, kwargs: PyKwargs): FilterContext {.def.} =
  ## Add a filter to the graph.
  ##
  ## :param filter: A :class:`Filter`, or its name.
  ## :param args: A single command-line-style string of filter options
  ##     (mutually exclusive with keyword options). See :meth:`FilterContext.init`.
  ## :param kwargs: Filter options as keyword arguments; ``name`` sets this
  ##     instance's unique name within the graph.
  ## :return: The new :class:`FilterContext`.
  result = self.allocContext(filter, kwargs.pop("name", nil))
  try:
    result.init(args, **kwargs)
  except Exception:
    self.dropContext(result)
    raise
  # The new filter must be configured before it can push or pull.
  self.configured = false


proc addBufferOf(self: Graph, width, height, format, name, timeBase: PyObject, `template`: PyObject = nil): FilterContext =
  ## Adds a `buffer` filter once `add_buffer` has the values from its template.
  if width == nil:
    raise ValueError("missing width")
  if height == nil:
    raise ValueError("missing height")
  if format == nil:
    raise ValueError("missing format")

  var timeBase = timeBase
  if not timeBase:
    warnings.warn("missing time_base. Guessing 1/1000 time base. This is deprecated and may be removed in future releases.", DeprecationWarning)
    timeBase = AVRational(1, 1000)
  result = self.allocContext("buffer", name)
  # A frame on a hardware device gives its frames context to the source
  # before init: init fails for a hardware format without one, and hardware
  # filters after the source need it.
  try:
    if `template` of VideoFrame and cast[Frame](`template`).raw.hw_frames_ctx != nil:
      let params = lib.av_buffersrc_parameters_alloc()
      if params == nil:
        raise MemoryError("Could not allocate AVBufferSrcParameters")
      params.hw_frames_ctx = cast[Frame](`template`).raw.hw_frames_ctx
      let ret = lib.av_buffersrc_parameters_set(result.raw, params)
      lib.av_free(params)
      err_check(ret)
    result.init(video_size = &"{width}x{height}", pix_fmt = PyStr(PyInt(VideoFormat(format))), time_base = PyStr(timeBase), pixel_aspect = "1/1")
  except Exception:
    self.dropContext(result)
    raise
  self.configured = false

proc add_buffer(self: Graph, `template`, width, height, format, name, time_base: PyObject = nil): FilterContext {.def.} =
  ## Convenience method for adding a `buffer <https://ffmpeg.org/ffmpeg-filters.html#buffer>`_
  ## (video source) filter.
  ##
  ## Any of `width`, `height`, `format` or `time_base` left as ``None`` are
  ## taken from `template`, a :class:`.VideoFrame` or :class:`.VideoStream`.
  ## A :class:`.VideoFrame` on a hardware device also gives the source its
  ## hardware frames context, which hardware filters after it need.
  if `template` == nil:
    return self.addBufferOf(width, height, format, name, time_base)

  self.addBufferOf(
    (if width == nil: templateCtx(`template`).width else: width),
    (if height == nil: templateCtx(`template`).height else: height),
    (if format == nil: templateCtx(`template`).format else: format),
    name,
    (if time_base == nil: `template`.time_base else: time_base),
    `template`)

proc add_abuffer(self: Graph, `template`, sample_rate, format, layout, channels, name, time_base: PyObject = nil): FilterContext {.def.} =
  ## Convenience method for adding `abuffer <https://ffmpeg.org/ffmpeg-filters.html#abuffer>`_.
  var sample_rate = sample_rate
  var format = format
  var layout = layout
  var channels = channels
  var time_base = time_base
  if `template` != nil:
    if sample_rate == nil:
      sample_rate = templateCtx(`template`).sample_rate
    if format == nil:
      format = templateCtx(`template`).format
    if layout == nil:
      layout = templateCtx(`template`).layout.name
    if channels == nil:
      channels = templateCtx(`template`).layout.nb_channels
    if time_base == nil:
      time_base = `template`.time_base
  if sample_rate == nil:
    raise ValueError("missing sample_rate")

  if format == nil:
    raise ValueError("missing format")

  if layout == nil and channels == nil:
    raise ValueError("missing layout or channels")

  if not time_base:
    time_base = AVRational(1, sample_rate)
  let kwargs = {"sample_rate": &"{sample_rate}", "sample_fmt": AudioFormat(format).name, "time_base": &"{time_base}"}
  if layout:
    kwargs["channel_layout"] = AudioLayout(layout).name
  if channels:
    kwargs["channels"] = &"{channels}"
  self.add("abuffer", name = name, **kwargs)

proc set_audio_frame_size(self: Graph, frame_size: PyObject) {.def.} =
  ## Set the audio frame size for the graphs `abuffersink`.
  ## See `av_buffersink_set_frame_size <https://ffmpeg.org/doxygen/trunk/group__lavfi__buffersink.html#ga359d7d1e42c27ca14c07559d4e9adba7>`_.
  if not self.configured:
    raise ValueError("graph not configured")

  var found = false
  for i in 0 ..< self.raw.nb_filters:
    let cCtx = self.raw.filters[i]
    if strcmp(cCtx.filter.name, "abuffersink") == 0:
      lib.av_buffersink_set_frame_size(cCtx, frame_size)
      found = true
  if not found:
    raise ValueError("missing abuffersink filter")

proc push(self: Graph, frame: PyObject, at: cint = -1) {.def.} =
  ## Push a frame into the graph's buffer source(s).
  ##
  ## :param frame: An :class:`.AudioFrame` or :class:`.VideoFrame` to push into
  ##     the matching buffer sources, or ``None`` to signal end of stream to
  ##     every buffer source.
  ## :param int at: Index of a single buffer source to push to, for graphs with
  ##     multiple inputs (e.g. ``overlay``). The default of ``-1`` pushes to
  ##     every buffer source matching the frame's type.
  if frame == nil:
    self.pushToSources(nil, at, video = true, audio = true)
  elif frame of VideoFrame:
    self.pushToSources(cast[Frame](frame), at, video = true, audio = false)
  elif frame of AudioFrame:
    self.pushToSources(cast[Frame](frame), at, video = false, audio = true)
  else:
    raise ValueError(&"can only AudioFrame, VideoFrame or None; got {builtins.type(frame)}")

proc vpush(self: Graph, frame: OrNone[VideoFrame], at: cint = -1) {.def.} =
  ## Like :meth:`push`, but only for :class:`.VideoFrame`.
  self.pushToSources(frame, at, video = true, audio = false)

# TODO: Test complex filter graphs, add `at: int = 0` arg to pull() and vpull().
proc pull(self: Graph): PyObject {.def.} =
  ## Pull a decoded frame out of the graph's single sink filter.
  ##
  ## :raises ValueError: If the graph does not have exactly one
  ##     ``buffersink`` or ``abuffersink``.
  self.pullFromSink(video = true, audio = true)

proc vpull(self: Graph): PyObject {.def.} =
  ## Like `pull`, but only for VideoFrames.
  self.pullFromSink(video = true, audio = false)

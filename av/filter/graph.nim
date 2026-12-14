import libav as lib
from av/codec/hwaccel import HWDevice
from av/filter/context import FilterContext, wrap_filter_context
import py/warnings
from av/audio/format import AudioFormat
from av/audio/frame import AudioFrame
from av/audio/layout import AudioLayout
from av/error import err_check
from av/filter/filter import Filter, wrap_filter
from av/frame import Frame
from av/rational import AVRational
from av/video/format import VideoFormat
from av/video/frame import VideoFrame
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
  itsHWDevice: HWDevice
  nameCounts: PyDict
  contextByPtr*: PyDictOf[csize_t, FilterContext]
  contextByType: PyDictOf[PyStr, PyListOf[FilterContext]]
  configured* {.readonly.}: bool
  nbFiltersSeen: cuint

proc `=cinit`(self: Graph, hw_device: PyObject = nil) =
  self.raw = lib.avfilter_graph_alloc()
  if self.raw == nil:
    raise MemoryError("Could not allocate AVFilterGraph")

  if hw_device of HWDevice:
    self.itsHWDevice = hw_device
  elif hw_device != nil:
    raise TypeError("hw_device must be an HWDevice or None")

  self.configured = false
  self.nameCounts = {:}
  self.nbFiltersSeen = 0
  self.contextByPtr = {:}
  self.contextByType = {:}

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
  if self.raw.nb_filters:
    raise RuntimeError("Cannot change threads after filters have been added.")

  self.raw.nb_threads = value

proc getUniqueName(self: Graph, name: PyStr): PyStr =
  let count = self.nameCounts.get(name, 0)
  self.nameCounts[name] = count + 1
  if count:
    &"{name}_{count}"
  else:
    name

proc getContextByType(self: Graph, `type _`: PyStr): PyListOf[FilterContext] {.inline.} =
  self.contextByType.get(`type _`, [])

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
  # We get auto-inserted stuff here.
  self.autoRegister()

proc link_nodes(self: Graph, nodes: varargs[PyObject]): Graph {.def.} =
  ## Links nodes together for simple filter graphs.
  for c, n in zip(nodes, nodes[1..^1]):
    c.link_to(n)
  self

proc add(self: Graph, filter: PyObject, args: PyObject = nil, kwargs: PyKwargs): FilterContext {.def.} =
  ## Add a filter to the graph.
  ##
  ## :param filter: A :class:`Filter`, or its name.
  ## :param args: A single command-line-style string of filter options
  ##     (mutually exclusive with keyword options). See :meth:`FilterContext.init`.
  ## :param kwargs: Filter options as keyword arguments; ``name`` sets this
  ##     instance's unique name within the graph.
  ## :return: The new :class:`FilterContext`.
  var cy_filter: Filter
  if isinstance(filter, PyStr):
    cy_filter = Filter(filter)
  elif filter of Filter:
    cy_filter = filter
  else:
    raise TypeError("filter must be a string or Filter")

  let name: PyStr = self.getUniqueName(kwargs.pop("name", nil) or cy_filter.name)
  let raw: ptr lib.AVFilterContext = lib.avfilter_graph_alloc_filter(self.raw, cy_filter.raw, name)
  if raw == nil:
    raise RuntimeError("Could not allocate AVFilterContext")

  if self.itsHWDevice != nil and (cy_filter.raw.flags and lib.AVFILTER_FLAG_HWDEVICE) != 0:
    raw.hw_device_ctx = lib.av_buffer_ref(self.itsHWDevice.raw)
    if raw.hw_device_ctx == nil:
      raise MemoryError("Could not reference graph hardware device")

  # Manually construct this context (so we can return it).
  result = wrap_filter_context(self, cy_filter, raw)
  result.init(args, **kwargs)
  self.registerContext(result)
  # The new filter must be configured before it can push or pull.
  self.configured = false
  # There might have been automatic contexts added (e.g. resamplers,
  # fifos, and scalers). It is more likely to see them after the graph
  # is configured, but we want to be safe.
  self.autoRegister()

proc registerContext(self: Graph, ctx: FilterContext) =
  let name: PyStr = ctx.filter.raw.name
  self.contextByPtr[cast[csize_t](ctx.raw)] = ctx
  self.contextByType.setdefault(name, []).append(ctx)

proc autoRegister(self: Graph) =
  var cCtx: ptr lib.AVFilterContext
  # We assume that filters are never removed from the graph. At this
  # point we don't expose that in the API, so we should be okay...
  for i in (self.nbFiltersSeen) ..< self.raw.nb_filters:
    cCtx = self.raw.filters[i]
    if cast[csize_t](cCtx) notin self.contextByPtr:
      self.registerContext(wrap_filter_context(self, wrap_filter(cCtx.filter), cCtx))
  self.nbFiltersSeen = self.raw.nb_filters


proc addBufferOf(self: Graph, width, height, format, name, timeBase: PyObject): FilterContext =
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
  self.add("buffer", name = name, video_size = &"{width}x{height}", pix_fmt = PyStr(PyInt(VideoFormat(format))), time_base = PyStr(timeBase), pixel_aspect = "1/1")

proc add_buffer(self: Graph, `template`, width, height, format, name, time_base: PyObject = nil): FilterContext {.def.} =
  ## Convenience method for adding a `buffer <https://ffmpeg.org/ffmpeg-filters.html#buffer>`_
  ## (video source) filter.
  ##
  ## Any of `width`, `height`, `format` or `time_base` left as ``None`` are
  ## taken from `template`, a :class:`.VideoFrame` or :class:`.VideoStream`.
  if `template` == nil:
    return self.addBufferOf(width, height, format, name, time_base)

  self.addBufferOf(
    (if width == nil: templateCtx(`template`).width else: width),
    (if height == nil: templateCtx(`template`).height else: height),
    (if format == nil: templateCtx(`template`).format else: format),
    name,
    (if time_base == nil: `template`.time_base else: time_base))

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
      channels = templateCtx(`template`).channels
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

  let sinks = self.getContextByType("abuffersink")
  if not sinks:
    raise ValueError("missing abuffersink filter")

  for sink in sinks:
    lib.av_buffersink_set_frame_size(cast[FilterContext](sink).raw, frame_size)

proc push(self: Graph, frame: PyObject, at: cint = -1) {.def.} =
  ## Push a frame into the graph's buffer source(s).
  ##
  ## :param frame: An :class:`.AudioFrame` or :class:`.VideoFrame` to push into
  ##     the matching buffer sources, or ``None`` to signal end of stream to
  ##     every buffer source.
  ## :param int at: Index of a single buffer source to push to, for graphs with
  ##     multiple inputs (e.g. ``overlay``). The default of ``-1`` pushes to
  ##     every buffer source matching the frame's type.
  var contexts: PyListOf[FilterContext]
  if frame == nil:
    contexts = self.getContextByType("buffer") + self.getContextByType("abuffer")
  elif frame of VideoFrame:
    contexts = self.getContextByType("buffer")
  elif frame of AudioFrame:
    contexts = self.getContextByType("abuffer")
  else:
    raise ValueError(&"can only AudioFrame, VideoFrame or None; got {builtins.type(frame)}")

  let pushed = cast[Frame](frame)
  if at >= 0:
    if at >= len(contexts):
      raise IndexError(&"buffer source index {at} out of range; found {len(contexts)}")

    contexts[at].push(pushed)
    return
  for ctx in contexts:
    ctx.push(pushed)

proc vpush(self: Graph, frame: OrNone[VideoFrame], at: cint = -1) {.def.} =
  ## Like :meth:`push`, but only for :class:`.VideoFrame`.
  let contexts = self.getContextByType("buffer")
  if at >= 0:
    if at >= len(contexts):
      raise IndexError(&"buffer source index {at} out of range; found {len(contexts)}")

    contexts[at].push(frame)
    return
  for ctx in contexts:
    ctx.push(frame)

# TODO: Test complex filter graphs, add `at: int = 0` arg to pull() and vpull().
proc pull(self: Graph): PyObject {.def.} =
  ## Pull a decoded frame out of the graph's single sink filter.
  ##
  ## :raises ValueError: If the graph does not have exactly one
  ##     ``buffersink`` or ``abuffersink``.
  let vsinks = self.getContextByType("buffersink")
  let asinks = self.getContextByType("abuffersink")
  let nsinks = len(vsinks) + len(asinks)
  if nsinks != 1:
    raise ValueError(&"can only auto-pull with single sink; found {nsinks}")

  (vsinks or asinks)[0].pull()

proc vpull(self: Graph): PyObject {.def.} =
  ## Like `pull`, but only for VideoFrames.
  let vsinks = self.getContextByType("buffersink")
  let nsinks = len(vsinks)
  if nsinks != 1:
    raise ValueError(&"can only auto-pull with single sink; found {nsinks}")

  vsinks[0].pull()

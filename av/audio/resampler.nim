from av/audio/format import AudioFormat
from av/audio/frame import AudioFrame
from av/audio/layout import AudioLayout
from av/filter/context import FilterContext, receiveFrame
from av/filter/graph import Graph
export AudioFormat, AudioFrame, AudioLayout, Graph

type AudioResampler* {.final.} = ref object of RootObj
  ## AudioResampler(format=None, layout=None, rate=None, frame_size=None, options=None, threads=None)
  ##
  ## :param AudioFormat format: The target format, or string that parses to one
  ##     (e.g. ``"s16"``).
  ## :param AudioLayout layout: The target layout, or an int/string that parses
  ##     to one (e.g. ``"stereo"``).
  ## :param int rate: The target sample rate.
  ## :param int frame_size: The number of samples per output frame.
  ## :param dict options: ``libswresample`` options passed to the underlying
  ##     ``aresample`` filter (e.g. ``{"resampler": "soxr", "precision": "28"}``).
  ##     See the `FFmpeg resampler documentation
  ##     <https://ffmpeg.org/ffmpeg-resampler.html>`_ for the full list.
  ## :param int threads: How many threads the filter graph may use, or ``0`` for
  ##     automatic selection based on the number of available CPUs. Defaults to
  ##     ``0`` (auto).
  `template`: OrNone[AudioFrame]
  graph: OrNone[Graph]
  source: OrNone[FilterContext]
  sink: OrNone[FilterContext]
  format* {.readonly.}: OrNone[AudioFormat]
  layout* {.readonly.}: OrNone[AudioLayout]
  options* {.readonly.}: PyDict
  rate* {.readonly.}: cint
  frame_size* {.readonly.}: cuint
  threads* {.readonly.}: cint
  is_passthrough* {.readonly.}: bool

proc `=cinit`(self: AudioResampler, format, layout, rate, frame_size, options, threads: PyObject = nil) =
  if format != nil:
    self.format = (if format of AudioFormat: format else: AudioFormat(format))
  if layout != nil:
    self.layout = AudioLayout(layout)
  self.rate = (if rate: PyInt(rate) else: 0)
  self.frame_size = (if frame_size: PyInt(frame_size) else: 0)
  let strOptions = PyDict()
  if options:
    for k, v in options.items():
      strOptions[PyStr(k)] = PyStr(v)
  self.options = strOptions
  self.threads = (if threads: PyInt(threads) else: 0)
  self.graph = nil

method resample(self: AudioResampler, frame: OrNone[AudioFrame]): PyListOf[AudioFrame] {.cpdef.} =
  ## resample(frame)
  ##
  ## Convert the ``sample_rate``, ``channel_layout`` and/or ``format`` of
  ## a :class:`~.AudioFrame`.
  ##
  ## :param AudioFrame frame: The frame to convert, or `None` to drain the samples it still holds.
  ## :returns: A list of :class:`AudioFrame` in new parameters. If the nothing is to be done return the same frame
  ##     as a single element list.
  # We don't have any input, so don't bother even setting up.
  if self.graph == nil and frame == nil:
    return []
  # Shortcut for passthrough.
  if self.is_passthrough:
    if frame == nil:
      return []
    if frame.format.sample_fmt != self.format.sample_fmt or frame.layout != self.layout or frame.sample_rate != self.rate:
      raise ValueError("Frame does not match AudioResampler setup.")
    return [frame]
  # Take source settings from the first frame.
  if self.graph == nil:
    # Set some default descriptors. Like the graph, they are only kept once
    # the setup has worked, so that a failure leaves nothing behind.
    let format: AudioFormat = self.format or frame.format
    let layout: AudioLayout = self.layout or frame.layout
    let rate: cint = pyOr(self.rate, frame.sample_rate)
    # Check if we can passthrough or if there is actually work to do.
    if frame.format.sample_fmt == format.sample_fmt and frame.layout == layout and frame.sample_rate == rate and self.frame_size == 0:
      self.`template` = frame
      self.format = format
      self.layout = layout
      self.rate = rate
      self.is_passthrough = true
      return [frame]
    # handle resampling with aformat filter
    # (similar to configure_output_audio_filter from ffmpeg)
    let graph = Graph()
    graph.threads = self.threads
    let extra_args = {:}
    let timeBase = frame.time_base
    if timeBase.num != 0 and timeBase.den != 0:
      extra_args["time_base"] = &"{timeBase}"
    let abuffer = graph.add("abuffer", sample_rate = &"{frame.sample_rate}", sample_fmt = frame.format.name, channel_layout = frame.layout.name, **extra_args)
    let aformat = graph.add("aformat", sample_rates = &"{rate}", sample_fmts = format.name, channel_layouts = layout.name)
    let abuffersink = graph.add("abuffersink")
    # When libswresample options are given, do the conversion with an
    # explicit aresample filter (which owns the SwrContext) instead of
    # relying on the one FFmpeg auto-inserts before aformat.
    if self.options:
      let aresample = graph.add("aresample", **self.options)
      abuffer.link_to(aresample)
      aresample.link_to(aformat)
    else:
      abuffer.link_to(aformat)
    aformat.link_to(abuffersink)
    graph.configure()
    if self.frame_size > 0:
      graph.set_audio_frame_size(self.frame_size)
    self.`template` = frame
    self.format = format
    self.layout = layout
    self.rate = rate
    self.source = abuffer
    self.sink = abuffersink
    self.graph = graph
  if frame != nil:
    if frame.format.sample_fmt != self.`template`.format.sample_fmt or frame.layout != self.`template`.layout or frame.sample_rate != self.`template`.rate:
      raise ValueError("Frame does not match AudioResampler setup.")

  self.source.push(frame)
  var outFrame = self.sink.receiveFrame()
  while outFrame != nil:
    result.append(outFrame)
    outFrame = self.sink.receiveFrame()

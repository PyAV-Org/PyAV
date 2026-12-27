import libav as lib
from av/audio/stream import AudioStream
from av/container/core import Container, ContainerFlag, assertIdle
from av/error import err_check
from av/logging import restoreCallback, vsnprintf
from libc/errno import EAGAIN
from libc/string import memcpy, memset, strlen, strstr
export AudioStream

# The loudnorm filter reports its measurements by logging them, so they are
# caught by a log callback and kept here.
var jsonBuffer: array[2048, cchar]
var jsonCaptured: bool = false

proc captureJson(raw: pointer, level: cint, format: ptr Const[cchar], args: lib.va_list) {.cdecl, nogil, raises: [].} =
  ## A log callback. The loudnorm filter prints its stats as a JSON line.
  global jsonCaptured
  var line: array[2048, cchar]
  discard vsnprintf(line, 2048, format, args)
  let start: ptr cchar = strstr(line, "{")
  if start != nil:
    let size: csize_t = min(strlen(start), csize_t(2047))
    memcpy(jsonBuffer, start, size)
    jsonBuffer[size] = '\0'
    jsonCaptured = true

proc pump(formatCtx: ptr lib.AVFormatContext, codecCtx: ptr lib.AVCodecContext, src, sink: ptr lib.AVFilterContext, streamIndex: cint, packet: ptr lib.AVPacket, frame, filtered: ptr lib.AVFrame): cint {.nogil, raises: [].} =
  ## Decodes the stream through the filter graph, then flushes both. Returns
  ## a negative error code as soon as decoding or filtering fails.
  var ret: cint
  while lib.av_read_frame(formatCtx, packet) >= 0:
    if packet.stream_index == streamIndex and lib.avcodec_send_packet(codecCtx, packet) >= 0:
      # A packet may hold several frames: receive until the decoder wants more.
      while true:
        ret = lib.avcodec_receive_frame(codecCtx, frame)
        if ret == -EAGAIN or ret == lib.AVERROR_EOF:
          break
        if ret < 0:
          return ret
        ret = lib.av_buffersrc_add_frame_flags(src, frame, lib.AV_BUFFERSRC_FLAG_KEEP_REF)
        if ret < 0:
          return ret
        while true:
          ret = lib.av_buffersink_get_frame(sink, filtered)
          if ret == -EAGAIN or ret == lib.AVERROR_EOF:
            break
          if ret < 0:
            return ret
          lib.av_frame_unref(filtered)
    lib.av_packet_unref(packet)

  # Flush the decoder.
  discard lib.avcodec_send_packet(codecCtx, nil)
  while lib.avcodec_receive_frame(codecCtx, frame) >= 0:
    ret = lib.av_buffersrc_add_frame(src, frame)
    if ret < 0:
      return ret

  # Flush the filter.
  ret = lib.av_buffersrc_add_frame(src, nil)
  if ret < 0:
    return ret
  while lib.av_buffersink_get_frame(sink, filtered) >= 0:
    lib.av_frame_unref(filtered)
  0

proc measure(formatCtx: ptr lib.AVFormatContext, codecCtx: ptr lib.AVCodecContext, streamIndex: cint, srcArgs, loudnormArgs: ptr Const[cchar]): bool {.nogil, raises: [].} =
  ## Runs the stream through `abuffer -> loudnorm -> abuffersink`. True if the
  ## graph could be configured; the stats are then in `jsonBuffer`.
  var graph: ptr lib.AVFilterGraph = lib.avfilter_graph_alloc()
  var src, sink, loudnorm: ptr lib.AVFilterContext
  result =
    lib.avfilter_graph_create_filter(addr src, lib.avfilter_get_by_name("abuffer"), "src", srcArgs, nil, graph) >= 0 and
    lib.avfilter_graph_create_filter(addr sink, lib.avfilter_get_by_name("abuffersink"), "sink", nil, nil, graph) >= 0 and
    lib.avfilter_graph_create_filter(addr loudnorm, lib.avfilter_get_by_name("loudnorm"), "loudnorm", loudnormArgs, nil, graph) >= 0 and
    lib.avfilter_link(src, 0, loudnorm, 0) >= 0 and
    lib.avfilter_link(loudnorm, 0, sink, 0) >= 0 and
    lib.avfilter_graph_config(graph, nil) >= 0
  if result:
    var packet: ptr lib.AVPacket = lib.av_packet_alloc()
    var frame: ptr lib.AVFrame = lib.av_frame_alloc()
    var filtered: ptr lib.AVFrame = lib.av_frame_alloc()
    # An error part-way still leaves stats for what was read.
    discard pump(formatCtx, codecCtx, src, sink, streamIndex, packet, frame, filtered)
    lib.av_frame_free(addr filtered)
    lib.av_frame_free(addr frame)
    lib.av_packet_free(addr packet)

  # Freeing the graph uninits the loudnorm filter, which is what makes it
  # emit its JSON stats through our log callback. This happens synchronously
  # on this thread, so jsonBuffer is populated by the time this returns.
  lib.avfilter_graph_free(addr graph)

proc stats*(loudnorm_args: PyStr, stream: AudioStream): PyBytes {.cpdef.} =
  ## Get loudnorm statistics for an audio stream.
  ##
  ## Args:
  ##     loudnorm_args (str): Arguments for the loudnorm filter (e.g. "i=-24.0:lra=7.0:tp=-2.0")
  ##     stream (AudioStream): Input audio stream to analyze
  ##
  ## Returns:
  ##     bytes: JSON string containing the loudnorm statistics
  var loudnorm_args = loudnorm_args
  global jsonCaptured
  if "print_format=json" notin loudnorm_args:
    # No leading ":" for an empty string, which FFmpeg rejects.
    loudnorm_args = (if loudnorm_args == "": "print_format=json" else: loudnorm_args & ":print_format=json")
  let container = stream.container
  # The stream is decoded by reading its container.
  if cfWriteable in container.containerFlags:
    raise ValueError("loudnorm stats need a stream of an input container")
  # The container is closed below, which a read in progress cannot survive.
  container.assertIdle()
  let streamIndex = stream.index
  var formatPtr: ptr lib.AVFormatContext = container.raw
  container.raw = nil

  # Bail out cleanly if FFmpeg was built without a filter we depend on.
  if lib.avfilter_get_by_name("abuffer") == nil or lib.avfilter_get_by_name("abuffersink") == nil or lib.avfilter_get_by_name("loudnorm") == nil:
    lib.avformat_close_input(addr formatPtr)
    raise RuntimeError("Failed to get loudnorm stats")

  # Until FFmpeg is done with them, an exception must not leak the format
  # and codec contexts. (Both frees accept NULL, as they are once freed.)
  var codecCtx: ptr lib.AVCodecContext = nil
  var configured: bool
  try:
    let codecpar = formatPtr.streams[streamIndex].codecpar
    let codec = lib.avcodec_find_decoder(codecpar.codec_id)
    if codec == nil:
      raise ValueError("cannot decode unknown codec")
    codecCtx = lib.avcodec_alloc_context3(codec)
    if codecCtx == nil:
      raise MemoryError("Could not allocate a codec context")
    err_check(lib.avcodec_parameters_to_context(codecCtx, codecpar))
    err_check(lib.avcodec_open2(codecCtx, codec, nil))

    var layout: array[64, cchar]
    discard lib.av_channel_layout_describe(addr codecCtx.ch_layout, layout, 64)
    let timeBase = formatPtr.streams[streamIndex].time_base
    let sampleFmtName = lib.av_get_sample_fmt_name(codecCtx.sample_fmt)
    if sampleFmtName == nil:
      raise RuntimeError("Failed to get loudnorm stats")
    let sampleFmt: PyStr = sampleFmtName
    let layoutName: PyStr = layout
    let pySrcArgs: PyBytes = (&"time_base={timeBase.num}/{timeBase.den}:sample_rate={codecpar.sample_rate}:sample_fmt={sampleFmt}:channel_layout={layoutName}").encode("utf-8")
    let pyArgs: PyBytes = loudnorm_args.encode("utf-8")
    let cSrcArgs: ptr Const[cchar] = pySrcArgs
    let cArgs: ptr Const[cchar] = pyArgs

    jsonCaptured = false
    memset(jsonBuffer, 0, 2048)
    releaseGil:
      lib.av_log_set_callback(captureJson)
      configured = measure(formatPtr, codecCtx, streamIndex, cSrcArgs, cArgs)
      lib.avcodec_free_context(addr codecCtx)
      lib.avformat_close_input(addr formatPtr)
      lib.av_log_set_callback(lib.av_log_default_callback)
  except Exception:
    lib.avcodec_free_context(addr codecCtx)
    lib.avformat_close_input(addr formatPtr)
    raise

  restoreCallback()
  err_check(0)  # what the file object's read() raised
  if not (configured and jsonCaptured):
    raise RuntimeError("Failed to get loudnorm stats")

  let text: ptr Const[cchar] = jsonBuffer
  text[0..^1]  # A copy of the string

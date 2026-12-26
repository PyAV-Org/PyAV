{.push header: "libavfilter/avfilter.h", importc, nogil.}

proc avfilter_version*(): cuint
proc avfilter_configuration*(): ptr Const[cchar]
proc avfilter_license*(): ptr Const[cchar]

type AVFilterPad* {.importc: "struct AVFilterPad", incompleteStruct.} = object

proc avfilter_pad_get_name*(pads: ptr Const[AVFilterPad], index: cint): ptr Const[cchar]
proc avfilter_pad_get_type*(pads: ptr Const[AVFilterPad], index: cint): AVMediaType
proc avfilter_filter_pad_count*(filter: ptr Const[AVFilter], is_output: cint): cuint

type AVFilter* {.importc: "struct AVFilter".} = object
  name*: ptr Const[cchar]
  description*: ptr Const[cchar]
  inputs*: ptr Const[AVFilterPad]
  outputs*: ptr Const[AVFilterPad]
  priv_class*: ptr Const[AVClass]
  flags*: cint

proc avfilter_get_by_name*(name: ptr Const[cchar]): ptr Const[AVFilter]
proc av_filter_iterate*(opaque: ptr pointer): ptr Const[AVFilter]

type AVFilterContext* {.importc: "struct AVFilterContext".} = object
  av_class*: ptr Const[AVClass]
  filter*: ptr Const[AVFilter]
  name*: ptr cchar
  nb_inputs*: cuint
  input_pads*: ptr AVFilterPad
  inputs*: ptr ptr AVFilterLink
  nb_outputs*: cuint
  output_pads*: ptr AVFilterPad
  outputs*: ptr ptr AVFilterLink
  hw_device_ctx*: ptr AVBufferRef

var AVFILTER_FLAG_HWDEVICE*: cint
proc avfilter_init_str*(ctx: ptr AVFilterContext, args: ptr Const[cchar]): cint
proc avfilter_init_dict*(ctx: ptr AVFilterContext, options: ptr ptr AVDictionary): cint

type AVFilterLink* {.importc: "struct AVFilterLink".} = object
  src*: ptr AVFilterContext
  srcpad*: ptr AVFilterPad
  dst*: ptr AVFilterContext
  dstpad*: ptr AVFilterPad
  `type`*: AVMediaType
  w*: cint
  h*: cint
  sample_aspect_ratio*: AVRational
  ch_layout*: AVChannelLayout
  sample_rate*: cint
  format*: cint
  time_base*: AVRational

type AVFilterGraph* {.importc: "struct AVFilterGraph".} = object
  nb_filters*: cuint
  filters*: ptr ptr AVFilterContext
  nb_threads*: cint

type AVFilterInOut* {.importc: "struct AVFilterInOut".} = object
  name*: ptr cchar
  next*: ptr AVFilterInOut

proc avfilter_graph_alloc*(): ptr AVFilterGraph
proc avfilter_graph_free*(`ptr`: ptr ptr AVFilterGraph)
proc avfilter_free*(filter: ptr AVFilterContext)
proc avfilter_graph_alloc_filter*(graph: ptr AVFilterGraph, filter: ptr Const[AVFilter], name: ptr Const[cchar]): ptr AVFilterContext
proc avfilter_graph_create_filter*(filt_ctx: ptr ptr AVFilterContext, filt: ptr Const[AVFilter], name, args: ptr Const[cchar], opaque: pointer, graph_ctx: ptr AVFilterGraph): cint
proc avfilter_link*(src: ptr AVFilterContext, srcpad: cuint, dst: ptr AVFilterContext, dstpad: cuint): cint
proc avfilter_graph_config*(graph: ptr AVFilterGraph, logctx: pointer): cint
proc avfilter_process_command*(filter: ptr AVFilterContext, cmd, arg: ptr Const[cchar], res: ptr cchar, res_len, flags: cint): cint

{.pop.}
{.push header: "libavfilter/buffersink.h", importc, nogil.}

proc av_buffersink_set_frame_size*(ctx: ptr AVFilterContext, frame_size: cuint)
proc av_buffersink_get_frame*(ctx: ptr AVFilterContext, frame: ptr AVFrame): cint

{.pop.}
{.push header: "libavfilter/buffersrc.h", importc, nogil.}

var AV_BUFFERSRC_FLAG_KEEP_REF*: cint

proc av_buffersrc_write_frame*(ctx: ptr AVFilterContext, frame: ptr Const[AVFrame]): cint
proc av_buffersrc_add_frame*(ctx: ptr AVFilterContext, frame: ptr AVFrame): cint
proc av_buffersrc_add_frame_flags*(ctx: ptr AVFilterContext, frame: ptr AVFrame, flags: cint): cint

type AVBufferSrcParameters* = object
  hw_frames_ctx*: ptr AVBufferRef

proc av_buffersrc_parameters_alloc*(): ptr AVBufferSrcParameters
proc av_buffersrc_parameters_set*(ctx: ptr AVFilterContext, param: ptr AVBufferSrcParameters): cint

{.pop.}

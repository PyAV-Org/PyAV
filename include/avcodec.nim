
{.push header: "libavutil/channel_layout.h", importc, nogil.}

type AVChannel* = cint

type AVChannelLayout* = object
  nb_channels*: cint

proc av_channel_layout_default*(ch_layout: ptr AVChannelLayout, nb_channels: cint)
proc av_channel_layout_from_string*(channel_layout: ptr AVChannelLayout, str: ptr Const[cchar]): cint
proc av_channel_layout_describe*(channel_layout: ptr Const[AVChannelLayout], buf: ptr cchar, buf_size: csize_t): cint
proc av_channel_name*(buf: ptr cchar, buf_size: csize_t, channel_id: AVChannel): cint
proc av_channel_description*(buf: ptr cchar, buf_size: csize_t, channel_id: AVChannel): cint
proc av_channel_layout_compare*(chl, chl1: ptr Const[AVChannelLayout]): cint
proc av_channel_layout_channel_from_index*(channel_layout: ptr Const[AVChannelLayout], idx: cuint): AVChannel
proc av_channel_layout_uninit*(channel_layout: ptr AVChannelLayout)
proc av_channel_layout_copy*(dst: ptr AVChannelLayout, src: ptr Const[AVChannelLayout]): cint

{.pop.}
{.push header: "libavcodec/avcodec.h", importc, nogil.}

proc avcodec_version*(): cuint
proc avcodec_configuration*(): ptr Const[cchar]
proc avcodec_license*(): ptr Const[cchar]
proc avcodec_find_best_pix_fmt_of_list*(pix_fmt_list: ptr Const[AVPixelFormat], src_pix_fmt: AVPixelFormat, has_alpha: cint, loss_ptr: ptr cint): AVPixelFormat
var AV_INPUT_BUFFER_PADDING_SIZE*: csize_t
var AV_NOPTS_VALUE*: int64

let AV_CODEC_PROP_INTRA_ONLY*: cint
let AV_CODEC_PROP_LOSSY*: cint
let AV_CODEC_PROP_LOSSLESS*: cint
let AV_CODEC_PROP_REORDER*: cint
let AV_CODEC_PROP_FIELDS*: cint
let AV_CODEC_PROP_ENHANCEMENT*: cint
let AV_CODEC_PROP_BITMAP_SUB*: cint
let AV_CODEC_PROP_TEXT_SUB*: cint

let AV_CODEC_CAP_DRAW_HORIZ_BAND*: cint
let AV_CODEC_CAP_DR1*: cint
let AV_CODEC_CAP_DELAY*: cint
let AV_CODEC_CAP_SMALL_LAST_FRAME*: cint
let AV_CODEC_CAP_EXPERIMENTAL*: cint
let AV_CODEC_CAP_CHANNEL_CONF*: cint
let AV_CODEC_CAP_FRAME_THREADS*: cint
let AV_CODEC_CAP_SLICE_THREADS*: cint
let AV_CODEC_CAP_PARAM_CHANGE*: cint
let AV_CODEC_CAP_OTHER_THREADS*: cint
let AV_CODEC_CAP_VARIABLE_FRAME_SIZE*: cint
let AV_CODEC_CAP_AVOID_PROBING*: cint
let AV_CODEC_CAP_HARDWARE*: cint
let AV_CODEC_CAP_HYBRID*: cint
let AV_CODEC_CAP_ENCODER_REORDERED_OPAQUE*: cint
let AV_CODEC_CAP_ENCODER_FLUSH*: cint
let AV_CODEC_CAP_ENCODER_RECON_FRAME*: cint

let AV_PROFILE_UNKNOWN*: cint

let FF_THREAD_FRAME*: cint
let FF_THREAD_SLICE*: cint

let AV_CODEC_FLAG_UNALIGNED*: cint
let AV_CODEC_FLAG_QSCALE*: cint
let AV_CODEC_FLAG_4MV*: cint
let AV_CODEC_FLAG_OUTPUT_CORRUPT*: cint
let AV_CODEC_FLAG_QPEL*: cint
let AV_CODEC_FLAG_RECON_FRAME*: cint
let AV_CODEC_FLAG_COPY_OPAQUE*: cint
let AV_CODEC_FLAG_FRAME_DURATION*: cint
let AV_CODEC_FLAG_PASS1*: cint
let AV_CODEC_FLAG_PASS2*: cint
let AV_CODEC_FLAG_LOOP_FILTER*: cint
let AV_CODEC_FLAG_GRAY*: cint
let AV_CODEC_FLAG_PSNR*: cint
let AV_CODEC_FLAG_INTERLACED_DCT*: cint
let AV_CODEC_FLAG_LOW_DELAY*: cint
let AV_CODEC_FLAG_GLOBAL_HEADER*: cint
let AV_CODEC_FLAG_BITEXACT*: cint
let AV_CODEC_FLAG_AC_PRED*: cint
let AV_CODEC_FLAG_INTERLACED_ME*: cint
let AV_CODEC_FLAG_CLOSED_GOP*: cint

let AV_CODEC_FLAG2_FAST*: cint
let AV_CODEC_FLAG2_NO_OUTPUT*: cint
let AV_CODEC_FLAG2_LOCAL_HEADER*: cint
let AV_CODEC_FLAG2_CHUNKS*: cint
let AV_CODEC_FLAG2_IGNORE_CROP*: cint
let AV_CODEC_FLAG2_SHOW_ALL*: cint
let AV_CODEC_FLAG2_EXPORT_MVS*: cint
let AV_CODEC_FLAG2_SKIP_MANUAL*: cint
let AV_CODEC_FLAG2_RO_FLUSH_NOOP*: cint
let AV_CODEC_FLAG2_ICC_PROFILES*: cint

let AV_PKT_FLAG_KEY*: cint
let AV_PKT_FLAG_CORRUPT*: cint
let AV_PKT_FLAG_DISCARD*: cint
let AV_PKT_FLAG_TRUSTED*: cint
let AV_PKT_FLAG_DISPOSABLE*: cint

let AV_FRAME_FLAG_CORRUPT*: cint
let AV_FRAME_FLAG_KEY*: cint
let AV_FRAME_FLAG_INTERLACED*: cint

let FF_COMPLIANCE_NORMAL*: cint

let FF_DECODE_ERROR_INVALID_BITSTREAM*: cint
let FF_DECODE_ERROR_MISSING_REFERENCE*: cint
let FF_DECODE_ERROR_CONCEALMENT_ACTIVE*: cint
let FF_DECODE_ERROR_DECODE_SLICES*: cint

type AVCodecID* {.importc: "enum AVCodecID".} = enum
  AV_CODEC_ID_NONE
  AV_CODEC_ID_PCM_ALAW
  AV_CODEC_ID_PCM_BLURAY
  AV_CODEC_ID_PCM_DVD
  AV_CODEC_ID_PCM_F16LE
  AV_CODEC_ID_PCM_F24LE
  AV_CODEC_ID_PCM_F32BE
  AV_CODEC_ID_PCM_F32LE
  AV_CODEC_ID_PCM_F64BE
  AV_CODEC_ID_PCM_F64LE
  AV_CODEC_ID_PCM_LXF
  AV_CODEC_ID_PCM_MULAW
  AV_CODEC_ID_PCM_S16BE
  AV_CODEC_ID_PCM_S16BE_PLANAR
  AV_CODEC_ID_PCM_S16LE
  AV_CODEC_ID_PCM_S16LE_PLANAR
  AV_CODEC_ID_PCM_S24BE
  AV_CODEC_ID_PCM_S24DAUD
  AV_CODEC_ID_PCM_S24LE
  AV_CODEC_ID_PCM_S24LE_PLANAR
  AV_CODEC_ID_PCM_S32BE
  AV_CODEC_ID_PCM_S32LE
  AV_CODEC_ID_PCM_S32LE_PLANAR
  AV_CODEC_ID_PCM_S64BE
  AV_CODEC_ID_PCM_S64LE
  AV_CODEC_ID_PCM_S8
  AV_CODEC_ID_PCM_S8_PLANAR
  AV_CODEC_ID_PCM_U16BE
  AV_CODEC_ID_PCM_U16LE
  AV_CODEC_ID_PCM_U24BE
  AV_CODEC_ID_PCM_U24LE
  AV_CODEC_ID_PCM_U32BE
  AV_CODEC_ID_PCM_U32LE
  AV_CODEC_ID_PCM_U8
  AV_CODEC_ID_PCM_VIDC

type AVDiscard* {.importc: "enum AVDiscard".} = enum
  AVDISCARD_NONE
  AVDISCARD_DEFAULT
  AVDISCARD_NONREF
  AVDISCARD_BIDIR
  AVDISCARD_NONINTRA
  AVDISCARD_NONKEY
  AVDISCARD_ALL

type AVCodec* {.importc: "struct AVCodec".} = object
  name*: ptr Const[cchar]
  long_name*: ptr Const[cchar]
  `type`*: AVMediaType
  id*: AVCodecID
  capabilities*: cint
  max_lowres*: uint8
  priv_class*: ptr Const[AVClass]
  wrapper_name*: ptr Const[cchar]

proc av_codec_is_encoder*(arg0: ptr Const[AVCodec]): cint
proc av_codec_is_decoder*(arg0: ptr Const[AVCodec]): cint

type AVCodecConfig* {.importc: "enum AVCodecConfig".} = enum
  AV_CODEC_CONFIG_PIX_FORMAT
  AV_CODEC_CONFIG_FRAME_RATE
  AV_CODEC_CONFIG_SAMPLE_RATE
  AV_CODEC_CONFIG_SAMPLE_FORMAT

proc avcodec_get_supported_config*(avctx: ptr Const[AVCodecContext], codec: ptr Const[AVCodec], config: AVCodecConfig, flags: cuint, out_configs: ptr ptr Const[void], out_num_configs: ptr cint): cint

type AVProfile* {.importc: "struct AVProfile".} = object
  profile*: cint
  name*: ptr Const[cchar]

type AVCodecDescriptor* {.importc: "struct AVCodecDescriptor".} = object
  id*: AVCodecID
  `type`*: AVMediaType
  name*: ptr Const[cchar]
  long_name*: ptr Const[cchar]
  props*: cint
  profiles*: ptr Const[AVProfile]

proc avcodec_descriptor_next*(prev: ptr Const[AVCodecDescriptor]): ptr Const[AVCodecDescriptor]

let AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX*: cint
let AV_CODEC_HW_CONFIG_METHOD_HW_FRAMES_CTX*: cint
let AV_CODEC_HW_CONFIG_METHOD_INTERNAL*: cint
let AV_CODEC_HW_CONFIG_METHOD_AD_HOC*: cint

type AVCodecHWConfig* {.importc: "struct AVCodecHWConfig".} = object
  pix_fmt*: AVPixelFormat
  methods*: cint
  device_type*: AVHWDeviceType

proc avcodec_get_hw_config*(codec: ptr Const[AVCodec], index: cint): ptr Const[AVCodecHWConfig]

type AVHWAccel* {.importc: "struct AVHWAccel", incompleteStruct.} = object

type AVFieldOrder* {.importc: "enum AVFieldOrder", incompleteEnum.} = cint

type AVCodecContext* {.importc: "struct AVCodecContext".} = object
  av_class*: ptr Const[AVClass]
  codec_type*: AVMediaType
  codec*: ptr Const[AVCodec]
  codec_id*: AVCodecID
  codec_tag*: cuint
  opaque*: pointer
  bit_rate*: int64
  flags*: cint
  flags2*: cint
  extradata*: ptr uint8
  extradata_size*: cint
  time_base*: AVRational
  pkt_timebase*: AVRational
  framerate*: AVRational
  delay*: cint
  width*: cint
  height*: cint
  coded_width*: cint
  coded_height*: cint
  sample_aspect_ratio*: AVRational
  pix_fmt*: AVPixelFormat
  sw_pix_fmt*: AVPixelFormat
  color_primaries*: AVColorPrimaries
  color_trc*: AVColorTransferCharacteristic
  colorspace*: AVColorSpace
  color_range*: AVColorRange
  chroma_sample_location*: AVChromaLocation
  field_order*: AVFieldOrder
  has_b_frames*: cint
  get_format*: proc (s: ptr AVCodecContext, fmt: ptr Const[AVPixelFormat]): AVPixelFormat {.cdecl, raises: [].}
  max_b_frames*: cint
  mb_decision*: cint
  gop_size*: cint
  sample_rate*: cint
  sample_fmt*: AVSampleFormat
  ch_layout*: AVChannelLayout
  frame_size*: cint
  block_align*: cint
  initial_padding*: cint
  trailing_padding*: cint
  seek_preroll*: cint
  bit_rate_tolerance*: cint
  global_quality*: cint
  compression_level*: cint
  qmin*: cint
  qmax*: cint
  rc_buffer_size*: cint
  rc_max_rate*: int64
  rc_min_rate*: int64
  stats_in*: ptr cchar
  stats_out*: ptr cchar
  hwaccel*: ptr Const[AVHWAccel]
  hw_device_ctx*: ptr AVBufferRef
  hw_frames_ctx*: ptr AVBufferRef
  thread_count*: cint
  thread_type*: cint
  active_thread_type*: cint
  bits_per_coded_sample*: cint
  bits_per_raw_sample*: cint
  refs*: cint
  profile*: cint
  level*: cint
  skip_frame*: AVDiscard
  subtitle_header_size*: cint
  subtitle_header*: ptr uint8
  frame_num*: int64
  coded_side_data*: ptr AVPacketSideData
  nb_coded_side_data*: cint
  decoded_side_data*: ptr ptr AVFrameSideData
  nb_decoded_side_data*: cint

proc avcodec_alloc_context3*(codec: ptr Const[AVCodec]): ptr AVCodecContext
proc avcodec_free_context*(ctx: ptr ptr AVCodecContext)
proc avcodec_find_decoder*(id: AVCodecID): ptr Const[AVCodec]
proc avcodec_find_encoder*(id: AVCodecID): ptr Const[AVCodec]
proc avcodec_find_decoder_by_name*(name: ptr Const[cchar]): ptr Const[AVCodec]
proc avcodec_find_encoder_by_name*(name: ptr Const[cchar]): ptr Const[AVCodec]
proc av_codec_iterate*(opaque: ptr pointer): ptr Const[AVCodec]
proc avcodec_descriptor_get*(id: AVCodecID): ptr Const[AVCodecDescriptor]
proc avcodec_descriptor_get_by_name*(name: ptr Const[cchar]): ptr Const[AVCodecDescriptor]
proc avcodec_get_name*(id: AVCodecID): ptr Const[cchar]
proc avcodec_open2*(ctx: ptr AVCodecContext, codec: ptr Const[AVCodec], options: ptr ptr AVDictionary): cint
proc avcodec_is_open*(ctx: ptr AVCodecContext): cint

type AVPacketSideDataType* {.importc: "enum AVPacketSideDataType".} = enum
  AV_PKT_DATA_NEW_EXTRADATA
  AV_PKT_DATA_DISPLAYMATRIX

type AVPacketSideData* {.importc: "struct AVPacketSideData".} = object
  data*: ptr uint8
  size*: csize_t
  `type`*: AVPacketSideDataType

type AVFrameSideDataType* {.importc: "enum AVFrameSideDataType".} = enum
  AV_FRAME_DATA_PANSCAN
  AV_FRAME_DATA_A53_CC
  AV_FRAME_DATA_STEREO3D
  AV_FRAME_DATA_MATRIXENCODING
  AV_FRAME_DATA_DOWNMIX_INFO
  AV_FRAME_DATA_REPLAYGAIN
  AV_FRAME_DATA_DISPLAYMATRIX
  AV_FRAME_DATA_AFD
  AV_FRAME_DATA_MOTION_VECTORS
  AV_FRAME_DATA_SKIP_SAMPLES
  AV_FRAME_DATA_AUDIO_SERVICE_TYPE
  AV_FRAME_DATA_MASTERING_DISPLAY_METADATA
  AV_FRAME_DATA_GOP_TIMECODE
  AV_FRAME_DATA_SPHERICAL
  AV_FRAME_DATA_CONTENT_LIGHT_LEVEL
  AV_FRAME_DATA_ICC_PROFILE
  AV_FRAME_DATA_S12M_TIMECODE
  AV_FRAME_DATA_DYNAMIC_HDR_PLUS
  AV_FRAME_DATA_REGIONS_OF_INTEREST
  AV_FRAME_DATA_VIDEO_ENC_PARAMS
  AV_FRAME_DATA_SEI_UNREGISTERED
  AV_FRAME_DATA_FILM_GRAIN_PARAMS
  AV_FRAME_DATA_DETECTION_BBOXES
  AV_FRAME_DATA_DOVI_RPU_BUFFER
  AV_FRAME_DATA_DOVI_METADATA
  AV_FRAME_DATA_DYNAMIC_HDR_VIVID
  AV_FRAME_DATA_AMBIENT_VIEWING_ENVIRONMENT
  AV_FRAME_DATA_VIDEO_HINT
  AV_FRAME_DATA_LCEVC
  AV_FRAME_DATA_VIEW_ID
  AV_FRAME_DATA_3D_REFERENCE_DISPLAYS
  AV_FRAME_DATA_EXIF

type AVFrameSideData* {.importc: "struct AVFrameSideData".} = object
  `type`*: AVFrameSideDataType
  data*: ptr uint8
  size*: csize_t
  metadata*: ptr AVDictionary
  buf*: ptr AVBufferRef

type AVFrame* {.importc: "struct AVFrame".} = object
  data*: array[8, ptr uint8]
  linesize*: array[8, cint]
  extended_data*: ptr ptr uint8
  width*: cint
  height*: cint
  nb_samples*: cint
  format*: cint
  pict_type*: AVPictureType
  repeat_pict*: cint
  pts*: int64
  time_base*: AVRational
  pkt_dts*: int64
  best_effort_timestamp*: int64
  opaque*: pointer
  sample_rate*: cint
  buf*: array[8, ptr AVBufferRef]
  side_data*: ptr ptr AVFrameSideData
  nb_side_data*: cint
  flags*: cint
  color_range*: AVColorRange
  color_primaries*: AVColorPrimaries
  color_trc*: AVColorTransferCharacteristic
  colorspace*: AVColorSpace
  chroma_location*: AVChromaLocation
  metadata*: ptr AVDictionary
  decode_error_flags*: cint
  hw_frames_ctx*: ptr AVBufferRef
  opaque_ref*: ptr AVBufferRef
  ch_layout*: AVChannelLayout
  duration*: int64
  crop_top*: csize_t
  crop_bottom*: csize_t
  crop_left*: csize_t
  crop_right*: csize_t

{.pop.}
{.push header: "libavutil/frame.h", importc, nogil.}

proc av_frame_alloc*(): ptr AVFrame
proc av_frame_free*(arg0: ptr ptr AVFrame)
proc av_frame_ref*(dst: ptr AVFrame, src: ptr Const[AVFrame]): cint
proc av_frame_unref*(frame: ptr AVFrame)
proc av_frame_get_buffer*(frame: ptr AVFrame, align: cint): cint
proc av_frame_make_writable*(frame: ptr AVFrame): cint
proc av_frame_is_writable*(frame: ptr AVFrame): cint
proc av_frame_copy_props*(dst: ptr AVFrame, src: ptr Const[AVFrame]): cint
proc av_frame_copy*(dst: ptr AVFrame, src: ptr Const[AVFrame]): cint
proc av_frame_side_data_free*(sd: ptr ptr ptr AVFrameSideData, nb_sd: ptr cint)
proc av_frame_remove_side_data*(frame: ptr AVFrame, `type`: AVFrameSideDataType)
proc av_frame_apply_cropping*(frame: ptr AVFrame, flags: cint): cint
proc av_frame_get_plane_buffer*(frame: ptr Const[AVFrame], plane: cint): ptr AVBufferRef

{.pop.}
{.push header: "libavutil/hwcontext.h", importc, nogil.}

let AV_HWFRAME_MAP_READ*: cint

proc av_hwframe_map*(dst: ptr AVFrame, src: ptr Const[AVFrame], flags: cint): cint
proc av_hwframe_transfer_data*(dst: ptr AVFrame, src: ptr Const[AVFrame], flags: cint): cint
proc av_hwframe_get_buffer*(hwframe_ctx: ptr AVBufferRef, frame: ptr AVFrame, flags: cint): cint

{.pop.}
{.push header: "libavcodec/avcodec.h", importc, nogil.}

type AVPacket* {.importc: "struct AVPacket".} = object
  buf*: ptr AVBufferRef
  pts*: int64
  dts*: int64
  data*: ptr uint8
  size*: cint
  stream_index*: cint
  flags*: cint
  side_data*: ptr AVPacketSideData
  side_data_elems*: cint
  duration*: int64
  pos*: int64
  opaque*: pointer
  opaque_ref*: ptr AVBufferRef
  time_base*: AVRational

proc avcodec_fill_audio_frame*(frame: ptr AVFrame, nb_channels: cint, sample_fmt: AVSampleFormat, buf: ptr Const[uint8], buf_size, align: cint): cint
proc av_packet_alloc*(): ptr AVPacket
proc av_packet_free*(arg0: ptr ptr AVPacket)
proc av_new_packet*(arg0: ptr AVPacket, arg1: cint): cint
proc av_packet_ref*(dst: ptr AVPacket, src: ptr Const[AVPacket]): cint
proc av_packet_copy_props*(dst: ptr AVPacket, src: ptr Const[AVPacket]): cint
proc av_packet_unref*(pkt: ptr AVPacket)
proc av_packet_move_ref*(dst, src: ptr AVPacket)
proc av_packet_rescale_ts*(pkt: ptr AVPacket, src_tb, dst_tb: AVRational)

type AVSubtitleType* {.importc: "enum AVSubtitleType".} = enum
  SUBTITLE_NONE
  SUBTITLE_BITMAP
  SUBTITLE_TEXT
  SUBTITLE_ASS

type AVSubtitleRect* {.importc: "struct AVSubtitleRect".} = object
  x*: cint
  y*: cint
  w*: cint
  h*: cint
  nb_colors*: cint
  data*: array[4, ptr uint8]
  linesize*: array[4, cint]
  `type`*: AVSubtitleType
  text*: ptr cchar
  ass*: ptr cchar
  flags*: cint

type AVSubtitle* {.importc: "struct AVSubtitle".} = object
  format*: uint16
  start_display_time*: uint32
  end_display_time*: uint32
  num_rects*: cuint
  rects*: ptr ptr AVSubtitleRect
  pts*: int64

proc avcodec_decode_subtitle2*(ctx: ptr AVCodecContext, sub: ptr AVSubtitle, done: ptr cint, pkt: ptr Const[AVPacket]): cint
proc avcodec_encode_subtitle*(avctx: ptr AVCodecContext, buf: ptr uint8, buf_size: cint, sub: ptr Const[AVSubtitle]): cint
proc avsubtitle_free*(arg0: ptr AVSubtitle)
proc avcodec_flush_buffers*(ctx: ptr AVCodecContext)
proc avcodec_send_packet*(avctx: ptr AVCodecContext, packet: ptr Const[AVPacket]): cint
proc avcodec_receive_frame*(avctx: ptr AVCodecContext, frame: ptr AVFrame): cint
proc avcodec_send_frame*(avctx: ptr AVCodecContext, frame: ptr Const[AVFrame]): cint
proc avcodec_receive_packet*(avctx: ptr AVCodecContext, avpkt: ptr AVPacket): cint

type AVCodecParserContext* {.importc: "struct AVCodecParserContext".} = object
  pts*: int64
  dts*: int64
  pos*: int64
  offset*: int64
  duration*: cint
  key_frame*: cint

proc av_parser_init*(codec_id: AVCodecID): ptr AVCodecParserContext
proc av_parser_parse2*(s: ptr AVCodecParserContext, avctx: ptr AVCodecContext, poutbuf: ptr ptr uint8, poutbuf_size: ptr cint, buf: ptr Const[uint8], buf_size: cint, pts, dts, pos: int64): cint
proc av_parser_close*(s: ptr AVCodecParserContext)

type AVCodecParameters* {.importc: "struct AVCodecParameters".} = object
  codec_type*: AVMediaType
  codec_id*: AVCodecID
  codec_tag*: uint32
  extradata*: ptr uint8
  extradata_size*: cint
  width*: cint
  height*: cint
  framerate*: AVRational
  video_delay*: cint
  sample_rate*: cint
  coded_side_data*: ptr AVPacketSideData
  nb_coded_side_data*: cint

proc avcodec_parameters_copy*(dst: ptr AVCodecParameters, src: ptr Const[AVCodecParameters]): cint
proc avcodec_parameters_from_context*(par: ptr AVCodecParameters, codec: ptr Const[AVCodecContext]): cint
proc avcodec_parameters_to_context*(codec: ptr AVCodecContext, par: ptr Const[AVCodecParameters]): cint

{.pop.}
{.push header: "libavcodec/bsf.h", importc, nogil.}

type AVBitStreamFilter* {.importc: "struct AVBitStreamFilter".} = object
  name*: ptr Const[cchar]

type AVBSFContext* {.importc: "struct AVBSFContext".} = object
  filter*: ptr Const[AVBitStreamFilter]
  par_in*: ptr AVCodecParameters
  par_out*: ptr AVCodecParameters
  time_base_in*: AVRational
  time_base_out*: AVRational

proc av_bsf_list_parse_str*(str: ptr Const[cchar], bsf: ptr ptr AVBSFContext): cint
proc av_bsf_init*(ctx: ptr AVBSFContext): cint
proc av_bsf_free*(ctx: ptr ptr AVBSFContext)
proc av_bsf_iterate*(opaque: ptr pointer): ptr Const[AVBitStreamFilter]
proc av_bsf_send_packet*(ctx: ptr AVBSFContext, pkt: ptr AVPacket): cint
proc av_bsf_receive_packet*(ctx: ptr AVBSFContext, pkt: ptr AVPacket): cint
proc av_bsf_flush*(ctx: ptr AVBSFContext)

{.pop.}
{.push header: "libavcodec/packet.h", importc, nogil.}

proc av_packet_side_data_get*(sd: ptr Const[AVPacketSideData], nb_sd: cint, `type`: AVPacketSideDataType): ptr Const[AVPacketSideData]
proc av_packet_side_data_new*(psd: ptr ptr AVPacketSideData, pnb_sd: ptr cint, `type`: AVPacketSideDataType, size: csize_t, flags: cint): ptr AVPacketSideData
proc av_packet_get_side_data*(pkt: ptr Const[AVPacket], `type`: AVPacketSideDataType, size: ptr csize_t): ptr uint8
proc av_packet_add_side_data*(pkt: ptr AVPacket, `type`: AVPacketSideDataType, data: ptr uint8, size: csize_t): cint
proc av_packet_side_data_name*(`type`: AVPacketSideDataType): ptr Const[cchar]

{.pop.}

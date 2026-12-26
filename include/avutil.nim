from libc/stddef import ptrdiff_t

{.push header: "libavutil/audio_fifo.h", importc, nogil.}

type AVAudioFifo* {.importc: "struct AVAudioFifo", incompleteStruct.} = object

proc av_audio_fifo_free*(af: ptr AVAudioFifo)
proc av_audio_fifo_alloc*(sample_fmt: AVSampleFormat, channels, nb_samples: cint): ptr AVAudioFifo
proc av_audio_fifo_write*(af: ptr AVAudioFifo, data: ptr Const[pointer], nb_samples: cint): cint
proc av_audio_fifo_read*(af: ptr AVAudioFifo, data: ptr Const[pointer], nb_samples: cint): cint
proc av_audio_fifo_size*(af: ptr AVAudioFifo): cint

{.pop.}
{.push header: "libavutil/avutil.h", importc, nogil.}

proc av_version_info*(): ptr Const[cchar]
proc avutil_version*(): cuint
proc avutil_configuration*(): ptr Const[cchar]
proc avutil_license*(): ptr Const[cchar]
var FF_QP2LAMBDA*: cint

type AVPictureType* {.importc: "enum AVPictureType".} = enum
  AV_PICTURE_TYPE_NONE
  AV_PICTURE_TYPE_I
  AV_PICTURE_TYPE_P
  AV_PICTURE_TYPE_B
  AV_PICTURE_TYPE_S
  AV_PICTURE_TYPE_SI
  AV_PICTURE_TYPE_SP
  AV_PICTURE_TYPE_BI

type AVPixelFormat* {.importc: "enum AVPixelFormat".} = enum
  AV_PIX_FMT_NONE
  AV_PIX_FMT_YUV420P
  AV_PIX_FMT_YUV422P
  AV_PIX_FMT_PAL8
  AV_PIX_FMT_YUVJ420P
  AV_PIX_FMT_YUV420P10LE
  AV_PIX_FMT_YUYV422
  AV_PIX_FMT_YUV444P
  AV_PIX_FMT_YUVJ444P
  AV_PIX_FMT_YUVJ422P
  AV_PIX_FMT_YUV411P
  AV_PIX_FMT_YUVJ411P
  AV_PIX_FMT_YUV440P
  AV_PIX_FMT_YUVJ440P
  AV_PIX_FMT_YUV422P10LE
  AV_PIX_FMT_NV12
  AV_PIX_FMT_VIDEOTOOLBOX
  AV_PIX_FMT_NB

type AVColorSpace* {.importc: "enum AVColorSpace".} = enum
  AVCOL_SPC_BT709
  AVCOL_SPC_FCC
  AVCOL_SPC_SMPTE170M
  AVCOL_SPC_SMPTE240M
  AVCOL_SPC_BT2020_NCL

type AVColorRange* {.importc: "enum AVColorRange".} = enum
  AVCOL_RANGE_UNSPECIFIED
  AVCOL_RANGE_MPEG
  AVCOL_RANGE_JPEG
  AVCOL_RANGE_NB

type AVColorPrimaries* {.importc: "enum AVColorPrimaries".} = enum
  AVCOL_PRI_BT709
  AVCOL_PRI_UNSPECIFIED
  AVCOL_PRI_BT470M
  AVCOL_PRI_BT470BG
  AVCOL_PRI_SMPTE170M
  AVCOL_PRI_SMPTE240M
  AVCOL_PRI_FILM
  AVCOL_PRI_BT2020
  AVCOL_PRI_SMPTE428
  AVCOL_PRI_SMPTE431
  AVCOL_PRI_SMPTE432
  AVCOL_PRI_EBU3213
  AVCOL_PRI_V_GAMUT

type AVChromaLocation* {.importc: "enum AVChromaLocation".} = enum
  AVCHROMA_LOC_UNSPECIFIED
  AVCHROMA_LOC_LEFT
  AVCHROMA_LOC_CENTER
  AVCHROMA_LOC_TOPLEFT
  AVCHROMA_LOC_TOP
  AVCHROMA_LOC_BOTTOMLEFT
  AVCHROMA_LOC_BOTTOM

type AVColorTransferCharacteristic* {.importc: "enum AVColorTransferCharacteristic".} = enum
  AVCOL_TRC_BT709
  AVCOL_TRC_UNSPECIFIED
  AVCOL_TRC_GAMMA22
  AVCOL_TRC_GAMMA28
  AVCOL_TRC_SMPTE170M
  AVCOL_TRC_SMPTE240M
  AVCOL_TRC_LINEAR
  AVCOL_TRC_LOG
  AVCOL_TRC_LOG_SQRT
  AVCOL_TRC_IEC61966_2_4
  AVCOL_TRC_BT1361_ECG
  AVCOL_TRC_IEC61966_2_1
  AVCOL_TRC_BT2020_10
  AVCOL_TRC_BT2020_12
  AVCOL_TRC_SMPTE2084
  AVCOL_TRC_SMPTE428
  AVCOL_TRC_ARIB_STD_B67
  AVCOL_TRC_V_LOG

proc av_malloc*(size: csize_t): pointer
proc av_mallocz*(size: csize_t): pointer
proc av_realloc*(`ptr`: pointer, size: csize_t): pointer
proc av_free*(`ptr`: pointer)
proc av_freep*(`ptr`: pointer)

type AVRational* = object
  num*: cint
  den*: cint

type AVRounding* {.importc: "enum AVRounding".} = enum
  AV_ROUND_ZERO
  AV_ROUND_INF
  AV_ROUND_DOWN
  AV_ROUND_UP
  AV_ROUND_NEAR_INF
  AV_ROUND_PASS_MINMAX

proc av_rescale_q*(a: int64, bq, cq: AVRational): int64
proc av_rescale_q_rnd*(a: int64, bq, cq: AVRational, rnd: AVRounding): int64

type AVMediaType* {.importc: "enum AVMediaType".} = enum
  AVMEDIA_TYPE_VIDEO
  AVMEDIA_TYPE_AUDIO
  AVMEDIA_TYPE_DATA
  AVMEDIA_TYPE_SUBTITLE
  AVMEDIA_TYPE_ATTACHMENT

proc av_get_media_type_string*(media_type: AVMediaType): ptr Const[cchar]

{.pop.}
{.push header: "libavutil/buffer.h", importc, nogil.}

let AV_BUFFER_FLAG_READONLY*: cint

proc av_buffer_create*(data: ptr uint8, size: csize_t, free: proc (opaque: pointer, data: ptr uint8) {.cdecl, raises: [].}, opaque: pointer, flags: cint): ptr AVBufferRef
proc av_buffer_ref*(buf: ptr Const[AVBufferRef]): ptr AVBufferRef
proc av_buffer_unref*(buf: ptr ptr AVBufferRef)

type AVBuffer* {.importc: "struct AVBuffer", incompleteStruct.} = object

type AVBufferRef* {.importc: "struct AVBufferRef".} = object
  buffer*: ptr AVBuffer
  data*: ptr uint8
  size*: csize_t

{.pop.}
{.push header: "libavutil/dict.h", importc, nogil.}

type AVDictionary* {.incompleteStruct.} = object

type AVDictionaryEntry* = object
  key*: ptr cchar
  value*: ptr cchar

var AV_DICT_IGNORE_SUFFIX*: cint
proc av_dict_free*(arg0: ptr ptr AVDictionary)
proc av_dict_get*(dict: ptr Const[AVDictionary], key: ptr Const[cchar], prev: ptr Const[AVDictionaryEntry], flags: cint): ptr AVDictionaryEntry
proc av_dict_set*(pm: ptr ptr AVDictionary, key, value: ptr Const[cchar], flags: cint): cint
proc av_dict_count*(m: ptr Const[AVDictionary]): cint
proc av_dict_copy*(dst: ptr ptr AVDictionary, src: ptr Const[AVDictionary], flags: cint): cint

{.pop.}
{.push header: "libavutil/display.h", importc, nogil.}

proc av_display_rotation_get*(matrix: array[9, Const[int32]]): cdouble
proc av_display_rotation_set*(matrix: array[9, int32], angle: cdouble)
proc av_display_matrix_flip*(matrix: array[9, int32], hflip, vflip: cint)

{.pop.}
{.push header: "libavutil/error.h", importc, nogil.}

var AVERROR_BSF_NOT_FOUND*: cint
var AVERROR_BUG*: cint
var AVERROR_BUFFER_TOO_SMALL*: cint
var AVERROR_DECODER_NOT_FOUND*: cint
var AVERROR_DEMUXER_NOT_FOUND*: cint
var AVERROR_ENCODER_NOT_FOUND*: cint
var AVERROR_EOF*: cint
var AVERROR_EXIT*: cint
var AVERROR_EXTERNAL*: cint
var AVERROR_FILTER_NOT_FOUND*: cint
var AVERROR_INVALIDDATA*: cint
var AVERROR_MUXER_NOT_FOUND*: cint
var AVERROR_OPTION_NOT_FOUND*: cint
var AVERROR_PATCHWELCOME*: cint
var AVERROR_PROTOCOL_NOT_FOUND*: cint
var AVERROR_UNKNOWN*: cint
var AVERROR_EXPERIMENTAL*: cint
var AVERROR_INPUT_CHANGED*: cint
var AVERROR_OUTPUT_CHANGED*: cint
var AVERROR_HTTP_BAD_REQUEST*: cint
var AVERROR_HTTP_UNAUTHORIZED*: cint
var AVERROR_HTTP_FORBIDDEN*: cint
var AVERROR_HTTP_NOT_FOUND*: cint
var AVERROR_HTTP_TOO_MANY_REQUESTS*: cint
var AVERROR_HTTP_OTHER_4XX*: cint
var AVERROR_HTTP_SERVER_ERROR*: cint
var AV_ERROR_MAX_STRING_SIZE*: cint
proc av_strerror*(errno: cint, output: ptr cchar, output_size: csize_t): cint
proc av_err2str*(errnum: cint): ptr cchar

{.pop.}
{.push header: "libavutil/frame.h", importc, nogil.}

let AV_FRAME_CROP_UNALIGNED*: cint

{.pop.}
{.push header: "libavutil/hwcontext.h", importc, nogil.}

type AVHWDeviceContext* {.importc: "struct AVHWDeviceContext".} = object
  hwctx*: pointer
  free*: proc (ctx: ptr AVHWDeviceContext) {.cdecl, raises: [].}
  user_opaque*: pointer

type AVHWDeviceType* {.importc: "enum AVHWDeviceType".} = enum
  AV_HWDEVICE_TYPE_NONE
  AV_HWDEVICE_TYPE_VDPAU
  AV_HWDEVICE_TYPE_CUDA
  AV_HWDEVICE_TYPE_VAAPI
  AV_HWDEVICE_TYPE_DXVA2
  AV_HWDEVICE_TYPE_QSV
  AV_HWDEVICE_TYPE_VIDEOTOOLBOX
  AV_HWDEVICE_TYPE_D3D11VA
  AV_HWDEVICE_TYPE_DRM
  AV_HWDEVICE_TYPE_OPENCL
  AV_HWDEVICE_TYPE_MEDIACODEC
  AV_HWDEVICE_TYPE_VULKAN
  AV_HWDEVICE_TYPE_D3D12VA
  AV_HWDEVICE_TYPE_AMF
  AV_HWDEVICE_TYPE_OHCODEC

type AVHWFramesContext* = object
  av_class*: ptr Const[AVClass]
  device_ref*: ptr AVBufferRef
  device_ctx*: ptr AVHWDeviceContext
  hwctx*: pointer
  initial_pool_size*: cint
  format*: AVPixelFormat
  sw_format*: AVPixelFormat
  width*: cint
  height*: cint

proc av_hwdevice_ctx_alloc*(`type`: AVHWDeviceType): ptr AVBufferRef
proc av_hwdevice_ctx_init*(`ref`: ptr AVBufferRef): cint
proc av_hwdevice_ctx_create*(device_ctx: ptr ptr AVBufferRef, `type`: AVHWDeviceType, device: ptr Const[cchar], opts: ptr AVDictionary, flags: cint): cint
proc av_hwdevice_find_type_by_name*(name: ptr Const[cchar]): AVHWDeviceType
proc av_hwdevice_get_type_name*(`type`: AVHWDeviceType): ptr Const[cchar]
proc av_hwdevice_iterate_types*(prev: AVHWDeviceType): AVHWDeviceType
proc av_hwframe_ctx_alloc*(device_ref: ptr AVBufferRef): ptr AVBufferRef
proc av_hwframe_ctx_init*(`ref`: ptr AVBufferRef): cint

{.pop.}
{.push header: "libavutil/imgutils.h", importc, nogil.}

proc av_image_copy_plane*(dst: ptr uint8, dst_linesize: cint, src: ptr Const[uint8], src_linesize: cint, bytewidth, height: cint)
proc av_image_fill_linesizes*(linesizes: array[4, cint], pix_fmt: AVPixelFormat, width: cint): cint
proc av_image_fill_pointers*(pointers: array[4, ptr uint8], pix_fmt: AVPixelFormat, height: cint, `ptr`: ptr uint8, linesizes: array[4, Const[cint]]): cint
proc av_image_fill_arrays*(dst_data: ptr ptr uint8, dst_linesize: ptr cint, src: ptr Const[uint8], pix_fmt: AVPixelFormat, width, height, align: cint): cint
proc av_image_copy*(dst_data: ptr ptr uint8, dst_linesizes: ptr Const[cint], src_data: ptr ptr Const[uint8], src_linesizes: ptr Const[cint], pix_fmt: AVPixelFormat, width, height: cint)
proc av_image_get_buffer_size*(pix_fmt: AVPixelFormat, width, height, align: cint): cint
proc av_image_copy_to_buffer*(dst: ptr uint8, dst_size: cint, src_data: ptr ptr Const[uint8], src_linesize: ptr Const[cint], pix_fmt: AVPixelFormat, width, height, align: cint): cint
proc av_image_fill_color*(dst_data: array[4, Const[ptr uint8]], dst_linesize: array[4, Const[ptrdiff_t]], pix_fmt: AVPixelFormat, color: array[4, Const[uint32]], width, height, flags: cint): cint

{.pop.}
{.push header: "libavutil/log.h", importc, nogil.}

type AVClass* {.importc: "struct AVClass".} = object
  item_name*: proc (arg0: pointer): ptr Const[cchar] {.cdecl, raises: [], nogil.}
  option*: ptr Const[AVOption]

let AV_LOG_QUIET*: cint
let AV_LOG_PANIC*: cint
let AV_LOG_FATAL*: cint
let AV_LOG_ERROR*: cint
let AV_LOG_WARNING*: cint
let AV_LOG_INFO*: cint
let AV_LOG_VERBOSE*: cint
let AV_LOG_DEBUG*: cint
let AV_LOG_TRACE*: cint

proc av_log*(`ptr`: pointer, level: cint, fmt: ptr Const[cchar]) {.varargs.}

type av_log_callback* = proc (arg0: pointer, arg1: cint, arg2: ptr Const[cchar], arg3: va_list) {.cdecl, raises: [], nogil.}

proc av_log_default_callback*(arg0: pointer, arg1: cint, arg2: ptr Const[cchar], arg3: va_list) {.cdecl.}
proc av_log_set_callback*(callback: av_log_callback)
proc av_log_set_level*(level: cint)

{.pop.}
{.push header: "libavutil/motion_vector.h", importc.}

type AVMotionVector* {.importc: "struct AVMotionVector".} = object
  source*: int32
  w*: uint8
  h*: uint8
  src_x*: int16
  src_y*: int16
  dst_x*: int16
  dst_y*: int16
  flags*: uint64
  motion_x*: int32
  motion_y*: int32
  motion_scale*: uint16

{.pop.}
{.push header: "libavutil/opt.h", importc, nogil.}

type AVOptionType* {.importc: "enum AVOptionType".} = enum
  AV_OPT_TYPE_FLAGS
  AV_OPT_TYPE_INT
  AV_OPT_TYPE_INT64
  AV_OPT_TYPE_DOUBLE
  AV_OPT_TYPE_FLOAT
  AV_OPT_TYPE_STRING
  AV_OPT_TYPE_RATIONAL
  AV_OPT_TYPE_BINARY
  AV_OPT_TYPE_DICT
  AV_OPT_TYPE_UINT64
  AV_OPT_TYPE_CONST
  AV_OPT_TYPE_IMAGE_SIZE
  AV_OPT_TYPE_PIXEL_FMT
  AV_OPT_TYPE_SAMPLE_FMT
  AV_OPT_TYPE_VIDEO_RATE
  AV_OPT_TYPE_DURATION
  AV_OPT_TYPE_COLOR
  AV_OPT_TYPE_CHLAYOUT
  AV_OPT_TYPE_BOOL
  AV_OPT_TYPE_UINT
  AV_OPT_TYPE_FLAG_ARRAY

let AV_OPT_FLAG_ENCODING_PARAM*: cint
let AV_OPT_FLAG_DECODING_PARAM*: cint
let AV_OPT_FLAG_AUDIO_PARAM*: cint
let AV_OPT_FLAG_VIDEO_PARAM*: cint
let AV_OPT_FLAG_SUBTITLE_PARAM*: cint
let AV_OPT_FLAG_EXPORT*: cint
let AV_OPT_FLAG_READONLY*: cint
let AV_OPT_FLAG_BSF_PARAM*: cint
let AV_OPT_FLAG_RUNTIME_PARAM*: cint
let AV_OPT_FLAG_FILTERING_PARAM*: cint
let AV_OPT_FLAG_DEPRECATED*: cint
let AV_OPT_FLAG_CHILD_CONSTS*: cint

type AVOption* {.importc: "struct AVOption".} = object
  name*: ptr Const[cchar]
  help*: ptr Const[cchar]
  `type`*: AVOptionType
  offset*: cint
  min*: cdouble
  max*: cdouble
  flags*: cint
  unit*: ptr Const[cchar]

proc av_opt_next*(obj: ptr Const[void], prev: ptr Const[AVOption]): ptr Const[AVOption]
proc av_opt_child_next*(obj, prev: pointer): pointer
proc av_opt_get*(obj: pointer, name: ptr Const[cchar], search_flags: cint, out_val: ptr ptr uint8): cint

{.pop.}
{.push header: "libavutil/parseutils.h", importc, nogil.}

proc av_parse_color*(rgba_color: ptr uint8, color_string: ptr Const[cchar], slen: cint, log_ctx: pointer): cint

{.pop.}
{.push header: "libavutil/pixdesc.h", importc, nogil.}

type AVComponentDescriptor* {.importc: "struct AVComponentDescriptor".} = object
  plane*: cint
  step*: cint
  offset*: cint
  depth*: cint

type AVPixFmtFlags* {.importc: "enum AVPixFmtFlags".} = enum
  AV_PIX_FMT_FLAG_BE
  AV_PIX_FMT_FLAG_PAL
  AV_PIX_FMT_FLAG_BITSTREAM
  AV_PIX_FMT_FLAG_PLANAR
  AV_PIX_FMT_FLAG_RGB
  AV_PIX_FMT_FLAG_BAYER
  AV_PIX_FMT_FLAG_HWACCEL
  AV_PIX_FMT_FLAG_FLOAT

type AVPixFmtDescriptor* {.importc: "struct AVPixFmtDescriptor".} = object
  name*: ptr Const[cchar]
  nb_components*: uint8
  log2_chroma_w*: uint8
  log2_chroma_h*: uint8
  flags*: uint64
  comp*: array[4, AVComponentDescriptor]

proc av_pix_fmt_desc_get*(pix_fmt: AVPixelFormat): ptr Const[AVPixFmtDescriptor]
proc av_pix_fmt_desc_next*(prev: ptr Const[AVPixFmtDescriptor]): ptr Const[AVPixFmtDescriptor]
proc av_get_pix_fmt*(name: ptr Const[cchar]): AVPixelFormat
proc av_get_bits_per_pixel*(pixdesc: ptr Const[AVPixFmtDescriptor]): cint
proc av_get_padded_bits_per_pixel*(pixdesc: ptr Const[AVPixFmtDescriptor]): cint
proc av_read_image_line2*(dst: pointer, data: ptr ptr Const[uint8], linesize: ptr Const[cint], desc: ptr Const[AVPixFmtDescriptor], x, y, c, w, read_pal_component, dst_element_size: cint)

{.pop.}
{.push header: "libavutil/rational.h", importc, nogil.}

proc av_reduce*(dst_num, dst_den: ptr cint, num, den, max: int64): cint
proc av_gcd*(a, b: int64): int64
proc av_mul_q*(b, c: AVRational): AVRational
proc av_div_q*(b, c: AVRational): AVRational
proc av_add_q*(b, c: AVRational): AVRational
proc av_sub_q*(b, c: AVRational): AVRational

{.pop.}
{.push header: "libavutil/samplefmt.h", importc, nogil.}

type AVSampleFormat* {.importc: "enum AVSampleFormat".} = enum
  AV_SAMPLE_FMT_U8
  AV_SAMPLE_FMT_S16
  AV_SAMPLE_FMT_S32
  AV_SAMPLE_FMT_FLT
  AV_SAMPLE_FMT_DBL

proc av_get_sample_fmt*(name: ptr Const[cchar]): AVSampleFormat
proc av_get_sample_fmt_name*(sample_fmt: AVSampleFormat): ptr Const[cchar]
proc av_get_bytes_per_sample*(sample_fmt: AVSampleFormat): cint
proc av_sample_fmt_is_planar*(sample_fmt: AVSampleFormat): cint
proc av_get_packed_sample_fmt*(sample_fmt: AVSampleFormat): AVSampleFormat
proc av_get_planar_sample_fmt*(sample_fmt: AVSampleFormat): AVSampleFormat
proc av_samples_get_buffer_size*(linesize: ptr cint, nb_channels, nb_samples: cint, sample_fmt: AVSampleFormat, align: cint): cint

{.pop.}
{.push header: "libavutil/time.h", importc, nogil.}

proc av_gettime_relative*(): int64

{.pop.}
{.push header: "libavutil/video_enc_params.h", importc.}

type AVVideoEncParamsType* {.importc: "enum AVVideoEncParamsType".} = enum
  AV_VIDEO_ENC_PARAMS_NONE
  AV_VIDEO_ENC_PARAMS_VP9
  AV_VIDEO_ENC_PARAMS_H264
  AV_VIDEO_ENC_PARAMS_MPEG2

type AVVideoEncParams* {.importc: "struct AVVideoEncParams".} = object
  nb_blocks*: cuint
  blocks_offset*: csize_t
  block_size*: csize_t
  `type`*: AVVideoEncParamsType
  qp*: int32
  delta_qp*: array[4, array[2, int32]]

type AVVideoBlockParams* {.importc: "struct AVVideoBlockParams".} = object
  src_x*: cint
  src_y*: cint
  w*: cint
  h*: cint
  delta_qp*: int32

{.pop.}
{.push header: "stdarg.h", importc.}

type va_list* {.incompleteStruct.} = object

{.pop.}

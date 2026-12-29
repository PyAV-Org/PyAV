
{.push header: "libavformat/avformat.h", importc, nogil.}

proc avformat_version*(): cuint
proc avformat_configuration*(): ptr Const[cchar]
proc avformat_license*(): ptr Const[cchar]
var AV_TIME_BASE*: cint
var AVSEEK_FLAG_BACKWARD*: cint
var AVSEEK_FLAG_BYTE*: cint
var AVSEEK_FLAG_ANY*: cint
var AVSEEK_FLAG_FRAME*: cint
var AVIO_FLAG_WRITE*: cint

type AVStream* {.importc: "struct AVStream".} = object
  index*: cint
  id*: cint
  disposition*: cint
  `discard`*: AVDiscard
  codecpar*: ptr AVCodecParameters
  time_base*: AVRational
  start_time*: int64
  duration*: int64
  nb_frames*: int64
  metadata*: ptr AVDictionary
  avg_frame_rate*: AVRational
  r_frame_rate*: AVRational
  sample_aspect_ratio*: AVRational

type AVProgram* {.importc: "struct AVProgram".} = object
  id*: cint
  `discard`*: AVDiscard
  stream_index*: ptr cuint
  nb_stream_indexes*: cuint
  metadata*: ptr AVDictionary
  program_num*: cint
  pmt_pid*: cint
  pcr_pid*: cint

type AVChapter* {.importc: "struct AVChapter".} = object
  id*: int64
  start*: int64
  `end`*: int64
  time_base*: AVRational
  metadata*: ptr AVDictionary

type AVIOContext* {.importc: "struct AVIOContext".} = object
  buffer*: ptr cuchar
  buffer_size*: cint
  write_flag*: cint
  seekable*: cint
  max_packet_size*: cint
  opaque*: pointer
  read_packet*: proc (opaque: pointer, buf: ptr uint8, buf_size: cint): cint {.cdecl, raises: [].}

type AVIOInterruptCB* {.importc: "struct AVIOInterruptCB".} = object
  callback*: proc (arg0: pointer): cint {.cdecl, raises: [].}
  opaque*: pointer

var AVIO_SEEKABLE_NORMAL*: cint
var AVSEEK_SIZE*: cint
proc avio_alloc_context*(buffer: ptr cuchar, buffer_size, write_flag: cint, opaque: pointer, read_packet: proc (opaque: pointer, buf: ptr uint8, buf_size: cint): cint {.cdecl, raises: [].}, write_packet: proc (opaque: pointer, buf: ptr Const[uint8], buf_size: cint): cint {.cdecl, raises: [].}, seek: proc (opaque: pointer, offset: int64, whence: cint): int64 {.cdecl, raises: [].}): ptr AVIOContext

type AVInputFormat* {.importc: "struct AVInputFormat".} = object
  name*: ptr Const[cchar]
  long_name*: ptr Const[cchar]
  extensions*: ptr Const[cchar]
  flags*: cint
  priv_class*: ptr Const[AVClass]

type AVCodecTag* {.importc: "struct AVCodecTag".} = object

type AVOutputFormat* {.importc: "struct AVOutputFormat".} = object
  name*: ptr Const[cchar]
  long_name*: ptr Const[cchar]
  extensions*: ptr Const[cchar]
  audio_codec*: AVCodecID
  video_codec*: AVCodecID
  subtitle_codec*: AVCodecID
  flags*: cint
  codec_tag*: ptr Const[ptr Const[AVCodecTag]]
  priv_class*: ptr Const[AVClass]

let AVFMT_NOFILE*: cint
let AVFMT_NEEDNUMBER*: cint
let AVFMT_EXPERIMENTAL*: cint
let AVFMT_SHOW_IDS*: cint
let AVFMT_GLOBALHEADER*: cint
let AVFMT_NOTIMESTAMPS*: cint
let AVFMT_GENERIC_INDEX*: cint
let AVFMT_TS_DISCONT*: cint
let AVFMT_VARIABLE_FPS*: cint
let AVFMT_NODIMENSIONS*: cint
let AVFMT_NOSTREAMS*: cint
let AVFMT_NOBINSEARCH*: cint
let AVFMT_NOGENSEARCH*: cint
let AVFMT_NO_BYTE_SEEK*: cint
let AVFMT_TS_NONSTRICT*: cint
let AVFMT_TS_NEGATIVE*: cint
let AVFMT_SEEK_TO_PTS*: cint

let AVFMT_FLAG_GENPTS*: cint
let AVFMT_FLAG_IGNIDX*: cint
let AVFMT_FLAG_NONBLOCK*: cint
let AVFMT_FLAG_IGNDTS*: cint
let AVFMT_FLAG_NOFILLIN*: cint
let AVFMT_FLAG_NOPARSE*: cint
let AVFMT_FLAG_NOBUFFER*: cint
let AVFMT_FLAG_CUSTOM_IO*: cint
let AVFMT_FLAG_DISCARD_CORRUPT*: cint
let AVFMT_FLAG_FLUSH_PACKETS*: cint
let AVFMT_FLAG_BITEXACT*: cint
let AVFMT_FLAG_SORT_DTS*: cint
let AVFMT_FLAG_FAST_SEEK*: cint
let AVFMT_FLAG_AUTO_BSF*: cint

type AVDurationEstimationMethod* {.importc: "enum AVDurationEstimationMethod".} = enum
  AVFMT_DURATION_FROM_PTS
  AVFMT_DURATION_FROM_STREAM
  AVFMT_DURATION_FROM_BITRATE

proc av_find_best_stream*(ic: ptr AVFormatContext, `type`: AVMediaType, wanted_stream_nb, related_stream: cint, decoder_ret: ptr ptr Const[AVCodec], flags: cint): cint
proc av_find_input_format*(name: ptr Const[cchar]): ptr Const[AVInputFormat]

type AVFormatContext* {.importc: "struct AVFormatContext".} = object
  av_class*: ptr Const[AVClass]
  nb_streams*: cuint
  streams*: ptr ptr AVStream
  nb_programs*: cuint
  programs*: ptr ptr AVProgram
  nb_chapters*: cuint
  chapters*: ptr ptr AVChapter
  iformat*: ptr Const[AVInputFormat]
  oformat*: ptr Const[AVOutputFormat]
  pb*: ptr AVIOContext
  url*: ptr cchar
  interrupt_callback*: AVIOInterruptCB
  metadata*: ptr AVDictionary
  start_time*: int64
  start_time_realtime*: int64
  duration*: int64
  bit_rate*: int64
  flags*: cint
  audio_codec_id*: AVCodecID
  video_codec_id*: AVCodecID
  opaque*: pointer
  probe_score*: cint
  duration_estimation_method*: AVDurationEstimationMethod
  io_open*: proc (s: ptr AVFormatContext, pb: ptr ptr AVIOContext, url: ptr Const[cchar], flags: cint, options: ptr ptr AVDictionary): cint {.cdecl, raises: [].}
  io_close2*: proc (s: ptr AVFormatContext, pb: ptr AVIOContext): cint {.cdecl, raises: [].}

proc avformat_alloc_context*(): ptr AVFormatContext
proc avformat_open_input*(ctx: ptr ptr AVFormatContext, filename: ptr Const[cchar], format: ptr Const[AVInputFormat], options: ptr ptr AVDictionary): cint
proc avformat_close_input*(ctx: ptr ptr AVFormatContext)
proc avformat_write_header*(ctx: ptr AVFormatContext, options: ptr ptr AVDictionary): cint
proc av_write_trailer*(ctx: ptr AVFormatContext): cint
proc av_interleaved_write_frame*(ctx: ptr AVFormatContext, pkt: ptr AVPacket): cint
proc av_write_frame*(ctx: ptr AVFormatContext, pkt: ptr AVPacket): cint
proc avio_open*(s: ptr ptr AVIOContext, url: ptr Const[cchar], flags: cint): cint
proc avio_open2*(s: ptr ptr AVIOContext, url: ptr Const[cchar], flags: cint, int_cb: ptr Const[AVIOInterruptCB], options: ptr ptr AVDictionary): cint
proc avio_size*(s: ptr AVIOContext): int64
proc av_guess_format*(short_name, filename, mime_type: ptr Const[cchar]): ptr Const[AVOutputFormat]
proc avformat_query_codec*(ofmt: ptr Const[AVOutputFormat], codec_id: AVCodecID, std_compliance: cint): cint
proc av_codec_get_id*(tags: ptr Const[ptr Const[AVCodecTag]], tag: cuint): AVCodecID
proc av_codec_get_tag2*(tags: ptr Const[ptr Const[AVCodecTag]], id: AVCodecID, tag: var cuint): cint
proc avio_flush*(s: ptr AVIOContext)
proc avio_close*(s: ptr AVIOContext): cint
proc avio_closep*(s: ptr ptr AVIOContext): cint
proc avformat_find_stream_info*(ctx: ptr AVFormatContext, options: ptr ptr AVDictionary): cint
proc avformat_new_stream*(ctx: ptr AVFormatContext, c: ptr Const[AVCodec]): ptr AVStream
proc avformat_alloc_output_context2*(ctx: ptr ptr AVFormatContext, oformat: ptr Const[AVOutputFormat], format_name, filename: ptr Const[cchar]): cint
proc avformat_free_context*(ctx: ptr AVFormatContext)
proc av_dump_format*(ctx: ptr AVFormatContext, index: cint, url: ptr Const[cchar], is_output: cint)
proc av_read_frame*(ctx: ptr AVFormatContext, packet: ptr AVPacket): cint
proc av_seek_frame*(ctx: ptr AVFormatContext, stream_index: cint, timestamp: int64, flags: cint): cint
proc avformat_seek_file*(ctx: ptr AVFormatContext, stream_index: cint, min_ts, ts, max_ts: int64, flags: cint): cint
proc av_guess_frame_rate*(ctx: ptr AVFormatContext, stream: ptr AVStream, frame: ptr AVFrame): AVRational
proc av_guess_sample_aspect_ratio*(ctx: ptr AVFormatContext, stream: ptr AVStream, frame: ptr AVFrame): AVRational
proc av_demuxer_iterate*(opaque: ptr pointer): ptr Const[AVInputFormat]
proc av_muxer_iterate*(opaque: ptr pointer): ptr Const[AVOutputFormat]

type AVIndexEntry* {.importc: "struct AVIndexEntry".} = object
  pos*: int64
  timestamp*: int64
  flags*: cint
  size*: cint
  min_distance*: cint

let AVINDEX_KEYFRAME*: cint
let AVINDEX_DISCARD_FRAME*: cint

proc avformat_index_get_entry*(st: ptr AVStream, idx: cint): ptr Const[AVIndexEntry]
proc avformat_index_get_entries_count*(st: ptr Const[AVStream]): cint
proc av_index_search_timestamp*(st: ptr AVStream, timestamp: int64, flags: cint): cint

{.pop.}

# AVFMT_FIXED_FRAMESIZE is new in FFmpeg 9. Define it for FFmpeg 8, which
# never sets the flag, so the same source builds against both.
{.push importc, nogil, verbatim: """
    #include <libavformat/avformat.h>
    #ifndef AVFMT_FIXED_FRAMESIZE
    #define AVFMT_FIXED_FRAMESIZE 0x80000
    #endif
""".}

let AVFMT_FIXED_FRAMESIZE*: cint

{.pop.}

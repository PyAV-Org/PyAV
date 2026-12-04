from libc.stdint cimport int64_t, uint64_t


cdef extern from "libavformat/avformat.h" nogil:
    cdef unsigned int avformat_version()
    cdef const char* avformat_configuration()
    cdef const char* avformat_license()

    cdef int AV_TIME_BASE
    cdef int AVSEEK_FLAG_BACKWARD
    cdef int AVSEEK_FLAG_BYTE
    cdef int AVSEEK_FLAG_ANY
    cdef int AVSEEK_FLAG_FRAME
    cdef int AVIO_FLAG_WRITE

    cdef enum AVMediaType:
        AVMEDIA_TYPE_VIDEO
        AVMEDIA_TYPE_AUDIO
        AVMEDIA_TYPE_DATA
        AVMEDIA_TYPE_SUBTITLE
        AVMEDIA_TYPE_ATTACHMENT

    cdef struct AVStream:
        int index
        int id
        int disposition
        AVDiscard discard
        AVCodecParameters *codecpar
        AVRational time_base
        int64_t start_time
        int64_t duration
        int64_t nb_frames
        AVDictionary *metadata
        AVRational avg_frame_rate
        AVRational r_frame_rate
        AVRational sample_aspect_ratio

    cdef struct AVProgram:
        int id
        AVDiscard discard
        unsigned int *stream_index
        unsigned int nb_stream_indexes
        AVDictionary *metadata
        int program_num
        int pmt_pid
        int pcr_pid

    cdef struct AVChapter:
        int64_t id
        int64_t start
        int64_t end
        AVRational time_base
        AVDictionary *metadata

    # http://ffmpeg.org/doxygen/trunk/structAVIOContext.html
    cdef struct AVIOContext:
        unsigned char* buffer
        int buffer_size
        int write_flag
        int seekable
        int max_packet_size
        void *opaque

    # http://ffmpeg.org/doxygen/trunk/structAVIOInterruptCB.html
    cdef struct AVIOInterruptCB:
        int (*callback)(void*)
        void *opaque

    cdef int AVIO_SEEKABLE_NORMAL
    cdef int AVSEEK_SIZE

    cdef AVIOContext* avio_alloc_context(
        unsigned char *buffer,
        int buffer_size,
        int write_flag,
        void *opaque,
        int(*read_packet)(void *opaque, uint8_t *buf, int buf_size),
        int(*write_packet)(void *opaque, const uint8_t *buf, int buf_size),
        int64_t(*seek)(void *opaque, int64_t offset, int whence)
    )

    # https://ffmpeg.org/doxygen/trunk/structAVInputFormat.html
    cdef struct AVInputFormat:
        const char *name
        const char *long_name
        const char *extensions
        int flags
        const AVClass *priv_class

    # https://ffmpeg.org/doxygen/trunk/structAVOutputFormat.html
    cdef struct AVOutputFormat:
        const char *name
        const char *long_name
        const char *extensions
        AVCodecID audio_codec
        AVCodecID video_codec
        AVCodecID subtitle_codec
        int flags
        const AVClass *priv_class

    # AVInputFormat.flags and AVOutputFormat.flags
    cdef enum:
        AVFMT_NOFILE
        AVFMT_NEEDNUMBER
        AVFMT_EXPERIMENTAL
        AVFMT_SHOW_IDS
        AVFMT_GLOBALHEADER
        AVFMT_NOTIMESTAMPS
        AVFMT_GENERIC_INDEX
        AVFMT_TS_DISCONT
        AVFMT_VARIABLE_FPS
        AVFMT_NODIMENSIONS
        AVFMT_NOSTREAMS
        AVFMT_NOBINSEARCH
        AVFMT_NOGENSEARCH
        AVFMT_NO_BYTE_SEEK
        AVFMT_TS_NONSTRICT
        AVFMT_TS_NEGATIVE
        AVFMT_SEEK_TO_PTS

    # AVFormatContext.flags
    cdef enum:
        AVFMT_FLAG_GENPTS
        AVFMT_FLAG_IGNIDX
        AVFMT_FLAG_NONBLOCK
        AVFMT_FLAG_IGNDTS
        AVFMT_FLAG_NOFILLIN
        AVFMT_FLAG_NOPARSE
        AVFMT_FLAG_NOBUFFER
        AVFMT_FLAG_CUSTOM_IO
        AVFMT_FLAG_DISCARD_CORRUPT
        AVFMT_FLAG_FLUSH_PACKETS
        AVFMT_FLAG_BITEXACT
        AVFMT_FLAG_SORT_DTS
        AVFMT_FLAG_FAST_SEEK
        AVFMT_FLAG_AUTO_BSF

    cdef enum AVDurationEstimationMethod:
        AVFMT_DURATION_FROM_PTS
        AVFMT_DURATION_FROM_STREAM
        AVFMT_DURATION_FROM_BITRATE

    cdef int av_find_best_stream(
        AVFormatContext *ic,
        AVMediaType type,
        int wanted_stream_nb,
        int related_stream,
        const AVCodec **decoder_ret,
        int flags
    ) 

    cdef const AVInputFormat* av_find_input_format(const char *name)

    # http://ffmpeg.org/doxygen/trunk/structAVFormatContext.html
    cdef struct AVFormatContext:
        const AVClass *av_class
        unsigned int nb_streams
        AVStream **streams
        unsigned int nb_programs
        AVProgram **programs
        unsigned int nb_chapters
        AVChapter **chapters
        const AVInputFormat *iformat
        const AVOutputFormat *oformat
        AVIOContext *pb
        char *url
        AVIOInterruptCB interrupt_callback
        AVDictionary *metadata
        int64_t start_time
        int64_t start_time_realtime
        int64_t duration
        int64_t bit_rate
        int flags
        AVCodecID audio_codec_id
        AVCodecID video_codec_id
        void *opaque
        int probe_score
        AVDurationEstimationMethod duration_estimation_method
        int (*io_open)(
            AVFormatContext *s,
            AVIOContext **pb,
            const char *url,
            int flags,
            AVDictionary **options
        )
        int (*io_close2)(AVFormatContext *s, AVIOContext *pb)

    cdef AVFormatContext* avformat_alloc_context()
    cdef int avformat_open_input(
        AVFormatContext **ctx,
        const char *filename,
        const AVInputFormat *format,
        AVDictionary **options
    )

    cdef void avformat_close_input(AVFormatContext **ctx)
    cdef int avformat_write_header(AVFormatContext *ctx, AVDictionary **options)
    cdef int av_write_trailer(AVFormatContext *ctx)
    cdef int av_interleaved_write_frame(AVFormatContext *ctx, AVPacket *pkt)
    cdef int av_write_frame(AVFormatContext *ctx, AVPacket *pkt)
    cdef int avio_open(AVIOContext **s, const char *url, int flags)
    cdef int avio_open2(
        AVIOContext **s, const char *url, int flags,
        const AVIOInterruptCB *int_cb, AVDictionary **options
    )
    cdef int64_t avio_size(AVIOContext *s)
    cdef const AVOutputFormat* av_guess_format(
        const char *short_name, const char *filename, const char *mime_type
    )
    cdef int avformat_query_codec(
        const AVOutputFormat *ofmt, AVCodecID codec_id, int std_compliance
    )
    cdef void avio_flush(AVIOContext *s)
    cdef int avio_close(AVIOContext *s)
    cdef int avio_closep(AVIOContext **s)
    cdef int avformat_find_stream_info(AVFormatContext *ctx, AVDictionary **options)
    cdef AVStream* avformat_new_stream(AVFormatContext *ctx, const AVCodec *c)
    cdef int avformat_alloc_output_context2(
        AVFormatContext **ctx,
        const AVOutputFormat *oformat,
        const char *format_name,
        const char *filename
    )
    cdef void avformat_free_context(AVFormatContext *ctx)
    cdef void av_dump_format(AVFormatContext *ctx, int index, const char *url, int is_output)
    cdef int av_read_frame(AVFormatContext *ctx, AVPacket *packet)
    cdef int av_seek_frame(
        AVFormatContext *ctx, int stream_index, int64_t timestamp, int flags
    )
    cdef int avformat_seek_file(
        AVFormatContext *ctx,
        int stream_index,
        int64_t min_ts,
        int64_t ts,
        int64_t max_ts,
        int flags
    )
    cdef AVRational av_guess_frame_rate(
        AVFormatContext *ctx, AVStream *stream, AVFrame *frame
    )
    cdef AVRational av_guess_sample_aspect_ratio(
        AVFormatContext *ctx, AVStream *stream, AVFrame *frame
    )
    cdef const AVInputFormat* av_demuxer_iterate(void **opaque)
    cdef const AVOutputFormat* av_muxer_iterate(void **opaque)

    cdef struct AVIndexEntry:
        int64_t pos
        int64_t timestamp
        int flags
        int size
        int min_distance

    cdef enum:
        AVINDEX_KEYFRAME
        AVINDEX_DISCARD_FRAME

    cdef const AVIndexEntry *avformat_index_get_entry(AVStream *st, int idx)
    cdef int avformat_index_get_entries_count(const AVStream *st)
    cdef int av_index_search_timestamp(AVStream *st, int64_t timestamp, int flags)

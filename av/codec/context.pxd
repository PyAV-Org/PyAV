cimport libav as lib
from libc.stdint cimport int64_t, uint8_t

from av.buffer cimport ByteSource
from av.codec.codec cimport Codec
from av.codec.hwaccel cimport HWAccel
from av.frame cimport Frame
from av.packet cimport Packet


cdef class CodecContext:
    cdef lib.AVCodecContext *ptr
    cdef lib.AVCodecParserContext *parser
    cdef public dict options
    cdef object _shared_options
    cdef HWAccel hwaccel_ctx
    cdef Frame _next_frame
    cdef bytes _stats_in

    cdef uint8_t _ctxflags

    cdef void _init(self, lib.AVCodecContext *ptr, const lib.AVCodec *codec, HWAccel hwaccel)
    cdef void _assert_not_open(self, name)

    cpdef open(self, bint strict=?)
    cpdef encode(self, Frame frame=?)
    cpdef decode(self, Packet packet=?)
    cdef _decode(self, Packet packet)
    cpdef flush_buffers(self)
    cdef _prepare_and_time_rebase_frames_for_encode(self, Frame frame)
    cdef void _setup_encode_hwframes(self)
    cdef list[Frame | None] _prepare_frames_for_encode(self, Frame frame)
    cdef void _setup_encoded_packet(self, Packet)
    cdef void _setup_decoded_frame(self, Frame, Packet)

    cdef _recv_packet(self)
    cdef _recv_frame(self)
    cdef _transfer_hwframe(self, Frame frame)
    cdef Frame _alloc_next_frame(self)

cdef CodecContext wrap_codec_context(lib.AVCodecContext*, const lib.AVCodec*, HWAccel hwaccel)

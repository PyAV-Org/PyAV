cimport libav as lib

from av.codec.context cimport CodecContext
from av.video.format cimport VideoFormat
from av.video.frame cimport VideoFrame
from av.video.reformatter cimport VideoReformatter


cdef struct AVCodecPrivateData:
    lib.AVPixelFormat hardware_pix_fmt
    bint allow_software_fallback


cdef class VideoCodecContext(CodecContext):
    cdef AVCodecPrivateData _private_data
    cdef readonly VideoReformatter reformatter
    cdef VideoFrame next_frame
    cdef VideoFrame _encode_upload_frame(self, VideoFrame vframe)

cimport libav as lib
from libc.stdbool cimport bool as c_bool
from libc.stdint cimport uint8_t, uintptr_t

from av.frame cimport Frame
from av.video.format cimport VideoFormat
from av.video.reformatter cimport VideoReformatter


cdef class _CachedFrames:
    cdef lib.AVBufferRef *ptr


cdef class CudaContext:
    cdef readonly int device_id
    cdef readonly c_bool primary_ctx
    cdef readonly c_bool current_ctx
    cdef readonly uintptr_t cuda_stream
    cdef lib.AVBufferRef* _device_ref
    cdef dict _frames_cache
    cdef lib.AVBufferRef* _get_device_ref(self)
    cdef public lib.AVBufferRef* get_frames_ctx(
        self, lib.AVPixelFormat sw_fmt, int width, int height
    )

cdef class VideoFrame(Frame):
    cdef CudaContext _cuda_ctx
    cdef readonly VideoFormat format
    cdef readonly int _device_id
    cdef void _init(self, lib.AVPixelFormat format, unsigned int width, unsigned int height, int align=*)
    cdef void _init_user_attributes(self)

cdef VideoFrame alloc_video_frame()

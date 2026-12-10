cimport libav as lib
from libc.stdbool cimport bool as c_bool
from libc.stdint cimport int64_t, uint8_t


cdef int pyio_read(void *opaque, uint8_t *buf, int buf_size) noexcept nogil
cdef int pyio_write(void *opaque, const uint8_t *buf, int buf_size) noexcept nogil
cdef int64_t pyio_seek(void *opaque, int64_t offset, int whence) noexcept nogil
cdef int pyio_close_gil(lib.AVIOContext *pb)
cdef int pyio_close_custom_gil(lib.AVIOContext *pb)
cdef void hold_for_ffmpeg(PyIOFile file)
cdef PyIOFile held_pyio(lib.AVIOContext *pb)
cdef int close_held(PyIOFile file, lib.AVIOContext *pb) noexcept

cdef class PyIOFile:
    cdef readonly object file
    cdef object fread
    cdef object fwrite
    cdef object fseek
    cdef object ftell
    cdef object fclose

    cdef lib.AVIOContext *iocontext
    cdef unsigned char *buffer
    cdef int64_t pos
    cdef c_bool pos_is_valid
    cdef c_bool held_by_ffmpeg

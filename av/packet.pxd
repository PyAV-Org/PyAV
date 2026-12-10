from cython.cimports.libc.stdint import uint8_t

cimport libav as lib
from libc.stdbool cimport bool as c_bool

from av.buffer cimport Buffer, ByteSource
from av.stream cimport Stream


cdef class PacketSideData(Buffer):
    cdef uint8_t *data
    cdef size_t size
    cdef lib.AVPacketSideDataType dtype

    cdef size_t _buffer_size(self)
    cdef void* _buffer_ptr(self)
    cdef bint _buffer_writable(self)

cdef class Packet(Buffer):
    cdef lib.AVPacket* ptr
    cdef Stream _stream
    cdef c_bool _readonly
    cdef c_bool _unpadded
    cdef int _ref_padded(self, lib.AVPacket *dst)
    cdef lib.AVPacket* _padded_copy(self) except *
    cdef void _rebase_time(self, lib.AVRational)
    cdef size_t _buffer_size(self)
    cdef void* _buffer_ptr(self)
    cdef bint _buffer_writable(self)

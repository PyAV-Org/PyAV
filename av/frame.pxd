cimport libav as lib

from av.packet cimport Packet


cdef class Frame:
    cdef lib.AVFrame *ptr
    cdef lib.AVRational _time_base
    cdef bint _readonly
    cdef int _exports
    cdef void _rebase_time(self, lib.AVRational)
    cdef void _copy_internal_attributes(self, Frame source, bint data_layout=?)
    cdef void _init_user_attributes(self)

cimport libav as lib


cdef str value_to_str(object value)


cdef class Dictionary:
    cdef lib.AVDictionary *ptr
    cpdef Dictionary copy(self)

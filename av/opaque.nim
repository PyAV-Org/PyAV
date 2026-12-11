import libav as lib
from libc/string import memcpy

var opaque_container*: OpaqueContainer
# type:ignore
proc key_free(opaque: pointer; data: ptr uint8) {.cdecl, raises: [], nogil.} =
  let name = cast[ptr cchar](data)
  acquireGil:
    # A dict's pop with a default, on an integer key, does not fail.
    {.cast(raises: []).}:
      discard opaque_container.pop(name)
  lib.av_free(data)

type OpaqueContainer* {.final.} = ref object of RootObj
  objects: PyDict
  nextKey: uint64

proc `=cinit`(self: OpaqueContainer) =
  self.objects = {:}
  self.nextKey = 0

proc add*(self: OpaqueContainer; v: PyObject): ptr lib.AVBufferRef =
  # A fresh key per buffer. Keying on id(v) instead would give the same key
  # to one object held by two frames, and freeing either would drop the
  # entry out from under the other. Threads (without a GIL) each take their
  # own key.
  var key: uint64
  with cython.critical_section(self):
    key = self.nextKey
    self.nextKey += 1
  let data = cast[ptr uint8](lib.av_malloc(csize_t(sizeof(uint64))))
  if data == nil:
    raise MemoryError("Failed to allocate memory for key")

  memcpy(data, addr key, csize_t(sizeof(uint64)))
  # Create the buffer with our free callback
  result = lib.av_buffer_create(data, csize_t(sizeof(uint64)), key_free, nil, 0)
  if result == nil:
    # av_buffer_create() leaves the data to us when it fails.
    lib.av_free(data)
    raise MemoryError("Failed to create AVBufferRef")

  # Register only once key_free() is in place to unregister it again.
  self.objects[key] = v

proc get*(self: OpaqueContainer; name: ptr cchar): PyObject =
  self.objects.get(cast[ptr uint64](name)[0])

proc pop(self: OpaqueContainer; name: ptr cchar): PyObject =
  self.objects.pop(cast[ptr uint64](name)[0], nil)

opaque_container = OpaqueContainer()

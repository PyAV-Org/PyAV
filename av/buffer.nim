from cpython/buffer import Py_buffer, PyBUF_SIMPLE, PyBuffer_Release, PyObject_CheckBuffer, PyObject_GetBuffer
from cpython import PyBUF_WRITABLE, PyBuffer_FillInfo
from cpython/unicode import PyUnicode_AsUTF8AndSize
from libc/string import memcpy
export Py_buffer

type ByteSource* {.final.} = ref object of RootObj
  owner: PyObject
  has_view*: bool
  view*: Py_buffer
  raw* {.exportc: "ptr".}: ptr cuchar
  length*: csize_t

proc `=cinit`(self: ByteSource, owner: PyObject) =
  self.owner = owner
  var size: Py_ssize_t
  # Only immutable objects may be referenced without a buffer export; a
  # bytearray could be resized, freeing the memory self.ptr points to.
  if isinstance(owner, PyStr):
    # The str owns this UTF-8 buffer. len() would count characters, not
    # encoded bytes.
    self.raw = cast[ptr cuchar](PyUnicode_AsUTF8AndSize(owner, addr size))
    self.length = csize_t(size)
    return
  if owner of PyBytes:
    self.raw = owner
    self.length = csize_t(len(owner))
    return
  if PyObject_CheckBuffer(owner):
    # Can very likely use PyBUF_ND instead of PyBUF_SIMPLE
    let res = PyObject_GetBuffer(owner, addr self.view, PyBUF_SIMPLE)
    if res == 0:
      self.has_view = true
      self.raw = cast[ptr cuchar](self.view.buf)
      self.length = csize_t(self.view.len)
      return
  raise TypeError("expected bytes, bytearray or memoryview")

proc `=destroy`(self: ByteSource) =
  if self.has_view:
    PyBuffer_Release(addr self.view)

proc bytesource*(obj: PyObject, allow_none: bool = false): OrNone[ByteSource] =
  if allow_none and obj == nil: nil
  elif obj of ByteSource: obj
  else: ByteSource(obj)

type Buffer* = ref object of RootObj
  ## A base class for PyAV objects which support the buffer protocol, such
  ## as :class:`.Packet` and :class:`.Plane`.

method bufSize(self: Buffer): csize_t = 0

method bufPtr(self: Buffer): pointer {.raises: [].} = nil

method bufWriteable(self: Buffer): bool {.raises: [].} = true

method bufExported(self: Buffer, delta: cint) {.raises: [].} =
  ## A buffer view of it was made (+1) or released (-1).
  discard

proc `=getbuffer`(self: Buffer, view: ptr Py_buffer, flags: cint) =
  if (flags and PyBUF_WRITABLE) != 0 and not self.bufWriteable():
    raise ValueError("buffer is not writable")

  PyBuffer_FillInfo(view, self, self.bufPtr(), Py_ssize_t(self.bufSize()), not self.bufWriteable(), flags)
  self.bufExported(1)

proc `=releasebuffer`(self: Buffer, view: ptr Py_buffer) =
  self.bufExported(-1)

proc `=reduce`(self: Buffer): PyTuple =
  # A Buffer has no state of its own; what its subclasses wrap can't be pickled.
  if builtins.type(self) isnot Buffer:
    raise TypeError(&"cannot pickle '{builtins.type(self).`=name`}' object")
  (Buffer, ())

proc buffer_size(self: Buffer): csize_t {.def, property.} =
  ## The size of the buffer, in bytes.
  self.bufSize()

proc buffer_ptr(self: Buffer): csize_t {.def, property.} =
  ## The memory address of the buffer.
  cast[csize_t](self.bufPtr())

proc update(self: Buffer, input: PyObject) {.def.} =
  ## Replace the data in this object with the given buffer.
  ##
  ## Accepts anything that supports the `buffer protocol <https://docs.python.org/3/c-api/buffer.html>`_,
  ## e.g. bytes, NumPy arrays, other :class:`Buffer` objects, etc..
  if not self.bufWriteable():
    raise ValueError("buffer is not writable")

  let source: ByteSource = bytesource(input)
  var size: csize_t = self.bufSize()
  if source.length != size:
    raise ValueError(&"got {source.length} bytes; need {size} bytes")

  memcpy(self.bufPtr(), source.raw, size)

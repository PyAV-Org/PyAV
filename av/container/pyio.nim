import libav as lib
from av/error import stash_exception
from cpython/`ref` import Py_DECREF, Py_INCREF
from libc/string import memcpy

# type: ignore
type Buf = ptr uint8
type BufC = ptr Const[uint8]
let seek_func_t = cython.typedef("int64_t (*seek_func_t)(void *opaque, int64_t offset, int whence) noexcept nogil")
type PyIOFile* {.final.} = ref object of RootObj
  file* {.readonly.}: PyObject
  fread: PyObject
  fwrite: PyObject
  fseek: PyObject
  ftell: PyObject
  fclose: PyObject
  iocontext*: ptr lib.AVIOContext
  buffer: ptr cuchar
  pos: int64
  pos_is_valid: bool
  heldByFFmpeg: bool   ## made by io_open: see `holdForFFmpeg`

proc `=cinit`(self: PyIOFile; file, buffer_size: auto; writeable: auto = nil) =
  var writeable = writeable
  self.file = file
  var seekFunc: seek_func_t = nil
  let readable = getattr(self.file, "readable", nil)
  let writable = getattr(self.file, "writable", nil)
  let seekable = getattr(self.file, "seekable", nil)
  self.fread = getattr(self.file, "read", nil)
  self.fwrite = getattr(self.file, "write", nil)
  self.fseek = getattr(self.file, "seek", nil)
  self.ftell = getattr(self.file, "tell", nil)
  self.fclose = getattr(self.file, "close", nil)
  # To be seekable, the file object must have `seek` and `tell` methods.
  # If it also has a `seekable` method, it must return True.
  if self.fseek != nil and self.ftell != nil and (seekable == nil or seekable()):
    seekFunc = pyio_seek
  if writeable == nil:
    writeable = self.fwrite != nil
  if writeable:
    if self.fwrite == nil or writable != nil and not writable():
      raise ValueError("File object has no write() method, or writable() returned False.")
  else:
    if self.fread == nil or readable != nil and not readable():
      raise ValueError("File object has no read() method, or readable() returned False.")

  self.pos = 0
  self.pos_is_valid = true
  # This is effectively the maximum size of reads.
  self.buffer = cast[ptr cuchar](lib.av_malloc(buffer_size))
  self.iocontext = lib.avio_alloc_context(self.buffer, buffer_size, writeable, cast[pointer](self), pyio_read, pyio_write, seekFunc)
  # User data.
  if seekFunc != nil:
    self.iocontext.seekable = lib.AVIO_SEEKABLE_NORMAL
  self.iocontext.max_packet_size = buffer_size

proc `=destroy`(self: PyIOFile) =
  releaseGil:
    # FFmpeg will not release custom input, so it's up to us to free it.
    # Do not touch our original buffer as it may have been freed and replaced.
    if self.iocontext != nil:
      lib.av_freep(addr self.iocontext.buffer)
      lib.av_freep(addr self.iocontext)
    else:
      # We likely errored badly if we got here, and so we are still responsible.
      lib.av_freep(addr self.buffer)

proc pyio_read*(opaque: pointer; buf: ptr uint8; buf_size: cint): cint {.nogil, raises: [].} =
  acquireGil:
    return pyio_read_gil(opaque, buf, buf_size)

proc pyio_read_gil(opaque: pointer; buf: Buf; buf_size: cint): cint {.raises: [].} =
  var self: PyIOFile
  var res: PyBytes
  try:
    self = cast[PyIOFile](opaque)
    res = self.fread(buf_size)
    if len(res) > buf_size:
      raise ValueError(&"read({buf_size}) returned {len(res)} bytes; expected at most {buf_size}")

    memcpy(buf, cast[pointer](cast[ptr cchar](res)), len(res))
    self.pos += len(res)
    if not res:
      return lib.AVERROR_EOF
    return cast[cint](len(res))
  except Exception:
    return stash_exception()

proc pyio_write*(opaque: pointer; buf: ptr Const[uint8]; buf_size: cint): cint {.nogil, raises: [].} =
  acquireGil:
    return pyio_write_gil(opaque, buf, buf_size)

proc pyio_write_gil(opaque: pointer; buf: BufC; buf_size: cint): cint {.raises: [].} =
  var self: PyIOFile
  var bytes_to_write: PyBytes
  var bytesWritten: cint = 0
  try:
    self = cast[PyIOFile](opaque)
    bytes_to_write = buf[0..<buf_size]
    # FFmpeg does not retry a short write, so a raw file that takes part of
    # the buffer (a socket, pipe, ...) must be called until it takes it all.
    while bytesWritten < buf_size:
      let ret_value = self.fwrite((if bytesWritten == 0: bytes_to_write else: bytes_to_write[bytesWritten..^1]))
      if not (ret_value of PyInt):
        # File-likes that don't report a count are assumed to write it all.
        bytesWritten = buf_size
        break
      if ret_value <= 0:
        raise OSError("write() accepted no bytes")

      bytesWritten += builtins.min(ret_value, buf_size - bytesWritten)
    self.pos += bytesWritten
    return bytesWritten
  except Exception:
    return stash_exception()

proc pyio_seek*(opaque: pointer; offset: int64; whence: cint): int64 {.nogil, raises: [].} =
  # Seek takes the standard flags, but also a ad-hoc one which means that the library
  # wants to know how large the file is. We are generally allowed to ignore this.
  if whence == lib.AVSEEK_SIZE:
    return -1
  acquireGil:
    return pyio_seek_gil(opaque, offset, whence)

proc pyio_seek_gil(opaque: pointer; offset: int64; whence: cint): int64 {.raises: [].} =
  var self: PyIOFile
  try:
    self = cast[PyIOFile](opaque)
    var res = self.fseek(offset, whence)
    # Track the position for the user.
    if whence == 0:
      self.pos = offset
    elif whence == 1:
      self.pos += offset
    else:
      self.pos_is_valid = false
    if res == nil:
      if self.pos_is_valid:
        res = self.pos
      else:
        res = self.ftell()
    return res
  except Exception:
    return stash_exception()

proc pyio_close_gil*(pb: ptr lib.AVIOContext): cint {.raises: [].} =
  try:
    return lib.avio_close(pb)
  except Exception:
    return stash_exception()

proc pyio_close_custom_gil*(pb: ptr lib.AVIOContext): cint {.raises: [].} =
  var self: PyIOFile
  try:
    self = cast[PyIOFile](pb.opaque)
    # Flush bytes in the AVIOContext buffers to the custom I/O
    lib.avio_flush(pb)
    if self.fclose != nil:
      self.fclose()
    return 0
  except Exception:
    return stash_exception()

proc holdForFFmpeg*(self: PyIOFile) =
  ## For a file io_open made: FFmpeg holds a reference to it (and so to its
  ## AVIOContext) until io_close (`closeHeld`). The GC can't see that
  ## reference, so it neither frees nor clears the file while FFmpeg may
  ## still use it, even when the container's `open_files` is collected.
  self.heldByFFmpeg = true
  Py_INCREF(self)

proc heldPyIO*(pb: ptr lib.AVIOContext): PyIOFile =
  ## The file io_open made `pb` for, or nil (a context FFmpeg made). This
  ## doesn't depend on `open_files`, which the GC may have emptied.
  if pb != nil and pb.read_packet == pyio_read:
    let file = cast[PyIOFile](pb.opaque)
    if file.heldByFFmpeg: return file
  nil

proc closeHeld*(file: PyIOFile; pb: ptr lib.AVIOContext): cint {.raises: [].} =
  ## Closes a file io_open made and drops FFmpeg's reference to it, which
  ## may free it, and `pb` with it.
  result = pyio_close_custom_gil(pb)
  file.heldByFFmpeg = false
  Py_DECREF(file)

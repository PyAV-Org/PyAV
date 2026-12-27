import libav as lib
from av/error import stash_exception
from libc/stdio import SEEK_CUR, SEEK_SET
from libc/string import memcpy
from cpython/buffer import PyBUF_WRITE
from cpython/memoryview import PyMemoryView_FromMemory

# type: ignore
type Buf = ptr uint8
type BufC = ptr Const[uint8]
let seek_func_t = cython.typedef("int64_t (*seek_func_t)(void *opaque, int64_t offset, int whence) noexcept nogil")
# noGcClear: a held file's AVIOContext must outlive the container's
# context, so the GC can't clear `heldNext` out from under it.
type PyIOFile* {.final, noGcClear.} = ref object of RootObj
  file* {.readonly.}: PyObject
  fread: PyObject
  freadinto: PyObject   ## used in place of fread when it is safe to: see readintoOf
  fwrite: PyObject
  fseek: PyObject
  ftell: PyObject
  fclose: PyObject
  iocontext*: ptr lib.AVIOContext
  buffer: ptr cuchar
  pos: int64
  pos_is_valid: bool
  heldByFFmpeg*: bool   ## made by io_open, and not yet closed
  heldNext*: OrNone[PyIOFile]
    ## The next file io_open made for the same container: see
    ## `Container.heldFiles`.

proc readintoOf(file: PyObject): PyObject =
  # A file's readinto() reads into our buffer without the copy read() makes.
  # Only use it when it reads what read() would: not when a class overrides
  # read() (to decrypt, say) but inherits readinto() from one that doesn't.
  for cls in builtins.type(file).`=mro`:
    if "readinto" in cls.`=dict`:
      return getattr(file, "readinto", nil)
    if "read" in cls.`=dict`:
      return nil
  nil

proc `=cinit`(self: PyIOFile, file, buffer_size: PyObject, writeable: PyObject = nil) =
  var writeable = writeable
  self.file = file
  var seekFunc: seek_func_t = nil
  let readable = getattr(self.file, "readable", nil)
  let writable = getattr(self.file, "writable", nil)
  let seekable = getattr(self.file, "seekable", nil)
  self.fread = getattr(self.file, "read", nil)
  if self.fread != nil:
    self.freadinto = readintoOf(self.file)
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
  if self.buffer == nil:
    raise MemoryError("Could not allocate the I/O buffer")
  self.iocontext = lib.avio_alloc_context(self.buffer, buffer_size, writeable, cast[pointer](self), pyio_read, pyio_write, seekFunc)
  if self.iocontext == nil:
    raise MemoryError("Could not allocate the I/O context")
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

proc pyio_read*(opaque: pointer, buf: ptr uint8, buf_size: cint): cint {.cdecl, nogil, raises: [].} =
  acquireGil:
    return pyio_read_gil(opaque, buf, buf_size)

proc pyio_read_gil(opaque: pointer, buf: Buf, buf_size: cint): cint {.raises: [].} =
  var self: PyIOFile
  var res: PyBytes
  try:
    self = cast[PyIOFile](opaque)
    if self.freadinto != nil:
      return readInto(self, buf, buf_size)
    res = self.fread(buf_size)
    if len(res) > buf_size:
      raise ValueError(&"read({buf_size}) returned {len(res)} bytes; expected at most {buf_size}")

    memcpy(buf, cast[pointer](cast[ptr cchar](res)), csize_t(len(res)))
    self.pos += len(res)
    if not res:
      return lib.AVERROR_EOF
    return cast[cint](len(res))
  except Exception:
    return stash_exception()

proc readInto(self: PyIOFile, buf: Buf, buf_size: cint): cint =
  let view = PyMemoryView_FromMemory(cast[ptr cchar](buf), buf_size, PyBUF_WRITE)
  var got: PyObject
  try:
    got = self.freadinto(view)
  finally:
    view.release()  # so a file that keeps it can't reach our buffer later
  let n: PyInt = PyInt(got)
  if n < 0 or n > buf_size:
    raise ValueError(&"readinto() returned {n}; expected 0 to {buf_size}")
  self.pos += n
  if n == 0:
    return lib.AVERROR_EOF
  cast[cint](n)

proc pyio_write*(opaque: pointer, buf: ptr Const[uint8], buf_size: cint): cint {.cdecl, nogil, raises: [].} =
  acquireGil:
    return pyio_write_gil(opaque, buf, buf_size)

proc pyio_write_gil(opaque: pointer, buf: BufC, buf_size: cint): cint {.raises: [].} =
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

proc pyio_seek*(opaque: pointer, offset: int64, whence: cint): int64 {.cdecl, nogil, raises: [].} =
  # Seek takes the standard flags, but also a ad-hoc one which means that the library
  # wants to know how large the file is. We are generally allowed to ignore this.
  if whence == lib.AVSEEK_SIZE:
    return -1
  acquireGil:
    return pyio_seek_gil(opaque, offset, whence)

proc pyio_seek_gil(opaque: pointer, offset: int64, whence: cint): int64 {.raises: [].} =
  var self: PyIOFile
  try:
    self = cast[PyIOFile](opaque)
    var res: PyObject = self.fseek(offset, whence)
    # Track the position for the user.
    if whence == SEEK_SET:
      self.pos = offset
    elif whence == SEEK_CUR:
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

proc heldPyIO*(pb: ptr lib.AVIOContext): PyIOFile =
  ## The file io_open made `pb` for, or nil (a context FFmpeg made). This
  ## doesn't depend on `open_files`, which the GC may have emptied.
  if pb != nil and pb.read_packet == pyio_read:
    let file = cast[PyIOFile](pb.opaque)
    if file.heldByFFmpeg: return file
  nil

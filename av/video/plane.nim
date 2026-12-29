from av/plane import Plane
from av/video/format import VideoFormatComponent, componentHeight, componentWidth, get_pix_fmt, get_video_format
import libav as lib
from av/error import err_check
from av/video/frame import VideoFrame
from cpython import PyBUF_WRITABLE, PyBuffer_FillInfo
from cpython/buffer import Py_buffer
from cpython/pycapsule import PyCapsule_GetPointer, PyCapsule_IsValid, PyCapsule_New
from libc/stdlib import free, malloc
export Plane, VideoFormatComponent

type DeviceType* {.size: sizeof(int32).} = enum
  kCPU = 1
  kCuda = 2
type DataTypeCode* {.size: sizeof(uint8).} = enum
  kInt = 0
  kUInt = 1
  kFloat = 2
type DLDataType* = object
  code*: DataTypeCode
  bits*: uint8
  lanes*: uint16
type DLTensor* = object
  data*: pointer
  device_type*: DeviceType
  device_id*: cint
  ndim*: cint
  dtype*: DLDataType
  shape*: ptr int64
  strides*: ptr int64
  byte_offset*: uint64
type DLManagedTensorDeleter* = proc (arg0: ptr DLManagedTensor) {.cdecl, raises: [], nogil.}
type DLManagedTensor* = object
  dl_tensor*: DLTensor
  manager_ctx*: pointer
  deleter*: DLManagedTensorDeleter

type VideoPlane* {.final.} = ref object of Plane
  size: csize_t
  itsWidth: cuint
  itsHeight: cuint
  seenWidth: cint
  seenHeight: cint
  seenLinesize: cint
  seenData: pointer

proc `=cinit`(self: VideoPlane, frame: VideoFrame, index: cint) =
  self.seenData = nil
  self.refresh()

proc refresh(self: VideoPlane) =
  # Recompute the geometry derived from the frame. Called whenever the
  # frame's dimensions or data pointer change, e.g. after apply_cropping().
  let frame = cast[VideoFrame](self.frame)
  let index: cint = self.index
  let linesize = frame.raw.linesize[index]
  let data: pointer = frame.raw.data[index]
  if self.seenData == data and self.seenWidth == frame.raw.width and self.seenHeight == frame.raw.height and self.seenLinesize == linesize:
    return
  # The palette plane has no associated component or linesize; set fields manually
  var fmt = frame.format
  if frame.raw.hw_frames_ctx != nil:
    let framesCtx = cast[ptr lib.AVHWFramesContext](frame.raw.hw_frames_ctx.data)
    fmt = get_video_format(framesCtx.sw_format, frame.raw.width, frame.raw.height)
  if index == 1 and fmt.pix_fmt == lib.AV_PIX_FMT_PAL8:
    self.itsWidth = 256
    self.itsHeight = 1
    self.size = 256 * 4
  else:
    var found = false
    for i in 0 ..< fmt.raw.nb_components:
      if fmt.raw.comp[i].plane == index:
        self.itsWidth = cuint(fmt.componentWidth(i))
        self.itsHeight = cuint(fmt.componentHeight(i))
        found = true
        break
    if not found:
      raise RuntimeError(&"could not find plane {index} of {fmt!r}")

    # Sometimes, linesize is negative (and that is meaningful). We are only
    # insisting that the buffer size be based on the extent of linesize, and
    # ignore it's direction.
    self.size = abs(linesize) * self.itsHeight
    # The buffer can end with the last pixel of a borrowed plane, and cropping
    # moves the data pointer into it, so the padding of the last row can be
    # past its end. Clamp to what the plane's buffer holds.
    if frame.raw.hw_frames_ctx == nil:
      let buf: ptr lib.AVBufferRef = lib.av_frame_get_plane_buffer(frame.raw, index)
      if buf != nil:
        var start: ptr cuchar = frame.raw.data[index]
        if linesize < 0:   # as in bufPtr()
          start = start + (cint(self.itsHeight) - 1) * linesize
        var `end`: ptr cuchar = buf.data + buf.size
        if buf.data <= start and start < `end` and cast[csize_t](`end` - start) < self.size:
          self.size = csize_t(`end` - start)
  self.seenData = data
  self.seenWidth = frame.raw.width
  self.seenHeight = frame.raw.height
  self.seenLinesize = linesize

method bufSize(self: VideoPlane): csize_t =
  self.refresh()
  self.size

method bufPtr(self: VideoPlane): pointer =
  result = self.frame.raw.extended_data[self.index]
  let lineSize = self.frame.raw.linesize[self.index]
  if lineSize < 0 and result != nil:
    # A bottom-up plane's data points at its first row, the one at the
    # highest address: the buffer starts at its last row.
    {.cast(raises: []).}:
      self.refresh()
    result = cast[ptr cchar](result) + (cint(self.itsHeight) - 1) * lineSize

proc width(self: VideoPlane): cuint {.def, property.} =
  ## Width of this plane, in pixels.
  self.refresh()
  self.itsWidth

proc height(self: VideoPlane): cuint {.def, property.} =
  ## Height of this plane, in pixels.
  self.refresh()
  self.itsHeight

proc line_size(self: VideoPlane): cint {.def, property.} =
  ## Bytes per horizontal line in this plane.
  self.frame.raw.linesize[self.index]

method bufWriteable(self: VideoPlane): bool =
  if self.frame.raw.hw_frames_ctx != nil or self.frame.readonly: false
  else: true

proc `=getbuffer`(self: VideoPlane, view: ptr Py_buffer, flags: cint) =
  if self.frame.raw.hw_frames_ctx != nil:
    raise TypeError("Hardware frame planes do not support the Python buffer protocol. Use DLPack (__dlpack__) or download to a software frame.")

  if (flags and PyBUF_WRITABLE) != 0 and not self.bufWriteable():
    raise ValueError("buffer is not writable")

  let size = self.bufSize()
  PyBuffer_FillInfo(view, self, self.bufPtr(), Py_ssize_t(size), not self.bufWriteable(), flags)
  self.bufExported(1)

proc `=releasebuffer`(self: VideoPlane, view: ptr Py_buffer) =
  self.bufExported(-1)

proc `=dlpack_device`(self: VideoPlane): PyTuple {.def.} =
  if self.frame.raw.hw_frames_ctx != nil:
    if cast[lib.AVPixelFormat](self.frame.raw.format) != get_pix_fmt("cuda"):
      raise NotImplementedError("DLPack export is only implemented for CUDA hw frames")

    (kCuda, cast[VideoFrame](self.frame).itsDeviceId)
  else:
    (kCPU, 0)

proc `=dlpack`(self: VideoPlane, _: KwOnly, stream: OrNone[PyInt] = nil): PyObject {.def.} =
  if self.frame.raw.buf[0] == nil:
    raise TypeError("DLPack export requires a refcounted AVFrame (frame.buf[0] is NULL)")

  var swFmt: lib.AVPixelFormat
  var deviceType: DeviceType
  var deviceId: cint
  if self.frame.raw.hw_frames_ctx != nil:
    if cast[lib.AVPixelFormat](self.frame.raw.format) != get_pix_fmt("cuda"):
      raise NotImplementedError("DLPack export is only implemented for CUDA hw frames")

    if stream != nil:
      raise NotImplementedError("CUDA stream synchronization is not supported. Pass stream=None and synchronize before calling __dlpack__.")

    let framesCtx = cast[ptr lib.AVHWFramesContext](self.frame.raw.hw_frames_ctx.data)
    swFmt = framesCtx.sw_format
    deviceType = kCuda
    deviceId = cast[VideoFrame](self.frame).itsDeviceId
  else:
    swFmt = cast[lib.AVPixelFormat](self.frame.raw.format)
    deviceType = kCPU
    deviceId = 0
  self.refresh()
  let line_size = self.line_size
  if line_size < 0:
    raise NotImplementedError("negative linesize is not supported for DLPack export")

  let nv12 = get_pix_fmt("nv12")
  let p010le = get_pix_fmt("p010le")
  let p016le = get_pix_fmt("p016le")
  var ndim, bits, itemsize: cint
  var code = kUInt
  var s0, s1, s2: int64
  var st0, st1, st2: int64
  if swFmt == nv12:
    itemsize = 1
    bits = 8
    if self.index == 0:
      ndim = 2
      s0 = self.frame.raw.height
      s1 = self.frame.raw.width
      st0 = line_size
      st1 = 1
    elif self.index == 1:
      ndim = 3
      # the plane's own size: chroma rounds up for an odd frame
      s0 = int64(self.itsHeight)
      s1 = int64(self.itsWidth)
      s2 = 2
      st0 = line_size
      st1 = 2
      st2 = 1
    else:
      raise ValueError("invalid plane index for NV12")
  elif swFmt == p010le or swFmt == p016le:
    itemsize = 2
    bits = 16
    if line_size mod itemsize != 0:
      raise ValueError("linesize is not aligned to dtype")

    if self.index == 0:
      ndim = 2
      s0 = self.frame.raw.height
      s1 = self.frame.raw.width
      st0 = line_size div itemsize
      st1 = 1
    elif self.index == 1:
      ndim = 3
      s0 = int64(self.itsHeight)
      s1 = int64(self.itsWidth)
      s2 = 2
      st0 = line_size div itemsize
      st1 = 2
      st2 = 1
    else:
      raise ValueError("invalid plane index for P010/P016")
  elif deviceType != kCPU:
    raise NotImplementedError("unsupported sw_format for DLPack export")
  else:
    # Generic CPU export. Describe the plane straight from its
    # pixel-format descriptor: planes holding a single component (the
    # Y/U/V planes of planar YUV, gray, ...) become 2D (H, W), while
    # planes that interleave several components (packed RGB, the chroma
    # plane of NV12, ...) become 3D (H, W, C).
    let desc: ptr Const[lib.AVPixFmtDescriptor] = lib.av_pix_fmt_desc_get(swFmt)
    if desc == nil:
      raise NotImplementedError("unknown pixel format for DLPack export")

    if (desc.flags and (lib.AV_PIX_FMT_FLAG_BITSTREAM or lib.AV_PIX_FMT_FLAG_PAL or lib.AV_PIX_FMT_FLAG_BAYER)) != 0:
      raise NotImplementedError("bitstream, palette, and Bayer formats are not supported for DLPack export")

    var stepBytes: cint = 0
    var ncomp: cint = 0
    for i in 0 ..< desc.nb_components:
      if desc.comp[i].plane == self.index:
        if ncomp == 0:
          stepBytes = desc.comp[i].step
        elif cast[cint](desc.comp[i].step) != stepBytes:
          raise NotImplementedError("mixed component step is not supported for DLPack export")

        ncomp += 1
    if ncomp == 0:
      raise ValueError(&"plane {self.index} has no components")

    if stepBytes mod ncomp != 0:
      raise NotImplementedError("unsupported component packing for DLPack export")

    itemsize = stepBytes div ncomp
    if itemsize != 1 and itemsize != 2:
      raise NotImplementedError("only 8- and 16-bit components are supported for DLPack export")

    if itemsize == 2 and (desc.flags and lib.AV_PIX_FMT_FLAG_BE) != 0:
      raise NotImplementedError("big-endian formats are not supported for DLPack export")

    if (desc.flags and lib.AV_PIX_FMT_FLAG_FLOAT) != 0:
      code = kFloat
    bits = itemsize * 8
    if line_size mod itemsize != 0:
      raise ValueError("linesize is not aligned to dtype")

    if ncomp == 1:
      ndim = 2
      s0 = int64(self.itsHeight)
      s1 = int64(self.itsWidth)
      st0 = line_size div itemsize
      st1 = 1
    else:
      ndim = 3
      s0 = int64(self.itsHeight)
      s1 = int64(self.itsWidth)
      s2 = ncomp
      st0 = line_size div itemsize
      st1 = ncomp
      st2 = 1
  var frameRef: ptr lib.AVFrame = lib.av_frame_alloc()
  if frameRef == nil:
    raise MemoryError("av_frame_alloc() failed")

  let refRes = lib.av_frame_ref(frameRef, self.frame.raw)
  if refRes < 0:
    lib.av_frame_free(addr frameRef)
  err_check(refRes)
  let shape = cast[ptr int64](malloc(csize_t(ndim * sizeof(int64))))
  let strides = cast[ptr int64](malloc(csize_t(ndim * sizeof(int64))))
  if shape == nil or strides == nil:
    if shape != nil:
      free(shape)
    if strides != nil:
      free(strides)
    lib.av_frame_free(addr frameRef)
    raise MemoryError("malloc() failed")

  if ndim == 2:
    shape[0] = s0
    shape[1] = s1
    strides[0] = st0
    strides[1] = st1
  else:
    shape[0] = s0
    shape[1] = s1
    shape[2] = s2
    strides[0] = st0
    strides[1] = st1
    strides[2] = st2
  let ctx = cast[ptr pointer](malloc(csize_t(3 * sizeof(pointer))))
  if ctx == nil:
    free(shape)
    free(strides)
    lib.av_frame_free(addr frameRef)
    raise MemoryError("malloc() failed")

  ctx[0] = cast[pointer](frameRef)
  ctx[1] = cast[pointer](shape)
  ctx[2] = cast[pointer](strides)
  let managed = cast[ptr DLManagedTensor](malloc(csize_t(sizeof(DLManagedTensor))))
  if managed == nil:
    free(ctx)
    free(shape)
    free(strides)
    lib.av_frame_free(addr frameRef)
    raise MemoryError("malloc() failed")

  managed.dl_tensor.data = cast[pointer](frameRef.data[self.index])
  managed.dl_tensor.device_type = deviceType
  managed.dl_tensor.device_id = deviceId
  managed.dl_tensor.ndim = ndim
  managed.dl_tensor.dtype = DLDataType(code = code, bits = uint8(bits), lanes = 1)
  managed.dl_tensor.shape = shape
  managed.dl_tensor.strides = strides
  managed.dl_tensor.byte_offset = 0
  managed.manager_ctx = cast[pointer](ctx)
  managed.deleter = dlpackManagedTensorDeleter
  try:
    result = PyCapsule_New(cast[pointer](managed), "dltensor", dlpackCapsuleDestructor)
  except Exception:
    dlpackManagedTensorDeleter(managed)
    raise

proc dlpackManagedTensorDeleter(managed: ptr DLManagedTensor) {.cdecl, nogil, raises: [].} =
  if managed == nil:
    return
  let ctx = cast[ptr pointer](managed.manager_ctx)
  if ctx != nil:
    let frame_ref = cast[ptr lib.AVFrame](ctx[0])
    let shape = cast[ptr int64](ctx[1])
    let strides = cast[ptr int64](ctx[2])
    lib.av_frame_free(addr frame_ref)
    if shape != nil:
      free(shape)
    if strides != nil:
      free(strides)
    free(ctx)
  free(managed)

proc dlpackCapsuleDestructor(capsule: PyObject) {.cdecl, raises: [].} =
  if PyCapsule_IsValid(capsule, "dltensor"):
    # The capsule was just found valid, so getting its pointer does not fail.
    var managed: ptr DLManagedTensor
    {.cast(raises: []).}:
      managed = cast[ptr DLManagedTensor](PyCapsule_GetPointer(capsule, "dltensor"))
    if managed != nil and managed.deleter != nil:   # DLPack allows no deleter
      managed.deleter(managed)

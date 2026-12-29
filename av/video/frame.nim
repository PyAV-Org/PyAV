import libav as lib

from libc/stddef import ptrdiff_t
from libc/string import memcpy
from libc/stdint import uintptr_t

from cpython/buffer import Py_buffer, PyBUF_SIMPLE, PyBUF_WRITABLE, PyBuffer_Release, PyObject_GetBuffer
from cpython/exc import PyErr_Clear
from cpython/pycapsule import PyCapsule_GetPointer, PyCapsule_IsValid, PyCapsule_SetName
from cpython/`ref` import Py_DECREF, Py_INCREF

import py/threading
from py/`enum` import IntEnum

from av/frame import Frame
from av/video/format import VideoFormat, get_pix_fmt, get_video_format
from av/video/reformatter import VideoReformatter
from av/dictionary import Dictionary
from av/error import err_check
from av/sidedata/sidedata import get_display_rotation
from av/utils import check_ndarray
from av/video/plane import DLManagedTensor, VideoPlane, kCPU, kCuda, kFloat, kUInt
from hwcontext_cuda import AVCUDADeviceContext, CUstream

export uintptr_t, Frame, VideoFormat, VideoReformatter

# Holds the VideoReformatter shared by all frames converted on this thread.
let `_ thread_local` = threading.local()
proc cudaDeviceCtxFree(device_ctx: ptr lib.AVHWDeviceContext) {.cdecl, nogil, raises: [].} =
  var ownerRef: ptr lib.AVBufferRef = cast[ptr lib.AVBufferRef](device_ctx.user_opaque)
  lib.av_buffer_unref(addr ownerRef)
  device_ctx.user_opaque = nil

type `_ CachedFrames` {.final.} = ref object of RootObj
  ## A frames context in CudaContext's cache, freed with this object: so
  ## however the GC empties the cache, nothing leaks, without a `__del__`.
  raw: ptr lib.AVBufferRef

proc `=destroy`(self: `_ CachedFrames`) =
  lib.av_buffer_unref(addr self.raw)

type CudaContext* {.final.} = ref object of RootObj
  ## A reusable FFmpeg CUDA context for frames imported with DLPack.
  ##
  ## :param int device_id: CUDA device ordinal.
  ## :param bool primary_ctx: Retain the device's primary CUDA context.
  ## :param bool current_ctx: Wrap the CUDA context current on the calling thread
  ##     when this object is first used. This is mutually exclusive with
  ##     ``primary_ctx``.
  ## :param int cuda_stream: Optional raw ``CUstream`` pointer for FFmpeg CUDA
  ##     operations, including NVENC input and output. The caller owns the
  ##     stream and must keep it alive as long as this context can be used.
  ##     Nonzero stream pointers are currently supported only for logical CUDA
  ##     device 0. To use another physical GPU, expose it as logical device 0
  ##     via ``CUDA_VISIBLE_DEVICES``.
  device_id* {.readonly.}: cint
  primary_ctx* {.readonly.}: bool
  current_ctx* {.readonly.}: bool
  cuda_stream* {.readonly.}: uintptr_t
  deviceRef: ptr lib.AVBufferRef
  framesCache: PyDict

proc `=cinit`(self: CudaContext, device_id: cint = 0, primary_ctx: bool = true, current_ctx: bool = false, cuda_stream: PyObject = nil) =
  self.device_id = device_id
  self.primary_ctx = primary_ctx
  self.current_ctx = current_ctx
  self.cuda_stream = 0
  self.deviceRef = nil
  self.framesCache = {:}
  if primary_ctx and current_ctx:
    raise ValueError("primary_ctx and current_ctx are mutually exclusive")

  if cuda_stream != nil:
    if not (cuda_stream of PyInt):
      raise TypeError("cuda_stream must be an integer or None")

    if cuda_stream < 0:
      raise ValueError("cuda_stream must be non-negative")

    self.cuda_stream = cast[uintptr_t](cuda_stream)
  if self.cuda_stream != 0 and self.device_id != 0:
    raise ValueError("cuda_stream currently requires device_id 0; expose the desired physical GPU as logical device 0 via CUDA_VISIBLE_DEVICES")

proc `=destroy`(self: CudaContext) =
  # (The frames contexts in `framesCache` free themselves.)
  var `ref` = self.deviceRef
  if `ref` != nil:
    lib.av_buffer_unref(addr `ref`)
    self.deviceRef = nil

proc getDeviceRef(self: CudaContext): ptr lib.AVBufferRef =
  result = self.deviceRef
  var ownerRef: ptr lib.AVBufferRef
  if result != nil:
    return
  ownerRef = nil
  let device = $self.device_id
  let cDevice = cast[ptr cchar](cstring(device))
  let options_dict: PyDict = {"primary_ctx": (if self.primary_ctx: "1" else: "0")}
  if self.current_ctx:
    options_dict["current_ctx"] = "1"
  let options = Dictionary(options_dict)
  var ret: cint
  releaseGil:
    ret = lib.av_hwdevice_ctx_create(addr ownerRef, lib.AV_HWDEVICE_TYPE_CUDA, cDevice, options.raw, 0)

  err_check(ret)
  if self.cuda_stream == 0:
    self.deviceRef = ownerRef
    return ownerRef
  result = lib.av_hwdevice_ctx_alloc(lib.AV_HWDEVICE_TYPE_CUDA)
  if result == nil:
    lib.av_buffer_unref(addr ownerRef)
    raise MemoryError("av_hwdevice_ctx_alloc() failed")

  try:
    let ownerDeviceCtx = cast[ptr lib.AVHWDeviceContext](ownerRef.data)
    let ownerCudaCtx = cast[ptr AVCUDADeviceContext](ownerDeviceCtx.hwctx)
    let deviceCtx = cast[ptr lib.AVHWDeviceContext](result.data)
    let cudaCtx = cast[ptr AVCUDADeviceContext](deviceCtx.hwctx)
    cudaCtx.cuda_ctx = ownerCudaCtx.cuda_ctx
    cudaCtx.stream = cast[CUstream](self.cuda_stream)
    deviceCtx.free = cudaDeviceCtxFree
    deviceCtx.user_opaque = cast[pointer](ownerRef)
    ownerRef = nil
    err_check(lib.av_hwdevice_ctx_init(result))
  except Exception:
    lib.av_buffer_unref(addr result)
    lib.av_buffer_unref(addr ownerRef)
    raise

  self.deviceRef = result

proc get_frames_ctx(self: CudaContext, sw_fmt: lib.AVPixelFormat, width, height: cint): ptr lib.AVBufferRef =
  let key = (PyInt(sw_fmt), PyInt(width), PyInt(height))
  let cached = self.framesCache.get(key)
  var cachedRef: ptr lib.AVBufferRef
  var ret: cint
  if cached != nil:
    cachedRef = cast[`_ CachedFrames`](cached).raw
    result = lib.av_buffer_ref(cachedRef)
    if result == nil:
      raise MemoryError("av_buffer_ref() failed")

    return
  var framesRef: ptr lib.AVBufferRef = lib.av_hwframe_ctx_alloc(self.getDeviceRef())
  if framesRef == nil:
    raise MemoryError("av_hwframe_ctx_alloc() failed")

  try:
    let framesCtx = cast[ptr lib.AVHWFramesContext](framesRef.data)
    framesCtx.format = get_pix_fmt("cuda")
    framesCtx.sw_format = sw_fmt
    framesCtx.width = PyInt(width)
    framesCtx.height = PyInt(height)
    releaseGil:
      ret = lib.av_hwframe_ctx_init(framesRef)

    err_check(ret)
  except Exception:
    lib.av_buffer_unref(addr framesRef)
    raise

  let entry = `_ CachedFrames`()
  entry.raw = framesRef   # the cache's reference: freed with `entry`
  self.framesCache[key] = entry
  result = lib.av_buffer_ref(framesRef)
  if result == nil:
    raise MemoryError("av_buffer_ref() failed")

proc consumeDlpack(obj, stream: PyObject): ptr DLManagedTensor =
  var capsule: PyObject
  if hasattr(obj, "__dlpack__"):
    capsule = (if stream == nil: obj.`=dlpack`() else: obj.`=dlpack`(stream = stream))
  else:
    capsule = obj
  if not PyCapsule_IsValid(capsule, "dltensor"):
    PyErr_Clear()
    raise TypeError("expected a DLPack capsule or an object implementing __dlpack__")

  result = cast[ptr DLManagedTensor](PyCapsule_GetPointer(capsule, "dltensor"))
  if result == nil:
    raise ValueError("PyCapsule_GetPointer returned NULL")

  if PyCapsule_SetName(capsule, "used_dltensor") != 0:
    raise RuntimeError("PyCapsule_SetName failed")

proc dlpackReadonly(obj: PyObject): bool =
  ## DLPack can't say a tensor is read-only, but a plane's frame can.
  obj of VideoPlane and cast[VideoPlane](obj).frame.readonly

proc dlpackAvbufferFree(opaque: pointer, data: ptr uint8) {.cdecl, nogil, raises: [].} =
  let managed = cast[ptr DLManagedTensor](opaque)
  if managed != nil and managed.deleter != nil:   # DLPack allows no deleter
    managed.deleter(managed)

proc dlpackBuffer(managed: ptr DLManagedTensor, data: ptr uint8, linesize, rowSize, height: int64, flags: cint): ptr lib.AVBufferRef =
  ## A buffer of the memory a tensor's rows use, which frees the tensor. The
  ## last row ends at its last pixel: the tensor may be a view, whose row
  ## padding there may be past the end of the memory.
  # Checked here, as once the buffer is made, the tensor is no longer the
  # caller's to free on an error.
  if abs(linesize) > high(cint):
    raise OverflowError("the tensor's row stride is too large")
  var start = data
  var size: int64 = 0
  if height > 0 and rowSize > 0:
    size = abs(linesize) * (height - 1) + rowSize
    if linesize < 0:
      start = start + linesize * (height - 1)   # the last row comes first
  result = lib.av_buffer_create(start, csize_t(size), dlpackAvbufferFree, cast[pointer](managed), flags)
  if result == nil:
    raise MemoryError("av_buffer_create failed")

proc numpyAvbufferFree(opaque: pointer, data: ptr uint8) {.cdecl, nogil, raises: [].} =
  if opaque != nil:
    acquireGil:
      Py_DECREF(cast[PyObject](opaque))

# `pix_fmt`s supported by Frame.to_ndarray() and Frame.from_ndarray()
let supported_np_pix_fmts = {"abgr", "argb", "bayer_bggr16be", "bayer_bggr16le", "bayer_bggr8", "bayer_gbrg16be", "bayer_gbrg16le", "bayer_gbrg8", "bayer_grbg16be", "bayer_grbg16le", "bayer_grbg8", "bayer_rggb16be", "bayer_rggb16le", "bayer_rggb8", "bgr24", "bgr48be", "bgr48le", "bgr8", "bgra", "bgra64be", "bgra64le", "gbrap", "gbrap10be", "gbrap10le", "gbrap12be", "gbrap12le", "gbrap14be", "gbrap14le", "gbrap16be", "gbrap16le", "gbrapf32be", "gbrapf32le", "gbrp", "gbrp10be", "gbrp10le", "gbrp12be", "gbrp12le", "gbrp14be", "gbrp14le", "gbrp16be", "gbrp16le", "gbrp9be", "gbrp9le", "gbrpf32be", "gbrpf32le", "gray", "gray10be", "gray10le", "gray12be", "gray12le", "gray14be", "gray14le", "gray16be", "gray16le", "gray8", "gray9be", "gray9le", "grayf32be", "grayf32le", "nv12", "pal8", "rgb24", "rgb48be", "rgb48le", "rgb8", "rgba", "rgba64be", "rgba64le", "rgbaf16be", "rgbaf16le", "rgbaf32be", "rgbaf32le", "rgbf32be", "rgbf32le", "yuv420p", "yuv420p10le", "yuv422p", "yuv422p10le", "yuv444p", "yuv444p16be", "yuv444p16le", "yuva444p16be", "yuva444p16le", "yuvj420p", "yuvj444p", "yuyv422"}
# Mapping from format name to (itemsize, dtype) for formats where planes
# are simply concatenated into shape (height, width, channels).
var npPixFmtDtypes: PyDictOf[PyStr, (cuint, PyStr)] = {"abgr": (4, "uint8"), "argb": (4, "uint8"), "bayer_bggr8": (1, "uint8"), "bayer_gbrg8": (1, "uint8"), "bayer_grbg8": (1, "uint8"), "bayer_rggb8": (1, "uint8"), "bayer_bggr16le": (2, "uint16"), "bayer_bggr16be": (2, "uint16"), "bayer_gbrg16le": (2, "uint16"), "bayer_gbrg16be": (2, "uint16"), "bayer_grbg16le": (2, "uint16"), "bayer_grbg16be": (2, "uint16"), "bayer_rggb16le": (2, "uint16"), "bayer_rggb16be": (2, "uint16"), "bgr24": (3, "uint8"), "bgr48be": (6, "uint16"), "bgr48le": (6, "uint16"), "bgr8": (1, "uint8"), "bgra": (4, "uint8"), "bgra64be": (8, "uint16"), "bgra64le": (8, "uint16"), "gbrap": (1, "uint8"), "gbrap10be": (2, "uint16"), "gbrap10le": (2, "uint16"), "gbrap12be": (2, "uint16"), "gbrap12le": (2, "uint16"), "gbrap14be": (2, "uint16"), "gbrap14le": (2, "uint16"), "gbrap16be": (2, "uint16"), "gbrap16le": (2, "uint16"), "gbrapf32be": (4, "float32"), "gbrapf32le": (4, "float32"), "gbrp": (1, "uint8"), "gbrp10be": (2, "uint16"), "gbrp10le": (2, "uint16"), "gbrp12be": (2, "uint16"), "gbrp12le": (2, "uint16"), "gbrp14be": (2, "uint16"), "gbrp14le": (2, "uint16"), "gbrp16be": (2, "uint16"), "gbrp16le": (2, "uint16"), "gbrp9be": (2, "uint16"), "gbrp9le": (2, "uint16"), "gbrpf32be": (4, "float32"), "gbrpf32le": (4, "float32"), "gray": (1, "uint8"), "gray10be": (2, "uint16"), "gray10le": (2, "uint16"), "gray12be": (2, "uint16"), "gray12le": (2, "uint16"), "gray14be": (2, "uint16"), "gray14le": (2, "uint16"), "gray16be": (2, "uint16"), "gray16le": (2, "uint16"), "gray8": (1, "uint8"), "gray9be": (2, "uint16"), "gray9le": (2, "uint16"), "grayf32be": (4, "float32"), "grayf32le": (4, "float32"), "rgb24": (3, "uint8"), "rgb48be": (6, "uint16"), "rgb48le": (6, "uint16"), "rgb8": (1, "uint8"), "rgba": (4, "uint8"), "rgba64be": (8, "uint16"), "rgba64le": (8, "uint16"), "rgbaf16be": (8, "float16"), "rgbaf16le": (8, "float16"), "rgbaf32be": (16, "float32"), "rgbaf32le": (16, "float32"), "rgbf32be": (12, "float32"), "rgbf32le": (12, "float32"), "yuv444p": (1, "uint8"), "yuv444p16be": (2, "uint16"), "yuv444p16le": (2, "uint16"), "yuva444p16be": (2, "uint16"), "yuva444p16le": (2, "uint16"), "yuvj444p": (1, "uint8"), "yuyv422": (2, "uint8")}
# Mapping from format name to (channels, itemsize, dtype) for the formats
# from_ndarray() builds a plane per channel for.
let `_ plane_per_channel_fmts`: PyDict = {"bayer_bggr16be": (1, 2, "uint16"), "bayer_bggr16le": (1, 2, "uint16"), "bayer_bggr8": (1, 1, "uint8"), "bayer_gbrg16be": (1, 2, "uint16"), "bayer_gbrg16le": (1, 2, "uint16"), "bayer_gbrg8": (1, 1, "uint8"), "bayer_grbg16be": (1, 2, "uint16"), "bayer_grbg16le": (1, 2, "uint16"), "bayer_grbg8": (1, 1, "uint8"), "bayer_rggb16be": (1, 2, "uint16"), "bayer_rggb16le": (1, 2, "uint16"), "bayer_rggb8": (1, 1, "uint8"), "bgr8": (1, 1, "uint8"), "gbrap": (4, 1, "uint8"), "gbrap10be": (4, 2, "uint16"), "gbrap10le": (4, 2, "uint16"), "gbrap12be": (4, 2, "uint16"), "gbrap12le": (4, 2, "uint16"), "gbrap14be": (4, 2, "uint16"), "gbrap14le": (4, 2, "uint16"), "gbrap16be": (4, 2, "uint16"), "gbrap16le": (4, 2, "uint16"), "gbrapf32be": (4, 4, "float32"), "gbrapf32le": (4, 4, "float32"), "gbrp": (3, 1, "uint8"), "gbrp10be": (3, 2, "uint16"), "gbrp10le": (3, 2, "uint16"), "gbrp12be": (3, 2, "uint16"), "gbrp12le": (3, 2, "uint16"), "gbrp14be": (3, 2, "uint16"), "gbrp14le": (3, 2, "uint16"), "gbrp16be": (3, 2, "uint16"), "gbrp16le": (3, 2, "uint16"), "gbrp9be": (3, 2, "uint16"), "gbrp9le": (3, 2, "uint16"), "gbrpf32be": (3, 4, "float32"), "gbrpf32le": (3, 4, "float32"), "gray": (1, 1, "uint8"), "gray10be": (1, 2, "uint16"), "gray10le": (1, 2, "uint16"), "gray12be": (1, 2, "uint16"), "gray12le": (1, 2, "uint16"), "gray14be": (1, 2, "uint16"), "gray14le": (1, 2, "uint16"), "gray16be": (1, 2, "uint16"), "gray16le": (1, 2, "uint16"), "gray8": (1, 1, "uint8"), "gray9be": (1, 2, "uint16"), "gray9le": (1, 2, "uint16"), "grayf32be": (1, 4, "float32"), "grayf32le": (1, 4, "float32"), "rgb8": (1, 1, "uint8"), "yuv444p": (3, 1, "uint8"), "yuv444p16be": (3, 2, "uint16"), "yuv444p16le": (3, 2, "uint16"), "yuva444p16be": (4, 2, "uint16"), "yuva444p16le": (4, 2, "uint16"), "yuvj444p": (3, 1, "uint8")}
# The bytes in an item of each numpy dtype named above.
var npDtypeSizes: PyDictOf[PyStr, cuint] = {"uint8": 1, "uint16": 2, "float16": 2, "float32": 4}

proc `_ check_crop`(value, other, size, names: PyObject): PyInt {.def.} =
  # Mirror av_frame_apply_cropping(): the two crops on an axis must leave at
  # least one pixel. Some hardware filters read these fields unchecked.
  result = PyInt(value)
  if result < 0:
    raise ValueError(&"{names[0]} must not be negative")
  if result and result + other >= size:
    raise ValueError(&"{names[0]} + {names[1]} must be less than the frame {names[2]} ({size}), got {value} + {other}")

type PictureType {.pyclass.} = ref object of IntEnum
  NONE = lib.AV_PICTURE_TYPE_NONE  # Undefined
  I = lib.AV_PICTURE_TYPE_I  # Intra
  P = lib.AV_PICTURE_TYPE_P  # Predicted
  B = lib.AV_PICTURE_TYPE_B  # Bi-directional predicted
  S = lib.AV_PICTURE_TYPE_S  # S(GMC)-VOP MPEG-4
  SI = lib.AV_PICTURE_TYPE_SI  # Switching intra
  SP = lib.AV_PICTURE_TYPE_SP  # Switching predicted
  BI = lib.AV_PICTURE_TYPE_BI  # BI type

let isBigEndian: bool = cpuEndian == bigEndian

proc byteswap_array(array: PyObject, big_endian: bool): PyObject {.inline.} =
  # A cast to the other byte order swaps as it copies, several times faster than byteswap()
  if isBigEndian != big_endian: array.astype(array.dtype.newbyteorder()).view(array.dtype)
  else: array

# Planar RGB that swscale packs without changing a value, on several threads,
# for to_ndarray. Not 9 to 14 bit, which it rescales to 16.
let `_ packed_rgb`: PyDict = {"gbrp": "rgb24", "gbrap": "rgba", "gbrp16le": "rgb48le", "gbrp16be": "rgb48be", "gbrap16le": "rgba64le", "gbrap16be": "rgba64be"}

# What to_ndarray needs to know of each format in npPixFmtDtypes, by
# AVPixelFormat, so that it doesn't look the format up by name.
type NpInfo = object
  known, gbr, bigEndian, packed: bool
  itemsize, dtype: uint8  # dtype: an index into npDtypeNames

let npDtypeNames: PyTuple = ("uint8", "uint16", "float16", "float32")
var npInfo: array[lib.AV_PIX_FMT_NB, NpInfo]

proc initNpInfo() =
  for name, value in npPixFmtDtypes.pairs:
    let fmt = cint(lib.av_get_pix_fmt(name))
    if fmt < 0:
      continue  # not in this FFmpeg
    let (size, dtype) = value
    npInfo[fmt].known = true
    npInfo[fmt].itemsize = uint8(size)
    for i, dtypeName in npDtypeNames:
      if dtypeName == dtype:
        npInfo[fmt].dtype = uint8(i)
    npInfo[fmt].gbr = name.startswith("gbr")
    npInfo[fmt].bigEndian = name.endswith("be")
    npInfo[fmt].packed = name in `_ packed_rgb`

initNpInfo()
proc flipRow(dst {.noalias.}, src {.noalias.}: ptr uint8, width, bytes_per_pixel: csize_t) {.nogil, raises: [].} =
  ## Copy a row of pixels in reverse order.
  if bytes_per_pixel == 1:
    for x in csize_t(0) ..< width: dst[x] = src[width - 1 - x]
  elif bytes_per_pixel == 2:
    for x in csize_t(0) ..< width: memcpy(dst + 2 * x, src + 2 * (width - 1 - x), 2)
  elif bytes_per_pixel == 4:
    for x in csize_t(0) ..< width: memcpy(dst + 4 * x, src + 4 * (width - 1 - x), 4)
  else:
    for x in csize_t(0) ..< width: memcpy(dst + bytes_per_pixel * x, src + bytes_per_pixel * (width - 1 - x), bytes_per_pixel)

proc copyBytesToPlane(img_bytes: PyObject, plane: VideoPlane, bytes_per_pixel: csize_t, flip_horizontal, flip_vertical: bool) =
  let i_buf: MemoryView[Const[uint8]] = img_bytes
  let iStride: csize_t = plane.width * bytes_per_pixel
  let o_buf: MemoryView[uint8] = plane
  let oStride = csize_t(abs(plane.line_size))
  if iStride == 0 or plane.height == 0:
    return
  let height = csize_t(plane.height)
  let iSize = iStride * height
  if csize_t(len(i_buf)) < iSize:
    raise ValueError(&"expected {iSize} bytes for the plane, got {len(i_buf)}")
  # The buffer of a bottom-up plane (negative linesize) starts at its last row.
  var dst: ptr uint8 = addr o_buf[0]
  var dstStride = cint(oStride)
  if plane.line_size < 0:
    dst = dst + (height - 1) * oStride
    dstStride = -dstStride
  if not flip_horizontal:
    # One call copies every row, instead of a slice copy per row.
    var src: ptr Const[uint8] = addr i_buf[0]
    var srcStride = cint(iStride)
    if flip_vertical:
      src = addr i_buf[(height - 1) * iStride]
      srcStride = -srcStride
    lib.av_image_copy_plane(dst, dstStride, src, srcStride, cint(iStride), cint(plane.height))
    return
  let src = cast[ptr uint8](addr i_buf[0])
  let width = csize_t(plane.width)
  releaseGil:
    for row in csize_t(0) ..< height:
      flipRow(dst + ptrdiff_t(row) * dstStride, src + (if flip_vertical: height - 1 - row else: row) * iStride, width, bytes_per_pixel)

proc copyArrayToPlane(array: PyObject, plane: VideoPlane, bytes_per_pixel: csize_t) =
  var array = array
  if array.size == 0:
    return  # nothing to copy, and a memoryview of it can't be cast
  if not array.flags.c_contiguous:
    array = array.copy()
  copyBytesToPlane(memoryview(array).`cast`("B"), plane, bytes_per_pixel, false, false)

proc copy_array_to_frame(array: PyObject, frame: VideoFrame) =
  ## Copy an array holding the frame's planes one after another, without
  ## padding, into the frame with one call.
  if frame.raw.width == 0 or frame.raw.height == 0:
    return
  var array = array
  if not array.flags.c_contiguous:
    array = array.copy()
  let fmt = cast[lib.AVPixelFormat](frame.raw.format)
  var view: Py_buffer
  PyObject_GetBuffer(array, addr view, PyBUF_SIMPLE)
  var srcData: array[4, ptr uint8]
  var srcLinesize: array[4, cint]
  let size = lib.av_image_fill_arrays(addr srcData[0], addr srcLinesize[0], cast[ptr Const[uint8]](view.buf), fmt, frame.raw.width, frame.raw.height, 1)
  if size >= 0 and size <= view.len:
    releaseGil:
      lib.av_image_copy(addr frame.raw.data[0], cast[ptr Const[cint]](addr frame.raw.linesize[0]), cast[ptr ptr Const[uint8]](addr srcData[0]), cast[ptr Const[cint]](addr srcLinesize[0]), fmt, frame.raw.width, frame.raw.height)
  let length = view.len
  PyBuffer_Release(addr view)
  err_check(size)
  if size > length:
    raise ValueError(&"expected {size} bytes for the frame, got {length}")

# Copying a row between `n` (3 or 4) planes, a to d, and the packed pixels
# at p. A loop per count and direction, of statements this plain, is one a
# compiler turns into vector code, several times faster than numpy's copy of
# a channel at a time.
# x86-64 has no byte shuffle before SSSE3, so the loops get a version for
# each of these, picked when the library loads. That takes glibc: musl has
# no ifunc.
when defined(linux) and defined(amd64):
  {.pragma: clones, codegenDecl: "\n#ifdef __GLIBC__\n__attribute__((target_clones(\"default\",\"ssse3\",\"avx2\")))\n#endif\nstatic $1 $2$3".}
else:
  {.pragma: clones.}

proc packedRow[T: uint8 | uint16 | uint32](p {.noalias.}, a {.noalias.}, b {.noalias.}, c {.noalias.}, d {.noalias.}: ptr T, n, width: cint, unpack: bool) {.nogil, raises: [], clones.} =
  # An index of 64 bits: one of 32 may wrap under -fno-strict-overflow,
  # which Python builds with, and gcc then leaves the loops scalar.
  let w = csize_t(width)
  if n == 3:
    if unpack:
      for x in csize_t(0) ..< w: a[x] = p[3 * x]; b[x] = p[3 * x + 1]; c[x] = p[3 * x + 2]
    else:
      for x in csize_t(0) ..< w: p[3 * x] = a[x]; p[3 * x + 1] = b[x]; p[3 * x + 2] = c[x]
  elif unpack:
    for x in csize_t(0) ..< w: a[x] = p[4 * x]; b[x] = p[4 * x + 1]; c[x] = p[4 * x + 2]; d[x] = p[4 * x + 3]
  else:
    for x in csize_t(0) ..< w: p[4 * x] = a[x]; p[4 * x + 1] = b[x]; p[4 * x + 2] = c[x]; p[4 * x + 3] = d[x]

# Reversing the bytes of `n` items of 2 or 4 bytes: where they are, and as
# they are copied. gcc leaves a loop scalar when its pointers may overlap.
proc swapRow(p: ptr uint8, n: csize_t, itemsize: cint) {.nogil, raises: [].} =
  if itemsize == 2:
    let d = cast[ptr uint16](p)
    for x in csize_t(0) ..< n:
      let v = d[x]
      d[x] = uint16((v shr 8) or (v shl 8))
  else:
    let d = cast[ptr uint32](p)
    for x in csize_t(0) ..< n:
      let v = d[x]
      d[x] = (v shr 24) or ((v shr 8) and 0xff00'u32) or ((v shl 8) and 0xff0000'u32) or (v shl 24)

proc swapCopyRow(dst {.noalias.}, src {.noalias.}: ptr uint8, n: csize_t, itemsize: cint) {.nogil, raises: [].} =
  if itemsize == 2:
    let d = cast[ptr uint16](dst)
    let s = cast[ptr uint16](src)
    for x in csize_t(0) ..< n:
      let v = s[x]
      d[x] = uint16((v shr 8) or (v shl 8))
  else:
    let d = cast[ptr uint32](dst)
    let s = cast[ptr uint32](src)
    for x in csize_t(0) ..< n:
      let v = s[x]
      d[x] = (v shr 24) or ((v shr 8) and 0xff00'u32) or ((v shl 8) and 0xff0000'u32) or (v shl 24)

proc copyPacked(frame: ptr lib.AVFrame, packed: ptr uint8, n, itemsize: cint, gbr, unpack: bool, swap: bool = false) {.nogil, raises: [].} =
  ## Copy every plane of `frame`, of one component each `itemsize` bytes wide,
  ## to the pixels at `packed` of `n` components each, or back with `unpack`.
  ## The planes of `gbr` hold the components in the order 1, 2, 0. With
  ## `swap`, the bytes of every component copied are reversed.
  var plane: array[4, cint]
  for i in cint(0) ..< 4:
    plane[i] = (if gbr and i < 3: (i + 2) mod 3 elif i < n: i else: 0)
  let rowSize = csize_t(frame.width) * csize_t(n) * csize_t(itemsize)
  for y in 0 ..< frame.height:
    let p = packed + csize_t(y) * rowSize
    let a = frame.data[plane[0]] + ptrdiff_t(y) * frame.linesize[plane[0]]
    let b = frame.data[plane[1]] + ptrdiff_t(y) * frame.linesize[plane[1]]
    let c = frame.data[plane[2]] + ptrdiff_t(y) * frame.linesize[plane[2]]
    let d = frame.data[plane[3]] + ptrdiff_t(y) * frame.linesize[plane[3]]
    if itemsize == 1: packedRow(p, a, b, c, d, n, frame.width, unpack)
    elif itemsize == 2: packedRow(cast[ptr uint16](p), cast[ptr uint16](a), cast[ptr uint16](b), cast[ptr uint16](c), cast[ptr uint16](d), n, frame.width, unpack)
    else: packedRow(cast[ptr uint32](p), cast[ptr uint32](a), cast[ptr uint32](b), cast[ptr uint32](c), cast[ptr uint32](d), n, frame.width, unpack)
    # A row at a time, while it is still in the cache.
    if swap and unpack:
      for i in 0 ..< n:
        let q = frame.data[i] + ptrdiff_t(y) * frame.linesize[i]
        swapRow(q, csize_t(frame.width), itemsize)
    elif swap:
      swapRow(p, csize_t(frame.width) * csize_t(n), itemsize)

# The same for 4:2:2, where a pair of pixels shares a chroma sample: the
# array holds that sample for both. Without `noalias`: clang's vector code
# for this loop is a third the speed of its plain one.
proc packedRow422(p, y, u, v: ptr uint16, pairs: csize_t, unpack: bool) {.nogil, raises: [].} =
  if unpack:
    for x in csize_t(0) ..< pairs: y[2 * x] = p[6 * x]; u[x] = p[6 * x + 1]; v[x] = p[6 * x + 2]; y[2 * x + 1] = p[6 * x + 3]
  else:
    for x in csize_t(0) ..< pairs: p[6 * x] = y[2 * x]; p[6 * x + 1] = u[x]; p[6 * x + 2] = v[x]; p[6 * x + 3] = y[2 * x + 1]; p[6 * x + 4] = u[x]; p[6 * x + 5] = v[x]

proc chromaRow422(wide {.noalias.}, narrow {.noalias.}: ptr uint16, pairs: csize_t, unpack: bool) {.nogil, raises: [].} =
  if unpack:
    for x in csize_t(0) ..< pairs: narrow[x] = wide[2 * x]
  else:
    for x in csize_t(0) ..< pairs: wide[2 * x] = narrow[x]; wide[2 * x + 1] = narrow[x]

proc copyYuv422(frame: ptr lib.AVFrame, arr: ptr uint16, channelLast, unpack: bool) {.nogil, raises: [].} =
  ## Copy the planes of a 16-bit 4:2:2 `frame` to the array at `arr`, of
  ## three components a pixel, or back with `unpack`.
  let w = csize_t(frame.width)
  let h = csize_t(frame.height)
  for row in csize_t(0) ..< h:
    let y = cast[ptr uint16](frame.data[0] + ptrdiff_t(row) * frame.linesize[0])
    let u = cast[ptr uint16](frame.data[1] + ptrdiff_t(row) * frame.linesize[1])
    let v = cast[ptr uint16](frame.data[2] + ptrdiff_t(row) * frame.linesize[2])
    if channelLast:
      packedRow422(arr + row * w * 3, y, u, v, w div 2, unpack)
    else:
      let py = arr + row * w
      if unpack: memcpy(y, py, w * 2) else: memcpy(py, y, w * 2)
      chromaRow422(arr + (h + row) * w, u, w div 2, unpack)
      chromaRow422(arr + (2 * h + row) * w, v, w div 2, unpack)

proc swapFrame(frame: ptr lib.AVFrame, itemsize: cint) {.nogil, raises: [].} =
  ## Reverse the bytes of every component, `itemsize` bytes wide, of a frame
  ## whose planes are all as tall as it.
  var rowSizes: array[4, cint]
  if lib.av_image_fill_linesizes(rowSizes, cast[lib.AVPixelFormat](frame.format), frame.width) < 0:
    return
  for i in 0 ..< 4:
    if frame.data[i] != nil:
      for row in 0 ..< frame.height:
        let p = frame.data[i] + ptrdiff_t(row) * frame.linesize[i]
        swapRow(p, csize_t(rowSizes[i] div itemsize), itemsize)

proc copy_array_swapped(array: PyObject, frame: VideoFrame, bytes_per_pixel: csize_t, itemsize: cint) =
  ## Copy an array of pixels to the frame's one plane, with the bytes of
  ## every component, `itemsize` wide, reversed.
  if not array.flags.c_contiguous or not array.flags.aligned:
    copyArrayToPlane(array, VideoPlane(frame, 0), bytes_per_pixel)
    releaseGil:
      swapFrame(frame.raw, itemsize)
    return
  let raw = frame.raw
  let rowSize = csize_t(raw.width) * bytes_per_pixel
  var view: Py_buffer
  PyObject_GetBuffer(array, addr view, PyBUF_SIMPLE)
  if csize_t(view.len) >= rowSize * csize_t(raw.height):
    releaseGil:
      for row in csize_t(0) ..< csize_t(raw.height):
        swapCopyRow(raw.data[0] + ptrdiff_t(row) * raw.linesize[0], cast[ptr uint8](view.buf) + row * rowSize, rowSize div csize_t(itemsize), itemsize)
  PyBuffer_Release(addr view)

proc views_frame(array: PyObject, frame: VideoFrame): bool =
  ## Whether `array` is a view of one of `frame`'s planes.
  var base = array.base
  while base != nil:
    if base of VideoPlane:
      return cast[VideoPlane](base).frame is frame
    base = getattr(base, "base", nil)
  false

proc usefulArray(plane: VideoPlane, bytes_per_pixel: cuint = 1, dtype: PyStr = "uint8"): PyObject {.inline.} =
  ## Return the useful part of the VideoPlane as a strided array.
  ##
  ## We are simply creating a view that discards any padding which was added for
  ## alignment.
  import py/numpy as np
  let line_size = plane.frame.raw.linesize[plane.index]
  let total_line_size = abs(line_size)
  let itemsize = npDtypeSizes[dtype]
  let channels = bytes_per_pixel div itemsize
  var shape: PyObject
  var strides: PyObject
  if channels == 1:
    shape = (plane.height, plane.width)
    strides = (total_line_size, itemsize)
  else:
    shape = (plane.height, plane.width, channels)
    strides = (total_line_size, bytes_per_pixel, itemsize)
  if line_size < 0:
    let offset = (plane.height - 1) * total_line_size
    strides = (-total_line_size, *strides[1..^1])
    np.ndarray(shape, dtype = dtype, buffer = plane, offset = offset, strides = strides)
  else:
    np.ndarray(shape, dtype = dtype, buffer = plane, strides = strides)

proc fillColor(frame: VideoFrame, color: ptr uint32) =
  var linesize: array[4, ptrdiff_t]
  for i in 0 ..< 4:
    linesize[i] = frame.raw.linesize[i]
  err_check(lib.av_image_fill_color(frame.raw.data, linesize, cast[lib.AVPixelFormat](frame.raw.format), color, frame.raw.width, frame.raw.height, 0))

proc check_ndarray_shape(array: PyObject, ok: bool) =
  if not ok:
    raise ValueError(&"Unexpected numpy array shape `{array.shape}`")

type VideoFrame* {.final.} = ref object of Frame
  itsCudaCtx: OrNone[CudaContext]
  format* {.readonly.}: VideoFormat
  itsDeviceId*: cint
  isBorrowed*: bool   ## its data is the caller's memory, with no padding

proc `=cinit`(self: VideoFrame, width, height: PyObject = 0, format: PyObject = "yuv420p") =
  # setup() takes them unsigned, but AVFrame holds a C int.
  if width > high(cint) or height > high(cint):
    raise OverflowError("width and height must fit in a C int")

  self.setup(get_pix_fmt(format), width, height)

proc setup*(self: VideoFrame, format: lib.AVPixelFormat, width, height: cuint, align: cint = 16) =
  var res: cint = 0
  releaseGil:
    self.raw.width = cint(width)
    self.raw.height = cint(height)
    self.raw.format = format
    # We enforce aligned buffers, otherwise `sws_scale_frame` can perform
    # poorly or even cause out-of-bounds reads and writes. An align of 0
    # uses FFmpeg's default, which is at least as large as its SIMD width.
    if width != 0 and height != 0:
      res = lib.av_frame_get_buffer(self.raw, align)

  if res != 0:
    err_check(res)
  self.initUserAttributes()

method initUserAttributes(self: VideoFrame) =
  self.format = get_video_format(cast[lib.AVPixelFormat](self.raw.format), self.raw.width, self.raw.height)

proc `=destroy`(self: VideoFrame) =
  lib.av_frame_unref(self.raw)

proc sw_format(self: VideoFrame): OrNone[VideoFormat] {.def, property.} =
  ## For a hardware frame (e.g. ``format.name == "cuda"``), the underlying
  ## software pixel format (``nv12``, ``yuv444p``, ``p010le``, ...). ``None``
  ## for a regular software frame.
  if self.raw.hw_frames_ctx == nil:
    return nil
  let framesCtx = cast[ptr lib.AVHWFramesContext](self.raw.hw_frames_ctx.data)
  get_video_format(framesCtx.sw_format, self.raw.width, self.raw.height)

proc `=repr`(self: VideoFrame): PyStr =
  &"<av.{self.className}, pts={self.pts} {self.format.name} {self.width}x{self.height} at 0x{builtins.id(self):x}>"

proc planes(self: VideoFrame): PyTuple {.def, property.} =
  ## A tuple of :class:`.VideoPlane` objects.
  if self.raw.format == cint(lib.AV_PIX_FMT_VIDEOTOOLBOX):
    let mapped = VideoFrame(raw: lib.av_frame_alloc())
    var res: cint
    releaseGil:
      res = lib.av_hwframe_map(mapped.raw, self.raw, lib.AV_HWFRAME_MAP_READ)
    err_check(res)
    mapped.readonly = true
    mapped.initUserAttributes()
    return mapped.planes
  # We need to detect which planes actually exist, but also constrain ourselves to
  # the maximum plane count (as determined only by VideoFrames so far), in case
  # the library implementation does not set the last plane to NULL.
  var fmt = self.format
  if self.raw.hw_frames_ctx != nil:
    let framesCtx = cast[ptr lib.AVHWFramesContext](self.raw.hw_frames_ctx.data)
    fmt = get_video_format(framesCtx.sw_format, self.raw.width, self.raw.height)
  var maxPlaneCount: cint = 0
  for i in 0 ..< fmt.raw.nb_components:
    let count = fmt.raw.comp[i].plane + 1
    if maxPlaneCount < count:
      maxPlaneCount = count
  if fmt.pix_fmt == lib.AV_PIX_FMT_PAL8:
    maxPlaneCount = 2
  var planeCount: cint = 0
  while planeCount < maxPlaneCount and self.raw.extended_data[planeCount] != nil:
    planeCount += 1
  if planeCount == 1: (VideoPlane(self, 0),)
  else:
    var planes = PyList()
    for i in 0 ..< planeCount:
      planes.add VideoPlane(self, i)
    PyTuple(planes)

proc width(self: VideoFrame): cint {.def, property.} =
  ## Width of the image, in pixels.
  self.raw.width

proc height(self: VideoFrame): cint {.def, property.} =
  ## Height of the image, in pixels.
  self.raw.height

proc rotation(self: VideoFrame): cint {.def, property.} =
  ## The rotation component of the `DISPLAYMATRIX` transformation matrix.
  ##
  ## Returns:
  ##     int: The angle (in degrees) by which the transformation rotates the frame
  ##         counterclockwise. The angle will be in range [-180, 180].
  get_display_rotation(self)

proc interlaced_frame(self: VideoFrame): PyBool {.def, property.} =
  ## Is this frame an interlaced or progressive?
  PyBool(self.raw.flags and lib.AV_FRAME_FLAG_INTERLACED)

proc crop_top(self: VideoFrame): csize_t {.def, property.} =
  ## Pixels to crop from the top of the frame.
  ##
  ## Decoders apply cropping themselves unless the ``apply_cropping`` codec
  ## option is ``"0"``, in which case the crop is reported here and can be
  ## applied with :meth:`apply_cropping`.
  ##
  ## Setting a value raises :class:`ValueError` if it would leave no rows,
  ## i.e. if ``crop_top + crop_bottom`` would reach :attr:`height`. The same
  ## goes for ``crop_left + crop_right`` and :attr:`width`.
  ##
  ## Wraps :ffmpeg:`AVFrame.crop_top`.
  self.raw.crop_top

proc `crop_top=`(self: VideoFrame, value: PyObject) {.def.} =
  self.raw.crop_top = `_ check_crop`(value, self.raw.crop_bottom, self.raw.height, ("crop_top", "crop_bottom", "height"))

proc crop_bottom(self: VideoFrame): csize_t {.def, property.} =
  ## Pixels to crop from the bottom of the frame. See :attr:`crop_top`.
  ##
  ## Wraps :ffmpeg:`AVFrame.crop_bottom`.
  self.raw.crop_bottom

proc `crop_bottom=`(self: VideoFrame, value: PyObject) {.def.} =
  self.raw.crop_bottom = `_ check_crop`(value, self.raw.crop_top, self.raw.height, ("crop_bottom", "crop_top", "height"))

proc crop_left(self: VideoFrame): csize_t {.def, property.} =
  ## Pixels to crop from the left of the frame. See :attr:`crop_top`.
  ##
  ## Wraps :ffmpeg:`AVFrame.crop_left`.
  self.raw.crop_left

proc `crop_left=`(self: VideoFrame, value: PyObject) {.def.} =
  self.raw.crop_left = `_ check_crop`(value, self.raw.crop_right, self.raw.width, ("crop_left", "crop_right", "width"))

proc crop_right(self: VideoFrame): csize_t {.def, property.} =
  ## Pixels to crop from the right of the frame. See :attr:`crop_top`.
  ##
  ## Wraps :ffmpeg:`AVFrame.crop_right`.
  self.raw.crop_right

proc `crop_right=`(self: VideoFrame, value: PyObject) {.def.} =
  self.raw.crop_right = `_ check_crop`(value, self.raw.crop_left, self.raw.width, ("crop_right", "crop_left", "width"))

proc apply_cropping(self: VideoFrame, unaligned: PyObject = false) {.def.} =
  ## Crop the frame in place according to its ``crop_*`` attributes.
  ##
  ## No pixels are copied; the planes are narrowed to the cropped region and
  ## the ``crop_*`` attributes are reset to 0.
  ##
  ## For hardware frames and 1-bit formats (``monob``, ``monow``), FFmpeg only
  ## applies :attr:`crop_right` and :attr:`crop_bottom`; :attr:`crop_left` and
  ## :attr:`crop_top` are left unapplied and keep their values.
  ##
  ## By default the left edge may be moved slightly to keep plane data
  ## aligned, leaving a few extra pixels. Pass ``unaligned=True`` to crop
  ## exactly.
  ##
  ## Wraps :ffmpeg:`av_frame_apply_cropping`.
  let flags: cint = (if unaligned: lib.AV_FRAME_CROP_UNALIGNED else: 0)
  err_check(lib.av_frame_apply_cropping(self.raw, flags))
  self.initUserAttributes()

proc pict_type(self: VideoFrame): lib.AVPictureType {.def, property.} =
  ## Returns an integer that corresponds to the PictureType enum.
  ##
  ## Wraps :ffmpeg:`AVFrame.pict_type`
  ##
  ## :type: int
  self.raw.pict_type

proc `pict_type=`(self: VideoFrame, value: lib.AVPictureType) {.def.} =
  self.raw.pict_type = value

proc repeat_pict(self: VideoFrame): cint {.def, property.} =
  ## How many extra fields to show this frame for, as used by soft
  ## telecine.
  ##
  ## The frame lasts ``repeat_pict + 2`` field durations, so ``1`` on an
  ## interlaced frame means it is shown as 3 fields. Decoders set this from
  ## MPEG-2 ``repeat_first_field`` or H.264 ``pic_struct``. Few encoders
  ## read it; Intel QSV is one.
  ##
  ## Wraps :ffmpeg:`AVFrame.repeat_pict`.
  self.raw.repeat_pict

proc `repeat_pict=`(self: VideoFrame, value: PyObject) {.def.} =
  self.raw.repeat_pict = value

proc colorspace(self: VideoFrame): lib.AVColorSpace {.def, property.} =
  ## The YUV/RGB transformation matrix of the frame, as FFmpeg's raw
  ## integer value. :class:`.Colorspace` names the values.
  ##
  ## Wraps :ffmpeg:`AVFrame.colorspace`.
  ##
  ## :type: int
  self.raw.colorspace

proc `colorspace=`(self: VideoFrame, value: lib.AVColorSpace) {.def.} =
  self.raw.colorspace = value

proc color_range(self: VideoFrame): lib.AVColorRange {.def, property.} =
  ## The signal range of the frame, as FFmpeg's raw integer value.
  ## :class:`.ColorRange` names the values.
  ##
  ## Wraps :ffmpeg:`AVFrame.color_range`.
  ##
  ## :type: int
  self.raw.color_range

proc `color_range=`(self: VideoFrame, value: lib.AVColorRange) {.def.} =
  self.raw.color_range = value

proc color_trc(self: VideoFrame): lib.AVColorTransferCharacteristic {.def, property.} =
  ## The linearization function (a.k.a. transfer characteristic) of the
  ## frame, as FFmpeg's raw integer value. :class:`.ColorTrc` names the
  ## values.
  ##
  ## Wraps :ffmpeg:`AVFrame.color_trc`.
  ##
  ## :type: int
  self.raw.color_trc

proc `color_trc=`(self: VideoFrame, value: lib.AVColorTransferCharacteristic) {.def.} =
  self.raw.color_trc = value

proc color_primaries(self: VideoFrame): lib.AVColorPrimaries {.def, property.} =
  ## The RGB/XYZ matrix of the frame, as FFmpeg's raw integer value.
  ## :class:`.ColorPrimaries` names the values.
  ##
  ## Wraps :ffmpeg:`AVFrame.color_primaries`.
  ##
  ## :type: int
  self.raw.color_primaries

proc `color_primaries=`(self: VideoFrame, value: lib.AVColorPrimaries) {.def.} =
  self.raw.color_primaries = value

proc chroma_location(self: VideoFrame): lib.AVChromaLocation {.def, property.} =
  ## The position of the chroma samples relative to the luma samples, as
  ## FFmpeg's raw integer value. :class:`.ChromaLocation` names the values.
  ##
  ## Wraps :ffmpeg:`AVFrame.chroma_location`. FFmpeg spells the same field
  ## ``chroma_sample_location`` on a codec context, and so does PyAV: see
  ## :attr:`.VideoCodecContext.chroma_sample_location`.
  ##
  ## :type: int
  self.raw.chroma_location

proc `chroma_location=`(self: VideoFrame, value: lib.AVChromaLocation) {.def.} =
  self.raw.chroma_location = value

proc reformat(self: VideoFrame, args: varargs[PyObject], kwargs: PyKwargs): VideoFrame {.def.} =
  ## reformat(width=None, height=None, format=None, src_colorspace=None, dst_colorspace=None, interpolation=None, threads=None)
  ##
  ## Create a new :class:`VideoFrame` with the given width/height/format/colorspace.
  ##
  ## .. seealso:: :meth:`.VideoReformatter.reformat` for arguments.
  # One SwsContext per thread rather than per frame: FFmpeg 8's swscale
  # retains ~15MB of graph state for a context's lifetime, so a context
  # per live frame is far too expensive. See #2320.
  var reformatter: VideoReformatter = getattr(`_ thread_local`, "reformatter", nil)
  if reformatter == nil:
    reformatter = VideoReformatter()
    `_ thread_local`.reformatter = reformatter
  reformatter.reformat(self, *args, **kwargs)

proc reformat_to(self: VideoFrame, args: varargs[PyObject], kwargs: PyKwargs) {.def.} =
  ## reformat_to(out, src_colorspace=None, dst_colorspace=None, interpolation=None, threads=None)
  ##
  ## Convert this frame into ``out``, using its format, width and height.
  ##
  ## .. seealso:: :meth:`.VideoReformatter.reformat_to` for arguments.
  var reformatter: VideoReformatter = getattr(`_ thread_local`, "reformatter", nil)
  if reformatter == nil:
    reformatter = VideoReformatter()
    `_ thread_local`.reformatter = reformatter
  reformatter.reformat_to(self, *args, **kwargs)

proc to_rgb(self: VideoFrame, kwargs: PyKwargs): VideoFrame {.def.} =
  ## Get an RGB version of this frame.
  ##
  ## Any ``**kwargs`` are passed to :meth:`.VideoReformatter.reformat`.
  ##
  ## >>> frame = VideoFrame(1920, 1080)
  ## >>> frame.format.name
  ## 'yuv420p'
  ## >>> frame.to_rgb().format.name
  ## 'rgb24'
  self.reformat(format = "rgb24", **kwargs)

proc save(self: VideoFrame, filepath: PyObject, options: PyKwargs) {.def.} =
  ## Save a VideoFrame as a JPG or PNG.
  ##
  ## :param filepath: str | Path
  ## :param \**options: Encoder options, e.g. ``pred="none"`` or
  ##     ``compression_level=1`` for PNG, ``qmin=10, qmax=10`` for a JPG
  ##     with a fixed quantizer (2 is the best quality, 31 the smallest
  ##     file). Values may be numbers or bools. The PNG defaults favor file size over speed;
  ##     ``pred="none"`` is roughly 3x faster and 2x larger.
  var isJpg: bool
  let name: PyStr = PyStr(filepath)
  if name.endswith(".png"):
    isJpg = false
  elif name.endswith(".jpg") or name.endswith(".jpeg"):
    isJpg = true
  else:
    raise ValueError("filepath must end with png or jpg.")

  let encoder: PyStr = (if isJpg: "mjpeg" else: "png")
  let pix_fmt: PyStr = (if isJpg: "yuvj420p" else: "rgb24")
  from py/av/container/core import open
  with builtins.open(filepath, "w", options = {"update": "1"}) as output:
    let output_stream = output.add_stream(encoder, pix_fmt = pix_fmt, options = options)
    output_stream.cctx.width = self.width
    output_stream.cctx.height = self.height
    output.mux(output_stream.encode(self.reformat(format = pix_fmt)))
    output.mux(output_stream.encode(nil))

proc to_image(self: VideoFrame, kwargs: PyKwargs): PyObject {.def.} =
  ## Get an RGB ``PIL.Image`` of this frame.
  ##
  ## Any ``**kwargs`` are passed to :meth:`.VideoReformatter.reformat`.
  ##
  ## .. note:: PIL or Pillow must be installed.
  from py/PIL import Image
  # Pillow stores RGB as four bytes a pixel, so it copies rgb0 rows as they
  # are, where it would unpack rgb24 pixel by pixel. On Linux, though, an
  # rgb0 frame is the size of the image, and glibc gives the memory of both
  # back to the system on every call, which costs more than it saves.
  when defined(macosx):
    let plane: VideoPlane = self.reformat(format = "rgb0", **kwargs).planes[0]
    let rawMode: PyStr = "RGBX"
  else:
    let plane: VideoPlane = self.reformat(format = "rgb24", **kwargs).planes[0]
    let rawMode: PyStr = "RGB"
  # The raw decoder skips the row padding itself. For bottom-up frames
  # (negative line_size) the buffer protocol exposes rows from the lowest
  # address, which is orientation -1 to the decoder.
  let lineSize: cint = plane.line_size
  Image.frombytes("RGB", (plane.width, plane.height), plane, "raw", rawMode, abs(lineSize), (if lineSize < 0: -1 else: 1))

proc to_ndarray(self: VideoFrame, channel_last: PyObject = false, copy: PyObject = nil, kwargs: PyKwargs): PyObject {.def.} =
  ## Get a numpy array of this frame.
  ##
  ## Any ``**kwargs`` are passed to :meth:`.VideoReformatter.reformat`.
  ##
  ## The array returned is generally of dimension (height, width, channels).
  ##
  ## :param bool channel_last: If True, the shape of array will be
  ##     (height, width, channels) rather than (channels, height, width) for
  ##     the "yuv444p" and "yuvj444p" formats.
  ## :param copy: Whether the array may share memory with this frame, as for
  ##     :func:`numpy.asarray`. ``None`` (the default) returns a view when
  ##     the format allows one and a copy otherwise, so writing to the array
  ##     may change the frame. ``True`` always returns an array of its own.
  ##     ``False`` always returns a view, and raises :class:`ValueError` when
  ##     the format, or ``**kwargs``, would need the data converted.
  ##
  ## .. note:: Numpy must be installed.
  ##
  ## .. note:: For formats which return an array of ``uint16``, ``float16`` or ``float32``,
  ##     the samples will be in the system's native byte order.
  ##
  ## .. note:: For ``pal8``, an ``(image, palette)`` tuple will be returned,
  ##     with the palette being in ARGB (PyAV will swap bytes if needed).
  ##
  ## .. note:: For ``gbrp`` formats, channels are flipped to RGB order.
  let array = self.makeNdarray(channel_last, PyDict(kwargs))
  if copy == nil:
    return array
  let isTuple: bool = array of PyTuple  # pal8's (image, palette)
  var arrays = (if isTuple: array else: (array,))
  if copy:
    var copies = PyList()
    for a in arrays:
      copies.add(if views_frame(a, self): a.copy() else: a)
    arrays = copies
  else:
    for a in arrays:
      if not views_frame(a, self):
        raise ValueError(&"Cannot view this {self.format.name} frame as an array without converting it; pass copy=None or copy=True")

  if isTuple: PyTuple(arrays) else: arrays[0]

proc makeNdarray(self: VideoFrame, channel_last: PyObject, kwargs: PyDict): PyObject =
  ## `to_ndarray` without `copy`. `kwargs` is reformat()'s.
  var kwargs = kwargs
  if self.raw.hw_frames_ctx != nil and "format" notin kwargs:
    let framesCtx = cast[ptr lib.AVHWFramesContext](self.raw.hw_frames_ctx.data)
    kwargs = PyDict(kwargs)
    kwargs["format"] = get_video_format(framesCtx.sw_format, self.raw.width, self.raw.height).name
  let frame: VideoFrame = (if len(kwargs) > 0: self.reformat(**kwargs) else: self)
  if frame.raw.hw_frames_ctx != nil:
    raise ValueError("Cannot convert a hardware frame to numpy directly.")

  import py/numpy as np
  let fmt = cast[lib.AVPixelFormat](frame.raw.format)
  var info: NpInfo
  if cint(fmt) >= 0 and fmt < lib.AV_PIX_FMT_NB:
    info = npInfo[cint(fmt)]
  # Under about half a megapixel swscale runs on one thread, as the copy
  # below does, without a reformatter to set up. The copy is also the faster
  # one when the bytes have to be reversed.
  if info.packed and (info.itemsize == 1 or info.bigEndian == isBigEndian) and int64(frame.raw.width) * frame.raw.height >= 500_000:
    return frame.reformat(format = `_ packed_rgb`[frame.format.name]).to_ndarray()
  # Planes FFmpeg packs one after another, as the array holds them.
  if fmt in {lib.AV_PIX_FMT_YUV420P, lib.AV_PIX_FMT_YUVJ420P, lib.AV_PIX_FMT_YUV422P, lib.AV_PIX_FMT_YUV420P10LE}:
    assert frame.raw.width mod 2 == 0, "width has to be even for this format"
    assert frame.raw.height mod 2 == 0, "height has to be even for this format"
    let is10bit = fmt == lib.AV_PIX_FMT_YUV420P10LE
    let itemsize: cint = (if is10bit: 2 else: 1)
    let dtype: PyStr = (if is10bit: "uint16" else: "uint8")
    if frame.raw.width == 0 or frame.raw.height == 0:
      return np.empty((0, frame.raw.width), dtype = dtype)
    let size = err_check(lib.av_image_get_buffer_size(fmt, frame.raw.width, frame.raw.height, 1))
    let joined = np.empty(size div itemsize, dtype = dtype)
    var view: Py_buffer
    PyObject_GetBuffer(joined, addr view, PyBUF_WRITABLE)
    var dstData: array[4, ptr uint8]
    var dstLinesize: array[4, cint]
    let res = lib.av_image_fill_arrays(addr dstData[0], addr dstLinesize[0], cast[ptr Const[uint8]](view.buf), fmt, frame.raw.width, frame.raw.height, 1)
    if res >= 0:
      let chromaRows = (if fmt == lib.AV_PIX_FMT_YUV422P: frame.raw.height else: frame.raw.height div 2)
      releaseGil:
        for i in 0 ..< 3:
          let rows = (if i == 0: frame.raw.height else: chromaRows)
          # A plane without padding is one block, which copies faster
          # than its rows one at a time.
          if frame.raw.linesize[i] == dstLinesize[i]:
            memcpy(dstData[i], frame.raw.data[i], csize_t(rows) * csize_t(dstLinesize[i]))
          else:
            lib.av_image_copy_plane(dstData[i], dstLinesize[i], cast[ptr Const[uint8]](frame.raw.data[i]), frame.raw.linesize[i], dstLinesize[i], rows)
    PyBuffer_Release(addr view)
    err_check(res)
    return joined.reshape(-1, frame.raw.width)
  if frame.raw.width == 0 or frame.raw.height == 0:
    # No planes are allocated: return an empty array of the usual shape.
    let h = frame.raw.height
    let w = frame.raw.width
    if fmt == lib.AV_PIX_FMT_PAL8:
      return (np.empty((h, w), dtype = "uint8"), np.zeros((256, 4), dtype = "uint8"))
    if fmt == lib.AV_PIX_FMT_NV12:
      return np.empty((0, w), dtype = "uint8")
    if info.known:
      let dtype: PyStr = npDtypeNames[info.dtype]
      var channels = cint(cuint(info.itemsize) div npDtypeSizes[dtype])
      var planeCount: cint = 0
      for i in 0 ..< frame.format.raw.nb_components:
        planeCount = max(planeCount, frame.format.raw.comp[i].plane + 1)
      if planeCount > 1:
        channels = planeCount
      if channels == 1:
        return np.empty((h, w), dtype = dtype)
      if planeCount > 1 and not channel_last and fmt in {lib.AV_PIX_FMT_YUV444P, lib.AV_PIX_FMT_YUVJ444P}:
        return np.empty((channels, h, w), dtype = dtype)
      return np.empty((h, w, channels), dtype = dtype)
  let planes: PyTupleOf[VideoPlane] = frame.planes
  # cases planes are simply concatenated in shape (height, width, channels)
  if info.known:
    if fmt == lib.AV_PIX_FMT_YUYV422:
      assert frame.raw.width mod 2 == 0, "width has to be even for yuyv422"
      assert frame.raw.height mod 2 == 0, "height has to be even for yuyv422"
    let itemsize = cuint(info.itemsize)
    let dtype: PyStr = npDtypeNames[info.dtype]
    let numPlanes = csize_t(len(planes))
    var array: PyObject
    let swap = info.bigEndian != isBigEndian
    if numPlanes == 1:
      # shortcut, avoid memory copy
      array = usefulArray(planes[0], itemsize, dtype)
    else:
      # general case
      # Copying whole planes is far cheaper than interleaving them, so
      # channel-first output is built in that order.
      let channelFirst = not channel_last and fmt in {lib.AV_PIX_FMT_YUV444P, lib.AV_PIX_FMT_YUVJ444P}
      let h = csize_t(frame.raw.height)
      let w = csize_t(frame.raw.width)
      array = np.empty((if channelFirst: (numPlanes, h, w) else: (h, w, numPlanes)), dtype = dtype)
      let isGbr = info.gbr
      if not channelFirst and numPlanes >= 3:
        var view: Py_buffer
        PyObject_GetBuffer(array, addr view, PyBUF_WRITABLE)
        releaseGil:
          copyPacked(frame.raw, cast[ptr uint8](view.buf), cint(numPlanes), cint(itemsize), isGbr, false, swap)
        PyBuffer_Release(addr view)
        return array
      else:
        for i in 0 ..< numPlanes:
          # The planes of gbr hold channels 1, 2 and 0 of rgb.
          let plane_array = usefulArray(planes[(if isGbr and i < 3: (i + 2) mod 3 else: i)], itemsize, dtype)
          if channelFirst:
            array[i] = plane_array
          else:
            array[0..^1, 0..^1, i] = plane_array
    return byteswap_array(array, info.bigEndian)
  # special cases
  if fmt == lib.AV_PIX_FMT_YUV422P10LE:
    assert frame.raw.width mod 2 == 0, "width has to be even for this format"
    assert frame.raw.height mod 2 == 0, "height has to be even for this format"
    # Every chroma sample is given to the two pixels it covers.
    let h = csize_t(frame.raw.height)
    let w = csize_t(frame.raw.width)
    let last: bool = channel_last
    let array = (if last: np.empty((h, w, 3), dtype = "uint16") else: np.empty((3, h, w), dtype = "uint16"))
    var view: Py_buffer
    PyObject_GetBuffer(array, addr view, PyBUF_WRITABLE)
    releaseGil:
      copyYuv422(frame.raw, cast[ptr uint16](view.buf), last, false)
    PyBuffer_Release(addr view)
    return array
  if fmt == lib.AV_PIX_FMT_PAL8:
    let image = usefulArray(planes[0])
    let palette = np.frombuffer(planes[1], "i4").astype(">i4").reshape(-1, 1).view(np.uint8)
    return (image, palette)
  if fmt == lib.AV_PIX_FMT_NV12:
    return np.hstack([usefulArray(planes[0]).reshape(-1), usefulArray(planes[1], 2).reshape(-1)]).reshape(-1, frame.raw.width)
  raise ValueError(&"Conversion to numpy array with format `{frame.format.name}` is not yet supported")

proc set_image(self: VideoFrame, img: PyObject) {.def.} =
  ## Update content from a ``PIL.Image``.
  var img = img
  if self.format.name != "rgb24":
    raise ValueError(&"set_image() needs an rgb24 frame, not {self.format.name}")

  if img.size[0] != self.raw.width or img.size[1] != self.raw.height:
    raise ValueError(&"the image is {img.size[0]}x{img.size[1]}, but the frame is {self.raw.width}x{self.raw.height}")

  if img.mode != "RGB":
    img = img.convert("RGB")
  copyBytesToPlane(img.tobytes(), self.planes[0], 3, false, false)

proc from_image(_: typedesc[VideoFrame], img: PyObject): VideoFrame {.def.} =
  ## Construct a frame from a ``PIL.Image``.
  result = VideoFrame(img.size[0], img.size[1], "rgb24")
  result.set_image(img)

proc from_numpy_buffer(_: typedesc[VideoFrame], array: PyObject, format: PyStr = "rgb24", width: PyObject = 0): VideoFrame {.def.} =
  ## Construct a frame from a numpy buffer.
  ##
  ## :param int width: optional width of actual image, if different from the array width.
  ##
  ## .. note:: For formats which expect an array of ``uint16``, ``float16`` or ``float32``,
  ##     the samples must be in the system's native byte order.
  ##
  ## .. note:: for ``gbrp`` formats, channels are assumed to be given in RGB order.
  ##
  ## .. note:: For formats where width of the array is not the same as the width of the image,
  ## for example with yuv420p images the UV rows at the bottom have padding bytes in the middle of the
  ## row as well as at the end. To cope with these, callers need to be able to pass the actual width.
  var width = width
  var array = array
  import py/numpy as np
  var height = array.shape[0]
  if not width:
    width = array.shape[1]
  var linesizes: PyTuple
  if format in {"rgb24", "bgr24"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (3, 1):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgb48le", "rgb48be", "bgr48le", "bgr48be"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (6, 2):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgbf32le", "rgbf32be"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (12, 4):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgba", "bgra", "argb", "abgr"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (4, 1):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgba64le", "rgba64be", "bgra64le", "bgra64be"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (8, 2):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgbaf16le", "rgbaf16be"}:
    check_ndarray(array, "float16", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (8, 2):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"rgbaf32le", "rgbaf32be"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (16, 4):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"gray", "gray8", "rgb8", "bgr8", "bayer_bggr8", "bayer_gbrg8", "bayer_grbg8", "bayer_rggb8"}:
    check_ndarray(array, "uint8", 2)
    if array.strides[1] != 1:
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"gray9be", "gray9le", "gray10be", "gray10le", "gray12be", "gray12le", "gray14be", "gray14le", "gray16be", "gray16le", "bayer_bggr16be", "bayer_bggr16le", "bayer_gbrg16be", "bayer_gbrg16le", "bayer_grbg16be", "bayer_grbg16le", "bayer_rggb16be", "bayer_rggb16le"}:
    check_ndarray(array, "uint16", 2)
    if array.strides[1] != 2:
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"grayf32le", "grayf32be"}:
    check_ndarray(array, "float32", 2)
    if array.strides[1] != 4:
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0],)
  elif format in {"gbrp"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (3, 1):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 3, array.strides[0] div 3, array.strides[0] div 3)
  elif format in {"gbrp9be", "gbrp9le", "gbrp10be", "gbrp10le", "gbrp12be", "gbrp12le", "gbrp14be", "gbrp14le", "gbrp16be", "gbrp16le"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (6, 2):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 3, array.strides[0] div 3, array.strides[0] div 3)
  elif format in {"gbrpf32be", "gbrpf32le"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    if array.strides[1..^1] != (12, 4):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 3, array.strides[0] div 3, array.strides[0] div 3)
  elif format in {"gbrap"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (4, 1):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4)
  elif format in {"gbrap10be", "gbrap10le", "gbrap12be", "gbrap12le", "gbrap14be", "gbrap14le", "gbrap16be", "gbrap16le"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (8, 2):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4)
  elif format in {"gbrapf32be", "gbrapf32le"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    if array.strides[1..^1] != (16, 4):
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    linesizes = (array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4, array.strides[0] div 4)
  elif format in {"yuv420p", "yuvj420p", "nv12"}:
    check_ndarray(array, "uint8", 2)
    check_ndarray_shape(array, array.shape[0] mod 3 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    height = height * 2 div 3
    if array.strides[1] != 1:
      raise ValueError("provided array does not have C_CONTIGUOUS rows")

    if format in {"yuv420p", "yuvj420p"}:
      # For YUV420 planar formats, the UV plane stride is always half the Y stride.
      linesizes = (array.strides[0], array.strides[0] div 2, array.strides[0] div 2)
    else:
      # Planes where U and V are interleaved have the same stride as Y.
      linesizes = (array.strides[0], array.strides[0])
  else:
    raise ValueError(&"Conversion from numpy array with format `{format}` is not yet supported")

  if format.startswith("gbrap"):
    # rgba -> gbra
    array = np.ascontiguousarray(np.moveaxis(array[Ellipsis, [1, 2, 0, 3]], -1, 0))
  elif format.startswith("gbrp"):
    # rgb -> gbr
    array = np.ascontiguousarray(np.moveaxis(array[Ellipsis, [1, 2, 0]], -1, 0))
  if format.startswith("gbr"):
    # The planar copy drops any row padding the input had.
    linesizes = (array.strides[1],) * array.shape[0]
  result = VideoFrame(raw: lib.av_frame_alloc())
  result.`_ image_fill_pointers_numpy`(array, width, height, linesizes, format)

proc paddedCopy*(frame: VideoFrame): VideoFrame =
  ## A copy of a frame whose data is the caller's memory. swscale reads a
  ## narrow row in blocks that run past its end, and that memory has no
  ## padding there.
  result = VideoFrame(raw: lib.av_frame_alloc())
  result.raw.format = frame.raw.format
  result.raw.width = frame.raw.width
  result.raw.height = frame.raw.height
  err_check(lib.av_frame_get_buffer(result.raw, 0))
  err_check(lib.av_frame_copy(result.raw, frame.raw))
  err_check(lib.av_frame_copy_props(result.raw, frame.raw))

proc needsPadding*(frame: VideoFrame): bool =
  frame.isBorrowed and frame.raw.width < 16

proc `_ image_fill_pointers_numpy`(self: VideoFrame, buffer, width, height: PyObject, linesizes: PyTuple, format: PyObject) {.def.} =
  # If you want to use the numpy notation, then you need to include the following lines at the top of the file:
  #      cimport numpy as cnp
  #      cnp.import_array()
  # And add the numpy include directories to the setup.py files
  # hint np.get_include()
  # cdef cnp.ndarray[
  #     dtype=cnp.uint8_t, ndim=1,
  #     negative_indices=False, mode='c'] c_buffer
  # c_buffer = buffer.reshape(-1)
  # c_ptr = &c_buffer[0]
  # c_ptr = <uint8_t*> (<void*>(buffer.ctypes.data))
  # Using buffer.ctypes.data helps avoid any kind of usage of the c-api from
  # numpy, which avoid the need to add numpy as a compile time dependency.
  let cData: Py_ssize_t = buffer.ctypes.data
  let cPtr = cast[ptr uint8](cData)
  let cFormat = get_pix_fmt(format)
  # Each row of `width` pixels must fit in the array's rows, or FFmpeg
  # reads past the end of the buffer.
  var minLinesizes: array[4, cint]
  err_check(lib.av_image_fill_linesizes(minLinesizes, cFormat, width))
  for i, linesize in linesizes:
    if minLinesizes[i] > linesize:
      raise ValueError(&"width {width} needs {minLinesizes[i]} bytes per row in plane {i}, but the array's rows are {linesize} bytes")

  lib.av_frame_unref(self.raw)
  # Hold on to a reference for the numpy buffer so that it doesn't get accidentally garbage collected
  self.raw.format = cFormat
  self.raw.width = width
  self.raw.height = height
  for i, linesize in linesizes:
    self.raw.linesize[i] = linesize
  var required: Py_ssize_t = err_check(lib.av_image_fill_pointers(self.raw.data, cast[lib.AVPixelFormat](self.raw.format), self.raw.height, cPtr, self.raw.linesize))
  # The last row ends at its last pixel: a view's row padding there may be
  # past the end of the memory.
  let last = len(linesizes) - 1
  if required > 0:
    required -= self.raw.linesize[last] - minLinesizes[last]
  # The planes may use memory of the array this one is a view of (yuv420p
  # chroma rows in the padding of the array's rows), but no more than that.
  import py/numpy as np
  var root = buffer
  var owner: PyObject = root.base
  while owner != nil:
    if not isinstance(owner, np.ndarray):
      owner = getattr(owner, "base", nil)   # as_strided() puts a holder between
      if not isinstance(owner, np.ndarray):
        break
    root = owner
    owner = root.base
  # Memory that is not an array's (a bytearray, an mmap) counts in full.
  var known = true
  owner = root.base
  if owner != nil:
    try:
      root = np.frombuffer(owner, np.uint8)
    except Exception:
      known = false
  let rootData: Py_ssize_t = root.ctypes.data
  var available: Py_ssize_t = rootData - cData + root.itemsize
  let ndim: int = root.ndim
  for i in 0 ..< ndim:
    let stride: Py_ssize_t = root.strides[i]
    let count: Py_ssize_t = root.shape[i]
    if stride > 0:
      available += (count - 1) * stride
  if root.size == 0:
    available = 0
  if known and required > available:
    raise ValueError(&"the frame needs {required} bytes of the array's memory, which has {available}")

  let py_buf = cast[PyObject](buffer)
  # The data is borrowed from the array, which may be read-only. (Read this,
  # which may raise, before taking the reference FFmpeg's buffer will own.)
  self.readonly = not buffer.flags.writeable
  Py_INCREF(py_buf)
  self.raw.buf[0] = lib.av_buffer_create(cPtr, csize_t(required), numpyAvbufferFree, cast[pointer](py_buf), (if self.readonly: lib.AV_BUFFER_FLAG_READONLY else: 0))
  if self.raw.buf[0] == nil:
    Py_DECREF(py_buf)
    raise MemoryError("av_buffer_create failed")

  self.isBorrowed = true
  self.initUserAttributes()

proc from_ndarray(_: typedesc[VideoFrame], array: PyObject, format: PyStr = "rgb24", channel_last: PyObject = false): VideoFrame {.def.} =
  ## Construct a frame from a numpy array.
  ##
  ## :param bool channel_last: If False (default), the shape for the yuv444p and yuvj444p
  ##     is given by (channels, height, width) rather than (height, width, channels).
  ##
  ## .. note:: For formats which expect an array of ``uint16``, ``float16`` or ``float32``,
  ##     the samples must be in the system's native byte order.
  ##
  ## .. note:: for ``pal8``, an ``(image, palette)`` pair must be passed. `palette` must
  ##     have shape (256, 4) and is given in ARGB format (PyAV will swap bytes if needed).
  ##
  ## .. note:: for ``gbrp`` formats, channels are assumed to be given in RGB order.
  var array = array
  import py/numpy as np
  # case layers are concatenated
  let planeInfo: PyObject = `_ plane_per_channel_fmts`.get(format)
  if planeInfo != nil:
    let channels: int = planeInfo[0]
    let itemsize: int = planeInfo[1]
    let dtype: PyObject = planeInfo[2]
    if array.ndim == 2:
      # (height, width) -> (height, width, 1)
      array = array[0..^1, 0..^1, nil]
    check_ndarray(array, dtype, 3)
    if not channel_last and format in {"yuv444p", "yuvj444p"}:
      array = np.moveaxis(array, 0, 2)  # (channels, h, w) -> (h, w, channels)
    check_ndarray_shape(array, array.shape[2] == channels)
    let height: int = array.shape[0]
    let width: int = array.shape[1]
    result = VideoFrame(width, height, format)
    let isGbr: bool = format.startswith("gbr")
    let nbChannels = cint(channels)
    let componentSize = cint(itemsize)
    # The frame's own bytes are reversed once they are copied.
    let swap = componentSize > 1 and format.endswith("be") != isBigEndian
    if swap and nbChannels == 1:
      copy_array_swapped(array, result, csize_t(componentSize), componentSize)
      return
    if nbChannels >= 3 and result.raw.width > 0 and result.raw.height > 0 and array.flags.c_contiguous and array.flags.aligned:
      var view: Py_buffer
      PyObject_GetBuffer(array, addr view, PyBUF_SIMPLE)
      releaseGil:
        copyPacked(result.raw, cast[ptr uint8](view.buf), nbChannels, componentSize, isGbr, true, swap)
      PyBuffer_Release(addr view)
      return
    # not inplace to avoid bad surprises
    for i in 0 ..< nbChannels:
      # The planes of gbr hold channels 1, 2 and 0 of rgb.
      let channel: cint = (if isGbr and i < 3: (i + 1) mod 3 else: i)
      copyArrayToPlane(array[0..^1, 0..^1, channel], VideoPlane(result, i), csize_t(componentSize))
    if swap:
      releaseGil:
        swapFrame(result.raw, componentSize)
    return
  # other cases
  if format == "pal8":
    let (image, palette) = array
    check_ndarray(image, "uint8", 2)
    check_ndarray(palette, "uint8", 2)
    check_ndarray_shape(palette, palette.shape == (256, 4))
    result = VideoFrame(image.shape[1], image.shape[0], format)
    if image.size == 0:
      return  # no planes are allocated, the palette's included
    copyArrayToPlane(image, VideoPlane(result, 0), 1)
    VideoPlane(result, 1).update(palette.view(">i4").astype("i4").tobytes())
    return
  elif format in {"yuv420p", "yuvj420p"}:
    check_ndarray(array, "uint8", 2)
    check_ndarray_shape(array, array.shape[0] mod 3 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    result = VideoFrame(array.shape[1], array.shape[0] * 2 div 3, format)
    copy_array_to_frame(array, result)
    return
  elif format == "yuv420p10le":
    check_ndarray(array, "uint16", 2)
    check_ndarray_shape(array, array.shape[0] mod 3 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    result = VideoFrame(array.shape[1], array.shape[0] * 2 div 3, format)
    copy_array_to_frame(array, result)
    return
  elif format == "yuv422p":
    check_ndarray(array, "uint8", 2)
    check_ndarray_shape(array, array.shape[0] mod 4 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    result = VideoFrame(array.shape[1], array.shape[0] div 2, format)
    copy_array_to_frame(array, result)
    return
  elif format == "yuv422p10le":
    if not isinstance(array, np.ndarray) or array.dtype != np.uint16:
      raise ValueError("Array must be uint16 type")

    let last: bool = array.ndim == 3 and channel_last and array.shape[2] == 3
    if array.ndim != 3 or (not last and array.shape[0] != 3):
      raise ValueError("Array must have shape (3, height, width) or (height, width, 3)")

    let height: int = array.shape[(if last: 0 else: 1)]
    let width: int = array.shape[(if last: 1 else: 2)]
    if width mod 2 != 0 or height mod 2 != 0:
      raise ValueError("Width and height must be even")

    result = VideoFrame(width, height, format)
    if not array.flags.c_contiguous:
      array = array.copy()
    # The chroma of every other column is kept.
    var view: Py_buffer
    PyObject_GetBuffer(array, addr view, PyBUF_SIMPLE)
    releaseGil:
      copyYuv422(result.raw, cast[ptr uint16](view.buf), last, true)
    PyBuffer_Release(addr view)
    return
  elif format == "yuyv422":
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[0] mod 2 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    check_ndarray_shape(array, array.shape[2] == 2)
  elif format in {"rgb24", "bgr24"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
  elif format in {"argb", "rgba", "abgr", "bgra"}:
    check_ndarray(array, "uint8", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
  elif format in {"rgb48be", "rgb48le", "bgr48be", "bgr48le"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    result = VideoFrame(array.shape[1], array.shape[0], format)
    if format.endswith("be") != isBigEndian:
      copy_array_swapped(array, result, 6, 2)
    else:
      copyArrayToPlane(array, VideoPlane(result, 0), 6)
    return
  elif format in {"rgbf32be", "rgbf32le"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 3)
    result = VideoFrame(array.shape[1], array.shape[0], format)
    if format.endswith("be") != isBigEndian:
      copy_array_swapped(array, result, 12, 4)
    else:
      copyArrayToPlane(array, VideoPlane(result, 0), 12)
    return
  elif format in {"rgba64be", "rgba64le", "bgra64be", "bgra64le"}:
    check_ndarray(array, "uint16", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    result = VideoFrame(array.shape[1], array.shape[0], format)
    if format.endswith("be") != isBigEndian:
      copy_array_swapped(array, result, 8, 2)
    else:
      copyArrayToPlane(array, VideoPlane(result, 0), 8)
    return
  elif format in {"rgbaf16be", "rgbaf16le"}:
    check_ndarray(array, "float16", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    result = VideoFrame(array.shape[1], array.shape[0], format)
    if format.endswith("be") != isBigEndian:
      copy_array_swapped(array, result, 8, 2)
    else:
      copyArrayToPlane(array, VideoPlane(result, 0), 8)
    return
  elif format in {"rgbaf32be", "rgbaf32le"}:
    check_ndarray(array, "float32", 3)
    check_ndarray_shape(array, array.shape[2] == 4)
    result = VideoFrame(array.shape[1], array.shape[0], format)
    if format.endswith("be") != isBigEndian:
      copy_array_swapped(array, result, 16, 4)
    else:
      copyArrayToPlane(array, VideoPlane(result, 0), 16)
    return
  elif format == "nv12":
    check_ndarray(array, "uint8", 2)
    check_ndarray_shape(array, array.shape[0] mod 3 == 0)
    check_ndarray_shape(array, array.shape[1] mod 2 == 0)
    result = VideoFrame(array.shape[1], array.shape[0] * 2 div 3, format)
    copy_array_to_frame(array, result)
    return
  else:
    raise ValueError(&"Conversion from numpy array with format `{format}` is not yet supported")

  result = VideoFrame(array.shape[1], array.shape[0], format)
  copy_array_to_frame(array, result)

proc from_bytes(_: typedesc[VideoFrame], img_bytes: PyBytes, width, height: PyInt, format: PyStr = "rgba", flip_horizontal, flip_vertical: bool = false): VideoFrame {.def.} =
  ## Create a frame from raw, tightly-packed pixel bytes.
  ##
  ## :param bytes img_bytes: The raw pixel data, with no stride padding.
  ## :param format: ``'rgba'``, or one of the supported Bayer formats (e.g.
  ##     ``'bayer_bggr8'``).
  ## :param bool flip_horizontal: Mirror the image left-to-right while copying.
  ## :param bool flip_vertical: Mirror the image top-to-bottom while copying.
  result = VideoFrame(width, height, format)
  if format == "rgba":
    copyBytesToPlane(img_bytes, VideoPlane(result, 0), 4, flip_horizontal, flip_vertical)
  elif format in {"bayer_bggr8", "bayer_rggb8", "bayer_gbrg8", "bayer_grbg8", "bayer_bggr16le", "bayer_rggb16le", "bayer_gbrg16le", "bayer_grbg16le", "bayer_bggr16be", "bayer_rggb16be", "bayer_gbrg16be", "bayer_grbg16be"}:
    copyBytesToPlane(img_bytes, VideoPlane(result, 0), csize_t(if format.endswith("8"): 1 else: 2), flip_horizontal, flip_vertical)
  else:
    raise NotImplementedError(&"Format '{format}' is not supported.")

proc solid(_: typedesc[VideoFrame], width, height: PyInt, color: PyObject = "black", format: PyObject = "yuv420p"): VideoFrame {.def.} =
  ## Create a frame filled with a single color.
  ##
  ## :param color: A color FFmpeg can parse, like ``"red"``, ``"#ff8000"``, or
  ##     ``"white@0.5"``; or an ``(r, g, b)`` or ``(r, g, b, a)`` tuple of ints
  ##     from 0 to 255.
  ## :param format: The pixel format. The color is converted to it the same
  ##     way :meth:`reformat` converts an RGB frame.
  ##
  ## >>> frame = VideoFrame.solid(64, 64, "red", "rgb24")
  ## >>> bytes(frame.planes[0])[:3]
  ## b'\xff\x00\x00'
  var rgba: array[4, uint8]
  if isinstance(color, PyStr):
    if lib.av_parse_color(rgba, color, -1, nil) < 0:
      raise ValueError(&"Invalid color {color!r}")
  else:
    var values = PyTuple(color)
    if len(values) == 3:
      values += (255,)
    var valid = len(values) == 4
    if valid:
      for v in values:
        if not (0 <= v and v <= 255):
          valid = false
          break
    if not valid:
      raise ValueError(&"Expected an (r, g, b) or (r, g, b, a) tuple of 0-255, got {color!r}")

    for i in 0 ..< 4:
      rgba[i] = values[i]
  result = VideoFrame(width, height, format)
  let desc: ptr Const[lib.AVPixFmtDescriptor] = lib.av_pix_fmt_desc_get(cast[lib.AVPixelFormat](result.raw.format))
  if (desc.flags and (lib.AV_PIX_FMT_FLAG_PAL or lib.AV_PIX_FMT_FLAG_BAYER)) != 0:
    raise ValueError(&"Cannot fill format '{format}' with a solid color")

  # Let swscale convert a small RGBA block, so the result matches what
  # reformat() would produce, then copy its components across the frame
  # without converting every pixel. 16x16 covers any chroma subsampling.
  var color32: array[4, uint32]
  for i in 0 ..< 4:
    color32[i] = rgba[i]
  var `block`: VideoFrame = VideoFrame(16, 16, "rgba")
  fillColor(`block`, color32)
  `block` = `block`.reformat(format = format)
  for i in 0 ..< desc.nb_components:
    lib.av_read_image_line2(addr color32[i], cast[ptr ptr Const[uint8]](addr `block`.raw.data[0]), cast[ptr Const[cint]](addr `block`.raw.linesize[0]), desc, 0, 0, cint(i), 1, 0, 4)
  fillColor(result, color32)
  result.raw.colorspace = `block`.raw.colorspace
  result.raw.color_range = `block`.raw.color_range

proc from_dlpack(_: typedesc[VideoFrame], planes: PyObject, format: PyStr = "nv12", width, height: PyInt = 0, stream: PyObject = nil, device_id: OrNone[PyInt] = nil, primary_ctx: OrNone[PyBool] = nil, cuda_context: PyObject = nil, current_ctx: OrNone[PyBool] = nil): VideoFrame {.def.} =
  ## Import one or more DLPack-capable tensors as the planes of a frame,
  ## without copying CPU data or GPU data already on the right CUDA device.
  ##
  ## :param planes: A single DLPack-capable object, or one per plane (e.g.
  ##     Y and UV for ``'nv12'``).
  ## :param format: The pixel format the planes represent.
  ## :param int width: Required unless it can be read from the tensors.
  ## :param int height: Required unless it can be read from the tensors.
  ## :param stream: A CUDA stream to synchronize with before reading the
  ##     tensors.
  ## :param int device_id: The expected CUDA device; inferred from the
  ##     tensors if omitted.
  ## :param cuda_context: A :class:`CudaContext` to use, built from
  ##     `device_id`, `primary_ctx` and `current_ctx` if omitted.
  var planes = planes
  var device_id = device_id
  var width = width
  var height = height
  if not (planes of PyTuple or planes of PyList):
    planes = (planes,)
  let swFmt = get_pix_fmt(format)
  let nv12 = get_pix_fmt("nv12")
  let p010le = get_pix_fmt("p010le")
  let p016le = get_pix_fmt("p016le")
  if swFmt notin (nv12, p010le, p016le):
    return VideoFrame.`_ from_dlpack_planar`(planes, swFmt, format, width, height, stream, device_id)
  if len(planes) != 2:
    raise ValueError("from_dlpack currently supports 2-plane formats only (nv12/p010le/p016le)")

  let expected_bits = (if swFmt == nv12: 8 else: 16)
  let itemsize = (if expected_bits == 8: 1 else: 2)
  var m0: ptr DLManagedTensor = nil
  var m1: ptr DLManagedTensor = nil
  var frame: OrNone[VideoFrame] = nil
  try:
    m0 = consumeDlpack(planes[0], stream)
    m1 = consumeDlpack(planes[1], stream)
    let dev_type0 = m0.dl_tensor.device_type
    let dev_type1 = m1.dl_tensor.device_type
    if dev_type0 != dev_type1:
      raise ValueError("plane tensors must have the same device_type")

    if dev_type0 notin (kCuda, kCPU):
      raise NotImplementedError("only CPU and CUDA DLPack tensors are supported")

    let dev0 = m0.dl_tensor.device_id
    let dev1 = m1.dl_tensor.device_id
    if dev0 != dev1:
      raise ValueError("plane tensors must be on the same CUDA device")

    if dev_type0 == kCuda:
      if device_id == nil:
        device_id = dev0
      elif device_id != dev0:
        raise ValueError("device_id does not match the DLPack tensor device_id")
    else:
      if device_id != nil and device_id != 0:
        raise ValueError("device_id must be 0 for CPU tensors")

      device_id = 0
    if dev_type0 == kCPU and (dev0 != 0 or dev1 != 0):
      raise ValueError("CPU DLPack tensors must have device_id == 0")

    if m0.dl_tensor.dtype.code != kUInt or m0.dl_tensor.dtype.bits != expected_bits or m0.dl_tensor.dtype.lanes != 1:
      raise TypeError("unexpected dtype for plane 0")

    if m1.dl_tensor.dtype.code != kUInt or m1.dl_tensor.dtype.bits != expected_bits or m1.dl_tensor.dtype.lanes != 1:
      raise TypeError("unexpected dtype for plane 1")

    if m0.dl_tensor.ndim != 2:
      raise ValueError("plane 0 must be 2D (H, W)")

    let y_h = cast[int64](m0.dl_tensor.shape[0])
    let y_w = cast[int64](m0.dl_tensor.shape[1])
    if width == 0 and height == 0:
      width = cast[PyInt](y_w)
      height = cast[PyInt](y_h)
    elif width == 0 or height == 0:
      raise ValueError("either specify both width/height or neither")
    else:
      if y_w != width or y_h != height:
        raise ValueError("plane 0 shape does not match width/height")

    if width mod 2 or height mod 2:
      raise ValueError("width/height must be even for nv12/p010le/p016le")

    var y_pitch_elems: int64
    if m0.dl_tensor.strides != nil:
      if m0.dl_tensor.strides[1] != 1:
        raise ValueError("plane 0 must be contiguous in the last dimension")

      y_pitch_elems = cast[int64](m0.dl_tensor.strides[0])
    else:
      y_pitch_elems = cast[int64](width)
    let y_linesize = cast[PyInt](y_pitch_elems * itemsize)
    let uv_ndim = m1.dl_tensor.ndim
    let uv_h_expected = height div 2
    var uv_pitch_elems: int64
    var uv_h: PyInt
    if uv_ndim == 2:
      uv_h = cast[PyInt](m1.dl_tensor.shape[0])
      let uv_w = cast[PyInt](m1.dl_tensor.shape[1])
      if uv_h != uv_h_expected or uv_w != width:
        raise ValueError("plane 1 must have shape (H/2, W) for 2D UV")

      if m1.dl_tensor.strides != nil:
        if m1.dl_tensor.strides[1] != 1:
          raise ValueError("plane 1 must be contiguous in the last dimension")

        uv_pitch_elems = cast[int64](m1.dl_tensor.strides[0])
      else:
        uv_pitch_elems = cast[int64](uv_w)
    elif uv_ndim == 3:
      uv_h = cast[PyInt](m1.dl_tensor.shape[0])
      let uv_w2 = cast[PyInt](m1.dl_tensor.shape[1])
      let uv_c = cast[PyInt](m1.dl_tensor.shape[2])
      if uv_h != uv_h_expected or uv_w2 != width div 2 or uv_c != 2:
        raise ValueError("plane 1 must have shape (H/2, W/2, 2) for 3D UV")

      if m1.dl_tensor.strides != nil:
        if m1.dl_tensor.strides[2] != 1 or m1.dl_tensor.strides[1] != 2:
          raise ValueError("unexpected UV plane strides for (H/2, W/2, 2)")

        uv_pitch_elems = cast[int64](m1.dl_tensor.strides[0])
      else:
        uv_pitch_elems = cast[int64](width)
    else:
      raise ValueError("plane 1 must be 2D or 3D")

    let uv_linesize = cast[PyInt](uv_pitch_elems * itemsize)
    frame = VideoFrame(raw: lib.av_frame_alloc())
    frame.raw.width = width
    frame.raw.height = height
    if dev_type0 == kCuda:
      var ctx: CudaContext
      var framesRef: ptr lib.AVBufferRef
      if cuda_context == nil:
        ctx = CudaContext(device_id = device_id, primary_ctx = (if primary_ctx == nil: not current_ctx else: primary_ctx), current_ctx = PyBool(current_ctx))
      else:
        if not (cuda_context of CudaContext):
          raise TypeError("cuda_context must be a CudaContext")

        if PyInt(cuda_context.device_id) != PyInt(device_id):
          raise ValueError("cuda_context.device_id does not match the DLPack tensor device_id")

        if primary_ctx != nil and PyBool(cuda_context.primary_ctx) != PyBool(primary_ctx):
          raise ValueError("cuda_context.primary_ctx does not match primary_ctx")

        if current_ctx != nil and PyBool(cuda_context.current_ctx) != PyBool(current_ctx):
          raise ValueError("cuda_context.current_ctx does not match current_ctx")

        ctx = cast[CudaContext](cuda_context)
      framesRef = ctx.get_frames_ctx(swFmt, width, height)
      frame.raw.format = get_pix_fmt("cuda")
      frame.raw.hw_frames_ctx = framesRef
      frame.itsDeviceId = device_id
      frame.itsCudaCtx = ctx
    else:
      frame.raw.format = swFmt
    let y_ptr = cast[ptr uint8](m0.dl_tensor.data) + cast[csize_t](m0.dl_tensor.byte_offset)
    let uv_ptr = cast[ptr uint8](m1.dl_tensor.data) + cast[csize_t](m1.dl_tensor.byte_offset)
    let readonly = dlpackReadonly(planes[0]) or dlpackReadonly(planes[1])
    let bufFlags: cint = (if readonly: lib.AV_BUFFER_FLAG_READONLY else: 0)
    frame.readonly = readonly
    frame.isBorrowed = dev_type0 == kCPU
    frame.raw.buf[0] = dlpackBuffer(m0, y_ptr, y_linesize, width * itemsize, height, bufFlags)
    frame.raw.data[0] = y_ptr
    frame.raw.linesize[0] = y_linesize
    m0 = nil
    frame.raw.buf[1] = dlpackBuffer(m1, uv_ptr, uv_linesize, width * itemsize, height div 2, bufFlags)
    frame.raw.data[1] = uv_ptr
    frame.raw.linesize[1] = uv_linesize
    m1 = nil
    frame.initUserAttributes()
    return frame
  except Exception:
    if frame != nil:
      lib.av_frame_unref(frame.raw)
    if m0 != nil and m0.deleter != nil:
      m0.deleter(m0)
    if m1 != nil and m1.deleter != nil:
      m1.deleter(m1)
    raise

proc `_ from_dlpack_planar`(_: typedesc[VideoFrame], planes: PyObject, sw_fmt: lib.AVPixelFormat, format, width, height, stream, device_id: PyObject): VideoFrame {.def.} =
  var width = width
  var height = height
  # CPU-only import for planar formats whose planes each hold a single
  # component: yuv420p/yuv422p/yuv444p, gray, gbrp, and their 16-bit
  # little-endian variants. nv12/p010le/p016le keep their dedicated
  # 2-plane path in from_dlpack().
  let desc: ptr Const[lib.AVPixFmtDescriptor] = lib.av_pix_fmt_desc_get(sw_fmt)
  if desc == nil:
    raise NotImplementedError(&"unknown pixel format {format!r}")

  if (desc.flags and (lib.AV_PIX_FMT_FLAG_BITSTREAM or lib.AV_PIX_FMT_FLAG_PAL or lib.AV_PIX_FMT_FLAG_BAYER)) != 0:
    raise NotImplementedError(&"from_dlpack does not support bitstream, palette, or Bayer formats ({format!r})")

  var nbPlanes: cint = 0
  for i in 0 ..< desc.nb_components:
    if cast[cint](desc.comp[i].plane) + 1 > nbPlanes:
      nbPlanes = desc.comp[i].plane + 1
  var count: cint
  var comp_of_plane: PyList = [0] * nbPlanes
  for p in 0 ..< nbPlanes:
    count = 0
    for i in 0 ..< desc.nb_components:
      if cast[cint](desc.comp[i].plane) == p:
        comp_of_plane[p] = i
        count += 1
    if count != 1:
      raise NotImplementedError(&"from_dlpack supports nv12/p010le/p016le and planar single-component formats; {format!r} is not supported")

  if len(planes) != nbPlanes:
    raise ValueError(&"{format!r} requires {nbPlanes} plane(s), got {len(planes)}")

  let itemsize: cint = desc.comp[0].step
  if itemsize != 1 and itemsize != 2:
    raise NotImplementedError("only 8- and 16-bit components are supported for DLPack import")

  if itemsize == 2 and (desc.flags and lib.AV_PIX_FMT_FLAG_BE) != 0:
    raise NotImplementedError("big-endian formats are not supported for DLPack import")

  let expectedBits = itemsize * 8
  let isFloat = (desc.flags and lib.AV_PIX_FMT_FLAG_FLOAT) != 0
  let expectedCode = (if isFloat: kFloat else: kUInt)
  if device_id != nil and device_id != 0:
    raise ValueError("device_id must be 0 for CPU tensors")

  let log2W: cint = cint(desc.log2_chroma_w)
  let log2H: cint = cint(desc.log2_chroma_h)
  var frame: OrNone[VideoFrame] = nil
  var m: ptr DLManagedTensor = nil
  try:
    frame = VideoFrame(raw: lib.av_frame_alloc())
    frame.raw.format = sw_fmt
    frame.isBorrowed = true
    for p in 0 ..< nbPlanes:
      if dlpackReadonly(planes[p]):
        frame.readonly = true
    let bufFlags: cint = (if frame.readonly: lib.AV_BUFFER_FLAG_READONLY else: 0)
    for p in 0 ..< nbPlanes:
      m = consumeDlpack(planes[p], stream)
      if m.dl_tensor.device_type != kCPU:
        raise NotImplementedError("only CPU DLPack tensors are supported for this format")

      if m.dl_tensor.device_id != 0:
        raise ValueError("CPU DLPack tensors must have device_id == 0")

      if m.dl_tensor.dtype.code != expectedCode or m.dl_tensor.dtype.bits != expectedBits or m.dl_tensor.dtype.lanes != 1:
        raise TypeError(&"unexpected dtype for plane {p}")

      if m.dl_tensor.ndim != 2:
        raise ValueError(&"plane {p} must be 2D (H, W)")

      let ph = cast[int64](m.dl_tensor.shape[0])
      let pw = cast[int64](m.dl_tensor.shape[1])
      if p == 0:
        if width == 0 and height == 0:
          width = cast[PyInt](pw)
          height = cast[PyInt](ph)
        elif width == 0 or height == 0:
          raise ValueError("either specify both width/height or neither")
        elif pw != width or ph != height:
          raise ValueError("plane 0 shape does not match width/height")

        if log2W != 0 and width mod 2 or log2H != 0 and height mod 2:
          raise ValueError(&"width/height must be even for {format!r}")

        frame.raw.width = width
        frame.raw.height = height
      let comp_idx = comp_of_plane[p]
      let is_chroma = (comp_idx == 1 or comp_idx == 2) and (log2W != 0 or log2H != 0)
      let exp_w = (if is_chroma: -(-width shr log2W) else: width)
      let exp_h = (if is_chroma: -(-height shr log2H) else: height)
      if pw != exp_w or ph != exp_h:
        raise ValueError(&"plane {p} must have shape ({exp_h}, {exp_w})")

      var pitch_elems: int64
      if m.dl_tensor.strides != nil:
        if m.dl_tensor.strides[1] != 1:
          raise ValueError(&"plane {p} must be contiguous in the last dimension")

        pitch_elems = cast[int64](m.dl_tensor.strides[0])
      else:
        pitch_elems = cast[int64](exp_w)
      let linesize = cast[PyInt](pitch_elems * itemsize)
      let raw = cast[ptr uint8](m.dl_tensor.data) + cast[csize_t](m.dl_tensor.byte_offset)
      frame.raw.buf[p] = dlpackBuffer(m, raw, linesize, exp_w * itemsize, exp_h, bufFlags)
      frame.raw.data[p] = raw
      frame.raw.linesize[p] = linesize
      m = nil
    frame.initUserAttributes()
    return frame
  except Exception:
    if frame != nil:
      lib.av_frame_unref(frame.raw)
    if m != nil and m.deleter != nil:
      m.deleter(m)
    raise

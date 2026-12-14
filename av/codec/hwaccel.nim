import libav as lib
import py/weakref
from py/`enum` import IntEnum, IntFlag
from av/codec/codec import Codec
from av/dictionary import Dictionary
from av/error import err_check
from av/video/format import get_video_format, VideoFormat

type HWDeviceType {.pyclass.} = ref object of IntEnum
  none = lib.AV_HWDEVICE_TYPE_NONE
  vdpau = lib.AV_HWDEVICE_TYPE_VDPAU
  cuda = lib.AV_HWDEVICE_TYPE_CUDA
  vaapi = lib.AV_HWDEVICE_TYPE_VAAPI
  dxva2 = lib.AV_HWDEVICE_TYPE_DXVA2
  qsv = lib.AV_HWDEVICE_TYPE_QSV
  videotoolbox = lib.AV_HWDEVICE_TYPE_VIDEOTOOLBOX
  d3d11va = lib.AV_HWDEVICE_TYPE_D3D11VA
  drm = lib.AV_HWDEVICE_TYPE_DRM
  opencl = lib.AV_HWDEVICE_TYPE_OPENCL
  mediacodec = lib.AV_HWDEVICE_TYPE_MEDIACODEC
  vulkan = lib.AV_HWDEVICE_TYPE_VULKAN
  d3d12va = lib.AV_HWDEVICE_TYPE_D3D12VA
  amf = lib.AV_HWDEVICE_TYPE_AMF
  ohcodec = lib.AV_HWDEVICE_TYPE_OHCODEC

type HWConfigMethod {.pyclass.} = ref object of IntFlag
  none = 0
  hw_device_ctx = lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX
  # This is the only one we support.
  hw_frame_ctx = lib.AV_CODEC_HW_CONFIG_METHOD_HW_FRAMES_CTX
  internal = lib.AV_CODEC_HW_CONFIG_METHOD_INTERNAL
  ad_hoc = lib.AV_CODEC_HW_CONFIG_METHOD_AD_HOC

var cinitSentinel: PyObject = PyObject()
var singletons: PyObject = weakref.WeakValueDictionary()
proc wrap_hwconfig*(raw: ptr Const[lib.AVCodecHWConfig]): HWConfig =
  try:
    return singletons[cast[Py_ssize_t](raw)]
  except KeyError:
    discard
  result = HWConfig(cinitSentinel)
  result.raw = raw
  singletons[cast[Py_ssize_t](raw)] = result

type HWConfig* {.final.} = ref object of RootObj
  `=weakref`: PyObject
  raw* {.exportc: "ptr".}: ptr Const[lib.AVCodecHWConfig]

proc `=cinit`(self: HWConfig, sentinel: PyObject) =
  if sentinel isnot cinitSentinel:
    raise RuntimeError("Cannot instantiate CodecContext")

proc `=repr`(self: HWConfig): PyStr =
  &"<av.{self.className} device_type={lib.av_hwdevice_get_type_name(self.raw.device_type)} format={(if self.format != nil: self.format.name else: nil)} is_supported={self.is_supported} at 0x{cast[Py_ssize_t](self.raw):x}>"

proc device_type(self: HWConfig): HWDeviceType {.def, property.} =
  ## The :class:`HWDeviceType` this configuration applies to.
  HWDeviceType(self.raw.device_type)

proc format(self: HWConfig): OrNone[VideoFormat] {.def, property.} =
  get_video_format(self.raw.pix_fmt, 0, 0)

proc methods(self: HWConfig): HWConfigMethod {.def, property.} =
  ## Bitmask of :class:`HWConfigMethod` describing how this configuration
  ## can be set up.
  HWConfigMethod(self.raw.methods)

proc is_supported(self: HWConfig): PyBool {.def, property.} =
  ## Whether PyAV can use this configuration; only the device-context
  ## method (:attr:`HWConfigMethod.hw_device_ctx`) is implemented.
  PyBool(self.raw.methods and lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)

proc hwdevices_available(): PyListOf[PyStr] {.cpdef.} =
  ## Return the names of the hardware device types FFmpeg was built with,
  ## e.g. ``["cuda", "videotoolbox"]``.
  var x: lib.AVHWDeviceType = lib.AV_HWDEVICE_TYPE_NONE
  while true:
    x = lib.av_hwdevice_iterate_types(x)
    if x == lib.AV_HWDEVICE_TYPE_NONE:
      break
    result.append(lib.av_hwdevice_get_type_name(HWDeviceType(x)))

type HWDevice* {.final.} = ref object of RootObj
  ## HWDevice(device_type, device=None, options=None, flags=None)
  ##
  ## A hardware device context which can be shared by components such as filter
  ## graphs. The underlying FFmpeg buffer is reference counted; consumers take
  ## their own references and this object never exposes the raw pointer.
  ##
  ## :param device_type: The kind of device, e.g. ``"cuda"``, ``"vaapi"`` or
  ##     ``"vulkan"``. See :func:`hwdevices_available` for the types supported by
  ##     the loaded FFmpeg.
  ## :type device_type: str or HWDeviceType
  ## :param str device: An optional device identifier. Uses the default device if
  ##     ``None``.
  ## :param dict options: Options passed to ``av_hwdevice_ctx_create``.
  ## :param int flags: Flags passed to ``av_hwdevice_ctx_create``.
  raw* {.exportc: "ptr".}: ptr lib.AVBufferRef
  options* {.readonly.}: PyDict
  itsDeviceType: cint
  flags* {.readonly.}: cint

proc `=cinit`(self: HWDevice) =
  self.raw = nil

proc `=init`(self: HWDevice, device_type: PyObject, device, options, flags: PyObject = nil) =
  if device_type of HWDeviceType:
    self.itsDeviceType = PyInt(device_type)
  elif isinstance(device_type, PyStr):
    self.itsDeviceType = PyInt(lib.av_hwdevice_find_type_by_name(device_type))
    if self.itsDeviceType == lib.AV_HWDEVICE_TYPE_NONE:
      raise ValueError(&"Unknown hardware device type: {device_type}")
  elif device_type of PyInt:
    self.itsDeviceType = device_type
  else:
    raise TypeError("device_type must be a string, integer, or HWDeviceType")

  if self.itsDeviceType == lib.AV_HWDEVICE_TYPE_NONE:
    raise ValueError("Hardware device type cannot be 'none'")

  self.options = (if not options: {:} else: PyDict(options))
  self.flags = (if flags == nil: 0 else: flags)
  var cDevice: ptr cchar = nil
  let device_name = (if device == nil: nil else: &"{device}")
  if device_name:
    let device_bytes = device_name.encode()
    cDevice = device_bytes
  let c_options = Dictionary(self.options)
  let cDeviceType: lib.AVHWDeviceType = cast[lib.AVHWDeviceType](self.itsDeviceType)
  var ret: cint
  releaseGil:
    lib.av_buffer_unref(addr self.raw)   # one from an earlier call
    ret = lib.av_hwdevice_ctx_create(addr self.raw, cDeviceType, cDevice, c_options.raw, self.flags)

  err_check(ret)

proc device_type(self: HWDevice): HWDeviceType {.def, property.} =
  ## The :class:`HWDeviceType` of this device.
  HWDeviceType(self.itsDeviceType)

proc `=destroy`(self: HWDevice) =
  if self.raw != nil:
    lib.av_buffer_unref(addr self.raw)

type HWAccel* {.final.} = ref object of RootObj
  ## HWAccel(device_type, device=None, allow_software_fallback=True, options=None, flags=None, is_hw_owned=False)
  ##
  ## Settings for hardware-accelerated decoding and encoding. Pass an instance to
  ## :func:`av.open` to decode on the device, or to
  ## :meth:`OutputContainer.add_stream <av.container.OutputContainer.add_stream>`
  ## to encode on it.
  ##
  ## :param device_type: The kind of device, e.g. ``"cuda"``, ``"vaapi"``,
  ##     ``"videotoolbox"``. See :func:`hwdevices_available` for the types
  ##     supported by the loaded FFmpeg.
  ## :type device_type: str or HWDeviceType
  ## :param str device: An optional device identifier, e.g. a DRI render node path
  ##     (``"/dev/dri/renderD128"``) for VAAPI or a device index (``"1"``) for CUDA.
  ##     Uses the default device if ``None``.
  ## :param bool allow_software_fallback: Whether decoding falls back to a software
  ##     decoder when the hardware decoder cannot handle the stream.
  ## :param dict options: Options passed to ``av_hwdevice_ctx_create``.
  ## :param int flags: Flags passed to ``av_hwdevice_ctx_create``.
  ## :param bool is_hw_owned: If True, decoded frames stay on the device (for
  ##     consumption via DLPack, for example) instead of being downloaded to
  ##     system memory.
  itsDevice: PyStr
  config* {.readonly.}: HWConfig
  raw* {.exportc: "ptr".}: ptr lib.AVBufferRef
  options* {.public.}: PyDict
  itsDeviceType*: cint
  device_id* {.readonly.}: cint
  flags* {.public.}: cint
  is_hw_owned* {.readonly.}: bool
  allow_software_fallback* {.public.}: bool

proc `=init`(self: HWAccel, device_type: PyObject, device: PyObject = nil, allow_software_fallback: PyObject = true, options, flags: PyObject = nil, is_hw_owned: PyObject = false) =
  if device_type of HWDeviceType:
    self.itsDeviceType = device_type
  elif isinstance(device_type, PyStr):
    self.itsDeviceType = PyInt(lib.av_hwdevice_find_type_by_name(device_type))
    if self.itsDeviceType == lib.AV_HWDEVICE_TYPE_NONE:
      raise ValueError(&"Unknown hardware device type: {device_type}")
  elif device_type of PyInt:
    self.itsDeviceType = device_type
  else:
    raise ValueError("Unknown type for device_type")

  self.is_hw_owned = is_hw_owned
  self.device_id = 0
  if self.itsDeviceType == HWDeviceType.cuda and device:
    self.device_id = PyInt(device)
  self.itsDevice = (if device == nil: nil else: &"{device}")
  self.allow_software_fallback = allow_software_fallback
  self.options = (if not options: {:} else: PyDict(options))
  if self.itsDeviceType == HWDeviceType.cuda and self.is_hw_owned:
    self.options.setdefault("primary_ctx", "1")
  self.flags = (if not flags: 0 else: flags)
  lib.av_buffer_unref(addr self.raw)   # `__init__` may be called again
  self.config = nil

proc `_ initialize_hw_context`(self: HWAccel, codec: Codec, for_encoding: PyBool = false) {.def.} =
  # Decoders advertise the device-context method, while encoders (e.g.
  # h264_vaapi) advertise the frames-context method. Accept either one when
  # setting up an encoder.
  var supportedMethods: cint = lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX
  if for_encoding:
    supportedMethods = supportedMethods or lib.AV_CODEC_HW_CONFIG_METHOD_HW_FRAMES_CTX
  var config: HWConfig
  var found = false
  for candidate in codec.hardware_configs:
    if (candidate.raw.methods and supportedMethods) != 0 and
        (self.itsDeviceType == 0 or candidate.device_type == self.itsDeviceType):
      config = candidate
      found = true
      break
  if not found:
    raise NotImplementedError(&"No supported hardware config for {codec}")

  self.config = config
  var cDevice: ptr cchar = nil
  if self.itsDevice:
    let device_bytes = self.itsDevice.encode()
    cDevice = device_bytes
  let c_options = Dictionary(self.options)
  let cDeviceType: lib.AVHWDeviceType = config.raw.device_type
  var ret: cint
  releaseGil:
    lib.av_buffer_unref(addr self.raw)   # one from an earlier call
    ret = lib.av_hwdevice_ctx_create(addr self.raw, cDeviceType, cDevice, c_options.raw, self.flags)

  err_check(ret)

proc create(self: HWAccel, codec: Codec, for_encoding: PyBool = false): HWAccel {.def.} =
  ## Create a new hardware accelerator context with the given codec
  if self.raw != nil:
    raise RuntimeError("Hardware context already initialized")

  result = HWAccel(device_type = self.itsDeviceType, device = self.itsDevice, allow_software_fallback = self.allow_software_fallback, options = self.options, flags = self.flags, is_hw_owned = self.is_hw_owned)
  result.`_ initialize_hw_context`(codec, for_encoding = for_encoding)

proc `=destroy`(self: HWAccel) =
  if self.raw != nil:
    lib.av_buffer_unref(addr self.raw)

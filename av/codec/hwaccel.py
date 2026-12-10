import weakref
from enum import IntEnum, IntFlag

import cython
import cython.cimports.libav as lib
from cython.cimports.av.codec.codec import Codec
from cython.cimports.av.dictionary import Dictionary
from cython.cimports.av.error import err_check
from cython.cimports.av.video.format import get_video_format


class HWDeviceType(IntEnum):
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


class HWConfigMethod(IntFlag):
    none = 0
    hw_device_ctx = (
        lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX
    )  # This is the only one we support.
    hw_frame_ctx = lib.AV_CODEC_HW_CONFIG_METHOD_HW_FRAMES_CTX
    internal = lib.AV_CODEC_HW_CONFIG_METHOD_INTERNAL
    ad_hoc = lib.AV_CODEC_HW_CONFIG_METHOD_AD_HOC


_cinit_sentinel = cython.declare(object, object())
_singletons = cython.declare(object, weakref.WeakValueDictionary())


@cython.cfunc
def wrap_hwconfig(ptr: cython.pointer[cython.const[lib.AVCodecHWConfig]]) -> HWConfig:
    try:
        return _singletons[cython.cast(cython.Py_ssize_t, ptr)]
    except KeyError:
        pass
    config: HWConfig = HWConfig(_cinit_sentinel)
    config._init(ptr)
    _singletons[cython.cast(cython.Py_ssize_t, ptr)] = config
    return config


@cython.final
@cython.cclass
class HWConfig:
    def __cinit__(self, sentinel):
        if sentinel is not _cinit_sentinel:
            raise RuntimeError("Cannot instantiate CodecContext")

    @cython.cfunc
    def _init(
        self, ptr: cython.pointer[cython.const[lib.AVCodecHWConfig]]
    ) -> cython.void:
        self.ptr = ptr

    def __repr__(self):
        return (
            f"<av.{self.__class__.__name__} "
            f"device_type={lib.av_hwdevice_get_type_name(self.device_type)} "
            f"format={self.format.name if self.format else None} "
            f"is_supported={self.is_supported} at 0x{cython.cast(cython.Py_ssize_t, self.ptr):x}>"
        )

    @property
    def device_type(self):
        return HWDeviceType(self.ptr.device_type)

    @property
    def format(self):
        return get_video_format(self.ptr.pix_fmt, 0, 0)

    @property
    def methods(self):
        return HWConfigMethod(self.ptr.methods)

    @property
    def is_supported(self):
        return bool(self.ptr.methods & lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)


@cython.ccall
def hwdevices_available():
    """Return the names of the hardware device types FFmpeg was built with,
    e.g. ``["cuda", "videotoolbox"]``."""
    result: list[str] = []
    x: lib.AVHWDeviceType = lib.AV_HWDEVICE_TYPE_NONE
    while True:
        x = lib.av_hwdevice_iterate_types(x)
        if x == lib.AV_HWDEVICE_TYPE_NONE:
            break
        result.append(lib.av_hwdevice_get_type_name(HWDeviceType(x)))
    return result


@cython.final
@cython.cclass
class HWDevice:
    """HWDevice(device_type, device=None, options=None, flags=None)

    A hardware device context which can be shared by components such as filter
    graphs. The underlying FFmpeg buffer is reference counted; consumers take
    their own references and this object never exposes the raw pointer.

    :param device_type: The kind of device, e.g. ``"cuda"``, ``"vaapi"`` or
        ``"vulkan"``. See :func:`hwdevices_available` for the types supported by
        the loaded FFmpeg.
    :type device_type: str or HWDeviceType
    :param str device: An optional device identifier. Uses the default device if
        ``None``.
    :param dict options: Options passed to ``av_hwdevice_ctx_create``.
    :param int flags: Flags passed to ``av_hwdevice_ctx_create``.
    """

    def __cinit__(self):
        self.ptr = cython.NULL

    def __init__(self, device_type, device=None, options=None, flags=None):
        if isinstance(device_type, HWDeviceType):
            self._device_type = int(device_type)
        elif isinstance(device_type, str):
            self._device_type = int(lib.av_hwdevice_find_type_by_name(device_type))
            if self._device_type == lib.AV_HWDEVICE_TYPE_NONE:
                raise ValueError(f"Unknown hardware device type: {device_type}")
        elif isinstance(device_type, int):
            self._device_type = device_type
        else:
            raise TypeError("device_type must be a string, integer, or HWDeviceType")

        if self._device_type == lib.AV_HWDEVICE_TYPE_NONE:
            raise ValueError("Hardware device type cannot be 'none'")

        self.options = {} if not options else dict(options)
        self.flags = 0 if flags is None else flags

        c_device: cython.p_char = cython.NULL
        device_name = None if device is None else f"{device}"
        if device_name:
            device_bytes = device_name.encode()
            c_device = device_bytes
        c_options: Dictionary = Dictionary(self.options)

        c_device_type: lib.AVHWDeviceType = cython.cast(
            lib.AVHWDeviceType, self._device_type
        )
        ret: cython.int
        with cython.nogil:
            lib.av_buffer_unref(cython.address(self.ptr))  # from an earlier call
            ret = lib.av_hwdevice_ctx_create(
                cython.address(self.ptr),
                c_device_type,
                c_device,
                c_options.ptr,
                self.flags,
            )
        err_check(ret)

    @property
    def device_type(self):
        return HWDeviceType(self._device_type)

    def __dealloc__(self):
        if self.ptr:
            lib.av_buffer_unref(cython.address(self.ptr))


@cython.final
@cython.cclass
class HWAccel:
    """HWAccel(device_type, device=None, allow_software_fallback=True, options=None, flags=None, is_hw_owned=False)

    Settings for hardware-accelerated decoding and encoding. Pass an instance to
    :func:`av.open` to decode on the device, or to
    :meth:`OutputContainer.add_stream <av.container.OutputContainer.add_stream>`
    to encode on it.

    :param device_type: The kind of device, e.g. ``"cuda"``, ``"vaapi"``,
        ``"videotoolbox"``. See :func:`hwdevices_available` for the types
        supported by the loaded FFmpeg.
    :type device_type: str or HWDeviceType
    :param str device: An optional device identifier, e.g. a DRI render node path
        (``"/dev/dri/renderD128"``) for VAAPI or a device index (``"1"``) for CUDA.
        Uses the default device if ``None``.
    :param bool allow_software_fallback: Whether decoding falls back to a software
        decoder when the hardware decoder cannot handle the stream.
    :param dict options: Options passed to ``av_hwdevice_ctx_create``.
    :param int flags: Flags passed to ``av_hwdevice_ctx_create``.
    :param bool is_hw_owned: If True, decoded frames stay on the device (for
        consumption via DLPack, for example) instead of being downloaded to
        system memory.
    """

    def __init__(
        self,
        device_type,
        device=None,
        allow_software_fallback=True,
        options=None,
        flags=None,
        is_hw_owned=False,
    ):
        if isinstance(device_type, HWDeviceType):
            self._device_type = device_type
        elif isinstance(device_type, str):
            self._device_type = int(lib.av_hwdevice_find_type_by_name(device_type))
            if self._device_type == lib.AV_HWDEVICE_TYPE_NONE:
                raise ValueError(f"Unknown hardware device type: {device_type}")
        elif isinstance(device_type, int):
            self._device_type = device_type
        else:
            raise ValueError("Unknown type for device_type")

        self.is_hw_owned = is_hw_owned
        self.device_id = 0
        if self._device_type == HWDeviceType.cuda and device:
            self.device_id = int(device)

        self._device = None if device is None else f"{device}"
        self.allow_software_fallback = allow_software_fallback

        self.options = {} if not options else dict(options)
        if self._device_type == HWDeviceType.cuda and self.is_hw_owned:
            self.options.setdefault("primary_ctx", "1")
        self.flags = 0 if not flags else flags
        lib.av_buffer_unref(cython.address(self.ptr))  # `__init__` may run again
        self.config = None

    def _initialize_hw_context(self, codec: Codec, for_encoding: bool = False):
        # Decoders advertise the device-context method, while encoders (e.g.
        # h264_vaapi) advertise the frames-context method. Accept either one when
        # setting up an encoder.
        supported_methods: cython.int = lib.AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX
        if for_encoding:
            supported_methods |= lib.AV_CODEC_HW_CONFIG_METHOD_HW_FRAMES_CTX

        config: HWConfig
        for config in codec.hardware_configs:
            if not (config.ptr.methods & supported_methods):
                continue
            if self._device_type and config.device_type != self._device_type:
                continue
            break
        else:  # nobreak
            raise NotImplementedError(f"No supported hardware config for {codec}")

        self.config = config
        c_device: cython.p_char = cython.NULL
        if self._device:
            device_bytes = self._device.encode()
            c_device = device_bytes
        c_options: Dictionary = Dictionary(self.options)

        c_device_type: lib.AVHWDeviceType = config.ptr.device_type
        ret: cython.int
        with cython.nogil:
            lib.av_buffer_unref(cython.address(self.ptr))  # from an earlier call
            ret = lib.av_hwdevice_ctx_create(
                cython.address(self.ptr),
                c_device_type,
                c_device,
                c_options.ptr,
                self.flags,
            )
        err_check(ret)

    def create(self, codec: Codec, for_encoding: bool = False) -> HWAccel:
        """Create a new hardware accelerator context with the given codec"""
        if self.ptr:
            raise RuntimeError("Hardware context already initialized")

        ret = HWAccel(
            device_type=self._device_type,
            device=self._device,
            allow_software_fallback=self.allow_software_fallback,
            options=self.options,
            flags=self.flags,
            is_hw_owned=self.is_hw_owned,
        )
        ret._initialize_hw_context(codec, for_encoding=for_encoding)
        return ret

    def __dealloc__(self):
        if self.ptr:
            lib.av_buffer_unref(cython.address(self.ptr))

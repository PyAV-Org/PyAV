import cython
import cython.cimports.libav as lib
from cython.cimports.av.error import err_check
from cython.cimports.av.video.format import (
    VideoFormatComponent,
    get_pix_fmt,
    get_video_format,
)
from cython.cimports.av.video.frame import VideoFrame
from cython.cimports.cpython import PyBUF_WRITABLE, PyBuffer_FillInfo
from cython.cimports.cpython.buffer import Py_buffer
from cython.cimports.cpython.pycapsule import (
    PyCapsule_GetPointer,
    PyCapsule_IsValid,
    PyCapsule_New,
)
from cython.cimports.libc.stdlib import free, malloc


@cython.final
@cython.cclass
class VideoPlane(Plane):
    def __cinit__(self, frame: VideoFrame, index: cython.int):
        self._seen_data = cython.NULL
        self._refresh()

    @cython.cfunc
    def _refresh(self) -> cython.void:
        # Recompute the geometry derived from the frame. Called whenever the
        # frame's dimensions or data pointer change, e.g. after apply_cropping().
        frame: VideoFrame = self.frame
        index: cython.int = self.index
        linesize: cython.int = frame.ptr.linesize[index]
        data: cython.p_void = frame.ptr.data[index]
        if (
            self._seen_data == data
            and self._seen_width == frame.ptr.width
            and self._seen_height == frame.ptr.height
            and self._seen_linesize == linesize
        ):
            return

        # The palette plane has no associated component or linesize; set fields manually
        fmt = frame.format
        if frame.ptr.hw_frames_ctx:
            frames_ctx: cython.pointer[lib.AVHWFramesContext] = cython.cast(
                cython.pointer[lib.AVHWFramesContext], frame.ptr.hw_frames_ctx.data
            )
            fmt = get_video_format(
                frames_ctx.sw_format, frame.ptr.width, frame.ptr.height
            )

        if index == 1 and fmt.name == "pal8":
            self._width = 256
            self._height = 1
            self._size = 256 * 4
        else:
            for i in range(fmt.ptr.nb_components):
                if fmt.ptr.comp[i].plane == index:
                    component = VideoFormatComponent(fmt, i)
                    self._width = component.width
                    self._height = component.height
                    break
            else:
                raise RuntimeError(f"could not find plane {index} of {fmt!r}")

            # Sometimes, linesize is negative (and that is meaningful). We are only
            # insisting that the buffer size be based on the extent of linesize, and
            # ignore it's direction.
            self._size = abs(linesize) * self._height

            # Cropping moves the data pointer into the buffer, so the last row can
            # end past the allocation. Clamp to what the plane's buffer holds.
            if not frame.ptr.hw_frames_ctx and linesize >= 0:
                buf: cython.pointer[lib.AVBufferRef] = lib.av_frame_get_plane_buffer(
                    frame.ptr, index
                )
                if buf != cython.NULL:
                    start: cython.p_uchar = frame.ptr.data[index]
                    end: cython.p_uchar = buf.data + buf.size
                    if (
                        buf.data <= start < end
                        and cython.cast(cython.size_t, end - start) < self._size
                    ):
                        self._size = end - start

        self._seen_data = data
        self._seen_width = frame.ptr.width
        self._seen_height = frame.ptr.height
        self._seen_linesize = linesize

    @cython.cfunc
    def _buffer_size(self) -> cython.size_t:
        self._refresh()
        return self._size

    @property
    def buffer_size(self):
        return self._buffer_size()

    @property
    def width(self):
        """Width of this plane, in pixels.

        :type: int
        """
        self._refresh()
        return self._width

    @property
    def height(self):
        """Height of this plane, in pixels.

        :type: int
        """
        self._refresh()
        return self._height

    @property
    def line_size(self):
        """
        Bytes per horizontal line in this plane.

        :type: int
        """
        return self.frame.ptr.linesize[self.index]

    @cython.cfunc
    def _buffer_writable(self) -> cython.bint:
        if self.frame.ptr.hw_frames_ctx or self.frame._readonly:
            return False
        return True

    def __getbuffer__(self, view: cython.pointer[Py_buffer], flags: cython.int):
        if self.frame.ptr.hw_frames_ctx:
            raise TypeError(
                "Hardware frame planes do not support the Python buffer protocol. "
                "Use DLPack (__dlpack__) or download to a software frame."
            )
        if flags & PyBUF_WRITABLE and not self._buffer_writable():
            raise ValueError("buffer is not writable")

        size: cython.size_t = self._buffer_size()
        ptr: cython.p_void = self._buffer_ptr()
        line_size: cython.int = self.frame.ptr.linesize[self.index]
        if line_size < 0:
            height: cython.int = self._height
            ptr = cython.cast(cython.p_char, ptr) + (height - 1) * line_size

        PyBuffer_FillInfo(view, self, ptr, size, not self._buffer_writable(), flags)
        self._buffer_exported(1)

    def __releasebuffer__(self, view: cython.pointer[Py_buffer]):
        self._buffer_exported(-1)

    def __dlpack_device__(self):
        if self.frame.ptr.hw_frames_ctx:
            if cython.cast(lib.AVPixelFormat, self.frame.ptr.format) != get_pix_fmt(
                b"cuda"
            ):
                raise NotImplementedError(
                    "DLPack export is only implemented for CUDA hw frames"
                )
            return (kCuda, self.frame._device_id)
        return (kCPU, 0)

    def __dlpack__(self, *, stream: int | None = None):
        if self.frame.ptr.buf[0] == cython.NULL:
            raise TypeError(
                "DLPack export requires a refcounted AVFrame (frame.buf[0] is NULL)"
            )

        sw_fmt: lib.AVPixelFormat
        device_type: cython.int
        device_id: cython.int

        if self.frame.ptr.hw_frames_ctx:
            if cython.cast(lib.AVPixelFormat, self.frame.ptr.format) != get_pix_fmt(
                b"cuda"
            ):
                raise NotImplementedError(
                    "DLPack export is only implemented for CUDA hw frames"
                )
            if stream is not None:
                raise NotImplementedError(
                    "CUDA stream synchronization is not supported. "
                    "Pass stream=None and synchronize before calling __dlpack__."
                )

            frames_ctx: cython.pointer[lib.AVHWFramesContext] = cython.cast(
                cython.pointer[lib.AVHWFramesContext], self.frame.ptr.hw_frames_ctx.data
            )
            sw_fmt = frames_ctx.sw_format
            device_type = kCuda
            device_id = self.frame._device_id
        else:
            sw_fmt = cython.cast(lib.AVPixelFormat, self.frame.ptr.format)
            device_type = kCPU
            device_id = 0

        self._refresh()
        line_size = self.line_size
        if line_size < 0:
            raise NotImplementedError(
                "negative linesize is not supported for DLPack export"
            )

        nv12 = get_pix_fmt(b"nv12")
        p010le = get_pix_fmt(b"p010le")
        p016le = get_pix_fmt(b"p016le")

        ndim, bits, itemsize = cython.declare(cython.int)
        s0, s1, s2 = cython.declare(int64_t)
        st0, st1, st2 = cython.declare(int64_t)

        if sw_fmt == nv12:
            itemsize = 1
            bits = 8
            if self.index == 0:
                ndim = 2
                s0 = self.frame.ptr.height
                s1 = self.frame.ptr.width
                st0 = line_size
                st1 = 1
            elif self.index == 1:
                ndim = 3
                s0 = self.frame.ptr.height // 2
                s1 = self.frame.ptr.width // 2
                s2 = 2
                st0 = line_size
                st1 = 2
                st2 = 1
            else:
                raise ValueError("invalid plane index for NV12")
        elif sw_fmt == p010le or sw_fmt == p016le:
            itemsize = 2
            bits = 16
            if line_size % itemsize:
                raise ValueError("linesize is not aligned to dtype")
            if self.index == 0:
                ndim = 2
                s0 = self.frame.ptr.height
                s1 = self.frame.ptr.width
                st0 = line_size // itemsize
                st1 = 1
            elif self.index == 1:
                ndim = 3
                s0 = self.frame.ptr.height // 2
                s1 = self.frame.ptr.width // 2
                s2 = 2
                st0 = line_size // itemsize
                st1 = 2
                st2 = 1
            else:
                raise ValueError("invalid plane index for P010/P016")
        elif device_type != kCPU:
            raise NotImplementedError("unsupported sw_format for DLPack export")
        else:
            # Generic CPU export. Describe the plane straight from its
            # pixel-format descriptor: planes holding a single component (the
            # Y/U/V planes of planar YUV, gray, ...) become 2D (H, W), while
            # planes that interleave several components (packed RGB, the chroma
            # plane of NV12, ...) become 3D (H, W, C).
            desc: cython.pointer[cython.const[lib.AVPixFmtDescriptor]] = (
                lib.av_pix_fmt_desc_get(sw_fmt)
            )
            if desc == cython.NULL:
                raise NotImplementedError("unknown pixel format for DLPack export")
            if desc.flags & (
                lib.AV_PIX_FMT_FLAG_BITSTREAM
                | lib.AV_PIX_FMT_FLAG_PAL
                | lib.AV_PIX_FMT_FLAG_BAYER
            ):
                raise NotImplementedError(
                    "bitstream, palette, and Bayer formats are not supported for "
                    "DLPack export"
                )

            step_bytes: cython.int = 0
            ncomp: cython.int = 0
            i: cython.int
            for i in range(desc.nb_components):
                if desc.comp[i].plane != self.index:
                    continue
                if ncomp == 0:
                    step_bytes = desc.comp[i].step
                elif cython.cast(cython.int, desc.comp[i].step) != step_bytes:
                    raise NotImplementedError(
                        "mixed component step is not supported for DLPack export"
                    )
                ncomp += 1

            if ncomp == 0:
                raise ValueError(f"plane {self.index} has no components")
            if step_bytes % ncomp:
                raise NotImplementedError(
                    "unsupported component packing for DLPack export"
                )
            itemsize = step_bytes // ncomp
            if itemsize != 1 and itemsize != 2:
                raise NotImplementedError(
                    "only 8- and 16-bit components are supported for DLPack export"
                )
            if itemsize == 2 and desc.flags & lib.AV_PIX_FMT_FLAG_BE:
                raise NotImplementedError(
                    "big-endian formats are not supported for DLPack export"
                )
            bits = itemsize * 8
            if line_size % itemsize:
                raise ValueError("linesize is not aligned to dtype")

            if ncomp == 1:
                ndim = 2
                s0 = self._height
                s1 = self._width
                st0 = line_size // itemsize
                st1 = 1
            else:
                ndim = 3
                s0 = self._height
                s1 = self._width
                s2 = ncomp
                st0 = line_size // itemsize
                st1 = ncomp
                st2 = 1

        frame_ref: cython.pointer[lib.AVFrame] = lib.av_frame_alloc()
        if frame_ref == cython.NULL:
            raise MemoryError("av_frame_alloc() failed")
        ref_res: cython.int = lib.av_frame_ref(frame_ref, self.frame.ptr)
        if ref_res < 0:
            lib.av_frame_free(cython.address(frame_ref))
        err_check(ref_res)

        shape = cython.cast(
            cython.pointer[int64_t], malloc(ndim * cython.sizeof(int64_t))
        )
        strides = cython.cast(
            cython.pointer[int64_t], malloc(ndim * cython.sizeof(int64_t))
        )
        if shape == cython.NULL or strides == cython.NULL:
            if shape != cython.NULL:
                free(shape)
            if strides != cython.NULL:
                free(strides)
            lib.av_frame_free(cython.address(frame_ref))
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

        ctx = cython.cast(
            cython.pointer[cython.p_void], malloc(3 * cython.sizeof(cython.p_void))
        )
        if ctx == cython.NULL:
            free(shape)
            free(strides)
            lib.av_frame_free(cython.address(frame_ref))
            raise MemoryError("malloc() failed")

        ctx[0] = cython.cast(cython.p_void, frame_ref)
        ctx[1] = cython.cast(cython.p_void, shape)
        ctx[2] = cython.cast(cython.p_void, strides)

        managed = cython.cast(
            cython.pointer[DLManagedTensor], malloc(cython.sizeof(DLManagedTensor))
        )
        if managed == cython.NULL:
            free(ctx)
            free(shape)
            free(strides)
            lib.av_frame_free(cython.address(frame_ref))
            raise MemoryError("malloc() failed")

        managed.dl_tensor.data = cython.cast(cython.p_void, frame_ref.data[self.index])
        managed.dl_tensor.device_type = device_type
        managed.dl_tensor.device_id = device_id
        managed.dl_tensor.ndim = ndim
        managed.dl_tensor.dtype = DLDataType(code=1, bits=bits, lanes=1)
        managed.dl_tensor.shape = shape
        managed.dl_tensor.strides = strides
        managed.dl_tensor.byte_offset = 0
        managed.manager_ctx = cython.cast(cython.p_void, ctx)
        managed.deleter = _dlpack_managed_tensor_deleter

        try:
            capsule = PyCapsule_New(
                cython.cast(cython.p_void, managed),
                b"dltensor",
                _dlpack_capsule_destructor,
            )
        except Exception:
            _dlpack_managed_tensor_deleter(managed)
            raise

        return capsule


@cython.cfunc
@cython.nogil
@cython.exceptval(check=False)
def _dlpack_managed_tensor_deleter(
    managed: cython.pointer[DLManagedTensor],
) -> cython.void:
    if managed == cython.NULL:
        return
    ctx = cython.cast(cython.pointer[cython.p_void], managed.manager_ctx)
    if ctx != cython.NULL:
        frame_ref = cython.cast(cython.pointer[lib.AVFrame], ctx[0])
        shape = cython.cast(cython.pointer[int64_t], ctx[1])
        strides = cython.cast(cython.pointer[int64_t], ctx[2])

        if frame_ref != cython.NULL:
            lib.av_frame_free(cython.address(frame_ref))
        if shape != cython.NULL:
            free(shape)
        if strides != cython.NULL:
            free(strides)
        free(ctx)

    free(managed)


@cython.cfunc
@cython.exceptval(check=False)
def _dlpack_capsule_destructor(capsule: object) -> cython.void:
    if PyCapsule_IsValid(capsule, b"dltensor"):
        managed = cython.cast(
            cython.pointer[DLManagedTensor],
            PyCapsule_GetPointer(capsule, b"dltensor"),
        )
        if managed != cython.NULL and managed.deleter != cython.NULL:  # may be none
            managed.deleter(managed)

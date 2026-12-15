from enum import IntEnum
from pathlib import Path
from typing import Literal, Self, TypedDict, Unpack, final, overload

import numpy as np
import numpy.typing as npt
from PIL.Image import Image

from av.frame import Frame

from .format import VideoFormat
from .plane import VideoPlane
from .reformatter import ColorPrimaries, ColorTrc

type _SupportedNDarray = (
    npt.NDArray[np.uint8]
    | npt.NDArray[np.uint16]
    | npt.NDArray[np.float16]
    | npt.NDArray[np.float32]
)

supported_np_pix_fmts: set[str]

class _ReformatKwargs(TypedDict, total=False):
    width: int | None
    height: int | None
    src_colorspace: str | int | None
    dst_colorspace: str | int | None
    interpolation: int | str | None
    src_color_range: int | str | None
    dst_color_range: int | str | None
    dst_color_trc: int | ColorTrc | None
    dst_color_primaries: int | ColorPrimaries | None
    threads: int | None

class _ToNdarrayKwargs(_ReformatKwargs, total=False):
    format: str | VideoFormat | None

class PictureType(IntEnum):
    NONE = 0
    I = 1
    P = 2
    B = 3
    S = 4
    SI = 5
    SP = 6
    BI = 7

@final
class CudaContext:
    @property
    def device_id(self) -> int: ...
    @property
    def primary_ctx(self) -> bool: ...
    @property
    def current_ctx(self) -> bool: ...
    @property
    def cuda_stream(self) -> int: ...
    def __new__(
        cls,
        device_id: int = 0,
        primary_ctx: bool = True,
        current_ctx: bool = False,
        cuda_stream: int | None = None,
    ) -> Self: ...

@final
class VideoFrame(Frame):
    @property
    def format(self) -> VideoFormat: ...
    @property
    def planes(self) -> tuple[VideoPlane, ...]: ...
    pict_type: int
    repeat_pict: int
    colorspace: int
    color_range: int
    color_trc: int
    color_primaries: int
    chroma_location: int

    @property
    def sw_format(self) -> VideoFormat | None: ...
    @property
    def width(self) -> int: ...
    @property
    def height(self) -> int: ...
    @property
    def interlaced_frame(self) -> bool: ...
    crop_top: int
    crop_bottom: int
    crop_left: int
    crop_right: int
    def apply_cropping(self, unaligned: bool = False) -> None: ...
    @property
    def rotation(self) -> int: ...
    def __new__(
        cls, width: int = 0, height: int = 0, format: str = "yuv420p"
    ) -> Self: ...
    def reformat(
        self,
        width: int | None = None,
        height: int | None = None,
        format: str | VideoFormat | None = None,
        src_colorspace: str | int | None = None,
        dst_colorspace: str | int | None = None,
        interpolation: int | str | None = None,
        src_color_range: int | str | None = None,
        dst_color_range: int | str | None = None,
        dst_color_trc: int | ColorTrc | None = None,
        dst_color_primaries: int | ColorPrimaries | None = None,
        threads: int | None = None,
    ) -> VideoFrame: ...
    def reformat_to(
        self,
        out: VideoFrame,
        src_colorspace: str | int | None = None,
        dst_colorspace: str | int | None = None,
        interpolation: int | str | None = None,
        src_color_range: int | str | None = None,
        dst_color_range: int | str | None = None,
        dst_color_trc: int | ColorTrc | None = None,
        dst_color_primaries: int | ColorPrimaries | None = None,
        threads: int | None = None,
    ) -> None: ...
    def to_rgb(self, **kwargs: Unpack[_ReformatKwargs]) -> VideoFrame: ...
    def save(self, filepath: str | Path, **options: object) -> None: ...
    def set_image(self, img: Image) -> None: ...
    def to_image(self, **kwargs: Unpack[_ReformatKwargs]) -> Image: ...
    @overload
    def to_ndarray(  # type: ignore[overload-overlap]
        self,
        channel_last: bool = False,
        copy: bool | None = None,
        *,
        format: Literal["pal8"],
        **kwargs: Unpack[_ReformatKwargs],
    ) -> tuple[npt.NDArray[np.uint8], npt.NDArray[np.uint8]]: ...
    @overload
    def to_ndarray(
        self,
        channel_last: bool = False,
        copy: bool | None = None,
        **kwargs: Unpack[_ToNdarrayKwargs],
    ) -> _SupportedNDarray: ...
    @staticmethod
    def from_image(img: Image) -> VideoFrame: ...
    @staticmethod
    def from_numpy_buffer(
        array: _SupportedNDarray, format: str = "rgb24", width: int = 0
    ) -> VideoFrame: ...
    @overload
    @staticmethod
    def from_ndarray(
        array: tuple[npt.NDArray[np.uint8], npt.NDArray[np.uint8]],
        format: Literal["pal8"],
        channel_last: bool = False,
    ) -> VideoFrame: ...
    @overload
    @staticmethod
    def from_ndarray(
        array: _SupportedNDarray, format: str = "rgb24", channel_last: bool = False
    ) -> VideoFrame: ...
    @staticmethod
    def from_bytes(
        img_bytes: bytes,
        width: int,
        height: int,
        format: str = "rgba",
        flip_horizontal: bool = False,
        flip_vertical: bool = False,
    ) -> VideoFrame: ...
    @staticmethod
    def solid(
        width: int,
        height: int,
        color: str | tuple[int, int, int] | tuple[int, int, int, int] = "black",
        format: str = "yuv420p",
    ) -> VideoFrame: ...
    @staticmethod
    def from_dlpack(
        planes: object | tuple[object, ...],
        format: str = "nv12",
        width: int = 0,
        height: int = 0,
        stream: int | None = None,
        device_id: int | None = None,
        primary_ctx: bool | None = None,
        cuda_context: CudaContext | None = None,
        current_ctx: bool | None = None,
    ) -> VideoFrame: ...

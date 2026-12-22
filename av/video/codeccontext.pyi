from collections.abc import Iterator
from fractions import Fraction
from typing import Any, Literal, final

from typing_extensions import override

from av.codec.context import CodecContext
from av.packet import Packet
from av.rational import AVRational
from av.stream import Stream

from .format import VideoFormat
from .frame import VideoFrame
from .reformatter import VideoReformatter

@final
class VideoCodecContext(CodecContext):
    @property
    def format(self) -> VideoFormat | None: ...
    @format.setter
    def format(self, value: VideoFormat) -> None: ...
    width: int
    height: int
    bits_per_coded_sample: int
    @property
    def pix_fmt(self) -> str | None: ...
    @pix_fmt.setter
    def pix_fmt(self, value: str) -> None: ...
    @property
    def reformatter(self) -> VideoReformatter | None: ...
    @property
    def sw_format(self) -> VideoFormat | None: ...
    @sw_format.setter
    def sw_format(self, value: str) -> None: ...
    @property
    def framerate(self) -> AVRational: ...
    @framerate.setter
    def framerate(self, value: AVRational | Fraction | int) -> None: ...
    @property
    def rate(self) -> AVRational: ...
    @rate.setter
    def rate(self, value: AVRational | Fraction | int) -> None: ...
    gop_size: int
    @property
    def sample_aspect_ratio(self) -> AVRational: ...
    @sample_aspect_ratio.setter
    def sample_aspect_ratio(self, value: AVRational | Fraction | int) -> None: ...
    @property
    def display_aspect_ratio(self) -> AVRational: ...
    @property
    def has_b_frames(self) -> bool: ...
    reorder_depth: int
    max_b_frames: int
    @property
    def coded_width(self) -> int: ...
    @property
    def coded_height(self) -> int: ...
    color_range: int
    color_primaries: int
    color_trc: int
    colorspace: int
    field_order: int
    chroma_sample_location: int
    refs: int
    mb_decision: int
    qmin: int
    qmax: int
    @property
    def type(self) -> Literal["video"]: ...
    @override
    def encode(self, frame: VideoFrame | None = None) -> list[Packet[Stream]]: ...  # type: ignore[override]
    @override
    def encode_lazy(  # type: ignore[override]
        self, frame: VideoFrame | None = None
    ) -> Iterator[Packet[Stream]]: ...
    @override
    def decode(self, packet: Packet[Any] | None = None) -> list[VideoFrame]: ...

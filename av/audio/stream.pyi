from collections.abc import Iterator
from typing import Any, Literal, final

from typing_extensions import deprecated

from av.codec.codec import Codec
from av.dictionary import OptionValue
from av.packet import Packet
from av.stream import Stream

from .codeccontext import AudioCodecContext
from .format import AudioFormat
from .frame import AudioFrame
from .layout import AudioLayout

@final
class AudioStream(Stream):
    @property
    def cctx(self) -> AudioCodecContext: ...
    @property
    def codec_context(self) -> AudioCodecContext: ...
    def encode(self, frame: AudioFrame | None = None) -> list[Packet[AudioStream]]: ...
    def drain(self) -> list[Packet[AudioStream]]: ...
    def encode_lazy(
        self, frame: AudioFrame | None = None
    ) -> Iterator[Packet[AudioStream]]: ...
    def decode(self, packet: Packet[Any] | None = None) -> list[AudioFrame]: ...
    @property
    def name(self) -> str: ...
    @property
    def type(self) -> Literal["audio"]: ...

    # Deprecated passthroughs to the codec context
    @property
    @deprecated("Use AudioStream.cctx.codec instead")
    def codec(self) -> Codec: ...
    @property
    @deprecated("Use AudioStream.cctx.codec_tag instead")
    def codec_tag(self) -> str: ...
    @codec_tag.setter
    @deprecated("Use AudioStream.cctx.codec_tag instead")
    def codec_tag(self, value: str | bytes | bytearray) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.options instead")
    def options(self) -> dict[str, OptionValue]: ...
    @options.setter
    @deprecated("Use AudioStream.cctx.options instead")
    def options(self, value: dict[str, OptionValue]) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.frame_size instead")
    def frame_size(self) -> int: ...
    @property
    @deprecated("Use AudioStream.cctx.sample_rate instead")
    def sample_rate(self) -> int: ...
    @sample_rate.setter
    @deprecated("Use AudioStream.cctx.sample_rate instead")
    def sample_rate(self, value: int) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.bit_rate instead")
    def bit_rate(self) -> int | None: ...
    @bit_rate.setter
    @deprecated("Use AudioStream.cctx.bit_rate instead")
    def bit_rate(self, value: int | None) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.max_bit_rate instead")
    def max_bit_rate(self) -> int | None: ...
    @max_bit_rate.setter
    @deprecated("Use AudioStream.cctx.max_bit_rate instead")
    def max_bit_rate(self, value: int) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.rate instead")
    def rate(self) -> int: ...
    @rate.setter
    @deprecated("Use AudioStream.cctx.rate instead")
    def rate(self, value: int) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.channels instead")
    def channels(self) -> int: ...
    @property
    @deprecated("Use AudioStream.cctx.format instead")
    def format(self) -> AudioFormat | None: ...
    @format.setter
    @deprecated("Use AudioStream.cctx.format instead")
    def format(self, value: AudioFormat | str) -> None: ...
    @property
    @deprecated("Use AudioStream.cctx.layout instead")
    def layout(self) -> AudioLayout: ...
    @layout.setter
    @deprecated("Use AudioStream.cctx.layout instead")
    def layout(self, value: AudioLayout | str) -> None: ...

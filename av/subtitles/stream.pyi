from typing import Any, final

from typing_extensions import deprecated

from av.codec.codec import Codec
from av.dictionary import OptionValue
from av.packet import Packet
from av.stream import Stream
from av.subtitles.subtitle import AssSubtitle, BitmapSubtitle, SubtitleSet

from .codeccontext import SubtitleCodecContext

@final
class SubtitleStream(Stream):
    @property
    def cctx(self) -> SubtitleCodecContext: ...
    @property
    def codec_context(self) -> SubtitleCodecContext: ...
    @property
    def name(self) -> str: ...
    def decode(
        self, packet: Packet[Any] | None = None
    ) -> list[AssSubtitle] | list[BitmapSubtitle]: ...

    # Deprecated passthroughs to the codec context
    @property
    @deprecated("Use SubtitleStream.cctx.codec instead")
    def codec(self) -> Codec: ...
    @property
    @deprecated("Use SubtitleStream.cctx.codec_tag instead")
    def codec_tag(self) -> str: ...
    @codec_tag.setter
    @deprecated("Use SubtitleStream.cctx.codec_tag instead")
    def codec_tag(self, value: str | bytes | bytearray) -> None: ...
    @property
    @deprecated("Use SubtitleStream.cctx.options instead")
    def options(self) -> dict[str, OptionValue]: ...
    @options.setter
    @deprecated("Use SubtitleStream.cctx.options instead")
    def options(self, value: dict[str, OptionValue]) -> None: ...
    @deprecated("Use SubtitleStream.cctx.decode2 instead")
    def decode2(self, packet: Packet[Any]) -> SubtitleSet | None: ...

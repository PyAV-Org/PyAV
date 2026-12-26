from collections.abc import Iterator
from fractions import Fraction
from typing import Literal, final, overload

from typing_extensions import Buffer as _BufferLike

from av.audio.frame import AudioFrame
from av.audio.stream import AudioStream
from av.rational import AVRational
from av.stream import Stream
from av.subtitles.stream import SubtitleStream
from av.subtitles.subtitle import AssSubtitle, BitmapSubtitle
from av.video.frame import VideoFrame
from av.video.stream import VideoStream

from .buffer import Buffer
from .stream import Stream

# Sync with definition in 'packet.py'
PktSideDataT = Literal[
    "palette",
    "new_extradata",
    "param_change",
    "h263_mb_info",
    "replay_gain",
    "display_matrix",
    "stereo_3d",
    "audio_service_type",
    "quality_stats",
    "fallback_track",
    "cpb_properties",
    "skip_samples",
    "jp_dual_mono",
    "strings_metadata",
    "subtitle_position",
    "matroska_block_additional",
    "webvtt_identifier",
    "webvtt_settings",
    "metadata_update",
    "mpegts_stream_id",
    "mastering_display_metadata",
    "spherical",
    "content_light_level",
    "a53_cc",
    "encryption_init_info",
    "encryption_info",
    "afd",
    "prft",
    "icc_profile",
    "dovi_conf",
    "s12m_timecode",
    "dynamic_hdr10_plus",
    "iamf_mix_gain_param",
    "iamf_info_param",
    "iamf_recon_gain_info_param",
    "ambient_viewing_environment",
    "frame_cropping",
    "lcevc",
    "3d_reference_displays",
    "rtcp_sr",
    "exif",
    "dynamic_hdr_smpte_2094_app5",
    "hevc_conf",
    "gain_map_params",
]

@final
class PacketSideData(Buffer):
    @staticmethod
    def from_packet(
        packet: Packet[Stream], data_type: PktSideDataT
    ) -> PacketSideData: ...
    def to_packet(self, packet: Packet[Stream], move: bool = False) -> None: ...
    @property
    def data_type(self) -> str: ...
    @property
    def data_desc(self) -> str: ...
    @property
    def data_size(self) -> int: ...
    def __bool__(self) -> bool: ...

def packet_sidedata_type_to_literal(dtype: int) -> PktSideDataT: ...
def packet_sidedata_type_from_literal(dtype: PktSideDataT) -> int: ...

@final
class Packet[StreamT: Stream](Buffer):
    @property
    def stream(self) -> StreamT | None: ...
    @stream.setter
    def stream(self, value: StreamT | None) -> None: ...
    @property
    def stream_index(self) -> int: ...
    @property
    def time_base(self) -> AVRational: ...
    @time_base.setter
    def time_base(self, value: AVRational | Fraction | int) -> None: ...
    pts: int | None
    dts: int | None
    @property
    def pos(self) -> int | None: ...
    @property
    def size(self) -> int: ...
    duration: int | None
    opaque: object
    is_keyframe: bool
    is_corrupt: bool
    @property
    def is_discard(self) -> bool: ...
    @property
    def is_trusted(self) -> bool: ...
    @property
    def is_disposable(self) -> bool: ...
    def __init__(
        self: Packet[Stream], input: int | str | _BufferLike | None = None
    ) -> None: ...
    def rescale_ts(self, time_base: AVRational) -> None: ...

    # Overloads that return the same type as the stream's decode method
    @overload
    def decode(self: Packet[VideoStream]) -> list[VideoFrame]: ...
    @overload
    def decode(self: Packet[AudioStream]) -> list[AudioFrame]: ...
    @overload
    def decode(
        self: Packet[SubtitleStream],
    ) -> list[AssSubtitle] | list[BitmapSubtitle]: ...
    @overload
    def decode(
        self,
    ) -> list[VideoFrame | AudioFrame | AssSubtitle | BitmapSubtitle]: ...
    def has_sidedata(self, dtype: PktSideDataT) -> bool: ...
    def get_sidedata(self, dtype: PktSideDataT) -> PacketSideData: ...
    def set_sidedata(self, sidedata: PacketSideData, move: bool = False) -> None: ...
    def iter_sidedata(self) -> Iterator[PacketSideData]: ...

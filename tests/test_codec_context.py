from __future__ import annotations

import mmap
import os
from collections.abc import Iterator
from fractions import Fraction
from typing import Any, TypedDict, overload

import pytest

import av
from av import (
    AudioCodecContext,
    AudioFrame,
    AudioLayout,
    AudioResampler,
    AudioStream,
    Codec,
    Packet,
    VideoCodecContext,
    VideoFrame,
)
from av.codec.codec import UnknownCodecError
from av.codec.context import Flags, OptionFlags, OptionType
from av.video.frame import PictureType

from .common import TestCase, fate_suite


class Options(TypedDict, total=False):
    b: str
    crf: str
    pix_fmt: str
    width: int
    height: int
    max_frames: int
    time_base: Fraction
    gop_size: int


@overload
def iter_raw_frames(
    path: str, packet_sizes: list[int], ctx: VideoCodecContext
) -> Iterator[VideoFrame]: ...
@overload
def iter_raw_frames(
    path: str, packet_sizes: list[int], ctx: AudioCodecContext
) -> Iterator[AudioFrame]: ...
def iter_raw_frames(
    path: str, packet_sizes: list[int], ctx: VideoCodecContext | AudioCodecContext
) -> Iterator[VideoFrame | AudioFrame]:
    with open(path, "rb") as f:
        for i, size in enumerate(packet_sizes):
            packet = Packet(size)
            read_size = f.readinto(packet)
            assert size
            assert read_size == size
            if not read_size:
                break
            for frame in ctx.decode(packet):
                yield frame

        while True:
            try:
                frames = ctx.decode(None)
            except EOFError:
                break
            for frame in frames:
                yield frame
            if not frames:
                break


class TestCodecContext(TestCase):
    def test_supported_options(self) -> None:
        ctx = Codec("flac", "w").create()
        supported = ctx.supported_options
        generic = {option.name: option for option in supported.generic}
        private = {option.name: option for option in supported.private}

        bit_rate = generic["b"]
        assert bit_rate.type is OptionType.INT64
        assert bit_rate.default is not None
        assert bit_rate.flags & OptionFlags.ENCODING_PARAM
        assert bit_rate.flags & OptionFlags.AUDIO_PARAM

        strict_choices = {choice.name for choice in generic["strict"].choices}
        assert "experimental" in strict_choices

        lpc_type = private["lpc_type"]
        assert lpc_type.type is OptionType.INT
        assert lpc_type.default == "-1"
        assert {choice.name for choice in lpc_type.choices} >= {
            "none",
            "fixed",
            "levinson",
        }

        # Descriptors report FFmpeg's defaults, not values changed on this context.
        ctx.bit_rate = 123456
        changed_supported = ctx.supported_options
        changed_generic = {option.name: option for option in changed_supported.generic}
        assert changed_generic["b"].default == bit_rate.default

    def test_global_quality(self) -> None:
        ctx = Codec("mpeg4", "w").create()
        ctx.global_quality = 5
        assert ctx.global_quality == 5

    def test_level(self) -> None:
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            assert container.streams.video[0].cctx.level == 41

        ctx = Codec("mpeg4", "w").create()
        ctx.level = 5
        assert ctx.level == 5

    def test_field_order(self) -> None:
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            assert container.streams.video[0].cctx.field_order == 2

        ctx = Codec("mpeg4", "w").create("video")
        ctx.field_order = 1
        assert ctx.field_order == 1

    def test_skip_frame_default(self) -> None:
        ctx = Codec("png", "w").create()
        assert ctx.skip_frame == "DEFAULT"

    def test_codec_delay(self) -> None:
        with av.open(fate_suite("mkv/codec_delay_opus.mkv")) as container:
            cctx = container.streams.audio[0].cctx
            assert cctx.initial_padding == 312
            # Since FFmpeg 9.1 the decoder sets delay itself when opened.
            cctx.open()
            assert cctx.delay == 312
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            assert container.streams.video[0].cctx.delay == 0

    def test_codec_tag(self) -> None:
        ctx = Codec("mpeg4", "w").create()
        assert ctx.codec_tag == "\x00\x00\x00\x00"
        ctx.codec_tag = "xvid"
        assert ctx.codec_tag == "xvid"

        # Tags need not be ASCII, e.g. WAV's 0x00FF for AAC.
        ctx.codec_tag = "\xff\x00\x00\x00"
        assert ctx.codec_tag == "\xff\x00\x00\x00"
        with pytest.raises(ValueError, match="U\\+0000..U\\+00FF"):
            ctx.codec_tag = "\u0100abc"

        ctx.codec_tag = b"hev1"
        assert ctx.codec_tag == "hev1"
        ctx.codec_tag = bytearray(b"\xff\x00\x00\x00")
        assert ctx.codec_tag == "\xff\x00\x00\x00"
        with pytest.raises(ValueError, match="or 4 bytes"):
            ctx.codec_tag = b"abc"

        # wrong length
        with pytest.raises(
            ValueError, match="Codec tag should be a 4 character string"
        ):
            ctx.codec_tag = "bob"

        # wrong type
        with pytest.raises(
            ValueError, match="Codec tag should be a 4 character string"
        ):
            ctx.codec_tag = 123  # type: ignore[assignment]

        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            assert container.streams.video[0].cctx.codec_tag == "avc1"

    def test_decoder_extradata(self) -> None:
        ctx = av.codec.Codec("h264", "r").create()
        assert ctx.extradata is None
        assert ctx.extradata_size == 0

        ctx.extradata = b"123"
        assert ctx.extradata == b"123"
        assert ctx.extradata_size == 3

        ctx.extradata = b"54321"
        assert ctx.extradata == b"54321"
        assert ctx.extradata_size == 5

        ctx.extradata = None
        assert ctx.extradata is None
        assert ctx.extradata_size == 0

    def test_decoder_gop_size(self) -> None:
        ctx = av.codec.Codec("h264", "r").create("video")

        with pytest.raises(RuntimeError):
            ctx.gop_size

    def test_decoder_timebase(self) -> None:
        ctx = av.codec.Codec("h264", "r").create()

        with pytest.raises(RuntimeError):
            ctx.time_base

        with pytest.raises(RuntimeError):
            ctx.time_base = Fraction(1, 25)

    def test_encoder_extradata(self) -> None:
        ctx = av.codec.Codec("h264", "w").create()
        assert ctx.extradata is None
        assert ctx.extradata_size == 0

        ctx.extradata = b"123"
        assert ctx.extradata == b"123"
        assert ctx.extradata_size == 3

    def test_encoder_pix_fmt(self) -> None:
        ctx = av.codec.Codec("h264", "w").create("video")

        assert ctx.pix_fmt is None

        # valid format
        ctx.pix_fmt = "yuv420p"
        assert ctx.pix_fmt == "yuv420p"

        # invalid format
        with self.assertRaises(ValueError) as cm:
            ctx.pix_fmt = "__unknown_pix_fmt"
        assert str(cm.exception) == "not a pixel format: '__unknown_pix_fmt'"
        assert ctx.pix_fmt == "yuv420p"

    def test_bits_per_coded_sample(self) -> None:
        with av.open(fate_suite("qtrle/aletrek-rle.mov")) as container:
            stream = container.streams.video[0]
            stream.cctx.bits_per_coded_sample = 32

            for packet in container.demux(stream):
                for frame in packet.decode():
                    pass
                assert isinstance(packet.stream, av.VideoStream)
                assert packet.stream.cctx.bits_per_coded_sample == 32

        with av.open(fate_suite("qtrle/aletrek-rle.mov")) as container:
            stream = container.streams.video[0]
            stream.cctx.bits_per_coded_sample = 31

            with pytest.raises(av.error.InvalidDataError):
                for _ in container.decode(stream):
                    pass

        with av.open(self.sandboxed("output.mov"), "w") as output:
            stream = output.add_stream("qtrle")

            with pytest.raises(ValueError):
                stream.cctx.bits_per_coded_sample = 32

    def test_decode_keeps_frames_before_error(self) -> None:
        # Regression test for #2044: a single packet may contain a valid frame
        # followed by undecodable bytes (e.g. a truncated final FLAC frame).
        # FFmpeg yields the good frame and only reports the error on the next
        # receive, so decode() must return what it already decoded instead of
        # raising and discarding it.
        import io

        import numpy as np

        # Build an in-memory FLAC stream with several independent frames.
        buf = io.BytesIO()
        with av.open(buf, "w", format="flac") as output:
            stream = output.add_stream("flac", rate=44100)
            assert isinstance(stream, AudioStream)
            stream.cctx.format = "s16"
            stream.cctx.layout = "mono"
            n = 0
            for _ in range(8):
                samples = 4096
                t = (np.arange(n, n + samples) / 44100).astype(np.float32)
                sig = (np.sin(2 * np.pi * 440 * t) * 16000).astype(np.int16)
                frame = AudioFrame.from_ndarray(
                    sig.reshape(1, -1), format="s16", layout="mono"
                )
                frame.rate = 44100
                frame.pts = n
                for packet in stream.encode(frame):
                    output.mux(packet)
                n += samples
            for packet in stream.encode(None):
                output.mux(packet)

        # Re-read the raw (parser-split) frame packets and decoder extradata.
        buf.seek(0)
        with av.open(buf, "r") as container:
            audio = container.streams.audio[0]
            extradata = audio.cctx.extradata
            packets = [bytes(p) for p in container.demux(audio) if p.size]

        assert len(packets) >= 3

        def make_ctx() -> AudioCodecContext:
            ctx = Codec("flac", "r").create("audio")
            assert isinstance(ctx, AudioCodecContext)
            ctx.extradata = extradata
            return ctx

        # A leading frame that decodes cleanly on its own.
        good_frames = make_ctx().decode(Packet(packets[0]))
        good_samples = sum(f.samples for f in good_frames)
        assert good_samples > 0

        # Trailing bytes that are undecodable on their own.
        corrupt: bytes | None = None
        for raw in packets[1:]:
            chunk = raw[: len(raw) // 2]
            try:
                make_ctx().decode(Packet(chunk))
            except av.error.InvalidDataError:
                corrupt = chunk
                break
        assert corrupt is not None, "could not construct an undecodable chunk"

        # [valid frame][undecodable bytes] in one packet must still yield the
        # valid frame rather than raising and dropping everything.
        frames = make_ctx().decode(Packet(packets[0] + corrupt))
        assert sum(f.samples for f in frames) >= good_samples

        # A packet that is *only* undecodable bytes still raises.
        with pytest.raises(av.error.InvalidDataError):
            make_ctx().decode(Packet(corrupt))

    def test_parse(self) -> None:
        # This one parses into a single packet.
        self._assert_parse("mpeg4", fate_suite("h264/interlaced_crop.mp4"))

        # This one parses into many small packets.
        self._assert_parse("mpeg2video", fate_suite("mpeg2/mpeg2_field_encoding.ts"))

    def _assert_parse(self, codec_name: str, path: str) -> None:
        fh = av.open(path)
        packets: list[av.Packet[Any]] = []
        for packet in fh.demux(video=0):
            packets.append(packet)

        full_source = b"".join(bytes(p) for p in packets)

        for size in 1024, 8192, 65535:
            ctx = Codec(codec_name).create()
            packets = []

            for i in range(0, len(full_source), size):
                block = full_source[i : i + size]
                packets.extend(ctx.parse(block))
            packets.extend(ctx.parse())

            parsed_source = b"".join(bytes(p) for p in packets)
            assert len(parsed_source) == len(full_source)
            assert full_source == parsed_source

    def test_parse_assigns_packet_timing(self) -> None:
        # Regression test for #1919: the parser-inferred timing information
        # should be propagated onto the returned packets.
        path = fate_suite("mpeg2/mpeg2_field_encoding.ts")
        full_source = b"".join(bytes(p) for p in av.open(path).demux(video=0))

        ctx = Codec("mpeg2video").create()
        packets = []
        for i in range(0, len(full_source), 4096):
            packets.extend(ctx.parse(full_source[i : i + 4096]))
        packets.extend(ctx.parse())

        # The parser is able to determine the byte position for this stream,
        # so at least some packets should carry it through.
        assert any(p.pos is not None for p in packets)

    def test_parse_too_large(self) -> None:
        ctx = Codec("h264").create()
        # Anonymous memory which is never touched, so it costs nothing.
        with mmap.mmap(-1, 2**31) as memory, memoryview(memory) as data:
            with pytest.raises(OverflowError, match="parser input is too large"):
                ctx.parse(data)
        assert ctx.parse(b"") == []

    def test_failed_open_preserves_codec(self) -> None:
        # A failed avcodec_open2() runs FFmpeg's cleanup, which clears
        # avctx->codec. open() must restore it so the context stays usable.
        ctx = av.AudioCodecContext.create("aac", "w")
        ctx.format = av.AudioFormat("s16")  # AAC wants fltp, so open() fails.
        ctx.layout = "stereo"
        ctx.sample_rate = 44100

        with pytest.raises(av.error.FFmpegError):
            ctx.open()

        # The selected codec is still known after the failure.
        assert ctx.codec is not None
        assert ctx.codec.name == "aac"
        assert ctx.is_encoder and not ctx.is_decoder
        assert not ctx.is_open

        # Fixing the offending parameters and retrying works on the same context.
        ctx.format = av.AudioFormat("fltp")
        ctx.layout = "stereo"
        ctx.sample_rate = 44100
        ctx.open()
        assert ctx.is_open


class TestEncoding(TestCase):
    def test_encoding_png(self) -> None:
        self.image_sequence_encode("png")

    def test_encoding_mjpeg(self) -> None:
        self.image_sequence_encode("mjpeg")

    def test_encoding_tiff(self) -> None:
        self.image_sequence_encode("tiff")

    def image_sequence_encode(self, codec_name: str) -> None:
        try:
            codec = Codec(codec_name, "w")
        except UnknownCodecError:
            pytest.skip(f"Unknown codec: {codec_name}")

        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        video_stream = container.streams.video[0]

        width = 640
        height = 480

        ctx = codec.create("video")

        assert ctx.codec.video_formats
        pix_fmt = ctx.codec.video_formats[0].name

        ctx.width = width
        ctx.height = height

        assert video_stream.time_base is not None
        ctx.time_base = video_stream.time_base
        ctx.pix_fmt = pix_fmt
        ctx.open()

        frame_count = 1
        path_list = []
        for frame in container.decode(video_stream):
            new_frame = frame.reformat(width, height, pix_fmt)
            new_packets = ctx.encode(new_frame)

            assert len(new_packets) == 1
            new_packet = new_packets[0]

            path = self.sandboxed(
                f"{codec_name}/encoder.{frame_count:04d}."
                f"{codec_name if codec_name != 'mjpeg' else 'jpg'}"
            )
            path_list.append(path)
            with open(path, "wb") as f:
                f.write(new_packet)
            frame_count += 1
            if frame_count > 5:
                break

        ctx = av.Codec(codec_name, "r").create("video")

        for path in path_list:
            with open(path, "rb") as f:
                size = os.fstat(f.fileno()).st_size
                packet = Packet(size)
                size = f.readinto(packet)
                frame = ctx.decode(packet)[0]
                assert frame.width == width
                assert frame.height == height
                assert frame.format.name == pix_fmt

    def test_encoding_h264(self) -> None:
        self.video_encoding("h264", {"crf": "19"})

    def test_encoding_mpeg4(self) -> None:
        self.video_encoding("mpeg4")

    def test_encoding_xvid(self) -> None:
        self.video_encoding("mpeg4", codec_tag="xvid")

    def test_encoding_mpeg1video(self) -> None:
        self.video_encoding("mpeg1video")

    def test_encoding_dvvideo(self) -> None:
        options: Options = {"pix_fmt": "yuv411p", "width": 720, "height": 480}
        self.video_encoding("dvvideo", options)

    def test_encoding_dnxhd(self) -> None:
        options: Options = {
            "b": "90M",  # bitrate
            "pix_fmt": "yuv422p",
            "width": 1920,
            "height": 1080,
            "time_base": Fraction(1001, 30_000),
            "max_frames": 5,
        }
        self.video_encoding("dnxhd", options)

    def video_encoding(
        self,
        codec_name: str,
        options: Options = {},
        codec_tag: str | None = None,
    ) -> None:
        try:
            codec = Codec(codec_name, "w")
        except UnknownCodecError:
            pytest.skip(f"Unknown codec: {codec_name}")

        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        video_stream = container.streams.video[0]

        assert video_stream.time_base is not None

        pix_fmt = options.pop("pix_fmt", "yuv420p")
        width = options.pop("width", 640)
        height = options.pop("height", 480)
        max_frames = options.pop("max_frames", 50)
        time_base = options.pop("time_base", video_stream.time_base)
        gop_size = options.pop("gop_size", 20)

        ctx = codec.create("video")
        ctx.width = width
        ctx.height = height
        ctx.time_base = time_base
        ctx.framerate = 1 / ctx.time_base
        ctx.pix_fmt = pix_fmt
        ctx.gop_size = gop_size
        ctx.options = options  # type: ignore
        if codec_tag:
            ctx.codec_tag = codec_tag
        ctx.open()

        path = self.sandboxed(f"encoder.{codec_name}")
        packet_sizes = []
        frame_count = 0

        with open(path, "wb") as f:
            for frame in container.decode(video_stream):
                new_frame = frame.reformat(width, height, pix_fmt)

                # reset the picture type
                new_frame.pict_type = PictureType.NONE

                for packet in ctx.encode(new_frame):
                    packet_sizes.append(packet.size)
                    f.write(packet)

                frame_count += 1
                if frame_count >= max_frames:
                    break

            for packet in ctx.encode(None):
                packet_sizes.append(packet.size)
                f.write(packet)

        dec_codec_name = codec_name
        if codec_name == "libx264":
            dec_codec_name = "h264"

        ctx = av.Codec(dec_codec_name, "r").create("video")
        ctx.open()

        keyframe_indices = []
        decoded_frame_count = 0
        for frame in iter_raw_frames(path, packet_sizes, ctx):
            decoded_frame_count += 1
            assert frame.width == width
            assert frame.height == height
            assert frame.format.name == pix_fmt
            if frame.key_frame:
                keyframe_indices.append(decoded_frame_count)

        assert frame_count == decoded_frame_count

        assert isinstance(
            all(keyframe_index for keyframe_index in keyframe_indices), int
        )
        decoded_gop_sizes = [
            j - i for i, j in zip(keyframe_indices[:-1], keyframe_indices[1:])
        ]
        if codec_name in ("dvvideo", "dnxhd") and all(
            i == 1 for i in decoded_gop_sizes
        ):
            pytest.skip()
        for i in decoded_gop_sizes:
            assert i == gop_size

        final_gop_size = decoded_frame_count - max(keyframe_indices)
        assert final_gop_size < gop_size

    def test_encoding_pcm_s24le(self) -> None:
        self.audio_encoding("pcm_s24le")

    def test_encoding_aac(self) -> None:
        self.audio_encoding("aac")

    def test_encoding_mp2(self) -> None:
        self.audio_encoding("mp2")

    def audio_encoding(self, codec_name: str) -> None:
        self._audio_encoding(codec_name=codec_name, channel_layout="stereo")
        self._audio_encoding(
            codec_name=codec_name, channel_layout=AudioLayout("stereo")
        )

    def _audio_encoding(
        self, *, codec_name: str, channel_layout: str | AudioLayout
    ) -> None:
        try:
            codec = Codec(codec_name, "w")
        except UnknownCodecError:
            pytest.skip(f"Unknown codec: {codec_name}")

        ctx = codec.create(kind="audio")

        if ctx.codec.experimental:
            pytest.skip(f"Experimental codec: {codec_name}")

        assert ctx.codec.audio_formats
        sample_fmt = ctx.codec.audio_formats[-1].name
        sample_rate = 48000

        ctx.time_base = Fraction(1) / sample_rate
        ctx.sample_rate = sample_rate
        ctx.format = sample_fmt
        ctx.layout = channel_layout

        ctx.open()

        resampler = AudioResampler(sample_fmt, channel_layout, sample_rate)

        container = av.open(fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav"))
        audio_stream = container.streams.audio[0]

        path = self.sandboxed(f"encoder.{codec_name}")

        samples = 0
        packet_sizes = []

        with open(path, "wb") as f:
            for frame in container.decode(audio_stream):
                resampled_frames = resampler.resample(frame)
                for resampled_frame in resampled_frames:
                    assert resampled_frame.time_base == Fraction(1, 48000)
                    samples += resampled_frame.samples

                    for packet in ctx.encode(resampled_frame):
                        assert packet.time_base == Fraction(1, 48000)
                        packet_sizes.append(packet.size)
                        f.write(packet)

            for packet in ctx.encode(None):
                assert packet.time_base == Fraction(1, 48000)
                packet_sizes.append(packet.size)
                f.write(packet)

        ctx = Codec(codec_name, "r").create("audio")
        ctx.sample_rate = sample_rate
        ctx.format = sample_fmt
        ctx.layout = channel_layout
        ctx.open()

        result_samples = 0

        for frame in iter_raw_frames(path, packet_sizes, ctx):
            result_samples += frame.samples
            assert frame.sample_rate == sample_rate
            assert frame.layout.nb_channels == 2


class TestNewlyExposedFields(TestCase):
    def test_encoder_scalars_roundtrip(self) -> None:
        ctx = av.CodecContext.create("libx264", "w")
        assert isinstance(ctx, av.video.codeccontext.VideoCodecContext)

        ctx.bit_rate_tolerance = 4000
        ctx.max_bit_rate = 2_000_000
        ctx.min_bit_rate = 500_000
        ctx.rc_buffer_size = 1_000_000
        ctx.compression_level = 5
        ctx.bits_per_raw_sample = 8
        ctx.trailing_padding = 0
        ctx.chroma_sample_location = 1
        ctx.refs = 3
        ctx.mb_decision = 2
        ctx.pkt_timebase = Fraction(1, 1000)

        assert ctx.bit_rate_tolerance == 4000
        assert ctx.max_bit_rate == 2_000_000
        assert ctx.min_bit_rate == 500_000
        assert ctx.rc_buffer_size == 1_000_000
        assert ctx.compression_level == 5
        assert ctx.bits_per_raw_sample == 8
        assert ctx.trailing_padding == 0
        assert ctx.chroma_sample_location == 1
        assert ctx.refs == 3
        assert ctx.mb_decision == 2
        assert ctx.pkt_timebase == Fraction(1, 1000)
        assert ctx.frame_num == 0

    def test_stats_in_rejects_junk(self) -> None:
        ctx = av.CodecContext.create("libx264", "w")
        with pytest.raises(TypeError):
            ctx.stats_in = 5  # type: ignore[assignment]

    def test_stats_in_out(self) -> None:
        ctx = av.CodecContext.create("libx264", "w")
        assert ctx.stats_in is None
        assert ctx.stats_out is None

        ctx.stats_in = "frame in:0 out:0;"
        assert ctx.stats_in == "frame in:0 out:0;"
        ctx.stats_in = None
        assert ctx.stats_in is None

    def test_stats_out_after_encode(self) -> None:
        def make(flag: Flags) -> VideoCodecContext:
            ctx = av.CodecContext.create("mpeg4", "w")
            assert isinstance(ctx, VideoCodecContext)
            ctx.width = ctx.height = 64
            ctx.pix_fmt = "yuv420p"
            ctx.framerate = Fraction(30)
            ctx.bit_rate = 200_000
            ctx.flags |= flag
            return ctx

        def frames() -> Iterator[VideoFrame]:
            for i in range(5):
                frame = VideoFrame(64, 64, "yuv420p")
                frame.pts = i
                yield frame

        ctx = make(Flags.pass1)
        stats = ""
        for frame in frames():
            packets = ctx.encode(frame)
            stats_out = ctx.stats_out
            assert stats_out is not None
            assert stats_out.count(";") == len(packets)
            stats += stats_out
        ctx.encode(None)
        stats += ctx.stats_out or ""
        assert stats.count(";") == 5

        lazy = make(Flags.pass1)
        lazy_stats = ""
        for frame in frames():
            for _ in lazy.encode_lazy(frame):
                pass
            lazy_stats += lazy.stats_out or ""
        for _ in lazy.encode_lazy(None):
            pass
        lazy_stats += lazy.stats_out or ""
        assert lazy_stats.count(";") == 5

        second = make(Flags.pass2)
        second.stats_in = stats
        count = sum(len(second.encode(frame)) for frame in frames())
        assert count + len(second.encode(None)) == 5

    def test_format_rejects_none(self) -> None:
        ctx = av.CodecContext.create("mpeg4", "w")
        assert isinstance(ctx, VideoCodecContext)
        ctx.width, ctx.height, ctx.pix_fmt = 64, 48, "yuv420p"
        with pytest.raises(TypeError):
            ctx.format = None  # type: ignore[assignment]
        assert (ctx.width, ctx.height, ctx.pix_fmt) == (64, 48, "yuv420p")

    def test_global_quality_overflow(self) -> None:
        ctx = av.CodecContext.create("mpeg4", "w")
        ctx.global_quality = 5
        for value in (20_000_000, -20_000_000):
            with pytest.raises(OverflowError):
                ctx.global_quality = value
        assert ctx.global_quality == 5

    def test_encode_leaves_video_frame_times(self) -> None:
        ctx = av.CodecContext.create("mpeg4", "w")
        assert isinstance(ctx, VideoCodecContext)
        ctx.width = ctx.height = 64
        ctx.pix_fmt = "yuv420p"
        ctx.framerate = Fraction(30)

        # A still image: the same frame, in the encoder's format, every time.
        frame = VideoFrame(64, 64, "yuv420p")
        packets = []
        for _ in range(3):
            packets.extend(ctx.encode(frame))
            assert frame.pts is None
            assert not frame.time_base
        packets.extend(ctx.encode(None))
        assert [packet.pts for packet in packets] == [0, 1, 2]

        # The count is in the encoder's time base, whatever the frame's is.
        frame.time_base = Fraction(1, 1000)
        ctx = av.CodecContext.create("mpeg4", "w")
        assert isinstance(ctx, VideoCodecContext)
        ctx.width = ctx.height = 64
        ctx.pix_fmt = "yuv420p"
        ctx.framerate = Fraction(30)
        packets = []
        for _ in range(3):
            packets.extend(ctx.encode(frame))
            assert frame.pts is None
            assert frame.time_base == Fraction(1, 1000)
        packets.extend(ctx.encode(None))
        assert [packet.pts for packet in packets] == [0, 1, 2]

        frame.pts = 9000
        frame.time_base = Fraction(1, 90000)
        ctx = av.CodecContext.create("mpeg4", "w")
        assert isinstance(ctx, VideoCodecContext)
        ctx.width = ctx.height = 64
        ctx.pix_fmt = "yuv420p"
        ctx.framerate = Fraction(30)
        packets = ctx.encode(frame) + ctx.encode(None)
        assert [packet.pts for packet in packets] == [3]
        assert frame.pts == 9000
        assert frame.time_base == Fraction(1, 90000)

    def test_encode_leaves_audio_frame_times(self) -> None:
        ctx = av.CodecContext.create("pcm_s16le", "w")
        assert isinstance(ctx, AudioCodecContext)
        ctx.sample_rate = 44100
        ctx.format = "s16"
        ctx.layout = "stereo"
        ctx.time_base = Fraction(1, 1000)

        frame = AudioFrame(format="s16", layout="stereo", samples=441)
        frame.sample_rate = 44100
        frame.pts = 441
        frame.time_base = Fraction(1, 44100)
        packets = ctx.encode(frame)
        assert [packet.pts for packet in packets] == [10]
        assert frame.pts == 441
        assert frame.time_base == Fraction(1, 44100)

    def test_failed_open_keeps_time_base(self) -> None:
        ctx = av.CodecContext.create("mpeg4", "w")
        assert isinstance(ctx, VideoCodecContext)
        with pytest.raises(av.ArgumentError):
            ctx.open()  # no size or pixel format yet
        assert not ctx.time_base

        ctx.width = ctx.height = 64
        ctx.pix_fmt = "yuv420p"
        ctx.framerate = Fraction(30)
        ctx.open()
        assert ctx.time_base == Fraction(1, 30)

    def test_audio_padding(self) -> None:
        with av.open(fate_suite("mkv/codec_delay_opus.mkv")) as container:
            ctx = container.streams.audio[0].cctx
            assert ctx.initial_padding == 312
            assert ctx.seek_preroll == 3840
            assert ctx.block_align == 0

    def test_coded_side_data(self) -> None:
        with av.open(fate_suite("mov/displaymatrix.mov")) as container:
            stream = container.streams.video[0]
            ctx = stream.cctx
            assert ctx.bits_per_raw_sample == 8
            assert len(ctx.coded_side_data["display_matrix"]) == 36

            for _ in container.decode(stream):
                break
            assert ctx.frame_num == 1

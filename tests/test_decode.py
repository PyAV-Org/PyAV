import functools
import gc
import io
import pathlib
from fractions import Fraction
from typing import cast

import numpy as np
import pytest

import av
from av.codec.hwaccel import HWConfig
from av.sidedata.encparams import VideoBlockParams, VideoEncParams
from av.sidedata.motionvectors import MotionVector, MotionVectors
from av.sidedata.sidedata import SideData, Type
from av.subtitles.subtitle import SubtitleSet

from .common import TestCase, fate_suite, hwaccel_device_type


@functools.cache
def make_h264_test_video(path: str) -> None:
    """Generates a black H264 test video with two streams for testing hardware decoding."""

    # We generate a file here that's designed to be as compatible as possible with hardware
    # encoders. Hardware encoders are sometimes very picky and the errors we get are often
    # opaque, so there is nothing much we (PyAV) can do. The user needs to figure that out
    # if they want to use hwaccel. We only want to test the PyAV plumbing here.
    # Our video is H264, 1280x720p (note that some decoders have a minimum resolution limit), 24fps,
    # 8-bit yuv420p.
    pathlib.Path(path).parent.mkdir(parents=True, exist_ok=True)
    output_container = av.open(path, "w")

    streams = []
    for _ in range(2):
        stream = output_container.add_stream("libx264", rate=24)
        assert isinstance(stream, av.VideoStream)
        stream.cctx.width = 1280
        stream.cctx.height = 720
        stream.cctx.pix_fmt = "yuv420p"
        streams.append(stream)

    for _ in range(24):
        frame = av.VideoFrame.from_ndarray(
            np.zeros((720, 1280, 3), dtype=np.uint8), format="rgb24"
        )
        for stream in streams:
            for packet in stream.encode(frame):
                output_container.mux(packet)

    for stream in streams:
        for packet in stream.encode():
            output_container.mux(packet)

    output_container.close()


def make_av1_test_video(path: str) -> None:
    """Generates a black AV1 test video, or skips the test without an AV1 encoder."""
    for encoder in ("libsvtav1", "libaom-av1", "librav1e"):
        if encoder in av.codecs_available:
            break
    else:
        pytest.skip("No AV1 encoder is available to generate the test video.")

    pathlib.Path(path).parent.mkdir(parents=True, exist_ok=True)
    with av.open(path, "w") as output_container:
        stream = output_container.add_stream(encoder, rate=24)
        assert isinstance(stream, av.VideoStream)
        stream.cctx.width = 1280
        stream.cctx.height = 720
        stream.cctx.pix_fmt = "yuv420p"

        for _ in range(24):
            frame = av.VideoFrame.from_ndarray(
                np.zeros((720, 1280, 3), dtype=np.uint8), format="rgb24"
            )
            output_container.mux(stream.encode(frame))
        output_container.mux(stream.encode())


@pytest.mark.parametrize(
    "cls",
    [HWConfig, SideData, MotionVectors, MotionVector, VideoEncParams, VideoBlockParams],
)
def test_wrapper_cannot_be_created_empty(cls: type[object]) -> None:
    # Skipping the constructor used to leave a NULL pointer that getters read.
    with pytest.raises(TypeError):
        cls.__new__(cls)


class TestDecode(TestCase):
    def test_decode_stream_without_codec_context(self) -> None:
        buffer = io.BytesIO()
        with av.open(buffer, "w", format="mp4") as output:
            stream = output.add_mux_stream("h264", width=16, height=16)
            packet = av.Packet(b"invalid")
            packet.stream = stream
            packet.pts = packet.dts = 0
            packet.time_base = Fraction(1, 1000)
            output.mux(packet)

        # Keep the MP4 video stream while making its codec unknown to FFmpeg.
        data = buffer.getvalue().replace(b"avc1", b"zzzz")
        with av.open(io.BytesIO(data)) as container:
            stream = container.streams.video[0]
            assert stream.cctx is None
            with pytest.raises(av.DecoderNotFoundError):
                list(container.decode(stream))

    def test_mux_stream_without_codec_context(self) -> None:
        with av.open(io.BytesIO(), "w", format="mp4") as output:
            stream = output.add_mux_stream("h264", width=16, height=16)
            assert isinstance(stream, av.VideoStream)
            assert stream.cctx is None
            with pytest.raises(av.EncoderNotFoundError):
                stream.encode(None)

            # A bitstream filter only needs to update codecpar for a mux stream.
            av.BitStreamFilterContext("h264_mp4toannexb", "h264", out_stream=stream)

    def test_decoded_video_frame_count(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        video_stream = next(s for s in container.streams if s.type == "video")

        assert video_stream is container.streams.video[0]

        frame_count = 0
        for frame in container.decode(video_stream):
            frame_count += 1

        assert frame_count == video_stream.frames

    def test_best_effort_timestamp(self) -> None:
        assert av.VideoFrame(16, 16, "yuv420p").best_effort_timestamp is None

        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            for frame in container.decode(video=0):
                # MP4 stores valid PTS, so the decoder's estimate is the PTS.
                assert frame.pts is not None
                assert frame.best_effort_timestamp == frame.pts

    def test_flush_packets_have_stream_index(self) -> None:
        with av.open(fate_suite("mpegts/pmtchange.ts")) as container:
            flush = [packet for packet in container.demux() if packet.dts is None]
            assert len(flush) == len(container.streams)
            for packet in flush:
                assert packet.stream is not None
                assert packet.stream_index == packet.stream.index

    def test_flushed_frames_keep_time_base(self) -> None:
        # `decode()` with no packet has no packet to take the time base from;
        # it must fall back to the one the container set on the context.
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        ctx = stream.cctx
        assert ctx is not None

        for packet in container.demux(stream):
            if packet.dts is None:  # the dummy flush packet
                break
            ctx.decode(packet)

        flushed = ctx.decode()
        assert flushed
        for frame in flushed:
            assert frame.time_base == stream.time_base

    def test_decode_audio_corrupt(self) -> None:
        # write an empty file
        path = self.sandboxed("empty.flac")
        with open(path, "wb"):
            pass

        packet_count = 0
        frame_count = 0
        audio_frame: av.AudioFrame | None = None

        with av.open(path) as container:
            for packet in container.demux(audio=0):
                for frame in packet.decode():
                    frame_count += 1
                    audio_frame = frame
                packet_count += 1

        assert packet_count == 1
        assert frame_count == 0

    def test_decode_audio_sample_count(self) -> None:
        container = av.open(fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav"))
        audio_stream = next(s for s in container.streams if s.type == "audio")

        assert audio_stream is container.streams.audio[0]
        assert isinstance(audio_stream, av.AudioStream)

        sample_count = 0

        for frame in container.decode(audio_stream):
            sample_count += frame.samples

        assert audio_stream.duration is not None
        assert audio_stream.time_base is not None
        total_samples = (
            audio_stream.duration
            * audio_stream.cctx.sample_rate.numerator
            / audio_stream.time_base.denominator
        )
        assert sample_count == total_samples

    def test_decoded_time_base(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]

        assert stream.time_base == Fraction(1, 25)

        video_frame: av.VideoFrame | None = None

        for packet in container.demux(stream):
            for frame in packet.decode():
                video_frame = frame
                assert not isinstance(frame, SubtitleSet)
                assert packet.time_base == frame.time_base
                assert stream.time_base == frame.time_base
                return

    def test_decoded_motion_vectors(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        cctx = stream.cctx
        cctx.options = {"flags2": "+export_mvs"}

        for frame in container.decode(stream):
            vectors = frame.side_data.get("MOTION_VECTORS")
            if frame.key_frame:
                # Key frame don't have motion vectors
                assert vectors is None
            else:
                assert vectors is not None and len(vectors) > 0
                return

    def test_motion_vector_index_bounds(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        stream.cctx.options = {"flags2": "+export_mvs"}

        for frame in container.decode(stream):
            vectors = frame.side_data.get("MOTION_VECTORS")
            if vectors is None or not len(vectors):
                continue

            # Negative indices count from the end rather than reading off the
            # front of the buffer.
            assert vectors[-1].source == vectors[len(vectors) - 1].source
            for bad in (len(vectors), -len(vectors) - 1, -(10**9)):
                with pytest.raises(IndexError):
                    vectors[bad]
            return

    def test_decoded_motion_vectors_no_flag(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]

        for frame in container.decode(stream):
            vectors = frame.side_data.get("MOTION_VECTORS")
            if not frame.key_frame:
                assert vectors is None
                return

    def test_decoded_video_enc_params(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        stream.cctx.options = {"export_side_data": "venc_params"}

        for frame in container.decode(stream):
            video_enc_params = cast(
                VideoEncParams,
                frame.side_data.get("VIDEO_ENC_PARAMS"),
            )
            assert video_enc_params is not None
            assert video_enc_params.nb_blocks == 40 * 24

            first_block = video_enc_params.block_params(0)
            assert video_enc_params.qp + first_block.delta_qp == 29

            # The block points into the side data, so it must keep it alive.
            assert video_enc_params in gc.get_referents(first_block)
            return

    def test_decoded_video_enc_params_no_flag(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        # When no additional flag is given, there should be no side data with the video encoding params

        for frame in container.decode(stream):
            video_enc_params = frame.side_data.get("VIDEO_ENC_PARAMS")
            assert video_enc_params is None

    def test_decode_video_corrupt(self) -> None:
        # write an empty file
        path = self.sandboxed("empty.h264")
        with open(path, "wb"):
            pass

        packet_count = 0
        frame_count = 0

        with av.open(path) as container:
            for packet in container.demux(video=0):
                for frame in packet.decode():
                    frame_count += 1
                packet_count += 1

        assert packet_count == 1
        assert frame_count == 0

    def test_decode_close_then_use(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        container.close()

        # Check accessing every attribute either works or raises
        # an `AssertionError`.
        for attr in dir(container):
            with self.subTest(attr=attr):
                try:
                    getattr(container, attr)
                except AssertionError:
                    pass

    def test_flush_decoded_video_frame_count(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        video_stream = container.streams.video[0]

        # Decode the first GOP, which requires a flush to get all frames
        have_keyframe = False
        input_count = 0
        output_count = 0

        for packet in container.demux(video_stream):
            if packet.is_keyframe:
                if have_keyframe:
                    break
                have_keyframe = True

            input_count += 1

            for frame in video_stream.decode(packet):
                output_count += 1

        # Check the test works as expected and requires a flush
        assert output_count < input_count

        for frame in video_stream.decode(None):
            # Flushing has no packet to take the time base from, so it comes
            # from the context.
            assert frame.time_base == video_stream.time_base
            output_count += 1

        assert output_count == input_count

    def test_side_data_mapping_protocol(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        stream.cctx.options = {"flags2": "+export_mvs"}

        for frame in container.decode(stream):
            side_data = frame.side_data
            if not len(side_data):
                continue

            # Iteration yields keys, so the Mapping mixins work off it.
            keys = list(side_data)
            assert all(isinstance(key, Type) for key in keys)
            assert keys == list(side_data.keys())
            assert len(keys) == len(side_data)
            assert list(side_data.items()) == [(k, side_data[k]) for k in keys]
            assert list(side_data.values()) == [side_data[k] for k in keys]
            assert side_data == dict(side_data)
            assert keys[0] in side_data

            # Values stay reachable positionally.
            assert side_data[0] is side_data[keys[0]]
            assert list(side_data[:]) == list(side_data.values())

            # An out-of-range position is a missing key to get() and `in`.
            assert side_data.get(99) is None
            assert 99 not in side_data  # type: ignore[comparison-overlap]
            with pytest.raises(IndexError):
                side_data[99]
            return

    def test_side_data_outlives_make_writable(self) -> None:
        # Making a frame writable replaces its side data entries, which the
        # SideData objects taken from it must not point into.
        enc = av.CodecContext.create("mpeg4", "w")
        enc.width, enc.height, enc.pix_fmt = 64, 64, "yuv420p"
        enc.time_base = Fraction(1, 25)
        packets: list[av.Packet[av.stream.Stream]] = []
        for i in range(4):
            frame = av.VideoFrame.from_ndarray(
                np.roll(np.arange(64 * 64, dtype=np.uint8).reshape(64, 64), 4 * i, 1),
                format="gray",
            ).reformat(format="yuv420p")
            frame.pts = i
            packets += enc.encode(frame)
        packets += enc.encode(None)

        dec = av.CodecContext.create("mpeg4", "r")
        dec.options = {"flags2": "+export_mvs"}
        # The decoder keeps a reference to its last frame, so making that one
        # writable copies it.
        for packet in packets:
            frames = dec.decode(packet)
            if frames and frames[0].side_data.get("MOTION_VECTORS"):
                break
        frame = frames[0]
        vectors = cast(MotionVectors, frame.side_data.get("MOTION_VECTORS"))
        before = (vectors.type, bytes(vectors), vectors.to_ndarray().tolist())

        frame.make_writable()
        del frames, packets
        gc.collect()
        # Reallocate the freed memory, so a dangling pointer would read new data.
        _reuse = [bytearray(len(before[1])) for _ in range(1000)]
        assert (vectors.type, bytes(vectors), vectors.to_ndarray().tolist()) == before

    def test_side_data_type_unknown(self) -> None:
        """A type only a newer FFmpeg names must not take Type() down."""
        unknown = Type(1 << 20)
        assert unknown.name == "UNKNOWN_1048576"
        assert unknown.value == 1 << 20
        assert Type(1 << 20) is unknown
        assert "UNKNOWN_1048576" not in Type.__members__

        with pytest.raises(ValueError):
            Type("not a side data type")

    def test_no_side_data(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        frame = next(container.decode(video=0))
        assert frame.rotation == 0

    def test_side_data(self) -> None:
        container = av.open(fate_suite("mov/displaymatrix.mov"))
        frame = next(container.decode(video=0))
        assert frame.rotation == -90

    def test_hardware_decode(self) -> None:
        device_type = hwaccel_device_type()

        test_video_path = "tests/assets/black.mp4"
        make_h264_test_video(test_video_path)

        hwaccel = av.codec.hwaccel.HWAccel(
            device_type=device_type, allow_software_fallback=False
        )

        container = av.open(test_video_path, hwaccel=hwaccel)
        video_stream = container.streams.video[0]
        assert video_stream.cctx.is_hwaccel

        frame_count = 0
        for frame in container.decode(video_stream):
            frame_count += 1

        assert frame_count == video_stream.frames

    def test_hardware_decode_picks_a_decoder_for_the_device(self) -> None:
        device_type = hwaccel_device_type()

        # The default AV1 decoder is libdav1d when FFmpeg is built with it, and
        # it has no hardware configs. The native decoder owns the hwaccels.
        native = av.Codec("av1", "r")
        if not any(
            config.device_type.name == device_type for config in native.hardware_configs
        ):
            pytest.skip(f"FFmpeg has no AV1 hwaccel for {device_type}.")

        test_video_path = "tests/assets/black_av1.mp4"
        make_av1_test_video(test_video_path)

        hwaccel = av.codec.hwaccel.HWAccel(
            device_type=device_type, allow_software_fallback=False, is_hw_owned=True
        )

        with av.open(test_video_path, hwaccel=hwaccel) as container:
            video_stream = container.streams.video[0]
            assert video_stream.codec_context.is_hwaccel
            hardware_format = next(
                config.format
                for config in video_stream.codec_context.codec.hardware_configs
                if config.device_type.name == device_type
            )
            assert hardware_format is not None

            frames = container.decode(video_stream)
            try:
                first_frame = next(frames)
            except NotImplementedError:
                pytest.skip(f"The {device_type} device cannot decode AV1.")

            formats = [first_frame.format.name]
            formats.extend(frame.format.name for frame in frames)

        assert formats == [hardware_format.name] * 24

    def test_hardware_create_keeps_flags(self) -> None:
        device_type = hwaccel_device_type()

        # AV_CUDA_USE_PRIMARY_CONTEXT. It is the only flag FFmpeg defines for
        # device creation, and every other device type ignores it.
        hwaccel = av.codec.hwaccel.HWAccel(device_type=device_type, flags=1)
        created = hwaccel.create(av.Codec("h264", "r"))
        assert created.flags == 1


@pytest.mark.parametrize("is_hw_owned", [False, True])
def test_hardware_decode_download_preserves_frame_props(is_hw_owned: bool) -> None:
    device_type = hwaccel_device_type()

    test_video_path = fate_suite("hevc/hdr10_plus_h265_sample.hevc")
    cpu_frame = decode_first_video_frame(test_video_path)
    hw_frame = decode_first_video_frame(
        test_video_path,
        av.codec.hwaccel.HWAccel(
            device_type=device_type,
            is_hw_owned=is_hw_owned,
            allow_software_fallback=False,
        ),
    )

    # Ensure that hardware decoding preserves the frame properties, see #2231
    assert_video_frame_color_props_match(hw_frame, cpu_frame)

    # Ensure that reformatting also preserves them, even for hardware frames
    cpu_frame = cpu_frame.reformat(format="bgr24")
    hw_frame = hw_frame.reformat(format="bgr24")
    assert_video_frame_color_props_match(hw_frame, cpu_frame)


@pytest.mark.parametrize(
    "path, sw_format",
    [
        ("h264/extradata-reload-multi-stsd.mov", "nv12"),
        ("hevc/hdr10_plus_h265_sample.hevc", "p010le"),
    ],
)
def test_videotoolbox_planes_match_downloaded_frame(path: str, sw_format: str) -> None:
    if hwaccel_device_type() != "videotoolbox":
        pytest.skip("only VideoToolbox frames are mapped")

    frame = decode_first_video_frame(
        fate_suite(path),
        av.codec.hwaccel.HWAccel("videotoolbox", is_hw_owned=True),
    )
    assert frame.sw_format is not None and frame.sw_format.name == sw_format
    copied = frame.reformat(format=sw_format)
    for mapped, plane in zip(frame.planes, copied.planes, strict=True):
        assert memoryview(mapped).readonly
        assert np.array_equal(np.from_dlpack(mapped), np.from_dlpack(plane))


def test_hardware_frame_resize_without_format() -> None:
    device_type = hwaccel_device_type()

    hw_frame = decode_first_video_frame(
        fate_suite("h264/extradata-reload-multi-stsd.mov"),
        av.codec.hwaccel.HWAccel(
            device_type=device_type,
            is_hw_owned=True,
            allow_software_fallback=False,
        ),
    )
    assert hw_frame.sw_format is not None

    # Without a format, the downloaded frame keeps its software format.
    resized = hw_frame.reformat(width=128, height=64)
    assert resized.format.name == hw_frame.sw_format.name
    assert (resized.width, resized.height) == (128, 64)


def test_videotoolbox_planes_stay_read_only_through_dlpack() -> None:
    if hwaccel_device_type() != "videotoolbox":
        pytest.skip("only VideoToolbox frames are mapped")

    frame = decode_first_video_frame(
        fate_suite("h264/extradata-reload-multi-stsd.mov"),
        av.codec.hwaccel.HWAccel("videotoolbox", is_hw_owned=True),
    )
    imported = av.VideoFrame.from_dlpack(frame.planes, format="nv12")
    for plane in imported.planes:
        assert memoryview(plane).readonly


def test_hardware_frame_reformat_matches_downloaded_frame() -> None:
    device_type = hwaccel_device_type()

    test_video_path = fate_suite("h264/extradata-reload-multi-stsd.mov")
    downloaded_frame = decode_first_video_frame(
        test_video_path,
        av.codec.hwaccel.HWAccel(
            device_type=device_type,
            is_hw_owned=False,
            allow_software_fallback=False,
        ),
    )
    hw_frame = decode_first_video_frame(
        test_video_path,
        av.codec.hwaccel.HWAccel(
            device_type=device_type,
            is_hw_owned=True,
            allow_software_fallback=False,
        ),
    )
    assert downloaded_frame.format.name != hw_frame.format.name  # E.g. cuda vs nv12

    # Download hw_frame to CPU and ensure the contents match downloaded_frame
    sw_format = downloaded_frame.format.name
    reformatted_frame = hw_frame.reformat(format=sw_format)
    assert reformatted_frame.format.name == downloaded_frame.format.name
    assert np.array_equal(
        reformatted_frame.to_ndarray(format=sw_format),
        downloaded_frame.to_ndarray(format=sw_format),
    )


def decode_first_video_frame(
    path: str, hwaccel: av.codec.hwaccel.HWAccel | None = None
) -> av.VideoFrame:
    with av.open(path, hwaccel=hwaccel) as container:
        for packet in container.demux(video=0):
            frames = packet.decode()
            if frames:
                return frames[0]
    raise AssertionError("expected at least one decoded frame")


def assert_video_frame_color_props_match(
    actual: av.VideoFrame, expected: av.VideoFrame
) -> None:
    assert actual.color_range == expected.color_range
    assert actual.colorspace == expected.colorspace
    assert actual.color_primaries == expected.color_primaries
    assert actual.color_trc == expected.color_trc

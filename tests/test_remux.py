import io
import os
from fractions import Fraction
from typing import Any

import numpy as np
import pytest

import av
import av.datasets

from .common import fate_suite, sandboxed


def test_video_remux() -> None:
    input_path = av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")
    output_path = sandboxed("remuxed.mkv")
    input_ = av.open(input_path)
    output = av.open(output_path, "w")

    in_stream = input_.streams.video[0]
    out_stream = output.add_stream_from_template(in_stream)

    for packet in input_.demux(in_stream):
        if packet.size == 0:  # skip the flushing packet, not keyframes with no DTS
            continue

        packet.stream = out_stream
        output.mux(packet)

    input_.close()
    output.close()

    with av.open(output_path) as container:
        # Assert output is a valid media file
        assert len(container.streams.video) == 1
        assert len(container.streams.audio) == 0
        assert container.streams.video[0].cctx.codec.name == "h264"

        packet_count = 0
        for packet in container.demux(video=0):
            packet_count += 1

        assert packet_count > 50


def test_add_mux_stream_video() -> None:
    """add_mux_stream creates a video stream without a CodecContext."""
    input_path = av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")

    buf = io.BytesIO()
    with av.open(input_path) as input_:
        in_stream = input_.streams.video[0]
        width = in_stream.cctx.width
        height = in_stream.cctx.height

        with av.open(buf, "w", format="mp4") as output:
            out_stream = output.add_mux_stream(
                in_stream.cctx.name, width=width, height=height
            )
            assert isinstance(out_stream, av.VideoStream)
            assert out_stream.cctx is None
            assert out_stream.type == "video"

            out_stream.time_base = in_stream.time_base

            for packet in input_.demux(in_stream):
                if packet.size == 0:
                    continue
                packet.stream = out_stream
                output.mux(packet)

    buf.seek(0)
    with av.open(buf) as result:
        assert len(result.streams.video) == 1
        assert result.streams.video[0].cctx.width == width
        assert result.streams.video[0].cctx.height == height


def test_add_mux_stream_no_codec_context() -> None:
    """add_mux_stream streams have no codec context and repr does not crash."""
    buf = io.BytesIO()
    with av.open(buf, "w", format="mp4") as output:
        video_stream = output.add_mux_stream("h264", width=1920, height=1080)
        audio_stream = output.add_mux_stream("aac", rate=44100)

        assert video_stream.cctx is None
        assert audio_stream.cctx is None
        # repr should not crash
        assert "video/<nocodec>" in repr(video_stream)
        assert "audio/<nocodec>" in repr(audio_stream)


def test_add_mux_stream_matroska_extradata() -> None:
    """Regression test for #2198.

    Muxing pre-encoded H.264 packets into Matroska used to fail in
    ``avformat_write_header`` because the muxer needs ``CodecPrivate`` (the codec
    extradata) before the first packet is written. When the packets are annex-b
    with in-band parameter sets but the stream has no extradata,
    ``add_mux_stream`` extracts it from the bitstream so the file is written and
    stays decodable.
    """
    if av.codec.Codec("h264", "w").name != "libx264":
        pytest.skip("requires libx264")

    # Encode without a global header, so the packets carry annex-b parameter
    # sets in-band and the codec context exposes no extradata to copy.
    cc = av.CodecContext.create("libx264", "w")
    cc.width, cc.height, cc.pix_fmt = 320, 240, "yuv420p"
    cc.time_base = Fraction(1, 24)
    cc.framerate = Fraction(24, 1)

    packets = []
    for i in range(24):
        frame = av.VideoFrame.from_ndarray(
            np.zeros((240, 320, 3), dtype="uint8"), format="rgb24"
        )
        frame.pts = i
        frame.time_base = Fraction(1, 24)
        packets.extend(cc.encode(frame))
    packets.extend(cc.encode(None))
    assert cc.extradata is None  # nothing to copy onto the stream

    buf = io.BytesIO()
    with av.open(buf, "w", format="matroska") as output:
        out_stream = output.add_mux_stream("libx264", rate=24, width=320, height=240)
        for packet in packets:
            packet.stream = out_stream
            output.mux(packet)

    assert _decoded_frame_count(buf) == 24


def test_add_stream_from_template_copies_time_base() -> None:
    """add_stream_from_template must propagate the source stream's time_base.

    AVCodecParameters does not carry time_base, so without an explicit copy
    the output stream's time_base stays as None
    """
    video_path = av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")
    with (
        av.open(video_path) as input_,
        av.open(io.BytesIO(), "w", format="mp4") as output,
    ):
        in_video = input_.streams.video[0]
        out_video = output.add_stream_from_template(in_video)
        assert out_video.time_base is not None
        assert out_video.time_base == in_video.time_base

    audio_path = fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav")
    with (
        av.open(audio_path) as input_,
        av.open(io.BytesIO(), "w", format="wav") as output,
    ):
        in_audio = input_.streams.audio[0]
        out_audio = output.add_stream_from_template(in_audio)
        assert out_audio.time_base is not None
        assert out_audio.time_base == in_audio.time_base


def _make_b_frame_mkv(n: int = 48) -> io.BytesIO:
    """Encode `n` frames with B-frames into an in-memory MKV.

    Matroska stores only presentation timestamps, so when this is demuxed again
    libavformat cannot reconstruct a DTS for the leading reordered packets and
    leaves it as None -- including on the very first packet, which is the
    keyframe. That is exactly the layout that broke the remux example in #1917.
    """
    buf = io.BytesIO()
    with av.open(buf, "w", format="matroska") as out:
        stream = out.add_stream("h264", rate=30)
        stream.cctx.width, stream.cctx.height, stream.cctx.pix_fmt = 160, 120, "yuv420p"
        stream.cctx.options = {"bf": "3", "g": "30"}
        for i in range(n):
            img = np.full((120, 160, 3), (i * 5) % 256, dtype="uint8")
            frame = av.VideoFrame.from_ndarray(img, format="rgb24")
            for packet in stream.encode(frame):
                out.mux(packet)
        for packet in stream.encode(None):
            out.mux(packet)
    buf.seek(0)
    return buf


def _decoded_frame_count(buf: io.BytesIO) -> int:
    buf.seek(0)
    with av.open(buf, "r") as container:
        return sum(1 for _ in container.decode(video=0))


def test_remux_keeps_keyframe_with_none_dts() -> None:
    """Regression test for #1917.

    A keyframe can legitimately demux with ``dts is None`` (B-frame stream in a
    PTS-only container like MKV). The remux loop must skip only the empty
    flushing packet (``size == 0``), not every ``dts is None`` packet, otherwise
    the keyframe is dropped and the output is undecodable.
    """
    if av.codec.Codec("h264", "w").name != "libx264":
        pytest.skip("requires libx264")

    source = _make_b_frame_mkv()
    expected_frames = _decoded_frame_count(source)
    assert expected_frames > 0

    # Precondition: the first packet really is a keyframe without a DTS, which is
    # what the old `dts is None` filter would have wrongly discarded.
    source.seek(0)
    with av.open(source, "r") as input_:
        first = next(p for p in input_.demux(input_.streams.video[0]) if p.size)
        assert first.is_keyframe
        assert first.dts is None

    source.seek(0)
    output = io.BytesIO()
    with (
        av.open(source, "r") as input_,
        av.open(output, "w", format="matroska") as out,
    ):
        in_video = input_.streams.video[0]
        out_video = out.add_stream_from_template(in_video)
        for packet in input_.demux(in_video):
            if packet.size == 0:  # the flushing packet, not a keyframe with no DTS
                continue
            packet.stream = out_video
            out.mux(packet)

    # The keyframe survived: every frame still decodes and the first packet of
    # the remuxed stream is a keyframe.
    assert _decoded_frame_count(output) == expected_frames
    output.seek(0)
    with av.open(output, "r") as container:
        first_out = next(p for p in container.demux(video=0) if p.size)
        assert first_out.is_keyframe


def test_remux_clear_initial_padding() -> None:
    """A segment cut from the middle of an AAC stream has no priming samples.

    Matroska stores the template's initial_padding as CodecDelay, so unless it
    is cleared the decoder drops the segment's first 1024 real samples. The
    source is Matroska too: the MP4 demuxer only reports AAC priming as
    initial_padding from libavformat 63 (FFmpeg 9) on.
    """
    source = io.BytesIO()
    with av.open(source, "w", format="matroska") as out:
        stream = out.add_stream("aac", rate=48000, layout="mono")
        for i in range(20):
            frame = av.AudioFrame.from_ndarray(
                np.zeros((1, 1024), dtype="f4"), format="fltp", layout="mono"
            )
            frame.sample_rate = 48000
            frame.pts = i * 1024
            for packet in stream.encode(frame):
                out.mux(packet)
        for packet in stream.encode():
            out.mux(packet)

    source.seek(0)
    segment = io.BytesIO()
    with (
        av.open(source, "r") as input_,
        av.open(segment, "w", format="matroska") as out,
    ):
        in_audio = input_.streams.audio[0]
        assert in_audio.cctx.initial_padding == 1024

        out_audio = out.add_stream_from_template(in_audio)
        assert out_audio.cctx.initial_padding == 1024
        out_audio.cctx.initial_padding = 0

        packets = [p for p in input_.demux(in_audio) if p.dts is not None][10:]
        start = packets[0].pts
        assert start is not None
        for packet in packets:
            assert packet.pts is not None and packet.dts is not None
            packet.pts -= start
            packet.dts -= start
            packet.stream = out_audio
            out.mux(packet)

    segment.seek(0)
    with av.open(segment, "r") as container:
        audio = container.streams.audio[0]
        assert audio.cctx.initial_padding == 0
        assert sum(f.samples for f in container.decode(audio)) == len(packets) * 1024


def _annexb_packets(count: int) -> tuple[list[av.Packet[Any]], int, int]:
    """H.264 packets with in-band parameter sets, and their width and height."""
    if "h264_mp4toannexb" not in av.bitstream.bitstream_filters_available:
        pytest.skip("requires the h264_mp4toannexb bitstream filter")

    packets: list[av.Packet[Any]] = []
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as input_:
        stream = input_.streams.video[0]
        bsf = av.bitstream.BitStreamFilterContext("h264_mp4toannexb", in_stream=stream)
        for packet in input_.demux(stream):
            if packet.size == 0:
                continue
            for filtered in bsf.filter(packet):
                filtered.time_base = stream.time_base
                packets.append(filtered)
        return packets[:count], stream.cctx.width, stream.cctx.height


def test_add_mux_stream_buffered_packets_are_not_aliased() -> None:
    packets, width, height = _annexb_packets(20)
    time_base = packets[0].time_base
    expected = [float(p.pts * p.time_base) for p in packets if p.pts is not None]

    buf = io.BytesIO()
    with av.open(buf, "w", format="mp4") as output:
        video = output.add_mux_stream(
            "h264", width=width, height=height, time_base=time_base
        )
        # Never gets a packet, so the packets of the first stream are held
        # until close().
        output.add_mux_stream("h264", width=width, height=height, time_base=time_base)

        for packet in packets:
            packet.stream = video
            output.mux(packet)
            # The caller's packet is its own again once it is muxed.
            packet.pts = packet.dts = None

    buf.seek(0)
    with av.open(buf, "r") as result:
        got = [
            float(p.pts * p.time_base)
            for p in result.demux(video=0)
            if p.pts is not None
        ]
    assert len(expected) == len(packets)
    assert got == pytest.approx(expected)


def test_add_mux_stream_bad_stream_index_while_buffering() -> None:
    packets, width, height = _annexb_packets(20)
    time_base = packets[0].time_base

    buf = io.BytesIO()
    with (
        av.open(fate_suite("mpegts/pmtchange.ts")) as other,
        av.open(buf, "w", format="mp4") as output,
    ):
        video = output.add_mux_stream(
            "h264", width=width, height=height, time_base=time_base
        )
        output.add_mux_stream("h264", width=width, height=height, time_base=time_base)

        for i, packet in enumerate(packets):
            if i == 5:
                # Rejected now, not when close() flushes what it held.
                packet.stream = other.streams[9]
                with pytest.raises(ValueError, match="stream_index"):
                    output.mux(packet)
            packet.stream = video
            output.mux(packet)

    buf.seek(0)
    with av.open(buf, "r") as result:
        assert len([p for p in result.demux(video=0) if p.size]) == len(packets)


def test_close_after_failed_header() -> None:
    packets, _, _ = _annexb_packets(3)

    # Without a size, mp4 cannot write the header.
    output = av.open(io.BytesIO(), "w", format="mp4")
    stream = output.add_mux_stream("h264")
    for i, packet in enumerate(packets):
        packet.stream = stream
        # FFmpeg cannot write a header twice, so the first failure is final.
        with pytest.raises(av.ArgumentError if i == 0 else RuntimeError):
            output.mux(packet)
    output.close()

    with pytest.raises(RuntimeError, match="mine"):
        with av.open(io.BytesIO(), "w", format="mp4") as output:
            packets[0].stream = output.add_mux_stream("h264")
            with pytest.raises(av.ArgumentError):
                output.mux(packets[0])
            raise RuntimeError("mine")


def _count_open_files() -> int:
    return len(os.listdir("/dev/fd"))


@pytest.mark.skipif(not os.path.isdir("/dev/fd"), reason="needs /dev/fd")
def test_close_after_failed_start_closes_file() -> None:
    before = _count_open_files()
    output = av.open(sandboxed("failed_start.mkv"), "w")
    output.add_mux_stream("h264", width=16, height=16)
    output.metadata["title"] = 5  # type: ignore[assignment]
    with pytest.raises(AttributeError):
        output.start_encoding()
    output.close()
    assert _count_open_files() == before


@pytest.mark.skipif(not os.path.isdir("/dev/fd"), reason="needs /dev/fd")
def test_close_after_failed_flush_closes_file() -> None:
    before = _count_open_files()
    path = sandboxed("failed_flush.mp4")
    output = av.open(path, "w")
    packet = av.Packet(b"\0\0\0\1\x09\xf0")
    packet.stream = output.add_mux_stream("h264", width=16, height=16)
    packet.time_base = Fraction(1, 25)
    packet.pts, packet.dts = 5, 10  # which no muxer takes
    # Holds what is muxed, until this stream's extradata is known too.
    output.add_mux_stream("h264", width=16, height=16)
    output.mux(packet)
    with pytest.raises(av.ArgumentError):
        output.close()
    assert _count_open_files() == before
    # What was written before the failure is in the file.
    assert os.path.getsize(path) > 0


def test_add_stream_after_header() -> None:
    with (
        av.open(fate_suite("h264/interlaced_crop.mp4")) as input_,
        av.open(io.BytesIO(), "w", format="mpegts") as output,
    ):
        stream = output.add_stream("mpeg4", rate=24)
        stream.codec_context.width = stream.codec_context.height = 64
        stream.codec_context.pix_fmt = "yuv420p"
        output.start_encoding()

        with pytest.raises(ValueError, match="after the header"):
            output.add_stream("mpeg4", rate=24)
        with pytest.raises(ValueError, match="after the header"):
            output.add_mux_stream("h264", width=16, height=16)
        with pytest.raises(ValueError, match="after the header"):
            output.add_stream_from_template(input_.streams.video[0])
        with pytest.raises(ValueError, match="after the header"):
            output.add_data_stream()
        with pytest.raises(ValueError, match="after the header"):
            output.add_attachment("a.txt", "text/plain", b"a")
        assert len(output.streams) == 1


def test_mux_rejects_non_packets() -> None:
    with av.open(io.BytesIO(), "w", format="matroska") as output:
        output.add_stream("mpeg4", rate=24)
        with pytest.raises(TypeError):
            output.mux([None])  # type: ignore[list-item]


def test_sample_aspect_ratio_of_stream() -> None:
    # ffv1 does not carry it, so matroska writes the stream's.
    buf = io.BytesIO()
    with av.open(buf, "w", format="matroska") as output:
        stream = output.add_stream("ffv1", rate=24)
        stream.codec_context.width = stream.codec_context.height = 64
        stream.codec_context.pix_fmt = "yuv420p"
        stream.codec_context.sample_aspect_ratio = Fraction(4, 3)
        output.mux(stream.encode(av.VideoFrame(64, 64, "yuv420p")))
        output.mux(stream.encode(None))

    buf.seek(0)
    with av.open(buf) as result:
        assert result.streams.video[0].sample_aspect_ratio == Fraction(4, 3)


def test_template_keeps_stream_fields() -> None:
    buf = io.BytesIO()
    with (
        av.open(fate_suite("mov/displaymatrix.mov")) as input_,
        av.open(buf, "w", format="matroska") as output,
    ):
        template = input_.streams.video[0]
        assert template.sample_aspect_ratio == Fraction(1, 2)
        stream = output.add_stream_from_template(template)
        assert stream.disposition == template.disposition
        for packet in input_.demux(template):
            if packet.dts is not None:
                packet.stream = stream
                output.mux(packet)

    buf.seek(0)
    with av.open(buf) as result:
        video = result.streams.video[0]
        assert video.sample_aspect_ratio == Fraction(1, 2)
        assert video.disposition & av.stream.Disposition.default
        assert 29 < video.average_rate < 31


def test_template_copies_timecode_track() -> None:
    # mov writes a tmcd data stream for the timecode; copying it needs its rate.
    source = io.BytesIO()
    with av.open(source, "w", format="mov") as output:
        output.metadata["timecode"] = "01:00:00:00"
        stream = output.add_stream("mpeg4", rate=24)
        stream.codec_context.width = stream.codec_context.height = 64
        stream.codec_context.pix_fmt = "yuv420p"
        for i in range(3):
            frame = av.VideoFrame(64, 64, "yuv420p")
            frame.pts = i
            output.mux(stream.encode(frame))
        output.mux(stream.encode(None))

    source.seek(0)
    buf = io.BytesIO()
    with av.open(source, "r") as input_, av.open(buf, "w", format="mov") as output:
        assert len(input_.streams.data) == 1
        streams = {s.index: output.add_stream_from_template(s) for s in input_.streams}
        for packet in input_.demux():
            if packet.dts is not None:
                packet.stream = streams[packet.stream_index]
                output.mux(packet)

    buf.seek(0)
    with av.open(buf) as result:
        assert len(result.streams.data) == 1
        assert result.streams.data[0].metadata["timecode"] == "01:00:00:00"

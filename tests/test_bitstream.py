from __future__ import annotations

from fractions import Fraction
from typing import Any

import pytest

import av
from av import Packet
from av.bitstream import BitStreamFilterContext, bitstream_filters_available

from .common import fate_suite


def is_annexb(packet: Packet[Any] | bytes | None) -> bool:
    if packet is None:
        return False

    data = bytes(packet)
    return data[:3] == b"\0\0\x01" or data[:4] == b"\0\0\0\x01"


def test_filters_available() -> None:
    assert "h264_mp4toannexb" in bitstream_filters_available


def test_filter_chomp() -> None:
    ctx = BitStreamFilterContext("chomp")

    src_packets: tuple[Packet[Any], None] = (Packet(b"\x0012345\0\0\0"), None)
    assert bytes(src_packets[0]) == b"\x0012345\0\0\0"

    result_packets = []
    for p in src_packets:
        result_packets.extend(ctx.filter(p))

    assert len(result_packets) == 1
    assert bytes(result_packets[0]) == b"\x0012345"


def test_filter_keeps_input_packet() -> None:
    # The filter gets its own reference to the packet, so the caller's packet,
    # and a buffer view of it, still hold the data afterwards.
    ctx = BitStreamFilterContext("chomp")
    packet = Packet(b"\x0012345\0\0\0")
    view = memoryview(packet)

    assert [bytes(p) for p in ctx.filter(packet)] == [b"\x0012345"]
    assert bytes(packet) == b"\x0012345\0\0\0"
    assert bytes(view) == b"\x0012345\0\0\0"

    # An empty packet still means the end of the stream.
    assert ctx.filter(Packet()) == []
    with pytest.raises(av.ArgumentError):
        ctx.filter(Packet(b"more"))


def test_filter_setts() -> None:
    ctx = BitStreamFilterContext("setts=pts=N")

    ctx2 = BitStreamFilterContext(b"setts=pts=N")
    del ctx2

    p1 = Packet(b"\0")
    p1.pts = 42
    p2 = Packet(b"\0")
    p2.pts = 50
    src_packets = [p1, p2, None]

    result_packets: list[Packet[Any]] = []
    for p in src_packets:
        result_packets.extend(ctx.filter(p))

    assert len(result_packets) == 2
    assert result_packets[0].pts == 0
    assert result_packets[1].pts == 1


def test_filter_h264_mp4toannexb() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]
        ctx = BitStreamFilterContext("h264_mp4toannexb", stream)

        res_packets = []
        for p in container.demux(stream):
            assert not is_annexb(p)
            res_packets.extend(ctx.filter(p))

        assert len(res_packets) == stream.frames

        for res_packet in res_packets:
            assert is_annexb(res_packet)


def test_filter_setts_uses_stream_time_base() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]
        ctx = BitStreamFilterContext("setts=pts=PTS+10/TB", stream)

        offset = int(10 / stream.time_base)
        expected = []
        res_packets = []
        for p in container.demux(stream):
            if p.pts is not None:
                expected.append(p.pts + offset)
            res_packets.extend(ctx.filter(p))

        assert [p.pts for p in res_packets] == expected


def test_filter_setts_changes_time_base() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]
        time_base = Fraction(1, 1000)
        assert stream.time_base != time_base
        ctx = BitStreamFilterContext("setts=pts=PTS:dts=DTS:time_base=1/1000", stream)

        expected = []
        res_packets = []
        for p in container.demux(stream):
            if p.pts is not None:
                expected.append(float(p.pts * p.time_base))
            res_packets.extend(ctx.filter(p))

        assert [p.time_base for p in res_packets] == [time_base] * len(expected)
        for res_packet, seconds in zip(res_packets, expected):
            assert res_packet.pts is not None
            result = float(res_packet.pts * res_packet.time_base)
            assert abs(result - seconds) <= 0.0005


def test_filter_rescales_to_input_time_base() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]
        ctx = BitStreamFilterContext("setts=pts=PTS+1/TB", stream)

        packet = next(container.demux(stream))
        packet.time_base = Fraction(1, 10)
        packet.pts = packet.dts = 20

        # setts holds a packet until the next one, or the end.
        (result,) = ctx.filter(packet) + ctx.filter(None)
        assert result.pts is not None
        assert result.pts * result.time_base == 3
        # The caller's packet keeps its own times.
        assert packet.pts == 20
        assert packet.time_base == Fraction(1, 10)


def test_filter_in_stream_codec_and_name() -> None:
    # A Codec or codec-name str can stand in for a Stream to pin the input codec,
    # which is all a codec-specific filter needs to initialize.
    # (Filters that also need the stream's extradata, such as h264_mp4toannexb,
    # still require a full Stream to convert correctly.)
    for in_stream in ("h264", av.Codec("h264", "r")):
        ctx = BitStreamFilterContext("h264_mp4toannexb", in_stream)
        assert isinstance(ctx, BitStreamFilterContext)


def test_filter_in_stream_wrong_codec() -> None:
    # h264_mp4toannexb only supports h264, so a mismatched codec is rejected.
    with pytest.raises(av.ArgumentError):
        BitStreamFilterContext("h264_mp4toannexb", "hevc")


def test_filter_output_parameters() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]

        assert not is_annexb(stream.cctx.extradata)
        ctx = BitStreamFilterContext("h264_mp4toannexb", stream)
        assert not is_annexb(stream.cctx.extradata)
        del ctx

        _ = BitStreamFilterContext("h264_mp4toannexb", stream, out_stream=stream)
        assert is_annexb(stream.cctx.extradata)


def test_filter_flush() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4"), "r") as container:
        stream = container.streams.video[0]
        ctx = BitStreamFilterContext("h264_mp4toannexb", stream)

        res_packets = []
        for p in container.demux(stream):
            res_packets.extend(ctx.filter(p))
        assert len(res_packets) == stream.frames

        container.seek(0)
        # Without flushing, we expect to get an error: "A non-NULL packet sent after an EOF."
        with pytest.raises(av.ArgumentError):
            for p in container.demux(stream):
                ctx.filter(p)

        ctx.flush()
        container.seek(0)
        for p in container.demux(stream):
            res_packets.extend(ctx.filter(p))

        assert len(res_packets) == stream.frames * 2

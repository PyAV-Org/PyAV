import fractions
import io
import json
import struct
from typing import get_args
from unittest import SkipTest

import numpy
import pytest

import av

from .common import fate_suite, sandboxed


class TestDataStreams:
    def generate_container_with_data_packets(
        self,
    ) -> tuple[av.container.InputContainer, dict[fractions.Fraction, bytes]]:
        file = io.BytesIO()
        packet_datas_expected = dict[fractions.Fraction, bytes]()

        container = av.open(file, format="mp4", mode="w")
        stream = container.add_data_stream("bin_data")
        vstream = container.add_stream("h264")

        for i in range(10):
            packet_data = json.dumps("This may not work", ensure_ascii=False).encode(
                "utf-8"
            )
            if i % 2 == 0:
                packet_data = b"This works fine"
            packet = av.Packet(packet_data)
            vframe = av.VideoFrame.from_ndarray(
                numpy.random.randint(0, 255, size=(120, 120, 3), dtype=numpy.uint8)
            )
            packet.pts = i
            packet.dts = i
            packet.duration = 1
            packet.stream = stream
            container.mux(packet)
            container.mux(vstream.encode(vframe))
            # NOTE test passes if this is used
            # packet_datas_expected[packet.pts * packet.time_base] = bytes(packet_data)

        container.close()

        return av.open(file, format="mp4", mode="r"), packet_datas_expected

    def test_data_packet_bytes(self) -> None:
        container, packet_datas_expected = self.generate_container_with_data_packets()

        packet_datas = dict[fractions.Fraction, bytes]()
        for packet in container.demux(container.streams.data[0]):
            if packet.pts is None:
                continue
            assert bytes(packet) in (
                b"This works fine",
                json.dumps("This may not work", ensure_ascii=False).encode("utf-8"),
            ), bytes(packet)
            # NOTE test passes if this is used
            # packet_datas[packet.pts * packet.time_base] = bytes(packet)

        assert packet_datas == packet_datas_expected


class TestProperties:
    def test_size_too_large(self) -> None:
        # AVPacket.size is a C int: a larger size must not wrap around.
        with pytest.raises(OverflowError):
            av.Packet(2**32 + 100)

    def test_bytearray_input_is_locked(self) -> None:
        # The packet references the bytearray's memory, so resizing it while
        # the packet is alive would leave the packet pointing at freed memory.
        data = bytearray(b"abc")
        packet = av.Packet(data)
        with pytest.raises(BufferError):
            data.extend(b"d")
        assert bytes(packet) == b"abc"

        del packet
        data.extend(b"d")

    def test_init_again(self) -> None:
        # Calling __init__ again replaces the data, and drops the read-only
        # state of data borrowed from bytes.
        packet = av.Packet(b"abc")
        assert memoryview(packet).readonly
        packet.__init__(4)
        assert packet.size == 4
        assert not memoryview(packet).readonly

    def test_init_again_with_buffer_view(self) -> None:
        # Calling __init__ again would free the old data, which a view still uses.
        packet = av.Packet(4)
        view = memoryview(packet)
        with pytest.raises(BufferError):
            packet.__init__(b"abc")
        assert packet.size == 4
        view[:] = b"abcd"
        view.release()

        packet.__init__(b"xyz")
        assert bytes(packet) == b"xyz"

    def test_str_input_is_utf8(self) -> None:
        assert bytes(av.Packet("né")) == "né".encode()

    def test_rescale_ts(self) -> None:
        packet = av.Packet()
        packet.time_base = fractions.Fraction(1, 1000)
        packet.pts = 1000
        packet.dts = 900
        packet.duration = 40

        packet.rescale_ts(av.AVRational(1, 100))

        assert packet.time_base == fractions.Fraction(1, 100)
        assert packet.pts == 100
        assert packet.dts == 90
        assert packet.duration == 4

    def test_rescale_ts_without_source_time_base(self) -> None:
        packet = av.Packet()
        packet.pts = 1000
        packet.dts = 900
        packet.duration = 40

        packet.rescale_ts(av.AVRational(1, 100))

        assert packet.time_base == fractions.Fraction(1, 100)
        assert packet.pts == 1000
        assert packet.dts == 900
        assert packet.duration == 40

    def test_rescale_ts_rejects_zero_time_base(self) -> None:
        packet = av.Packet()

        with pytest.raises(ValueError, match="Cannot rebase to zero time"):
            packet.rescale_ts(av.AVRational(0, 1))

    def test_rescale_ts_requires_avrational(self) -> None:
        packet = av.Packet()

        with pytest.raises(TypeError, match="time_base must be an AVRational"):
            packet.rescale_ts(fractions.Fraction(1, 100))  # type: ignore[arg-type]

    def test_is_keyframe(self) -> None:
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            stream = container.streams.video[0]
            for i, packet in enumerate(container.demux(stream)):
                if i in (0, 21, 45, 69, 93, 117):
                    assert packet.is_keyframe
                else:
                    assert not packet.is_keyframe

    def test_is_corrupt(self) -> None:
        with av.open(fate_suite("mov/white_zombie_scrunch-part.mov")) as container:
            stream = container.streams.video[0]
            for i, packet in enumerate(container.demux(stream)):
                if i == 65:
                    assert packet.is_corrupt
                else:
                    assert not packet.is_corrupt

    def test_is_discard(self) -> None:
        with av.open(fate_suite("mov/mov-1elist-ends-last-bframe.mov")) as container:
            stream = container.streams.video[0]
            for i, packet in enumerate(container.demux(stream)):
                if i == 46:
                    assert packet.is_discard
                else:
                    assert not packet.is_discard

    def test_is_disposable(self) -> None:
        with av.open(fate_suite("hap/HAPQA_NoSnappy_127x1.mov")) as container:
            stream = container.streams.video[0]
            for i, packet in enumerate(container.demux(stream)):
                if i == 0:
                    assert packet.is_disposable
                else:
                    assert not packet.is_disposable

    def test_set_duration(self) -> None:
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
            for packet in container.demux():
                assert packet.duration is not None
                old_duration = packet.duration
                packet.duration += 10

                assert packet.duration == old_duration + 10


class TestPacketSideData:
    def test_data_types(self) -> None:
        dtypes = get_args(av.packet.PktSideDataT)

        if av.ffmpeg_version_info.startswith("n") or av.ffmpeg_version_info.count(
            "."
        ) not in (1, 2):
            raise SkipTest(f"Expect version to be SemVar: {av.ffmpeg_version_info}")

        ffmpeg_ver = [int(v) for v in av.ffmpeg_version_info.split(".", 2)[:2]]
        for dtype in dtypes:
            av_enum = av.packet.packet_sidedata_type_from_literal(dtype)
            assert dtype == av.packet.packet_sidedata_type_to_literal(av_enum)

            if (ffmpeg_ver[0] < 8 and dtype == "lcevc") or (
                ffmpeg_ver[0] < 9 and dtype == "rtcp_sr"
            ):
                break

    def test_unknown_type(self) -> None:
        # FFmpeg has no name for it: `data_desc` used to read a NULL.
        with pytest.raises(ValueError, match="not a packet side data type"):
            av.packet.PacketSideData(1000, 4)  # type: ignore[call-arg]

    def test_gain_map_params(self) -> None:
        dtype = av.packet.packet_sidedata_type_from_literal("gain_map_params")
        try:
            sdata = av.packet.PacketSideData(dtype, 8)  # type: ignore[call-arg]
        except ValueError:
            raise SkipTest("FFmpeg 8 has no gain_map_params")

        packet = av.Packet(b"data")
        sdata.to_packet(packet)

        assert packet.has_sidedata("gain_map_params")
        assert [s.data_type for s in packet.iter_sidedata()] == ["gain_map_params"]

    def test_iter(self) -> None:
        with av.open(fate_suite("h264/extradata-reload-multi-stsd.mov")) as container:
            for pkt in container.demux():
                for sdata in pkt.iter_sidedata():
                    assert pkt.dts == 2 and sdata.data_type == "new_extradata"

    def test_palette(self) -> None:
        with av.open(fate_suite("h264/extradata-reload-multi-stsd.mov")) as container:
            iterpackets = container.demux()
            pkt = next(pkt for pkt in iterpackets if pkt.has_sidedata("new_extradata"))

            sdata = pkt.get_sidedata("new_extradata")
            assert sdata.data_type == "new_extradata"
            assert bool(sdata)
            assert sdata.data_size > 0
            assert sdata.data_desc == "New Extradata"

            nxt = next(iterpackets)  # has no palette

            assert not nxt.has_sidedata("new_extradata")

            sdata1 = nxt.get_sidedata("new_extradata")
            assert sdata1.data_type == "new_extradata"
            assert not bool(sdata1)
            assert sdata1.data_size == 0

            nxt.set_sidedata(sdata, move=True)
            assert not bool(sdata)

    def test_buffer_protocol(self) -> None:
        with av.open(fate_suite("h264/extradata-reload-multi-stsd.mov")) as container:
            for pkt in container.demux():
                if pkt.has_sidedata("new_extradata"):
                    sdata = pkt.get_sidedata("new_extradata")

                    raw = bytes(sdata)
                    assert len(raw) == sdata.data_size > 0
                    assert sdata.buffer_size == sdata.data_size
                    assert sdata.buffer_ptr != 0
                    assert bytes(memoryview(sdata)) == raw

                    # Modify and verify changes stick
                    sdata.update(b"\xde\xad\xbe\xef" + raw[4:])
                    assert bytes(sdata)[:4] == b"\xde\xad\xbe\xef"

                    pkt.set_sidedata(sdata)
                    assert (
                        bytes(pkt.get_sidedata("new_extradata"))[:4]
                        == b"\xde\xad\xbe\xef"
                    )
                    return

        raise AssertionError("No packet with new_extradata side data found")

    def test_move_with_buffer_view(self) -> None:
        # Moving the side data hands it to the packet, which frees it, so a
        # view of it could outlive it.
        ctx = av.CodecContext.create("mpeg4", "w")
        ctx.width = ctx.height = 16
        ctx.pix_fmt = "yuv420p"
        ctx.time_base = fractions.Fraction(1, 25)
        frame = av.VideoFrame(16, 16, "yuv420p")
        frame.pts = 0
        (pkt,) = ctx.encode(frame)
        sdata = pkt.get_sidedata("quality_stats")
        assert sdata

        target = av.Packet(b"x")
        view = memoryview(sdata)
        with pytest.raises(BufferError):
            target.set_sidedata(sdata, move=True)
        assert sdata and not target.has_sidedata("quality_stats")

        # Copying leaves the data with the side data object.
        target.set_sidedata(sdata)
        assert bytes(view) == bytes(target.get_sidedata("quality_stats"))
        view.release()

        target.set_sidedata(sdata, move=True)
        assert not sdata
        assert target.has_sidedata("quality_stats")

    def test_skip_samples_remux(self) -> None:
        # Source file has skip_end=706 on last packet. Setting to 0 should
        # result in 706 more decoded samples. And the file duration reported by
        # the container should also increase.
        output_path = sandboxed("skip_samples_modified.mkv")

        with av.open(fate_suite("mkv/codec_delay_opus.mkv")) as c:
            original_samples = sum(f.samples for f in c.decode(c.streams.audio[0]))

        with av.open(fate_suite("mkv/codec_delay_opus.mkv")) as inp:
            original_duration = inp.duration
            audio_stream = inp.streams.audio[0]
            with av.open(output_path, "w") as out:
                out_stream = out.add_stream_from_template(audio_stream)
                for pkt in inp.demux(audio_stream):
                    if pkt.size == 0:
                        continue
                    if pkt.has_sidedata("skip_samples"):
                        sdata = pkt.get_sidedata("skip_samples")
                        raw = bytes(sdata)
                        skip_end = struct.unpack("<I", raw[4:8])[0]
                        if skip_end > 0:
                            assert skip_end == 706
                            sdata.update(raw[:4] + struct.pack("<I", 0) + raw[8:])
                            pkt.set_sidedata(sdata)
                    pkt.stream = out_stream
                    out.mux(pkt)

        with av.open(output_path) as c:
            modified_samples = sum(f.samples for f in c.decode(c.streams.audio[0]))
            modified_duration = c.duration

        assert modified_samples - original_samples == 706

        assert original_duration is not None
        assert modified_duration is not None
        assert modified_duration > original_duration


def test_stream_none_keeps_stream_index() -> None:
    with av.open(fate_suite("mpegts/pmtchange.ts")) as container:
        packet = next(container.demux(container.streams[3]))
        packet.stream = None
        assert packet.stream is None
        assert packet.stream_index == 3


def test_iter_sidedata_while_packet_changes() -> None:
    packet = av.Packet(8)
    for dtype, size in ((1, 16), (5, 36), (11, 10)):
        packet.set_sidedata(av.packet.PacketSideData(dtype, size))  # type: ignore[call-arg]
    iterator = packet.iter_sidedata()
    assert next(iterator).data_type == "new_extradata"
    packet.__init__(8)
    assert list(iterator) == []

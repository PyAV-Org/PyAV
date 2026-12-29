import io
import json
import os
import struct
import warnings
from collections.abc import Iterator
from fractions import Fraction
from pathlib import Path

import numpy as np
import pytest

import av
import av.datasets
import av.filter.loudnorm

from .common import fate_suite


def _crc32_mpeg(data: bytes) -> int:
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte << 24
        for _ in range(8):
            if crc & 0x80000000:
                crc = (crc << 1) ^ 0x04C11DB7
            else:
                crc <<= 1
            crc &= 0xFFFFFFFF
    return crc


def _make_ts_packet(pid: int, payload: bytes, pusi: bool = False, cc: int = 0) -> bytes:
    pid_hi = (pid >> 8) & 0x1F
    pid_lo = pid & 0xFF
    if pusi:
        pid_hi |= 0x40
    header = bytes([0x47, pid_hi, pid_lo, 0x10 | (cc & 0x0F)])
    pkt = header + payload
    return (pkt + b"\xff" * (188 - len(pkt)))[:188]


def _make_unknown_stream_ts() -> bytes:
    """Build a minimal MPEG-TS byte string whose only stream has AVMEDIA_TYPE_UNKNOWN.

    Uses stream_type=0x82 in the PMT, which FFmpeg does not map to any known
    media type, resulting in ``stream.type == "unknown"``.
    """
    pat_data = bytes(
        [0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xE1, 0x00]
    )
    pat_data += struct.pack(">I", _crc32_mpeg(pat_data))
    pat_payload = bytes([0x00]) + pat_data

    # fmt: off
    pmt_data = bytes([0x02, 0xB0, 0x12, 0x00, 0x01, 0xC1, 0x00, 0x00,
                      0xE1, 0x02, 0xF0, 0x00, 0x82, 0xE1, 0x02, 0xF0, 0x00,
    ])
    # fmt: on
    pmt_data += struct.pack(">I", _crc32_mpeg(pmt_data))
    pmt_payload = bytes([0x00]) + pmt_data

    pes_header = bytes([0x00, 0x00, 0x01, 0xBD, 0x00, 0x0A, 0x80, 0x00, 0x00])
    pes_data = pes_header + b"\xaa" * (184 - len(pes_header))

    packets: list[bytes] = []
    for i in range(2):
        packets.append(_make_ts_packet(0x0000, pat_payload, pusi=True, cc=i))
    for i in range(2):
        packets.append(_make_ts_packet(0x0100, pmt_payload, pusi=True, cc=i))
    for i in range(200):
        packets.append(_make_ts_packet(0x0102, pes_data, pusi=(i % 10 == 0), cc=i % 16))

    return b"".join(packets)


class TestStreams:
    @pytest.fixture(autouse=True)
    def cleanup(self) -> Iterator[None]:
        yield
        for file in (
            "data.ts",
            "data_source.ts",
            "data_copy.ts",
            "data_copy.mp4",
            "data_with_codec.ts",
            "data_invalid.ts",
            "out.mkv",
            "video_with_attachment.mkv",
            "remuxed_attachment.mkv",
        ):
            if os.path.exists(file):
                os.remove(file)

    def test_stream_tuples(self) -> None:
        for fate_name in ("h264/interlaced_crop.mp4",):
            container = av.open(fate_suite(fate_name))

            video_streams = tuple([s for s in container.streams if s.type == "video"])
            assert video_streams == container.streams.video

            audio_streams = tuple([s for s in container.streams if s.type == "audio"])
            assert audio_streams == container.streams.audio

    def test_loudnorm(self, tmp_path: Path) -> None:
        # Audio behind a video stream, so the stats must skip the video packets.
        # loudnorm measures over 3 second windows, so 4 seconds is enough.
        path = tmp_path / "loudnorm.mkv"
        rate = 22050
        with av.open(path, "w") as output:
            video = output.add_stream("mpeg4", rate=1)
            video.cctx.width = video.cctx.height = 16
            video.cctx.pix_fmt = "yuv420p"
            audio = output.add_stream("pcm_s16le", rate=rate, layout="mono")
            for i in range(4):
                frame = av.VideoFrame(16, 16, "yuv420p")
                frame.pts = i
                output.mux(video.encode(frame))

                t = np.arange(i * rate, (i + 1) * rate) / rate
                tone = (np.sin(2 * np.pi * 440 * t) * 8000).astype(np.int16)
                aframe = av.AudioFrame.from_ndarray(
                    tone[None], format="s16", layout="mono"
                )
                aframe.rate = rate
                aframe.pts = i * rate
                output.mux(audio.encode(aframe))
            output.mux(video.encode())
            output.mux(audio.encode())

        with av.open(path) as container:
            stats = av.filter.loudnorm.stats(
                "i=-24.0:lra=7.0:tp=-2.0", container.streams.audio[0]
            )

        assert isinstance(stats, bytes)
        assert b"inf" not in stats
        # A 440 Hz sine peaking at -12.25 dBFS measures about -16 LUFS.
        assert abs(float(json.loads(stats)["input_i"]) + 16) < 1

    def test_loudnorm_failure_restores_logging(self) -> None:
        av.logging.set_level(av.logging.VERBOSE)
        try:
            with av.open(
                fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav")
            ) as c:
                with pytest.raises(RuntimeError):
                    av.filter.loudnorm.stats("bogus_option=1", c.streams.audio[0])

            with av.logging.Capture() as logs:
                av.logging.log(av.logging.ERROR, "test", "after stats")
            assert ("test", "after stats") in [(n, m) for _, n, m in logs]
        finally:
            av.logging.set_level(None)

    # On Windows, FFmpeg's C runtime has a stderr of its own.
    @pytest.mark.skipif(os.name == "nt", reason="FFmpeg's stderr can't be captured")
    def test_loudnorm_keeps_default_callback(
        self, capfd: pytest.CaptureFixture[str]
    ) -> None:
        av.logging.restore_default_callback()
        try:
            with av.open(
                fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav")
            ) as c:
                av.filter.loudnorm.stats("i=-24.0", c.streams.audio[0])

            av.logging.log(av.logging.ERROR, "test", "after stats\n")
            assert "after stats" in capfd.readouterr().err
        finally:
            av.logging.set_level(None)

    def test_loudnorm_default_args(self) -> None:
        with av.open(fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav")) as c:
            stats = av.filter.loudnorm.stats("", c.streams.audio[0])
        assert "input_i" in json.loads(stats)

    def test_loudnorm_raises_read_error(self) -> None:
        class Reader(io.BytesIO):
            armed = False

            def read(self, size: int | None = -1) -> bytes:
                if self.armed:
                    raise KeyError("read failed")
                return super().read(size)

        with open(
            fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav"), "rb"
        ) as f:
            reader = Reader(f.read())
        container = av.open(reader, buffer_size=4096)
        reader.armed = True
        with pytest.raises(KeyError, match="read failed"):
            av.filter.loudnorm.stats("i=-24.0", container.streams.audio[0])

        # Nothing is left for an unrelated call to raise.
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as other:
            assert len(other.streams) == 1

    def test_loudnorm_rejects_output_stream(self) -> None:
        with av.open(io.BytesIO(), "w", format="wav") as output:
            stream = output.add_stream("pcm_s16le", rate=44100)
            with pytest.raises(ValueError, match="input container"):
                av.filter.loudnorm.stats("i=-24.0", stream)

    def test_selection(self) -> None:
        container = av.open(
            fate_suite("amv/MTV_high_res_320x240_sample_Penguin_Joke_MTV_from_WMV.amv")
        )
        video = container.streams.video[0]

        video.cctx.thread_type = av.codec.context.ThreadType.AUTO
        assert video.cctx.thread_type == av.codec.context.ThreadType.AUTO

        video.cctx.thread_type = 0x03
        assert video.cctx.thread_type == av.codec.context.ThreadType.AUTO

        video.cctx.thread_type = "AUTO"
        assert video.cctx.thread_type == av.codec.context.ThreadType.AUTO

        audio = container.streams.audio[0]

        assert [video] == container.streams.get(video=0)
        assert [video] == container.streams.get(video=(0,))
        assert [video, audio] == container.streams[:]
        assert [audio] == container.streams[1:]

        assert video == container.streams.best("video")
        assert audio == container.streams.best("audio")

        container = av.open(fate_suite("sub/MovText_capability_tester.mp4"))
        subtitle = container.streams.subtitles[0]
        assert subtitle == container.streams.best("subtitle")

        container = av.open(fate_suite("mxf/track_01_v02.mxf"))
        data = container.streams.data[0]
        assert data == container.streams.best("data")

    def test_best_after_close(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        streams = container.streams
        container.close()
        with pytest.raises(AssertionError):
            streams.best("video")

    def test_discard(self) -> None:
        from av.stream import Discard

        container = av.open(
            fate_suite("amv/MTV_high_res_320x240_sample_Penguin_Joke_MTV_from_WMV.amv")
        )
        audio = container.streams.audio[0]

        # Default discard policy.
        assert audio.discard == Discard.default

        # Setter accepts the enum and round-trips.
        audio.discard = Discard.all
        assert audio.discard == Discard.all

        audio.discard = Discard.nonkey
        assert audio.discard == Discard.nonkey
        container.close()

        # Discarding a stream makes demux skip (almost) all of its packets.
        def audio_packets(discard: Discard | None) -> int:
            c = av.open(
                fate_suite(
                    "amv/MTV_high_res_320x240_sample_Penguin_Joke_MTV_from_WMV.amv"
                )
            )
            if discard is not None:
                c.streams.audio[0].discard = discard
            count = sum(
                1
                for p in c.demux()
                if p.dts is not None
                and p.stream is not None
                and p.stream.type == "audio"
            )
            c.close()
            return count

        baseline = audio_packets(None)
        discarded = audio_packets(Discard.all)
        assert baseline > 0
        assert discarded < baseline

    def test_printing_video_stream(self) -> None:
        input_ = av.open(
            fate_suite("amv/MTV_high_res_320x240_sample_Penguin_Joke_MTV_from_WMV.amv")
        )
        container = av.open("out.mkv", "w")

        video_stream = container.add_stream("h264", rate=30)
        encoder = video_stream.cctx.codec.name

        video_stream.cctx.width = input_.streams.video[0].cctx.width
        video_stream.cctx.height = input_.streams.video[0].cctx.height
        video_stream.cctx.pix_fmt = "yuv420p"

        for frame in input_.decode(video=0):
            container.mux(video_stream.encode(frame))
            break

        repr = f"{video_stream}"
        assert repr.startswith(f"<av.VideoStream #0 {encoder}, yuv420p 160x120 at ")
        assert repr.endswith(">")

        container.close()
        input_.close()

    def test_printing_video_stream2(self) -> None:
        input_ = av.open(fate_suite("h264/interlaced_crop.mp4"))
        input_stream = input_.streams.video[0]
        container = av.open("out.mkv", "w")

        video_stream = container.add_stream_from_template(input_stream)
        encoder = video_stream.cctx.codec.name

        for frame in input_.decode(video=0):
            container.mux(video_stream.encode(frame))
            break

        repr = f"{video_stream}"
        assert repr.startswith(f"<av.VideoStream #0 {encoder}, yuv420p 640x360 at ")
        assert repr.endswith(">")

        container.close()
        input_.close()

    def test_name_uses_codec_context(self) -> None:
        # The encoder name differs from the codec descriptor name ("ac3").
        with av.open(io.BytesIO(), "w", format="ac3") as container:
            stream = container.add_stream("ac3_fixed")
            assert stream.name == "ac3_fixed"

    def test_data_stream(self) -> None:
        # First test writing and reading a simple data stream
        container1 = av.open("data.ts", "w")
        data_stream = container1.add_data_stream()

        test_data = [b"test data 1", b"test data 2", b"test data 3"]
        for i, data_ in enumerate(test_data):
            packet = av.Packet(data_)
            packet.pts = i
            packet.stream = data_stream
            container1.mux(packet)

        # Test string representation, while the container is still open.
        repr = f"{data_stream}"
        assert repr.startswith("<av.DataStream #0") and repr.endswith(">")

        container1.close()

        # Test reading back the data stream
        container = av.open("data.ts")

        # Test best stream selection
        data = container.streams.best("data")
        assert data == container.streams.data[0]

        # Test get method
        assert [data] == container.streams.get(data=0)
        assert [data] == container.streams.get(data=(0,))

        # Verify we can read back all the packets, ignoring empty ones
        packets = [p for p in container.demux(data) if bytes(p)]
        assert len(packets) == len(test_data)
        for read_packet, original_data in zip(packets, test_data):
            assert bytes(read_packet) == original_data

        container.close()

    def test_decode_with_data_stream(self) -> None:
        # A data stream gives no frames, so decoding every stream still works.
        path = fate_suite("mxf/track_01_v02.mxf")
        with av.open(path) as container:
            data = container.streams.data[0]
            assert data.decode() == []
        with av.open(path) as container:
            frames = list(container.decode())
        assert frames
        assert all(isinstance(f, av.VideoFrame | av.AudioFrame) for f in frames)

    def test_decode_packet_without_stream(self) -> None:
        with pytest.raises(ValueError, match="no stream"):
            av.Packet(b"abc").decode()

    def test_data_stream_from_template(self) -> None:
        source_path = "data_source.ts"
        payloads = [b"payload-a", b"payload-b", b"payload-c"]

        with av.open(source_path, "w") as source:
            source_stream = source.add_data_stream()
            for i, payload in enumerate(payloads):
                packet = av.Packet(payload)
                packet.pts = i
                packet.stream = source_stream
                source.mux(packet)

        copied_payloads: list[bytes] = []

        with av.open(source_path) as input_container:
            input_data_stream = input_container.streams.data[0]

            with av.open("data_copy.ts", "w") as output_container:
                output_data_stream = output_container.add_stream_from_template(
                    input_data_stream
                )

                for data_packet in input_container.demux(input_data_stream):
                    payload = bytes(data_packet)
                    if not payload:
                        continue
                    copied_payloads.append(payload)
                    clone = av.Packet(payload)
                    clone.pts = data_packet.pts
                    clone.dts = data_packet.dts
                    clone.time_base = data_packet.time_base
                    clone.stream = output_data_stream
                    output_container.mux(clone)

        with av.open("data_copy.ts") as remuxed:
            output_stream = remuxed.streams.data[0]
            assert output_stream.cctx is None

            remuxed_payloads: list[bytes] = []
            for data_packet in remuxed.demux(output_stream):
                payload = bytes(data_packet)
                if payload:
                    remuxed_payloads.append(payload)

        assert remuxed_payloads == copied_payloads

    def test_data_stream_from_template_to_other_format(self) -> None:
        # MPEG-TS tags the stream with its stream_type, which MP4 rejects.
        payloads = [b"payload-a", b"payload-b", b"payload-c"]

        with av.open("data_source.ts", "w") as source:
            source_stream = source.add_data_stream()
            for i, payload in enumerate(payloads):
                packet = av.Packet(payload)
                packet.pts = packet.dts = i * 3000
                packet.stream = source_stream
                source.mux(packet)

        with av.open("data_source.ts") as input_container:
            input_stream = input_container.streams.data[0]
            with av.open("data_copy.mp4", "w") as output_container:
                output_stream = output_container.add_stream_from_template(input_stream)
                for data_packet in input_container.demux(input_stream):
                    if data_packet.dts is None:
                        continue
                    data_packet.duration = 3000
                    data_packet.stream = output_stream
                    output_container.mux(data_packet)

        with av.open("data_copy.mp4") as remuxed:
            stream = remuxed.streams.data[0]
            assert [bytes(p) for p in remuxed.demux(stream) if p.size] == payloads

    def test_data_stream_with_codec(self) -> None:
        """Test adding a data stream with a specific codec name."""
        # Test that invalid codec names raise appropriate errors
        with pytest.raises(ValueError, match="Unknown data codec"):
            container = av.open("data_invalid.ts", "w")
            try:
                container.add_data_stream("not_a_real_codec_name_12345")
            finally:
                container.close()

        # Test that add_data_stream with codec parameter works correctly
        # We use "bin_data" which is a data codec that's always available
        output_path = "data_with_codec.ts"
        with av.open(output_path, "w") as container:
            # Try to create a data stream with a codec
            # bin_data is a simple passthrough codec for binary data
            data_stream = container.add_data_stream("bin_data")
            klv_stream = container.add_data_stream("klv")

            assert data_stream.type == "data"
            assert klv_stream.type == "data"
            # Note: cctx may be None for descriptor-only data codecs

            test_data = [b"test1", b"test2", b"test3"]
            for i, data in enumerate(test_data):
                packet = av.Packet(data)
                packet.pts = i
                packet.stream = data_stream
                container.mux(packet)

        with av.open(output_path) as newcontainer:
            data_stream = newcontainer.streams.data[0]
            klv_stream = newcontainer.streams.data[1]
            assert data_stream.type == "data"
            assert klv_stream.type == "data"
            assert "bin_data" in str(data_stream)
            assert "klv" in str(klv_stream)
            assert data_stream.name == "bin_data"
            assert klv_stream.name == "klv"
        try:
            os.remove(output_path)
        except Exception:
            pass

    def test_attachment_stream(self) -> None:
        input_path = av.datasets.curated(
            "pexels/time-lapse-video-of-night-sky-857195.mp4"
        )
        input_ = av.open(input_path)
        out1_path = "video_with_attachment.mkv"

        with av.open(out1_path, "w") as out1:
            out1.add_attachment(
                name="attachment.txt", mimetype="text/plain", data=b"hello\n"
            )

            in_v = input_.streams.video[0]
            out_v = out1.add_stream_from_template(in_v)

            for packet in input_.demux(in_v):
                if packet.size == 0:
                    continue
                packet.stream = out_v
                out1.mux(packet)

        input_.close()

        with av.open(out1_path) as c:
            attachments = c.streams.attachments
            assert len(attachments) == 1
            att = attachments[0]
            assert att.name == "attachment.txt"
            assert att.mimetype == "text/plain"
            assert att.data == b"hello\n"

        out2_path = "remuxed_attachment.mkv"
        with av.open(out1_path) as ic, av.open(out2_path, "w") as oc:
            stream_map = {}
            for s in ic.streams:
                stream_map[s.index] = oc.add_stream_from_template(s)

            for packet in ic.demux(ic.streams.video):
                if packet.size == 0:
                    continue
                updated_stream = stream_map.get(packet.stream_index)
                if isinstance(updated_stream, av.video.stream.VideoStream):
                    packet.stream = updated_stream
                else:
                    raise ValueError("Expected a VideoStream")
                oc.mux(packet)

        with av.open(out2_path) as c:
            attachments = c.streams.attachments
            assert len(attachments) == 1
            att = attachments[0]
            assert att.name == "attachment.txt"
            assert att.mimetype == "text/plain"
            assert att.data == b"hello\n"

    def test_unknown_stream_type(self) -> None:
        ts_data = _make_unknown_stream_ts()

        with av.open(io.BytesIO(ts_data), format="mpegts") as container:
            assert len(container.streams) == 1
            stream = container.streams[0]
            assert stream.type == "unknown"
            assert type(stream) is av.stream.Stream

    def test_stream_after_close(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        assert stream.time_base and stream.index == 0

        container.close()

        for name in (
            "id",
            "index",
            "time_base",
            "start_time",
            "duration",
            "frames",
            "disposition",
            "discard",
            "type",
            "average_rate",
            "base_rate",
            "guessed_rate",
        ):
            with pytest.raises(AssertionError):
                getattr(stream, name)

        with pytest.raises(AssertionError):
            stream.time_base = 1

        # Still describable, so a traceback or debugger does not blow up.
        assert "container closed" in repr(stream)

    def test_closed_stream_as_argument(self) -> None:
        container = av.open(fate_suite("h264/interlaced_crop.mp4"))
        stream = container.streams.video[0]
        container.close()

        with pytest.raises(AssertionError):
            av.Packet(10).stream = stream
        with pytest.raises(AssertionError):
            av.BitStreamFilterContext("h264_mp4toannexb", in_stream=stream)
        with av.open(fate_suite("h264/interlaced_crop.mp4")) as other:
            with pytest.raises(AssertionError):
                other.streams.best("video", related=stream)

    def test_encode_after_close(self) -> None:
        output = av.open(io.BytesIO(), "w", format="mp4")
        stream = output.add_stream("mpeg4", width=64, height=64)
        output.close()

        frame = av.VideoFrame(64, 64, "yuv420p")
        with pytest.raises(AssertionError):
            stream.encode(frame)
        with pytest.raises(AssertionError):
            next(stream.encode_lazy(frame))


def test_audio_format_layout_passthrough_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        stream = output.add_stream("aac", rate=48000)
        assert isinstance(stream, av.AudioStream)

        with pytest.warns(DeprecationWarning, match=r"cctx\.format"):
            stream.format = "fltp"
        with pytest.warns(DeprecationWarning, match=r"cctx\.layout"):
            stream.layout = "mono"
        fmt = stream.cctx.format
        assert fmt is not None and fmt.name == "fltp"
        assert stream.cctx.layout.name == "mono"

        with pytest.warns(DeprecationWarning, match=r"cctx\.format"):
            fmt = stream.format
        assert fmt is not None and fmt.name == "fltp"
        with pytest.warns(DeprecationWarning, match=r"cctx\.layout"):
            assert stream.layout.name == "mono"


def test_video_format_passthrough_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        stream = output.add_stream("mpeg4", rate=24)
        assert isinstance(stream, av.VideoStream)

        with pytest.warns(DeprecationWarning, match=r"cctx\.format"):
            stream.format = av.VideoFormat("yuv420p", 32, 32)
        assert stream.cctx.width == 32

        with pytest.warns(DeprecationWarning, match=r"cctx\.format"):
            assert stream.format is not None


def test_video_thread_type_passthrough_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        stream = output.add_stream("mpeg4", rate=24)
        assert isinstance(stream, av.VideoStream)

        with pytest.warns(DeprecationWarning, match=r"cctx\.thread_type"):
            stream.thread_type = "AUTO"
        assert stream.cctx.thread_type == av.codec.context.ThreadType.AUTO

        with pytest.warns(DeprecationWarning, match=r"cctx\.thread_type"):
            assert stream.thread_type == av.codec.context.ThreadType.AUTO


def test_video_thread_count_passthrough_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        stream = output.add_stream("mpeg4", rate=24)
        assert isinstance(stream, av.VideoStream)

        with pytest.warns(DeprecationWarning, match=r"cctx\.thread_count"):
            stream.thread_count = 2
        assert stream.cctx.thread_count == 2

        with pytest.warns(DeprecationWarning, match=r"cctx\.thread_count"):
            assert stream.thread_count == 2


def test_codec_context_passthrough_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        stream = output.add_stream("mpeg4", rate=24)

        with pytest.warns(DeprecationWarning, match=r"VideoStream\.cctx\.width"):
            stream.width = 32
        assert stream.cctx.width == 32
        with pytest.warns(DeprecationWarning, match=r"VideoStream\.cctx\.width"):
            assert stream.width == 32
        with pytest.warns(DeprecationWarning, match=r"VideoStream\.cctx\.codec"):
            assert stream.codec.name == "mpeg4"

        # AVStream has this field, so it is not deprecated: it will change meaning.
        with pytest.warns(FutureWarning, match=r"AVStream\.sample_aspect_ratio"):
            stream.sample_aspect_ratio = Fraction(4, 3)
        assert stream.cctx.sample_aspect_ratio == Fraction(4, 3)

        with warnings.catch_warnings():
            warnings.simplefilter("error", DeprecationWarning)
            # The stream's own attributes, and names the context lacks too.
            stream.time_base = Fraction(1, 24)
            assert stream.name == "mpeg4"
            assert not hasattr(stream, "no_such_attribute")

    with av.open(fate_suite("sub/MovText_capability_tester.mp4")) as container:
        sub = container.streams.subtitles[0]
        with pytest.warns(DeprecationWarning, match=r"SubtitleStream\.cctx\.codec"):
            assert sub.codec.name == "mov_text"


@pytest.mark.filterwarnings("error::DeprecationWarning")
def test_add_stream_format_layout_kwargs_not_deprecated() -> None:
    with av.open(io.BytesIO(), "w", format="mp4") as output:
        astream = output.add_stream("aac", rate=48000, format="fltp", layout="mono")
        assert astream.cctx.layout.name == "mono"

        vstream = output.add_stream(
            "mpeg4",
            rate=24,
            format=av.VideoFormat("yuv420p", 32, 32),
            thread_type="AUTO",
            thread_count=2,
        )
        assert vstream.cctx.width == 32
        assert vstream.cctx.thread_count == 2
        assert vstream.cctx.thread_type == av.codec.context.ThreadType.AUTO

        graph = av.filter.Graph()
        graph.add_buffer(template=vstream, time_base=Fraction(1, 24))
        graph.add_abuffer(template=astream, time_base=Fraction(1, 48000))


def test_codec_context_is_cctx_alias() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        stream = container.streams.video[0]
        assert stream.cctx is not None
        assert stream.codec_context is stream.cctx

    with av.open(io.BytesIO(), "w", format="mp4") as output:
        mux = output.add_mux_stream("h264", width=16, height=16)
        assert mux.cctx is None
        assert mux.codec_context is None


def test_add_data_stream_options_need_codec_context() -> None:
    with av.open(io.BytesIO(), "w", format="mpegts") as output:
        with pytest.raises(ValueError, match="no options"):
            output.add_data_stream(options={"a": "b"})
        with pytest.raises(ValueError, match="no options"):
            output.add_data_stream("klv", options={"a": "b"})

        assert len(output.streams) == 0
        assert output.add_data_stream("klv", options={}).index == 0


def test_failed_add_stream_leaves_no_stream() -> None:
    # FFmpeg cannot remove a stream, so nothing may raise once one is made.
    with (
        av.open(fate_suite("h264/interlaced_crop.mp4")) as input_,
        av.open(io.BytesIO(), "w", format="matroska") as output,
    ):
        template = input_.streams.video[0]

        with pytest.raises(OverflowError):
            output.add_stream("aac", rate=2**40)
        with pytest.raises(ValueError):
            output.add_stream("mpeg4", pix_fmt="nope")
        with pytest.raises(OverflowError):
            output.add_stream("mpeg4", id=2**40)
        with pytest.raises(OverflowError):
            output.add_mux_stream("aac", rate=2**40)
        with pytest.raises(ValueError):
            output.add_mux_stream("aac", discard="nope")
        with pytest.raises(AttributeError):
            output.add_stream_from_template(template, bogus=1)
        with pytest.raises(OverflowError):
            output.add_stream_from_template(template, id=2**40)
        with pytest.raises(UnicodeEncodeError):
            output.add_attachment("\ud800", "text/plain", b"x")

        assert len(output.streams) == 0

        # The container is still usable.
        video = output.add_stream("mpeg4", id=7, bit_rate=123456)
        audio = output.add_mux_stream("aac", rate=44100, id=8)
        assert (video.index, video.id, video.cctx.bit_rate) == (0, 7, 123456)
        assert (audio.index, audio.id) == (1, 8)
        assert len(output.streams) == 2

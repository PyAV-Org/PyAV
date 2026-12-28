import errno
from fractions import Fraction

import numpy as np
import pytest

import av
from av import AudioFrame, AVRational, VideoFrame
from av.audio.frame import format_dtypes
from av.filter import Filter, Graph
from av.filter.context import FilterContext

from .common import TestCase, has_pillow


def generate_audio_frame(
    frame_num: int,
    input_format: str = "s16",
    layout: str = "stereo",
    sample_rate: int = 44100,
    frame_size: int = 1024,
) -> AudioFrame:
    """
    Generate audio frame representing part of the sinusoidal wave
    """
    frame = AudioFrame(format=input_format, layout=layout, samples=frame_size)
    frame.sample_rate = sample_rate
    frame.pts = frame_num * frame_size

    for i in range(frame.layout.nb_channels):
        data = np.zeros(frame_size, dtype=format_dtypes[input_format])
        for j in range(frame_size):
            data[j] = np.sin(2 * np.pi * (frame_num + j) * (i + 1) / float(frame_size))
        frame.planes[i].update(data)

    return frame


def pull_until_blocked(graph: Graph) -> list[av.VideoFrame]:
    frames: list[av.VideoFrame] = []
    while True:
        try:
            frames.append(graph.vpull())
        except av.FFmpegError as e:
            if e.errno != errno.EAGAIN:
                raise
            return frames


def upload_to_device(device: av.codec.hwaccel.HWDevice) -> VideoFrame:
    """Upload a software frame to the device with hwupload."""
    graph = Graph(hw_device=device)
    src = graph.add_buffer(
        width=64, height=64, format="nv12", time_base=Fraction(1, 30)
    )
    graph.link_nodes(src, graph.add("hwupload"), graph.add("buffersink"))
    frame = VideoFrame(64, 64, "nv12")
    frame.pts = 0
    graph.vpush(frame)
    return graph.vpull()


class TestFilters(TestCase):
    def test_filter_descriptor(self) -> None:
        f = Filter("testsrc")
        assert f.name == "testsrc"
        assert f.description == "Generate test pattern."

    def test_graph_rejects_invalid_hw_device(self) -> None:
        with pytest.raises(TypeError, match="hw_device must be an HWDevice"):
            Graph(hw_device=object())  # type: ignore[arg-type]

    def test_hw_device_rejects_unknown_type(self) -> None:
        with pytest.raises(ValueError, match="Unknown hardware device type"):
            av.codec.hwaccel.HWDevice("definitely-not-a-hardware-device")

    def test_hwaccel_rejects_unknown_type(self) -> None:
        with pytest.raises(ValueError, match="Unknown hardware device type"):
            av.codec.hwaccel.HWAccel("definitely-not-a-hardware-device")

    def test_generator_graph(self) -> None:
        graph = Graph()
        src = graph.add("testsrc")
        lutrgb = graph.add(
            "lutrgb",
            "r=maxval+minval-val:g=maxval+minval-val:b=maxval+minval-val",
            name="invert",
        )
        sink = graph.add("buffersink")
        src.link_to(lutrgb)
        lutrgb.link_to(sink)

        # pads and links
        src_link = src.outputs[0].link
        lutrgb_link = lutrgb.inputs[0].link
        assert src_link is not None and lutrgb_link is not None
        assert src_link.output == lutrgb.inputs[0]
        assert lutrgb_link.input == src.outputs[0]

        frame = sink.pull()
        assert isinstance(frame, VideoFrame)

        if has_pillow:
            frame.to_image().save(self.sandboxed("mandelbrot2.png"))

    def test_link_keeps_graph_alive(self) -> None:
        import gc

        graph = Graph()
        src = graph.add("testsrc")
        sink = graph.add("buffersink")
        src.link_to(sink)
        graph.configure()

        link = src.outputs[0].link
        assert link is not None
        del graph, src, sink
        gc.collect()

        # The link points into the graph's memory, so holding it must hold the
        # graph, exactly as holding a filter context does.
        assert link.graph is not None
        assert link.input.context.name == "testsrc"
        assert link.output.context.name == "buffersink"

    def test_graph_freed_without_gc(self) -> None:
        import gc
        import weakref

        graph = Graph()
        src = graph.add("testsrc")
        sink = graph.add("buffersink")
        src.link_to(sink)
        graph.configure()
        graph.pull()

        ref = weakref.ref(graph)
        gc.disable()
        try:
            del graph, src, sink
            assert ref() is None
        finally:
            gc.enable()

    def test_link_pads_follow_auto_inserted_filters(self) -> None:
        # Configuring a graph splices a converter in where formats disagree,
        # which re-points the link. Reading a pad early must not pin the answer.
        def build() -> tuple[Graph, FilterContext]:
            graph = Graph()
            src = graph.add_buffer(
                width=64, height=64, format="yuv420p", time_base=AVRational(1, 24)
            )
            lutrgb = graph.add("lutrgb", "r=maxval-val:g=maxval-val:b=maxval-val")
            sink = graph.add("buffersink")
            src.link_to(lutrgb)
            lutrgb.link_to(sink)
            return graph, src

        early_graph, early_src = build()
        early_link = early_src.outputs[0].link
        assert early_link is not None
        early_link.output  # would have been cached
        early_graph.configure()

        late_graph, late_src = build()
        late_graph.configure()
        late_link = late_src.outputs[0].link
        assert late_link is not None

        assert early_link.output.context.name == late_link.output.context.name
        assert early_link.input.context.name == late_link.input.context.name

    def test_auto_find_sink(self) -> None:
        graph = Graph()
        src = graph.add("testsrc")
        src.link_to(graph.add("buffersink"))
        graph.configure()

        frame = graph.vpull()

        if has_pillow:
            frame.to_image().save(self.sandboxed("mandelbrot3.png"))

    def test_delegate_sink(self) -> None:
        graph = Graph()
        src = graph.add("testsrc")
        src.link_to(graph.add("buffersink"))
        graph.configure()

        frame = src.pull()
        assert isinstance(frame, av.VideoFrame)

        if has_pillow:
            frame.to_image().save(self.sandboxed("mandelbrot4.png"))

    def test_audio_buffer_sink(self) -> None:
        graph = Graph()
        audio_buffer = graph.add_abuffer(
            format="fltp",
            sample_rate=48000,
            layout="stereo",
            time_base=Fraction(1, 48000),
        )
        audio_buffer.link_to(graph.add("abuffersink"))
        graph.configure()

        try:
            graph.pull()
        except OSError as e:
            # we haven't pushed any input so expect no frames / EAGAIN
            if e.errno != errno.EAGAIN:
                raise

    def test_audio_buffer_resample(self) -> None:
        graph = Graph()
        graph.link_nodes(
            graph.add_abuffer(
                format="fltp",
                sample_rate=48000,
                layout="stereo",
                time_base=Fraction(1, 48000),
            ),
            graph.add(
                "aformat", "sample_fmts=s16:sample_rates=44100:channel_layouts=stereo"
            ),
            graph.add("abuffersink"),
        ).configure()

        graph.push(
            generate_audio_frame(
                0, input_format="fltp", layout="stereo", sample_rate=48000
            )
        )
        out_frame = graph.pull()
        assert isinstance(out_frame, av.AudioFrame)
        assert out_frame.format.name == "s16"
        assert out_frame.layout.name == "stereo"
        assert out_frame.sample_rate == 44100

    def test_audio_buffer_frame_size(self) -> None:
        graph = Graph()
        graph.link_nodes(
            graph.add_abuffer(
                format="fltp",
                sample_rate=48000,
                layout="stereo",
                time_base=Fraction(1, 48000),
            ),
            graph.add("abuffersink"),
        ).configure()
        graph.set_audio_frame_size(256)
        graph.push(
            generate_audio_frame(
                0,
                input_format="fltp",
                layout="stereo",
                sample_rate=48000,
                frame_size=1024,
            )
        )
        out_frame = graph.pull()
        assert isinstance(out_frame, av.AudioFrame)
        assert out_frame.sample_rate == 48000
        assert out_frame.samples == 256

    def test_audio_buffer_volume_filter(self) -> None:
        graph = Graph()
        graph.link_nodes(
            graph.add_abuffer(
                format="fltp",
                sample_rate=48000,
                layout="stereo",
                time_base=Fraction(1, 48000),
            ),
            graph.add("volume", volume="0.5"),
            graph.add("abuffersink"),
        ).configure()

        input_frame = generate_audio_frame(
            0, input_format="fltp", layout="stereo", sample_rate=48000
        )
        graph.push(input_frame)

        out_frame = graph.pull()
        assert isinstance(out_frame, av.AudioFrame)
        assert out_frame.format.name == "fltp"
        assert out_frame.layout.name == "stereo"
        assert out_frame.sample_rate == 48000

        input_data = input_frame.to_ndarray()
        output_data = out_frame.to_ndarray()

        assert np.allclose(input_data * 0.5, output_data)

    def test_audio_frame_metadata(self) -> None:
        graph = Graph()
        graph.link_nodes(
            graph.add_abuffer(
                format="fltp",
                sample_rate=48000,
                layout="stereo",
                time_base=Fraction(1, 48000),
            ),
            graph.add("ebur128", "metadata=1"),
            graph.add("abuffersink"),
        ).configure()

        frame = AudioFrame.from_ndarray(
            np.zeros((2, 4800), dtype=np.float32),
            format="fltp",
            layout="stereo",
        )
        frame.sample_rate = 48000
        frame.time_base = Fraction(1, 48000)
        frame.pts = 0

        graph.push(frame)
        graph.push(None)
        output = graph.pull()
        metadata = output.metadata

        assert "lavfi.r128.I" in metadata
        assert "lavfi.r128.LRA" in metadata

        # Frame.metadata returns a copy of the underlying AVDictionary.
        metadata.clear()
        assert "lavfi.r128.I" in output.metadata

    def _test_video_buffer(self, graph: Graph) -> None:
        input_container = av.open(format="lavfi", file="color=c=pink:duration=1:r=30")
        input_video_stream = input_container.streams.video[0]

        buffer = graph.add_buffer(template=input_video_stream)
        bwdif = graph.add("bwdif", "send_field:tff:all")
        buffersink = graph.add("buffersink")
        buffer.link_to(bwdif)
        bwdif.link_to(buffersink)
        graph.configure()

        for frame in input_container.decode():
            assert frame.time_base == Fraction(1, 30)
            graph.vpush(frame)
            filtered_frames = pull_until_blocked(graph)

            assert frame.pts is not None
            if frame.pts == 0:
                # no output for the first input frame
                assert len(filtered_frames) == 0
            else:
                # we expect two filtered frames per input frame
                assert len(filtered_frames) == 2

                assert filtered_frames[0].pts == (frame.pts - 1) * 2
                assert filtered_frames[0].time_base == Fraction(1, 60)

                assert filtered_frames[1].pts == (frame.pts - 1) * 2 + 1
                assert filtered_frames[1].time_base == Fraction(1, 60)

    def test_video_buffer(self) -> None:
        self._test_video_buffer(av.filter.Graph())

    def test_video_buffer_threading(self) -> None:
        graph = av.filter.Graph()
        graph.threads = 4
        self._test_video_buffer(graph)

    def test_video_buffer_hw_frame_template(self) -> None:
        hw_frame: VideoFrame | None = None
        for kind in ("videotoolbox", "vaapi", "cuda", "qsv", "d3d11va", "vulkan"):
            try:
                hw_frame = upload_to_device(av.codec.hwaccel.HWDevice(kind))
            except (av.FFmpegError, ValueError):
                continue
            break
        if hw_frame is None:
            pytest.skip("no hardware device to upload a frame to")

        # A buffer source made from a frame on a device takes its frames
        # context: init fails for a hardware format without one, and
        # hwdownload needs it to be configured.
        graph = Graph()
        src = graph.add_buffer(template=hw_frame)
        download = graph.add("hwdownload")
        to_nv12 = graph.add("format", "nv12")
        graph.link_nodes(src, download, to_nv12, graph.add("buffersink")).configure()
        graph.vpush(hw_frame)
        frame = graph.vpull()
        assert frame.format.name == "nv12"
        assert (frame.width, frame.height) == (64, 64)

    def test_EOF(self) -> None:
        input_container = av.open(format="lavfi", file="color=c=pink:duration=1:r=30")
        video_stream = input_container.streams.video[0]

        graph = av.filter.Graph()
        video_in = graph.add_buffer(template=video_stream)
        palette_gen_filter = graph.add("palettegen")
        video_out = graph.add("buffersink")
        video_in.link_to(palette_gen_filter)
        palette_gen_filter.link_to(video_out)
        graph.configure()

        for frame in input_container.decode(video=0):
            graph.vpush(frame)

        graph.vpush(None)

        # if we do not push None, we get a BlockingIOError
        palette_frame = graph.vpull()

        assert isinstance(palette_frame, av.VideoFrame)
        assert palette_frame.width == 16
        assert palette_frame.height == 16

    def test_push_at_index(self) -> None:
        # overlay has two video buffer sources; `at` targets a single one,
        # instead of broadcasting the same frame to both (like auto-editor's
        # pushIdx/flushIdx).
        width, height = 16, 16

        base = VideoFrame(width, height, "yuv420p")
        for plane in base.planes:
            plane.update(bytes(plane.buffer_size))
        base.pts = 0
        base.time_base = Fraction(1, 30)

        top = VideoFrame(width, height, "yuv420p")
        for i, plane in enumerate(top.planes):
            plane.update(bytes([200 if i == 0 else 128]) * plane.buffer_size)
        top.pts = 0
        top.time_base = Fraction(1, 30)

        graph = Graph()
        b0 = graph.add_buffer(
            width=width, height=height, format=base.format, time_base=base.time_base
        )
        b1 = graph.add_buffer(
            width=width, height=height, format=top.format, time_base=top.time_base
        )
        overlay = graph.add("overlay", "x=0:y=0")
        sink = graph.add("buffersink")
        b0.link_to(overlay, 0, 0)
        b1.link_to(overlay, 0, 1)
        overlay.link_to(sink)
        graph.configure()

        graph.push(base, at=0)
        graph.push(top, at=1)
        graph.push(None, at=0)
        graph.push(None, at=1)

        out = graph.vpull()
        assert isinstance(out, av.VideoFrame)
        assert (out.width, out.height) == (width, height)

        with self.assertRaises(IndexError):
            graph.push(base, at=2)

    def test_graph_threads(self) -> None:
        graph = Graph()
        assert graph.threads == 0

        graph.threads = 4
        assert graph.threads == 4

        graph.add("testsrc")

        with self.assertRaises(RuntimeError):
            graph.threads = 2

    def test_link_across_graphs(self) -> None:
        a = Graph().add("null")
        b = Graph().add("null")

        with pytest.raises(ValueError, match="different graphs"):
            a.link_to(b)

    def test_add_after_configure(self) -> None:
        graph = Graph()
        graph.configure()
        assert graph.configured

        src = graph.add_buffer(
            width=64, height=64, format="rgb24", time_base=Fraction(1, 24)
        )
        sink = graph.add("buffersink")
        assert not graph.configured
        src.link_to(sink)

        frame = VideoFrame(64, 64, "rgb24")
        frame.pts = 0
        src.push(frame)
        assert graph.configured
        out = sink.pull()
        assert (out.width, out.height, out.pts) == (64, 64, 0)

    def test_process_command_before_configure(self) -> None:
        graph = Graph()
        src = graph.add_buffer(
            width=64, height=64, format="rgb24", time_base=Fraction(1, 24)
        )
        scale = graph.add("scale", "32:32")
        sink = graph.add("buffersink")
        src.link_to(scale)
        scale.link_to(sink)

        scale.process_command("width", "16")
        assert graph.configured

    def test_process_command_without_arg(self) -> None:
        graph = Graph()
        src = graph.add_buffer(
            width=64, height=64, format="rgb24", time_base=Fraction(1, 24)
        )
        scale = graph.add("scale", "32:32")
        sink = graph.add("buffersink")
        graph.link_nodes(src, scale, sink)

        assert scale.process_command("ping") == "pong from:scale scale\n"
        with pytest.raises(av.FFmpegError):
            scale.process_command("width")

    def test_pull_unlinked_sink_after_configure(self) -> None:
        graph = Graph()
        graph.configure()
        sink = graph.add("buffersink")

        with pytest.raises(av.FFmpegError):
            sink.pull()

    def test_extend_running_graph(self) -> None:
        graph = Graph()
        src = graph.add_buffer(
            width=32, height=32, format="rgb24", time_base=Fraction(1, 24)
        )
        sink = graph.add("buffersink")
        src.link_to(sink)
        frame = VideoFrame(32, 32, "rgb24")
        frame.pts = 0
        src.push(frame)
        assert sink.pull().pts == 0

        src2 = graph.add_buffer(
            width=16, height=16, format="gray", time_base=Fraction(1, 24)
        )
        sink2 = graph.add("buffersink")
        src2.link_to(sink2)
        frame2 = VideoFrame(16, 16, "gray")
        frame2.pts = 0
        src2.push(frame2)
        out = sink2.pull()
        assert isinstance(out, VideoFrame) and out.format.name == "gray"

        frame.pts = 1
        src.push(frame)
        assert sink.pull().pts == 1

    def test_failed_add_leaves_graph_usable(self) -> None:
        graph = Graph()
        # The name of a filter that failed is free again.
        other = Graph()
        with pytest.raises(av.FFmpegError):
            other.add("scale", "bogus=1", name="resize")
        assert other.add("scale", "32:32", name="resize").name == "resize"

        with pytest.raises(av.FFmpegError):
            graph.add("scale", "bogus=1")
        with pytest.raises(ValueError, match="unused config"):
            graph.add("aresample", not_a_real_option="1")
        with pytest.raises(av.FFmpegError):
            graph.add_buffer(
                width=-5, height=32, format="rgb24", time_base=Fraction(1, 24)
            )

        src = graph.add_buffer(
            width=32, height=32, format="rgb24", time_base=Fraction(1, 24)
        )
        sink = graph.add("buffersink")
        src.link_to(sink)
        frame = VideoFrame(32, 32, "rgb24")
        frame.pts = 0
        src.push(frame)
        assert sink.pull().pts == 0

    def test_abuffer_from_frame_template(self) -> None:
        frame = AudioFrame(format="s16", layout="stereo", samples=1024)
        frame.sample_rate = 44100
        frame.pts = 0

        graph = Graph()
        src = graph.add_abuffer(template=frame)
        sink = graph.add("abuffersink")
        src.link_to(sink)
        src.push(frame)
        out = sink.pull()
        assert isinstance(out, AudioFrame)
        assert (out.format.name, out.layout.name, out.sample_rate, out.samples) == (
            "s16",
            "stereo",
            44100,
            1024,
        )

    def test_push_rebases_to_source_time_base(self) -> None:
        graph = Graph()
        src = graph.add_buffer(
            width=32, height=32, format="yuv420p", time_base=Fraction(1, 24)
        )
        graph.link_nodes(src, graph.add("buffersink"))

        for pts, time_base in ((24, Fraction(1, 24)), (90000, Fraction(1, 90000))):
            frame = VideoFrame(32, 32, "yuv420p")
            frame.pts = pts
            frame.time_base = time_base
            graph.push(frame)
            out = graph.vpull()
            assert out.pts == 24
            assert out.time_base == Fraction(1, 24)
            # The caller's frame keeps its own times.
            assert frame.pts == pts
            assert frame.time_base == time_base

        # Without a time base, the timestamps are taken to be in the source's.
        frame = VideoFrame(32, 32, "yuv420p")
        frame.pts = 25
        graph.push(frame)
        assert graph.vpull().pts == 25

    def test_push_rebases_narrow_numpy_frame(self) -> None:
        graph = Graph()
        src = graph.add_buffer(
            width=8, height=8, format="rgb24", time_base=Fraction(1, 24)
        )
        graph.link_nodes(src, graph.add("buffersink"))

        frame = VideoFrame.from_numpy_buffer(np.zeros((8, 8, 3), np.uint8), "rgb24")
        frame.pts = 1000
        frame.time_base = Fraction(1, 1000)
        graph.push(frame)
        assert graph.vpull().pts == 24
        assert frame.pts == 1000

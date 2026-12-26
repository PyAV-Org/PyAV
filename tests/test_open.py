import gc
import io
from pathlib import Path

import pytest

import av

from .common import fate_suite


def test_path_input() -> None:
    path = Path(fate_suite("h264/interlaced_crop.mp4"))
    assert isinstance(path, Path)

    container = av.open(path)
    assert type(container) is av.container.InputContainer


def test_str_input() -> None:
    path = fate_suite("h264/interlaced_crop.mp4")
    assert type(path) is str

    container = av.open(path)
    assert type(container) is av.container.InputContainer


def test_path_output() -> None:
    path = Path(fate_suite("h264/interlaced_crop.mp4"))
    assert isinstance(path, Path)

    container = av.open(path, "w")
    assert type(container) is av.container.OutputContainer


def test_str_output() -> None:
    path = fate_suite("h264/interlaced_crop.mp4")
    assert type(path) is str

    container = av.open(path, "w")
    assert type(container) is av.container.OutputContainer


def _container_no_close() -> None:
    buf = io.BytesIO()
    container = av.open(buf, mode="w", format="mp4")
    stream = container.add_stream("mpeg4", rate=24)
    stream.cctx.width = 320
    stream.cctx.height = 240
    stream.cctx.pix_fmt = "yuv420p"
    container.start_encoding()


def test_container_no_close() -> None:
    # Do not close so that container is freed through GC.
    _container_no_close()
    gc.collect()


def test_decode_after_close() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        frames = container.decode(video=0)
        next(frames)

    # Resuming the generator used to read from the freed format context.
    with pytest.raises(AssertionError, match="not open"):
        next(frames)


def test_output_container_is_closed_after_close(tmp_path: Path) -> None:
    path = str(tmp_path / "out.mp4")
    container = av.open(path, "w")
    stream = container.add_stream("mpeg4", rate=24)
    stream.cctx.width = stream.cctx.height = 64
    stream.cctx.pix_fmt = "yuv420p"
    container.mux(stream.encode(av.VideoFrame(64, 64, "yuv420p")))
    container.mux(stream.encode(None))
    container.close()

    # Muxing has no avformat_close_input() to null the context for it, so
    # everything below used to keep working on a finished file.
    for call in (
        lambda: container.add_stream("mpeg4", rate=24),
        lambda: container.add_mux_stream("h264"),
        lambda: container.add_data_stream(),
        lambda: container.add_attachment("a", "text/plain", b"b"),
        lambda: container.supported_codecs,
        lambda: container.mux(av.Packet(4)),
        lambda: container.start_encoding(),
        lambda: container.dumps_format(),
    ):
        with pytest.raises(AssertionError, match="Container is not open"):
            call()

    container.close()  # idempotent


def _write_png(path: str) -> None:
    with av.open(path, "w", format="image2") as container:
        stream = container.add_stream("png")
        stream.cctx.width = stream.cctx.height = 8
        stream.cctx.pix_fmt = "rgb24"
        container.mux(stream.encode(av.VideoFrame(8, 8, "rgb24")))


def test_path_with_colon(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.chdir(tmp_path)
    path = Path("pipe:x.png")

    _write_png(f"file:{path}")
    with av.open(path) as container:
        assert container.name == "pipe:x.png"
        assert len(list(container.decode(video=0))) == 1

    with av.open(path, "w") as container:
        assert container.name == "pipe:x.png"
        stream = container.add_stream("png")
        stream.cctx.width = stream.cctx.height = 8
        stream.cctx.pix_fmt = "rgb24"
        container.mux(stream.encode(av.VideoFrame(8, 8, "rgb24")))


def test_path_is_not_pattern(tmp_path: Path) -> None:
    for i in range(3):
        _write_png(str(tmp_path / f"shot{i}.png"))

    with av.open(str(tmp_path / "shot%d.png")) as container:
        assert len(list(container.decode(video=0))) == 3

    # A name with `%d` picks the image demuxer without opening the file.
    with pytest.raises(FileNotFoundError):
        with av.open(tmp_path / "shot%d.png") as container:
            next(container.decode(video=0))


def test_file_with_non_str_mode() -> None:
    # gzip.GzipFile.mode is an int before Python 3.13.
    class IntMode(io.BytesIO):
        mode = 1  # type: ignore[assignment]

    with open(fate_suite("h264/interlaced_crop.mp4"), "rb") as fh:
        buf = IntMode(fh.read())

    with av.open(buf) as container:
        assert type(container) is av.container.InputContainer
        assert len(container.streams.video) == 1

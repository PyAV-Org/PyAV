from __future__ import annotations

import functools
import gc
import io
import os
import types
import weakref
from collections.abc import Callable
from io import BytesIO
from re import escape
from typing import TYPE_CHECKING, Any

import pytest

import av
from av.filter import loudnorm

from .common import TestCase, fate_png, fate_suite, has_pillow
from .test_encode import assert_rgb_rotate, write_rgb_rotate

if TYPE_CHECKING:
    from collections.abc import Buffer, Callable


class MethodLogger:
    def __init__(self, obj: object) -> None:
        self._obj = obj
        self._log: list[tuple[str, object]] = []

    def __getattr__(self, name: str) -> object:
        def _method(
            name: str, meth: Callable[..., object], *args: Any, **kwargs: Any
        ) -> object:
            self._log.append((name, args))
            return meth(*args, **kwargs)

        value = getattr(self._obj, name)
        if isinstance(
            value,
            (
                types.MethodType,
                types.FunctionType,
                types.BuiltinFunctionType,
                types.BuiltinMethodType,
            ),
        ):
            return functools.partial(_method, name, value)
        else:
            self._log.append(("__getattr__", (name,)))
            return value

    def _filter(self, type_: str) -> list[tuple[str, object]]:
        return [log for log in self._log if log[0] == type_]


class BrokenBuffer(BytesIO):
    """
    Buffer which can be "broken" to simulate an I/O error.
    """

    broken = False

    def write(self, data: Buffer) -> int:
        if self.broken:
            raise OSError("It's broken")
        else:
            return super().write(data)


class ReadOnlyBuffer:
    """
    Minimal buffer which *only* implements the read() method.
    """

    def __init__(self, data: bytes) -> None:
        self.data = data

    def read(self, n: int) -> bytes:
        data = self.data[0:n]
        self.data = self.data[n:]
        return data


class ReadOnlyPipe(BytesIO):
    """
    Buffer which behaves like a readable pipe.
    """

    @property
    def name(self) -> int:
        return 123

    def seekable(self) -> bool:
        return False

    def writable(self) -> bool:
        return False


class WriteOnlyPipe(BytesIO):
    """
    Buffer which behaves like a writable pipe.
    """

    @property
    def name(self) -> int:
        return 123

    def readable(self) -> bool:
        return False

    def seekable(self) -> bool:
        return False


class ShortWritePipe(WriteOnlyPipe):
    """
    Writable pipe that, like a socket, may take only part of each write.
    """

    def write(self, data: Buffer) -> int:
        return super().write(bytes(data)[:7])


def read(
    fh: io.BufferedReader | BytesIO | ReadOnlyBuffer, seekable: bool = True
) -> None:
    wrapped = MethodLogger(fh)

    with av.open(wrapped, "r") as container:  # type: ignore[call-overload]
        assert container.format.name == "mpegts"
        assert container.format.long_name == "MPEG-TS (MPEG-2 Transport Stream)"
        assert len(container.streams) == 1
        assert container.size == (800000 if seekable else None)
        assert container.metadata == {}

    # Check method calls.
    assert wrapped._filter("read")
    if seekable:
        assert wrapped._filter("seek")


def write(fh: io.BufferedWriter | BytesIO) -> None:
    wrapped = MethodLogger(fh)

    with av.open(wrapped, "w", "mp4") as container:  # type: ignore[call-overload]
        write_rgb_rotate(container)

    # Check method calls.
    assert wrapped._filter("write")
    assert wrapped._filter("seek")


# Using a custom protocol will avoid the DASH muxer detecting or defaulting to a
# file: protocol and enabling the use of temporary files and renaming.
CUSTOM_IO_PROTOCOL = "pyavtest://"


class CustomIOLogger:
    """Log calls to open a file as well as method calls on the files"""

    def __init__(self) -> None:
        self._log: list[tuple[object, dict[str, Any]]] = []
        self._method_log: list[MethodLogger] = []

    def __call__(self, *args: Any, **kwargs: Any) -> MethodLogger:
        self._log.append((args, kwargs))
        self._method_log.append(self.io_open(*args, **kwargs))
        return self._method_log[-1]

    def io_open(self, url: str, flags: int, options: object) -> MethodLogger:
        # Remove the protocol prefix to reveal the local filename
        if CUSTOM_IO_PROTOCOL in url:
            url = url.split(CUSTOM_IO_PROTOCOL, 1)[1]

        if (flags & 3) == 3:
            mode = "r+b"
        elif (flags & 1) == 1:
            mode = "rb"
        elif (flags & 2) == 2:
            mode = "wb"
        else:
            raise RuntimeError(f"Unsupported io open mode {flags}")

        return MethodLogger(open(url, mode))


class ReentrantReader(io.BytesIO):
    """Calls `hook` from inside the container's own read."""

    hook: Callable[[], object] | None = None
    errors: list[BaseException]

    def read(self, size: int | None = -1) -> bytes:
        hook, self.hook = self.hook, None
        if hook is not None:
            try:
                hook()
            except RuntimeError as e:
                self.errors.append(e)
        return super().read(size)


class TestPythonIO(TestCase):
    def test_read_cannot_reenter_container(self) -> None:
        with open(
            fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav"), "rb"
        ) as f:
            data = f.read()

        for name in ("demux", "seek", "loudnorm"):
            reader = ReentrantReader(data)
            reader.errors = []
            container = av.open(reader, "r", buffer_size=4096)
            if name == "demux":
                reader.hook = lambda: next(container.demux())
            elif name == "seek":
                reader.hook = lambda: container.seek(0)
            else:
                stream = container.streams.audio[0]
                reader.hook = lambda: loudnorm.stats("i=-24.0", stream)

            assert len(list(container.demux())) > 10
            assert len(reader.errors) == 1, name
            assert "already reading or writing" in str(reader.errors[0])
            container.close()

    def test_buffer_size_must_be_positive(self) -> None:
        for size in (0, -1):
            with pytest.raises(ValueError, match="buffer_size"):
                av.open(io.BytesIO(), "w", format="mpegts", buffer_size=size)

    def test_basic_errors(self) -> None:
        self.assertRaises(Exception, av.open, None)
        self.assertRaises(Exception, av.open, None, "w")

    def test_reading_from_buffer(self) -> None:
        with open(fate_suite("mpeg2/mpeg2_field_encoding.ts"), "rb") as fh:
            buf = BytesIO(fh.read())
        read(buf, seekable=True)

    def test_size_raises_seek_error(self) -> None:
        class Failing(BytesIO):
            fail = False

            def seek(self, offset: int, whence: int = 0) -> int:
                if self.fail:
                    raise KeyError("seek failed")
                return super().seek(offset, whence)

        with open(fate_suite("h264/interlaced_crop.mp4"), "rb") as fh:
            buf = Failing(fh.read())

        with av.open(buf, "r") as container:
            buf.fail = True
            with pytest.raises(KeyError, match="seek failed"):
                container.size
            buf.fail = False

            # The exception was not left behind for an unrelated call.
            with av.open(fate_suite("h264/interlaced_crop.mp4")):
                pass
            assert container.size == len(buf.getvalue())

    def test_close_while_reading(self) -> None:
        class Closing(BytesIO):
            container: av.container.InputContainer | None = None

            def read(self, n: int | None = -1) -> bytes:
                if self.container is not None:
                    self.container.close()
                return super().read(n)

        with open(fate_suite("h264/interlaced_crop.mp4"), "rb") as fh:
            buf = Closing(fh.read())
        container = av.open(buf, "r", buffer_size=4096)
        buf.container = container
        with pytest.raises(RuntimeError, match="while it is reading"):
            for _ in container.demux():
                pass

        buf.container = None
        container.close()

    def test_read_returning_too_much(self) -> None:
        class Greedy:
            def read(self, n: int) -> bytes:
                return bytes(n + 1)

        # This used to overflow FFmpeg's I/O buffer.
        with pytest.raises(ValueError, match="expected at most"):
            av.open(Greedy(), format="mpegts")

    def test_reading_from_buffer_no_seek(self) -> None:
        with open(fate_suite("mpeg2/mpeg2_field_encoding.ts"), "rb") as fh:
            buf = ReadOnlyBuffer(fh.read())
        read(buf, seekable=False)

    def test_reading_from_file(self) -> None:
        with open(fate_suite("mpeg2/mpeg2_field_encoding.ts"), "rb") as fh:
            read(fh, seekable=True)

    def test_reading_from_pipe_readonly(self) -> None:
        with open(fate_suite("mpeg2/mpeg2_field_encoding.ts"), "rb") as fh:
            buf = ReadOnlyPipe(fh.read())
        read(buf, seekable=False)

    def test_reading_from_write_readonly(self) -> None:
        with open(fate_suite("mpeg2/mpeg2_field_encoding.ts"), "rb") as fh:
            buf = WriteOnlyPipe(fh.read())

        msg = escape("File object has no read() method, or readable() returned False.")
        with pytest.raises(ValueError, match=msg):
            read(buf, seekable=False)

    def test_writing_to_buffer(self) -> None:
        buf = BytesIO()

        write(buf)

        # Check contents.
        assert buf.tell()
        buf.seek(0)
        with av.open(buf, "r") as container:
            assert_rgb_rotate(self, container)

    def test_writing_to_buffer_broken(self) -> None:
        buf = BrokenBuffer()

        with pytest.raises(OSError):
            with av.open(buf, "w", "mp4") as container:
                write_rgb_rotate(container)

                # break I/O
                buf.broken = True

    def test_writing_to_buffer_broken_with_close(self) -> None:
        buf = BrokenBuffer()

        with av.open(buf, "w", "mp4") as container:
            write_rgb_rotate(container)

            # break I/O
            buf.broken = True

            # try to close file
            with pytest.raises(OSError):
                container.close()

    def test_custom_io_closed_by_gc(self) -> None:
        # A container left open is in a cycle with its streams; collecting it
        # must still close the files io_open gave it.
        files: list[io.BufferedReader] = []

        def io_open(url: str, flags: int, options: object) -> io.BufferedReader:
            files.append(open(url, "rb"))
            return files[-1]

        gc.disable()
        try:
            container = av.open(fate_suite("h264/interlaced_crop.mp4"), io_open=io_open)
            stream = container.streams.video[0]
            next(container.decode(stream))
            del container, stream
            gc.collect()
        finally:
            gc.enable()

        assert files
        assert all(f.closed for f in files)

    def test_file_container_collected_by_gc(self) -> None:
        # Collecting a container opened on a Python file must not free the
        # file's AVIOContext before the container is done with it.
        with open(fate_suite("h264/interlaced_crop.mp4"), "rb") as fh:
            buf = BytesIO(fh.read())

        gc.disable()
        try:
            container = av.open(buf, "r")
            stream = container.streams.video[0]
            next(container.decode(stream))
            del container, stream
            gc.collect()
        finally:
            gc.enable()

        assert not buf.closed

    def test_file_referencing_container_collected(self) -> None:
        class Referencing(BytesIO):
            container: object = None

        with open(fate_suite("h264/interlaced_crop.mp4"), "rb") as fh:
            data = fh.read()

        for close in (False, True):
            buf = Referencing(data)
            buf.container = av.open(buf, "r")
            if close:
                buf.container.close()
            ref = weakref.ref(buf)
            del buf
            gc.collect()
            assert ref() is None

    def test_io_open_file_referencing_container_collected(self) -> None:
        refs: list[weakref.ref[BytesIO]] = []

        class Referencing(BytesIO):
            container: object = None

        def io_open(url: str, flags: int, options: object) -> BytesIO:
            with open(url, "rb") as fh:
                f = Referencing(fh.read())
            refs.append(weakref.ref(f))
            f.container = container_ref
            return f

        container_ref: list[object] = []
        container = av.open(fate_suite("h264/interlaced_crop.mp4"), io_open=io_open)
        container_ref.append(container)
        del container, container_ref
        gc.collect()
        assert refs
        assert all(r() is None for r in refs)

    def test_io_open_file_closed_after_failed_open(self) -> None:
        files: list[BytesIO] = []

        def io_open(url: str, flags: int, options: object) -> BytesIO:
            files.append(BytesIO(b"not a video" * 10))
            return files[-1]

        with pytest.raises(av.InvalidDataError):
            av.open("custom://x", io_open=io_open, format="mp4")
        assert files
        assert all(f.closed for f in files)

    def test_unclosed_output_closes_file(self) -> None:
        path = self.sandboxed("unclosed.ts")
        output = av.open(path, "w")
        stream = output.add_stream("mpeg4", width=64, height=64)
        frame = av.VideoFrame(64, 64, "yuv420p")
        frame.pts = 0
        output.mux(stream.encode(frame))
        del output, stream
        gc.collect()

        # Closing the file flushed what FFmpeg still had buffered.
        assert os.path.getsize(path) > 0

    def test_writing_to_custom_io_image2(self) -> None:
        if not has_pillow:
            pytest.skip()

        import PIL.Image as Image

        # Custom I/O that opens file and logs calls
        wrapped_custom_io = CustomIOLogger()

        image = Image.open(fate_png())
        input_frame = av.VideoFrame.from_image(image)

        frame_count = 10
        sequence_filename = self.sandboxed("test%d.png")
        width = 160
        height = 90

        # Write a PNG image sequence using the custom IO
        with av.open(
            sequence_filename, "w", "image2", io_open=wrapped_custom_io
        ) as output:
            stream = output.add_stream("png")
            stream.cctx.width = width
            stream.cctx.height = height
            stream.cctx.pix_fmt = "rgb24"

            for _ in range(frame_count):
                for packet in stream.encode(input_frame):
                    output.mux(packet)

        # Check that "frame_count" files were opened using the custom IO
        assert len(wrapped_custom_io._log) == frame_count
        assert len(wrapped_custom_io._method_log) == frame_count

        # Check that all files were written to
        all_write = all(
            method_log._filter("write") for method_log in wrapped_custom_io._method_log
        )
        assert all_write

        # Check that all files were closed
        all_closed = all(
            method_log._filter("close") for method_log in wrapped_custom_io._method_log
        )
        assert all_closed

        # Check contents.
        with av.open(sequence_filename, "r", "image2") as container:
            assert len(container.streams) == 1
            assert isinstance(container.streams[0], av.video.stream.VideoStream)

            stream = container.streams[0]
            assert stream.duration == frame_count
            assert stream.type == "video"

            # codec context properties
            assert stream.cctx.codec.name == "png"
            assert stream.cctx.format is not None
            assert stream.cctx.format.name == "rgb24"
            assert stream.cctx.format.width == width
            assert stream.cctx.format.height == height

    def test_writing_to_file(self) -> None:
        path = self.sandboxed("writing.mp4")

        with open(path, "wb") as fh:
            write(fh)

        # Check contents.
        with av.open(path) as container:
            assert_rgb_rotate(self, container)

    def test_writing_to_pipe_readonly(self) -> None:
        buf = ReadOnlyPipe()
        with pytest.raises(
            ValueError,
            match=escape(
                "File object has no write() method, or writable() returned False."
            ),
        ) as cm:
            write(buf)

    def test_writing_to_pipe_short_writes(self) -> None:
        def mux(buf: BytesIO) -> bytes:
            with av.open(
                buf, "w", format="matroska", options={"fflags": "+bitexact"}
            ) as output:
                stream = output.add_stream("mpeg4", rate=24)
                stream.cctx.width = stream.cctx.height = 64
                stream.cctx.pix_fmt = "yuv420p"
                for i in range(5):
                    frame = av.VideoFrame(64, 64, "yuv420p")
                    for plane in frame.planes:  # Allocated uninitialized
                        plane.update(bytes(plane.buffer_size))
                    frame.pts = i
                    output.mux(stream.encode(frame))
                output.mux(stream.encode(None))
            return buf.getvalue()

        # Every byte the file didn't take must be offered again.
        assert mux(ShortWritePipe()) == mux(WriteOnlyPipe())

    def test_writing_to_pipe_writeonly(self) -> None:
        av.logging.set_level(av.logging.VERBOSE)

        buf = WriteOnlyPipe()
        with pytest.raises(
            av.ArgumentError,
            match=escape("[mp4] muxer does not support non seekable output"),
        ):
            write(buf)

        av.logging.set_level(None)


def test_flags_keep_custom_io() -> None:
    with open(fate_suite("audio-reference/chorusnoise_2ch_44kHz_s16.wav"), "rb") as f:
        container = av.open(io.BytesIO(f.read()))
    container.flags = av.container.Flags.gen_pts.value
    assert container.flags & av.container.Flags.custom_io.value
    assert container.flags & av.container.Flags.gen_pts.value
    container.close()

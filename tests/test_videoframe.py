import ctypes
import gc
import io
import mmap
import sys
import weakref
from fractions import Fraction
from pathlib import Path

import numpy
import pytest

import av
import av.filter
from av import VideoFrame
from av.frame import DecodeError
from av.video.frame import supported_np_pix_fmts
from av.video.reformatter import ColorRange, Colorspace, Interpolation

from .common import assertNdarraysEqual, fate_png, fate_suite, has_pillow


def assertPixelValue16(
    plane: av.video.plane.VideoPlane, expected: int, byteorder: str
) -> None:
    view = memoryview(plane)
    if byteorder == "big":
        assert view[0] == (expected >> 8 & 0xFF)
        assert view[1] == expected & 0xFF
    else:
        assert view[0] == expected & 0xFF
        assert view[1] == (expected >> 8 & 0xFF)


def test_frame_duration_matches_packet() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        packet_durations = [
            (p.pts, p.duration) for p in container.demux() if p.pts is not None
        ]
        packet_durations.sort(key=lambda x: x[0])

    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        frame_durations = [
            (f.pts, f.duration) for f in container.decode(video=0) if f.pts is not None
        ]
        frame_durations.sort(key=lambda x: x[0])

    assert len(packet_durations) == len(frame_durations)
    assert all(pd[1] == fd[1] for pd, fd in zip(packet_durations, frame_durations))


def test_invalid_pixel_format() -> None:
    with pytest.raises(ValueError, match="not a pixel format: '__unknown_pix_fmt'"):
        VideoFrame(640, 480, "__unknown_pix_fmt")


def test_null_constructor() -> None:
    frame = VideoFrame()
    assert frame.width == 0
    assert frame.height == 0
    assert frame.format.name == "yuv420p"


def test_manual_yuv_constructor() -> None:
    frame = VideoFrame(640, 480, "yuv420p")
    assert frame.width == 640
    assert frame.height == 480
    assert frame.format.name == "yuv420p"


def test_manual_rgb_constructor() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    assert frame.width == 640
    assert frame.height == 480
    assert frame.format.name == "rgb24"


def test_null_planes() -> None:
    frame = VideoFrame()  # yuv420p
    assert len(frame.planes) == 0


def test_yuv420p_planes() -> None:
    frame = VideoFrame(640, 480, "yuv420p")
    assert len(frame.planes) == 3
    assert frame.planes[0].width == 640
    assert frame.planes[0].height == 480
    assert frame.planes[0].line_size == 640
    assert frame.planes[0].buffer_size == 640 * 480
    for i in range(1, 3):
        assert frame.planes[i].width == 320
        assert frame.planes[i].height == 240
        assert frame.planes[i].line_size == 320
        assert frame.planes[i].buffer_size == 320 * 240


def test_yuv420p_planes_align() -> None:
    # If we request 8-byte alignment for a width which is not a multiple of 8,
    # the line sizes are larger than the plane width.
    frame = VideoFrame(318, 238, "yuv420p")
    assert len(frame.planes) == 3
    assert frame.planes[0].width == 318
    assert frame.planes[0].height == 238
    assert frame.planes[0].line_size == 320
    assert frame.planes[0].buffer_size == 320 * 238
    for i in range(1, 3):
        assert frame.planes[i].width == 159
        assert frame.planes[i].height == 119
        assert frame.planes[i].line_size == 160
        assert frame.planes[i].buffer_size == 160 * 119


def test_rgb24_planes() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    assert len(frame.planes) == 1
    assert frame.planes[0].width == 640
    assert frame.planes[0].height == 480
    assert frame.planes[0].line_size == 640 * 3
    assert frame.planes[0].buffer_size == 640 * 480 * 3


@pytest.mark.parametrize(
    "format", ["rgb24", "bgr0", "gbrp", "yuv420p", "nv12", "yuyv422", "yuv420p10le"]
)
def test_solid(format: str) -> None:
    # Odd sizes check the last row and column of subsampled planes get filled.
    frame = VideoFrame.solid(33, 17, "#ff8000", format)
    assert (frame.width, frame.height, frame.format.name) == (33, 17, format)

    rgb = frame.to_ndarray(format="rgb24").astype(int)
    assert numpy.abs(rgb - (255, 128, 0)).max() <= 2


def test_solid_matches_reformat() -> None:
    rgb = VideoFrame.solid(16, 16, (30, 140, 220), "rgb24")
    expected = rgb.reformat(format="yuv420p")
    frame = VideoFrame.solid(16, 16, (30, 140, 220), "yuv420p")
    assertNdarraysEqual(frame.to_ndarray(), expected.to_ndarray())


def test_solid_alpha() -> None:
    frame = VideoFrame.solid(8, 8, "white@0.5", "rgba")
    assert bytes(frame.planes[0])[:4] == b"\xff\xff\xff\x7f"
    frame = VideoFrame.solid(8, 8, (0, 0, 255, 64), "rgba")
    assert bytes(frame.planes[0])[:4] == b"\x00\x00\xff\x40"


def test_solid_invalid() -> None:
    with pytest.raises(ValueError, match="Invalid color"):
        VideoFrame.solid(8, 8, "notacolor")
    with pytest.raises(ValueError):
        VideoFrame.solid(8, 8, (255, 0))  # type: ignore[arg-type]
    with pytest.raises(ValueError):
        VideoFrame.solid(8, 8, (256, 0, 0))
    with pytest.raises(ValueError, match="pal8"):
        VideoFrame.solid(8, 8, "red", "pal8")


def test_memoryview_read() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    frame.planes[0].update(b"01234" + (b"x" * (640 * 480 * 3 - 5)))
    mem = memoryview(frame.planes[0])
    assert mem.ndim == 1
    assert mem.shape == (640 * 480 * 3,)
    assert not mem.readonly
    assert mem[1] == 49
    assert bytes(mem[:7]) == b"01234xx"
    mem[1] = 46
    assert bytes(mem[:7]) == b"0.234xx"


def test_opaque() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    frame.opaque = 3
    assert frame.opaque == 3
    frame.opaque = "a"
    assert frame.opaque == "a"

    greeting = "Hello World!"
    frame.opaque = greeting
    assert frame.opaque is greeting

    frame.opaque = None
    assert frame.opaque is None


def test_opaque_shared_between_frames() -> None:
    class Payload:
        pass

    payload = Payload()
    ref = weakref.ref(payload)
    frames = [VideoFrame(16, 16, "yuv420p") for _ in range(3)]
    for frame in frames:
        frame.opaque = payload

    # Dropping one holder must not take the object away from the others.
    while frames:
        assert all(f.opaque is payload for f in frames)
        frames.pop()
        gc.collect()

    # ...and the last one going away must still release it.
    del frame, payload
    gc.collect()
    assert ref() is None


def test_interpolation() -> None:
    container = av.open(fate_png())
    for _ in container.decode(video=0):
        frame = _
        break

    assert frame.width == 330 and frame.height == 330

    img = frame.reformat(width=200, height=100, interpolation=Interpolation.BICUBIC)
    assert img.width == 200 and img.height == 100

    img = frame.reformat(width=200, height=100, interpolation="BICUBIC")
    assert img.width == 200 and img.height == 100

    img = frame.reformat(
        width=200, height=100, interpolation=int(Interpolation.BICUBIC)
    )
    assert img.width == 200 and img.height == 100

    # Option flags can be combined with the scaling algorithm.
    combined = Interpolation.BILINEAR | Interpolation.ACCURATE_RND
    assert isinstance(combined, Interpolation)
    assert combined & Interpolation.ACCURATE_RND
    img = frame.reformat(width=200, height=100, interpolation=combined)
    assert img.width == 200 and img.height == 100


def test_basic_to_ndarray() -> None:
    array = VideoFrame(640, 480, "rgb24").to_ndarray()
    assert array.shape == (480, 640, 3)


def _vflip(frame: VideoFrame) -> VideoFrame:
    """Vertically flip a frame, which yields a bottom-up frame with a negative
    ``line_size`` (the same layout DirectShow produces, see GH-2213)."""
    graph = av.filter.Graph()
    src = graph.add_buffer(
        template=None,
        width=frame.width,
        height=frame.height,
        format=frame.format,
        time_base=Fraction(1, 1000),
    )
    vflip = graph.add("vflip")
    sink = graph.add("buffersink")
    src.link_to(vflip)
    vflip.link_to(sink)
    graph.configure()
    graph.push(frame)
    out = graph.pull()
    assert isinstance(out, VideoFrame)
    return out


@pytest.mark.parametrize("format", ["rgb24", "bgr24", "gray"])
def test_negative_linesize_to_ndarray(format: str) -> None:
    # Bottom-up packed frames have a negative line_size; to_ndarray() must read
    # them without crashing (GH-2213) and in the correct top-down order.
    height, width = 6, 4
    if format == "gray":
        array = numpy.arange(height * width, dtype=numpy.uint8).reshape(height, width)
    else:
        array = numpy.zeros((height, width, 3), dtype=numpy.uint8)
        for row in range(height):
            array[row, :, :] = row * 10

    frame = _vflip(VideoFrame.from_ndarray(array, format=format))
    assert frame.planes[0].line_size < 0

    result = frame.to_ndarray(format=format)
    assertNdarraysEqual(result, array[::-1])
    # Fully materializing the array used to segfault on a bottom-up frame.
    assert result.copy().sum() == int(array.sum())


@pytest.mark.skipif(not has_pillow, reason="Pillow is not installed")
def test_to_image_padded_and_bottom_up() -> None:
    # 33 pixels wide leaves padding at the end of each row.
    array = numpy.random.randint(0, 256, size=(17, 33, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="rgb24")
    assert frame.planes[0].line_size > 33 * 3
    assertNdarraysEqual(numpy.asarray(frame.to_image()), array)

    frame = _vflip(frame)
    assert frame.planes[0].line_size < 0
    assertNdarraysEqual(numpy.asarray(frame.to_image()), array[::-1])


def test_ndarray_copy() -> None:
    frame = VideoFrame(64, 48, "rgb24")
    frame.planes[0].update(bytes(frame.planes[0].buffer_size))

    # The default views the frame when the format allows it.
    frame.to_ndarray()[0, 0, 0] = 1
    assert bytes(frame.planes[0])[0] == 1

    copied = frame.to_ndarray(copy=True)
    copied[0, 0, 0] = 2
    assert bytes(frame.planes[0])[0] == 1

    frame.to_ndarray(copy=False)[0, 0, 0] = 3
    assert bytes(frame.planes[0])[0] == 3

    # Formats and options that need the data converted cannot be views.
    with pytest.raises(ValueError, match="copy=None or copy=True"):
        VideoFrame(64, 48, "yuv420p").to_ndarray(copy=False)
    with pytest.raises(ValueError):
        frame.to_ndarray(copy=False, format="bgr24")
    assert VideoFrame(64, 48, "yuv420p").to_ndarray(copy=True).shape == (72, 64)


def test_ndarray_copy_pal8() -> None:
    frame = VideoFrame(8, 8, "pal8")
    frame.planes[0].update(bytes(frame.planes[0].buffer_size))

    image, _ = frame.to_ndarray(copy=True)
    image[0, 0] = 1
    assert bytes(frame.planes[0])[0] == 0

    # The palette is always byteswapped into a new array.
    with pytest.raises(ValueError):
        frame.to_ndarray(copy=False)


def test_ndarray_gray() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640), dtype=numpy.uint8)
    for format in ("gray", "gray8"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == "gray"
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gray_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318), dtype=numpy.uint8)
    for format in ("gray", "gray8"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == "gray"
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gray9be() -> None:
    array = numpy.random.randint(0, 512, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray9be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray9be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "big")


def test_ndarray_gray9le() -> None:
    array = numpy.random.randint(0, 512, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray9le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray9le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "little")


def test_ndarray_gray10be() -> None:
    array = numpy.random.randint(0, 1024, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray10be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray10be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "big")


def test_ndarray_gray10le() -> None:
    array = numpy.random.randint(0, 1024, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray10le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray10le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "little")


def test_ndarray_gray12be() -> None:
    array = numpy.random.randint(0, 4096, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray12be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray12be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "big")


def test_ndarray_gray12le() -> None:
    array = numpy.random.randint(0, 4096, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray12le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray12le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "little")


def test_ndarray_gray14be() -> None:
    array = numpy.random.randint(0, 16384, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray14be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray14be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "big")


def test_ndarray_gray14le() -> None:
    array = numpy.random.randint(0, 16384, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray14le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray14le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "little")


def test_ndarray_gray16be() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray16be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray16be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "big")


@pytest.mark.parametrize(
    "format, shape, dtype",
    [
        ("gray16be", (238, 318), "uint16"),
        ("grayf32be", (238, 318), "float32"),
        ("rgb48be", (238, 318, 3), "uint16"),
        ("rgbaf32be", (238, 318, 4), "float32"),
        ("gbrp10be", (238, 318, 3), "uint16"),
        ("gbrapf32be", (238, 318, 4), "float32"),
        ("yuva444p16be", (238, 318, 4), "uint16"),
    ],
)
def test_ndarray_big_endian_layouts(
    format: str, shape: tuple[int, ...], dtype: str
) -> None:
    # 318 wide: the planes' rows are padded.
    array = numpy.random.randint(0, 1024, size=shape).astype(dtype)
    for layout in (array, array[::-1], numpy.asfortranarray(array)):
        frame = VideoFrame.from_ndarray(layout, format=format)
        assertNdarraysEqual(frame.to_ndarray(), layout)
        if dtype == "uint16":
            first = numpy.frombuffer(frame.planes[0], dtype=">u2")
        else:
            first = numpy.frombuffer(frame.planes[0], dtype=">f4")
        # gbr's first plane is green.
        channel = 1 if format.startswith("gbr") else 0
        assert first[0] == layout.reshape(238, 318, -1)[0, 0, channel]


def test_ndarray_gray16le() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="gray16le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gray16le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0], "little")


def test_ndarray_grayf32() -> None:
    array = numpy.random.random_sample(size=(480, 640)).astype(numpy.float32)
    for format in ("grayf32be", "grayf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_grayf32_align() -> None:
    array = numpy.random.random_sample(size=(238, 318)).astype(numpy.float32)
    for format in ("grayf32be", "grayf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgb() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640, 3), dtype=numpy.uint8)
    for format in ("rgb24", "bgr24"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgb_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318, 3), dtype=numpy.uint8)
    for format in ("rgb24", "bgr24"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgbf32() -> None:
    array = numpy.random.random_sample(size=(480, 640, 3)).astype(numpy.float32)
    for format in ("rgbf32be", "rgbf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgba() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640, 4), dtype=numpy.uint8)
    for format in ("argb", "rgba", "abgr", "bgra"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgba_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318, 4), dtype=numpy.uint8)
    for format in ("argb", "rgba", "abgr", "bgra"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_bayer8() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640), dtype=numpy.uint8)
    for format in ("bayer_bggr8", "bayer_gbrg8", "bayer_grbg8", "bayer_rggb8"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_bayer16() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640), dtype=numpy.uint16)
    for format in (
        "bayer_bggr16be",
        "bayer_bggr16le",
        "bayer_gbrg16be",
        "bayer_gbrg16le",
        "bayer_grbg16be",
        "bayer_grbg16le",
        "bayer_rggb16be",
        "bayer_rggb16le",
    ):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="gbrap")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gbrap"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="gbrap")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "gbrap"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap10() -> None:
    array = numpy.random.randint(0, 1024, size=(480, 640, 4), dtype=numpy.uint16)
    for format in ("gbrap10be", "gbrap10le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap10_align() -> None:
    array = numpy.random.randint(0, 1024, size=(238, 318, 4), dtype=numpy.uint16)
    for format in ("gbrap10be", "gbrap10le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap12() -> None:
    array = numpy.random.randint(0, 4096, size=(480, 640, 4), dtype=numpy.uint16)
    for format in ("gbrap12be", "gbrap12le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap12_align() -> None:
    array = numpy.random.randint(0, 4096, size=(238, 318, 4), dtype=numpy.uint16)
    for format in ("gbrap12be", "gbrap12le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap14() -> None:
    array = numpy.random.randint(0, 16384, size=(480, 640, 4), dtype=numpy.uint16)
    for format in ("gbrap14be", "gbrap14le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap14_align() -> None:
    array = numpy.random.randint(0, 16384, size=(238, 318, 4), dtype=numpy.uint16)
    for format in ("gbrap14be", "gbrap14le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap16() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    for format in ("gbrap16be", "gbrap16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrap16_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 4), dtype=numpy.uint16)
    for format in ("gbrap16be", "gbrap16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrapf32() -> None:
    array = numpy.random.random_sample(size=(480, 640, 4)).astype(numpy.float32)
    for format in ("gbrapf32be", "gbrapf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrapf32_align() -> None:
    array = numpy.random.random_sample(size=(238, 318, 4)).astype(numpy.float32)
    for format in ("gbrapf32be", "gbrapf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="gbrp")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "gbrp"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="gbrp")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "gbrp"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp9() -> None:
    array = numpy.random.randint(0, 512, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("gbrp9be", "gbrp9le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp9_align() -> None:
    array = numpy.random.randint(0, 512, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("gbrp9be", "gbrp9le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp10() -> None:
    array = numpy.random.randint(0, 1024, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("gbrp10be", "gbrp10le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp10_align() -> None:
    array = numpy.random.randint(0, 1024, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("gbrp10be", "gbrp10le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp12() -> None:
    array = numpy.random.randint(0, 4096, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("gbrp12be", "gbrp12le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp12_align() -> None:
    array = numpy.random.randint(0, 4096, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("gbrp12be", "gbrp12le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp14() -> None:
    array = numpy.random.randint(0, 16384, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("gbrp14be", "gbrp14le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp14_align() -> None:
    array = numpy.random.randint(0, 16384, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("gbrp14be", "gbrp14le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp16() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("gbrp16be", "gbrp16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrp16_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("gbrp16be", "gbrp16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert format in supported_np_pix_fmts
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrpf32() -> None:
    array = numpy.random.random_sample(size=(480, 640, 3)).astype(numpy.float32)
    for format in ("gbrpf32be", "gbrpf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_gbrpf32_align() -> None:
    array = numpy.random.random_sample(size=(238, 318, 3)).astype(numpy.float32)
    for format in ["gbrpf32be", "gbrpf32le"]:
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv420p() -> None:
    array = numpy.random.randint(0, 256, size=(720, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuv420p")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuv420p"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv420p10le() -> None:
    array = numpy.random.randint(0, 1024, size=(720, 640), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="yuv420p10le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuv420p10le"
    assert "yuv420p10le" in supported_np_pix_fmts
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv420p10le_align() -> None:
    array = numpy.random.randint(0, 1024, size=(357, 318), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="yuv420p10le")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "yuv420p10le"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv420p10le_zero_size() -> None:
    # A frame with zero width and/or height has no allocated planes; conversions
    # should degrade gracefully instead of raising IndexError.
    for w, h in ((0, 0), (0, 480), (640, 0)):
        frame = VideoFrame(w, h, "yuv420p10le")
        array = frame.to_ndarray()
        assert array.dtype == numpy.uint16
        assert array.size == 0

    empty = numpy.empty((0, 0), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(empty, format="yuv420p10le")
    assert frame.width == 0 and frame.height == 0
    assert frame.format.name == "yuv420p10le"
    assertNdarraysEqual(frame.to_ndarray(), empty)


def test_ndarray_yuv422p() -> None:
    array = numpy.random.randint(0, 256, size=(960, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuv422p")
    assert "yuv422p" in supported_np_pix_fmts
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuv422p"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_supported_np_pix_fmts_matches_to_ndarray() -> None:
    # supported_np_pix_fmts is public API describing what to_ndarray() accepts,
    # so it is checked against to_ndarray() itself rather than against a list
    # that would have to be kept in step with it by hand.
    converts = set()
    for name in av.video.format.names:
        try:
            VideoFrame(32, 16, name).to_ndarray()
        except Exception:
            continue
        converts.add(name)

    assert converts - supported_np_pix_fmts == set()

    # Names that av.video.format.names does not carry are aliases, so the
    # advertised set is checked directly rather than through the sweep.
    for name in supported_np_pix_fmts:
        VideoFrame(32, 16, name).to_ndarray()


def test_ndarray_yuv420p_align() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuv420p")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "yuv420p"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuvj420p() -> None:
    array = numpy.random.randint(0, 256, size=(720, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuvj420p")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuvj420p"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuyv422() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640, 2), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuyv422")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuyv422"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv444p() -> None:
    array = numpy.random.randint(0, 256, size=(3, 480, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuv444p")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuv444p"
    assertNdarraysEqual(frame.to_ndarray(), array)

    array = numpy.random.randint(0, 256, size=(3, 480, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, channel_last=False, format="yuv444p")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuv444p"
    assertNdarraysEqual(frame.to_ndarray(channel_last=False), array)
    assert array.shape != frame.to_ndarray(channel_last=True).shape
    assert (
        frame.to_ndarray(channel_last=False).shape
        != frame.to_ndarray(channel_last=True).shape
    )


def test_ndarray_yuvj444p() -> None:
    array = numpy.random.randint(0, 256, size=(3, 480, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuvj444p")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "yuvj444p"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv444p16() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    for format in ("yuv444p16be", "yuv444p16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuv422p10le() -> None:
    array = numpy.random.randint(0, 65536, size=(3, 480, 640), dtype=numpy.uint16)
    for format in ("yuv422p10le",):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assert format in supported_np_pix_fmts


@pytest.mark.parametrize("channel_last", [False, True])
def test_ndarray_yuv422p10le_chroma(channel_last: bool) -> None:
    # 318 wide: the planes' rows are padded.
    array = numpy.random.randint(0, 1024, size=(3, 238, 318), dtype=numpy.uint16)
    array[1:, :, 1::2] = array[1:, :, ::2]  # a chroma sample for each pair
    if channel_last:
        array = numpy.moveaxis(array, 0, 2)  # not contiguous
    frame = VideoFrame.from_ndarray(array, "yuv422p10le", channel_last=channel_last)
    assert frame.width == 318 and frame.height == 238
    assertNdarraysEqual(frame.to_ndarray(channel_last=channel_last), array)


def test_ndarray_yuv422p10le_ndim() -> None:
    for shape in ((3, 4), (3, 4, 4, 0)):
        with pytest.raises(ValueError, match="shape"):
            VideoFrame.from_ndarray(numpy.zeros(shape, numpy.uint16), "yuv422p10le")


def test_ndarray_yuv444p16_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 3), dtype=numpy.uint16)
    for format in ("yuv444p16be", "yuv444p16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuva444p16() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    for format in ("yuva444p16be", "yuva444p16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuva444p16_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 4), dtype=numpy.uint16)
    for format in ("yuva444p16be", "yuva444p16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 318 and frame.height == 238
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_yuyv422_align() -> None:
    array = numpy.random.randint(0, 256, size=(238, 318, 2), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="yuyv422")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "yuyv422"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgb48be() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="rgb48be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "rgb48be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining red value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "big")


def test_ndarray_bgr48be() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="bgr48be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "bgr48be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining blue value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "big")


def test_ndarray_rgb48le() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="rgb48le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "rgb48le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining red value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_bgr48le() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="bgr48le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "bgr48le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining blue value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_rgb48le_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="rgb48le")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "rgb48le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining red value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_bgr48le_align() -> None:
    array = numpy.random.randint(0, 65536, size=(238, 318, 3), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="bgr48le")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "bgr48le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining blue value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_rgba64be() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="rgba64be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "rgba64be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining red value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "big")


def test_ndarray_bgra64be() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="bgra64be")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "bgra64be"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining blue value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "big")


def test_ndarray_rgba64le() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="rgba64le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "rgba64le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining red value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_bgra64le() -> None:
    array = numpy.random.randint(0, 65536, size=(480, 640, 4), dtype=numpy.uint16)
    frame = VideoFrame.from_ndarray(array, format="bgra64le")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "bgra64le"
    assertNdarraysEqual(frame.to_ndarray(), array)

    # check endianness by examining blue value of first pixel
    assertPixelValue16(frame.planes[0], array[0][0][0], "little")


def test_ndarray_rgbaf16() -> None:
    array = numpy.random.random_sample(size=(480, 640, 4)).astype(numpy.float16)
    for format in ("rgbaf16be", "rgbaf16le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgbaf32() -> None:
    array = numpy.random.random_sample(size=(480, 640, 4)).astype(numpy.float32)
    for format in ("rgbaf32be", "rgbaf32le"):
        frame = VideoFrame.from_ndarray(array, format=format)
        assert frame.width == 640 and frame.height == 480
        assert frame.format.name == format
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_rgb8() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="rgb8")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "rgb8"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_bgr8() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="bgr8")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "bgr8"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_pal8() -> None:
    array = numpy.random.randint(0, 256, size=(480, 640), dtype=numpy.uint8)
    palette = numpy.random.randint(0, 256, size=(256, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray((array, palette), format="pal8")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "pal8"
    assert frame.format.name in supported_np_pix_fmts
    returned: object = frame.to_ndarray()
    assert type(returned) is tuple and len(returned) == 2
    assertNdarraysEqual(returned[0], array)
    assertNdarraysEqual(returned[1], palette)


def test_ndarray_nv12() -> None:
    array = numpy.random.randint(0, 256, size=(720, 640), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="nv12")
    assert frame.width == 640 and frame.height == 480
    assert frame.format.name == "nv12"
    assert frame.format.name in supported_np_pix_fmts
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_ndarray_nv12_align() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="nv12")
    assert frame.width == 318 and frame.height == 238
    assert frame.format.name == "nv12"
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_make_writable_with_plane_views() -> None:
    array = numpy.arange(64, dtype=numpy.uint8).reshape(8, 8)
    array.flags.writeable = False
    frame = VideoFrame.from_numpy_buffer(array, "gray")

    # Making a read-only frame writable copies its data, which would leave a
    # view of a plane pointing at the old data.
    view = memoryview(frame.planes[0])
    with pytest.raises(BufferError):
        frame.make_writable()
    view.release()

    frame.make_writable()
    assertNdarraysEqual(frame.to_ndarray(), array)

    # A writable frame is not copied, so views do not stop it.
    with memoryview(frame.planes[0]):
        frame.make_writable()


def test_plane_view_collected_with_plane() -> None:
    array = numpy.zeros((8, 8), dtype=numpy.uint8)
    array.flags.writeable = False
    frame = VideoFrame.from_numpy_buffer(array, "gray")

    class Holder:
        pass

    def make_cycle() -> None:
        # The plane is tracked before the holder, so the GC clears it
        # before the view it exports.
        plane = frame.planes[0]
        holder = Holder()
        holder.view = memoryview(plane)  # type: ignore[attr-defined]
        holder.cycle = holder  # type: ignore[attr-defined]

    make_cycle()
    gc.collect()
    frame.make_writable()


def test_shares_memory_gray() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "gray")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    array = array[:, :300]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "gray")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_gray8() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "gray8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    array = array[:, :300]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "gray8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_rgb8() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "rgb8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    array = array[:, :300]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "rgb8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_bgr8() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "bgr8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
    array = array[:, :300]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "bgr8")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_rgb24() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "rgb24")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    array = array[:, :300, :]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "rgb24")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_rgba() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "rgba")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    array = array[:, :300, :]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "rgba")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_bayer8() -> None:
    for format in ("bayer_rggb8", "bayer_bggr8", "bayer_grbg8", "bayer_gbrg8"):
        array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
        frame = VideoFrame.from_numpy_buffer(array, format)
        assertNdarraysEqual(frame.to_ndarray(), array)

        array[...] = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
        assertNdarraysEqual(frame.to_ndarray(), array)

        array = numpy.random.randint(0, 256, size=(357, 318), dtype=numpy.uint8)
        array = array[:, :300]
        assert not array.data.c_contiguous
        frame = VideoFrame.from_numpy_buffer(array, format)
        assertNdarraysEqual(frame.to_ndarray(), array)

        array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
        assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_yuv420p() -> None:
    array = numpy.random.randint(0, 256, size=(512 * 6 // 4, 256), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "yuv420p")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array where there are some padding bytes
    # note that the uv rows have half the padding in the middle of a row, and the
    # other half at the end
    height = 512
    stride = 256
    width = 200
    array = numpy.random.randint(
        0, 256, size=(height * 6 // 4, stride), dtype=numpy.uint8
    )
    uv_width = width // 2
    uv_stride = stride // 2

    # compare carefully, avoiding all the padding bytes which to_ndarray strips out
    frame = VideoFrame.from_numpy_buffer(array, "yuv420p", width=width)
    frame_array = frame.to_ndarray()
    assertNdarraysEqual(frame_array[:height, :width], array[:height, :width])
    assertNdarraysEqual(frame_array[height:, :uv_width], array[height:, :uv_width])
    assertNdarraysEqual(
        frame_array[height:, uv_width:],
        array[height:, uv_stride : uv_stride + uv_width],
    )

    # overwrite the array, and check the shared frame buffer changed too!
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    frame_array = frame.to_ndarray()
    assertNdarraysEqual(frame_array[:height, :width], array[:height, :width])
    assertNdarraysEqual(frame_array[height:, :uv_width], array[height:, :uv_width])
    assertNdarraysEqual(
        frame_array[height:, uv_width:],
        array[height:, uv_stride : uv_stride + uv_width],
    )


def test_shares_memory_yuvj420p() -> None:
    array = numpy.random.randint(0, 256, size=(512 * 6 // 4, 256), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "yuvj420p")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test with padding, just as we did in the yuv420p case
    height = 512
    stride = 256
    width = 200
    array = numpy.random.randint(
        0, 256, size=(height * 6 // 4, stride), dtype=numpy.uint8
    )
    uv_width = width // 2
    uv_stride = stride // 2

    # compare carefully, avoiding all the padding bytes which to_ndarray strips out
    frame = VideoFrame.from_numpy_buffer(array, "yuvj420p", width=width)
    frame_array = frame.to_ndarray()
    assertNdarraysEqual(frame_array[:height, :width], array[:height, :width])
    assertNdarraysEqual(frame_array[height:, :uv_width], array[height:, :uv_width])
    assertNdarraysEqual(
        frame_array[height:, uv_width:],
        array[height:, uv_stride : uv_stride + uv_width],
    )

    # overwrite the array, and check the shared frame buffer changed too!
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    frame_array = frame.to_ndarray()
    assertNdarraysEqual(frame_array[:height, :width], array[:height, :width])
    assertNdarraysEqual(frame_array[height:, :uv_width], array[height:, :uv_width])
    assertNdarraysEqual(
        frame_array[height:, uv_width:],
        array[height:, uv_stride : uv_stride + uv_width],
    )


@pytest.mark.parametrize("format", ["yuv420p", "yuvj420p", "nv12"])
def test_from_numpy_buffer_yuv420_height_not_multiple_of_4(format: str) -> None:
    array = numpy.random.randint(0, 256, size=(6 * 3 // 2, 8), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, format)
    assert frame.height == 6
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_nv12() -> None:
    array = numpy.random.randint(0, 256, size=(512 * 6 // 4, 256), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "nv12")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(512 * 6 // 4, 256), dtype=numpy.uint8)
    array = array[:, :200]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "nv12")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_bgr24() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "bgr24")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318, 3), dtype=numpy.uint8)
    array = array[:, :300, :]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "bgr24")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_shares_memory_bgra() -> None:
    array = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(array, "bgra")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)

    # repeat the test, but with an array that is not fully contiguous, though the
    # pixels in a row are
    array = numpy.random.randint(0, 256, size=(357, 318, 4), dtype=numpy.uint8)
    array = array[:, :300, :]
    assert not array.data.c_contiguous
    frame = VideoFrame.from_numpy_buffer(array, "bgra")
    assertNdarraysEqual(frame.to_ndarray(), array)

    # overwrite the array, the contents thereof
    array[...] = numpy.random.randint(0, 256, size=array.shape, dtype=numpy.uint8)
    # Make sure the frame reflects that
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_reformat_pts() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    frame.pts = 123
    frame.time_base = Fraction("456/1")
    frame = frame.reformat(320, 240)
    assert frame.pts == 123 and frame.time_base == 456


def test_reformat_identity() -> None:
    frame1 = VideoFrame(640, 480, "rgb24")
    frame2 = frame1.reformat(640, 480, "rgb24")
    assert frame1 is frame2


@pytest.mark.parametrize("format", ["yuv420p", "yuvj420p", "yuvj444p"])
def test_reformat_src_color_range(format: str) -> None:
    # Black in limited range: Y = 16, Cb = Cr = 128. A J format is full range
    # unless src_color_range says otherwise.
    frame = VideoFrame(16, 16, format)
    for plane, value in zip(frame.planes, (16, 128, 128)):
        memoryview(plane)[:] = bytes([value]) * plane.buffer_size

    def first_pixel(color_range: ColorRange | None) -> list[int]:
        array = frame.to_ndarray(format="rgb24", src_color_range=color_range)
        return [int(value) for value in array[0, 0]]

    assert first_pixel(ColorRange.MPEG) == [0, 0, 0]
    assert first_pixel(ColorRange.JPEG) == [16, 16, 16]
    assert first_pixel(None) == ([16, 16, 16] if "j" in format else [0, 0, 0])
    assert frame.format.name == format


def test_reformat_to() -> None:
    rgb = numpy.random.randint(0, 256, size=(32, 96, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(rgb, format="rgb24").reformat(format="yuv420p")
    array = numpy.zeros((32, 96, 3), dtype=numpy.uint8)
    out = VideoFrame.from_numpy_buffer(array, "bgr24")
    frame.reformat_to(out)
    assertNdarraysEqual(array, frame.reformat(format="bgr24").to_ndarray())


def test_reformat_to_width_not_multiple_of_16() -> None:
    frame = VideoFrame(100, 32, "yuv420p")
    array = numpy.zeros((32, 100, 3), dtype=numpy.uint8)
    out = VideoFrame.from_numpy_buffer(array, "bgr24")
    with pytest.raises(ValueError, match="multiple of 16"):
        frame.reformat_to(out)
    with pytest.raises(ValueError, match="multiple of 16"):
        frame.reformat_to(VideoFrame(2384, 32, "yuv422p10le"))  # chroma is 1192 wide


def test_reformat_to_read_only() -> None:
    frame = VideoFrame(64, 32, "yuv420p")
    array = numpy.frombuffer(bytes(32 * 64 * 3), dtype=numpy.uint8).reshape(32, 64, 3)
    out = VideoFrame.from_numpy_buffer(array, "bgr24")
    with pytest.raises(ValueError, match="writable"):
        frame.reformat_to(out)


def test_reformat_to_reused_out() -> None:
    array = numpy.zeros((360, 640, 3), dtype=numpy.uint8)
    out = VideoFrame.from_numpy_buffer(array, "bgr24")
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        for _, frame in zip(range(2), container.decode(video=0)):
            frame.reformat_to(out)
            assert list(out.side_data) == list(frame.side_data)


def test_reformat_to_same_format() -> None:
    rgb = numpy.random.randint(0, 256, size=(480, 640, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray(rgb, format="rgb24").reformat(format="yuv420p")
    array = numpy.zeros((720, 640), dtype=numpy.uint8)
    out = VideoFrame.from_numpy_buffer(array, "yuv420p")
    frame.reformat_to(out, threads=7)
    assertNdarraysEqual(array, frame.to_ndarray())


def test_reformat_shares_one_context_per_thread() -> None:
    # An SwsContext retains megabytes of graph state, so frames must not each
    # hold their own. See #2320.
    from threading import Thread

    from av.video.frame import _thread_local  # type: ignore[attr-defined]

    for _ in range(3):
        VideoFrame(640, 480, "yuv420p").reformat(format="rgb24")
    mine = _thread_local.reformatter
    assert mine is not None

    theirs = []

    def other() -> None:
        VideoFrame(640, 480, "yuv420p").reformat(format="rgb24")
        theirs.append(_thread_local.reformatter)

    thread = Thread(target=other)
    thread.start()
    thread.join()

    assert theirs, "worker thread failed"
    assert _thread_local.reformatter is mine
    assert theirs[0] is not mine


def test_reformat_colorspace() -> None:
    frame = VideoFrame(640, 480, "rgb24")
    frame.reformat(src_colorspace=None, dst_colorspace="smpte240m")

    frame = VideoFrame(640, 480, "rgb24")
    frame.reformat(src_colorspace=None, dst_colorspace=Colorspace.smpte240m)

    frame = VideoFrame(640, 480, "yuv420p")
    frame.reformat(src_colorspace=None, dst_colorspace="smpte240m")

    frame = VideoFrame(640, 480, "rgb24")
    frame.colorspace = Colorspace.smpte240m
    assert frame.colorspace == int(Colorspace.smpte240m)
    assert frame.colorspace == Colorspace.smpte240m


def test_reformat_pixel_format_align() -> None:
    height = 480
    for width in range(2, 258, 2):
        frame_yuv = VideoFrame(width, height, "yuv420p")
        for plane in frame_yuv.planes:
            plane.update(b"\xff" * plane.buffer_size)

        expected_rgb = numpy.zeros(shape=(height, width, 3), dtype=numpy.uint8)
        expected_rgb[:, :, 0] = 255
        expected_rgb[:, :, 1] = 124
        expected_rgb[:, :, 2] = 255

        frame_rgb = frame_yuv.reformat(format="rgb24")
        result = frame_rgb.to_ndarray()
        assert result.shape == expected_rgb.shape
        assert numpy.abs(result.astype(int) - expected_rgb.astype(int)).max() <= 1


@pytest.mark.parametrize("format", ["yuv422p10le", "yuv444p10le", "gray16le"])
def test_reformat_threaded_high_bit_depth(format: str) -> None:
    # On x86, swscale's SIMD output can write past the row width. With too little
    # row padding that spills into the first pixels of the next row, which is
    # raced by another slice thread (#2431).
    width, height = 2388, 1486
    t = numpy.linspace(0, 1, height)[:, None]
    col = numpy.stack([255 * t, 255 * (1 - t), numpy.full_like(t, 128)], axis=-1)
    rgb = numpy.repeat(col, width, axis=1).astype(numpy.uint8)

    def planes(frame: VideoFrame) -> list[numpy.ndarray]:
        return [
            numpy.frombuffer(p, dtype=numpy.uint16).reshape(p.height, -1)[:, : p.width]
            for p in frame.planes
        ]

    frame = VideoFrame.from_ndarray(rgb, format="rgb24")
    expected = planes(frame.reformat(format=format, threads=1))
    for threads in (4, 16):
        result = planes(frame.reformat(format=format, threads=threads))
        for result_plane, expected_plane in zip(result, expected):
            assertNdarraysEqual(result_plane, expected_plane)


def test_save_options(tmp_path: Path) -> None:
    y, x = numpy.mgrid[0:240, 0:320]
    array = numpy.dstack([x % 256, y % 256, (x + y) % 256]).astype(numpy.uint8)
    frame = VideoFrame.from_ndarray(array, format="rgb24")

    default = tmp_path / "default.png"
    unfiltered = tmp_path / "unfiltered.png"
    frame.save(default)
    frame.save(unfiltered, pred="none")

    # pred="none" skips the row filter: much faster, much bigger.
    assert unfiltered.stat().st_size > 4 * default.stat().st_size

    # Non-str values are coerced. The coarsest quantizer makes a smaller file.
    frame.save(tmp_path / "default.jpg")
    frame.save(tmp_path / "q.jpg", qmin=31, qmax=31)
    assert (tmp_path / "q.jpg").stat().st_size < (
        tmp_path / "default.jpg"
    ).stat().st_size


def test_crop_fields_from_decoder() -> None:
    path = fate_suite("h264/interlaced_crop.mp4")
    with av.open(path) as container:
        ref = next(container.decode(video=0))
    assert ref.crop_top == ref.crop_bottom == ref.crop_left == ref.crop_right == 0

    with av.open(path) as container:
        stream = container.streams.video[0]
        stream.cctx.options = {"apply_cropping": "0"}
        frame = next(container.decode(stream))

    assert frame.height == ref.height + 24
    assert frame.crop_bottom == 24

    frame.apply_cropping()
    assert (frame.width, frame.height) == (ref.width, ref.height)
    assert frame.crop_bottom == 0
    assert frame.format.height == ref.height
    assertNdarraysEqual(frame.to_ndarray(format="gray"), ref.to_ndarray(format="gray"))


def test_apply_cropping_unaligned() -> None:
    array = numpy.arange(48 * 64 * 3, dtype=numpy.uint8).reshape(48, 64, 3)
    frame = VideoFrame.from_ndarray(array, format="rgb24")
    frame.crop_top = 4
    frame.crop_left = 10
    frame.crop_right = 6
    frame.apply_cropping(unaligned=True)

    assert (frame.width, frame.height) == (48, 44)
    assertNdarraysEqual(frame.to_ndarray(), array[4:, 10:58])


def test_apply_cropping_plane_stays_in_buffer() -> None:
    array = numpy.arange(48 * 64 * 3, dtype=numpy.uint8).reshape(48, 64, 3)
    frame = VideoFrame.from_numpy_buffer(array, format="rgb24")
    frame.crop_left = 10
    frame.apply_cropping(unaligned=True)

    # The last row ends 30 bytes before linesize * height would reach.
    assert frame.planes[0].buffer_size == array.nbytes - 30
    assertNdarraysEqual(frame.to_ndarray(), array[:, 10:])


def test_crop_setters_reject_invalid() -> None:
    frame = VideoFrame(64, 48, "yuv420p")
    with pytest.raises(ValueError):
        frame.crop_left = 64
    with pytest.raises(ValueError):
        frame.crop_top = -1

    frame.crop_left = 40
    with pytest.raises(ValueError, match="crop_right"):
        frame.crop_right = 24
    frame.crop_right = 23

    frame.crop_bottom = 47
    with pytest.raises(ValueError, match="crop_top"):
        frame.crop_top = 1
    assert (frame.crop_left, frame.crop_right) == (40, 23)
    assert (frame.crop_top, frame.crop_bottom) == (0, 47)

    # Zero is always allowed, even on a frame with no pixels.
    empty = VideoFrame()
    empty.crop_left = 0
    with pytest.raises(ValueError):
        empty.crop_left = 1


def _encode_m2v() -> bytearray:
    buf = io.BytesIO()
    with av.open(buf, "w", format="mpeg2video") as out:
        stream = out.add_stream("mpeg2video", rate=25)
        stream.cctx.width = 64
        stream.cctx.height = 48
        stream.cctx.pix_fmt = "yuv420p"
        for i in range(6):
            frame = VideoFrame.solid(64, 48, (i * 40, 0, 0))
            frame.pts = i
            out.mux(stream.encode(frame))
        out.mux(stream.encode(None))
    return bytearray(buf.getvalue())


def _decode_m2v(data: bytearray) -> list[VideoFrame]:
    with av.open(io.BytesIO(bytes(data)), "r", format="mpeg2video") as container:
        return list(container.decode(video=0))


def test_repeat_pict() -> None:
    data = _encode_m2v()
    assert all(frame.repeat_pict == 0 for frame in _decode_m2v(data))

    # Set repeat_first_field and clear top_field_first in every picture coding
    # extension. On a progressive sequence, that doubles each frame.
    i = data.find(b"\x00\x00\x01\xb5")
    while i != -1:
        if data[i + 4] >> 4 == 8:
            data[i + 7] = (data[i + 7] | 0x02) & ~0x80
        i = data.find(b"\x00\x00\x01\xb5", i + 4)

    frames = _decode_m2v(data)
    assert frames
    assert all(frame.repeat_pict == 2 for frame in frames)


def test_decode_error_flags() -> None:
    data = _encode_m2v()
    for frame in _decode_m2v(data):
        assert frame.decode_error_flags == DecodeError(0)
        assert not frame.is_corrupt

    # Garble the start of every slice after the first frame's.
    slices = [
        i
        for i in range(len(data) - 3)
        if data[i : i + 3] == b"\x00\x00\x01" and 0x01 <= data[i + 3] <= 0xAF
    ]
    for i in slices[2:]:
        for j in range(i + 5, min(i + 12, len(data))):
            data[j] ^= 0xFF

    frames = _decode_m2v(data)
    assert any(DecodeError.concealment_active in f.decode_error_flags for f in frames)
    assert any(frame.is_corrupt for frame in frames)


def test_apply_cropping_updates_existing_planes() -> None:
    array = numpy.arange(48 * 64, dtype=numpy.uint8).reshape(48, 64)
    frame = VideoFrame.from_numpy_buffer(array, format="gray")
    plane = frame.planes[0]
    frame.crop_top = 40
    frame.crop_left = 8
    frame.apply_cropping(unaligned=True)

    # A plane made before cropping must not pair the shifted data pointer with
    # its old size, or reading it runs past the end of the array.
    assert (plane.width, plane.height) == (56, 8)
    assert plane.buffer_size == 64 * 7 + 56
    assert bytes(plane) == array.tobytes()[40 * 64 + 8 :]


@pytest.mark.parametrize("format", ["monob", "monow"])
def test_apply_cropping_bitstream(format: str) -> None:
    frame = VideoFrame(64, 48, format)
    plane = frame.planes[0]
    line_size = plane.line_size
    frame.crop_left = 8
    frame.crop_top = 4
    frame.crop_right = 3
    frame.crop_bottom = 5
    frame.apply_cropping()

    # FFmpeg cannot move a data pointer by a fraction of a byte, so only the
    # right and bottom crops apply.
    assert (frame.width, frame.height) == (61, 43)
    assert (frame.crop_left, frame.crop_top) == (8, 4)
    assert (frame.crop_right, frame.crop_bottom) == (0, 0)
    assert plane.buffer_size == line_size * 43
    assert frame.to_ndarray(format="rgb24").shape == (43, 61, 3)


def test_reformat_crop() -> None:
    frame = VideoFrame(64, 48, "yuv420p")
    frame.crop_left = 40
    frame.crop_top = 30
    frame.crop_bottom = 2

    # Same size: the crop still describes the same pixels.
    rgb = frame.reformat(format="rgb24")
    assert (rgb.crop_left, rgb.crop_top, rgb.crop_bottom) == (40, 30, 2)
    rgb.apply_cropping(unaligned=True)
    assert (rgb.width, rgb.height) == (24, 16)

    # Resized: the source crop no longer fits, so it is dropped.
    small = frame.reformat(width=32, height=24, format="rgb24")
    assert small.crop_left == small.crop_top == small.crop_bottom == 0
    assert small.crop_right == 0
    small.apply_cropping()
    assert (small.width, small.height) == (32, 24)


@pytest.mark.parametrize(
    "format, bytes_per_pixel",
    [("rgba", 4), ("bayer_bggr8", 1), ("bayer_rggb16le", 2)],
)
@pytest.mark.parametrize("flip_horizontal", [False, True])
@pytest.mark.parametrize("flip_vertical", [False, True])
def test_from_bytes_flip(
    format: str, bytes_per_pixel: int, flip_horizontal: bool, flip_vertical: bool
) -> None:
    # 318 wide: the plane's rows are padded.
    width, height = 318, 238
    pixels = numpy.random.randint(
        0, 256, size=(height, width, bytes_per_pixel), dtype=numpy.uint8
    )
    frame = VideoFrame.from_bytes(
        pixels.tobytes(),
        width,
        height,
        format,
        flip_horizontal=flip_horizontal,
        flip_vertical=flip_vertical,
    )
    if flip_horizontal:
        pixels = pixels[:, ::-1]
    if flip_vertical:
        pixels = pixels[::-1]
    plane = numpy.frombuffer(frame.planes[0], numpy.uint8).reshape(height, -1)
    assertNdarraysEqual(plane[:, : width * bytes_per_pixel], pixels.reshape(height, -1))


@pytest.mark.parametrize("flip_horizontal", [False, True])
def test_from_bytes_too_short(flip_horizontal: bool) -> None:
    with pytest.raises(ValueError, match="expected 64 bytes"):
        VideoFrame.from_bytes(bytes(10), 4, 4, flip_horizontal=flip_horizontal)


def test_reformat_interlaced_frame() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        frame = next(container.decode(video=0))
    assert frame.interlaced_frame

    # swscale would scale the two fields apart, which it cannot do for
    # every height.
    for height in (180, 182, 270):
        scaled = frame.reformat(width=320, height=height)
        assert (scaled.width, scaled.height) == (320, height)
        assert scaled.interlaced_frame
    assert frame.interlaced_frame


def test_reformat_hardware_format_raises() -> None:
    # swscale aborts the process on a hardware pixel format.
    frame = VideoFrame(16, 16, "yuv420p")
    with pytest.raises(ValueError, match="hardware pixel format"):
        frame.reformat(format="cuda")
    with pytest.raises(ValueError, match="hardware pixel format"):
        frame.to_ndarray(format="vaapi")
    with pytest.raises(ValueError, match="hardware frames context"):
        VideoFrame(0, 0, "cuda").reformat(format="rgb24")


def test_negative_linesize_plane_update() -> None:
    frame = _vflip(VideoFrame(16, 8, "rgb24"))
    plane = frame.planes[0]
    assert plane.line_size < 0

    # The buffer starts at the plane's last row, the lowest address.
    view = numpy.frombuffer(plane, numpy.uint8)
    assert plane.buffer_ptr == view.__array_interface__["data"][0]

    data = numpy.random.randint(
        0, 256, size=plane.buffer_size, dtype=numpy.uint8
    ).tobytes()
    plane.update(data)
    assert bytes(plane) == data


@pytest.mark.skipif(not has_pillow, reason="Pillow is not installed")
def test_set_image_needs_rgb24_of_the_same_size() -> None:
    from PIL import Image

    image = Image.new("RGB", (64, 48))
    for format in ("yuv420p", "gray", "rgba"):
        with pytest.raises(ValueError, match="rgb24"):
            VideoFrame(64, 48, format).set_image(image)
    with pytest.raises(ValueError, match="64x48"):
        VideoFrame(32, 24, "rgb24").set_image(image)
    VideoFrame(64, 48, "rgb24").set_image(image)


def test_set_image_bottom_up() -> None:
    from PIL import Image

    array = numpy.random.randint(0, 256, size=(8, 16, 3), dtype=numpy.uint8)
    frame = _vflip(VideoFrame(16, 8, "rgb24"))
    assert frame.planes[0].line_size < 0
    frame.set_image(Image.fromarray(array))
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_from_numpy_buffer_plane_ends_in_array() -> None:
    # The padding after the last row of a view is not the array's memory.
    base = numpy.zeros((4, 8, 3), dtype=numpy.uint8)
    frame = VideoFrame.from_numpy_buffer(base[:, 4:], "rgb24")
    plane = frame.planes[0]
    assert plane.line_size == 24
    assert plane.buffer_size == 3 * 24 + 12
    assert len(bytes(plane)) == plane.buffer_size

    stepped = numpy.zeros((5, 4, 3), dtype=numpy.uint8)[::4]
    frame = VideoFrame.from_numpy_buffer(stepped, "rgb24")
    assert frame.planes[0].buffer_size == 48 + 12

    # The chroma rows of this view would lie past the end of the array.
    yuv = numpy.zeros((6, 16), dtype=numpy.uint8)
    with pytest.raises(ValueError, match="array's memory"):
        VideoFrame.from_numpy_buffer(yuv[:, 12:], "yuv420p")


@pytest.mark.skipif(sys.platform == "win32", reason="needs mprotect")
def test_reformat_narrow_numpy_buffer() -> None:
    # swscale reads a narrow row in blocks that run past its end. Put the
    # array at the end of a page, with an unreadable page after it.
    page = mmap.PAGESIZE
    mapping = mmap.mmap(-1, 2 * page)
    address = ctypes.addressof(ctypes.c_char.from_buffer(mapping))
    libc = ctypes.CDLL(None, use_errno=True)
    libc.mprotect.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
    if libc.mprotect(address + page, page, 0) != 0:  # PROT_NONE
        pytest.skip("mprotect failed")

    tail = numpy.frombuffer(mapping, numpy.uint8, count=page)[page - 4 :]
    array = tail.reshape(2, 2)
    array[:] = [[10, 20], [30, 40]]
    frame = VideoFrame.from_numpy_buffer(array, "gray")
    expected = VideoFrame.from_ndarray(array.copy(), "gray").reformat(format="yuv420p")
    assertNdarraysEqual(
        frame.reformat(format="yuv420p").to_ndarray(), expected.to_ndarray()
    )

    # The scale filter is swscale too.
    graph = av.filter.Graph()
    src = graph.add_buffer(width=2, height=2, format="gray", time_base=Fraction(1, 25))
    scale = graph.add("scale", "32:32")
    sink = graph.add("buffersink")
    src.link_to(scale)
    scale.link_to(sink)
    frame.pts = 0
    graph.push(frame)
    scaled = graph.pull()
    assert isinstance(scaled, VideoFrame)
    assert (scaled.width, scaled.height) == (32, 32)


def test_from_numpy_buffer_strided_over_bytes() -> None:
    # I420 rows of 24 in a stride of 32: the chroma rows are in memory the
    # array's own extent does not cover, but that its bytearray does.
    height, stride, width = 4, 32, 24
    raw = bytearray(stride * height * 3 // 2)
    array = numpy.ndarray(
        (height * 3 // 2, width), numpy.uint8, buffer=raw, strides=(stride, 1)
    )
    strided = numpy.lib.stride_tricks.as_strided(
        numpy.frombuffer(raw, numpy.uint8), (height * 3 // 2, width), (stride, 1)
    )
    for candidate in (array, strided):
        frame = VideoFrame.from_numpy_buffer(candidate, "yuv420p")
        assert (frame.width, frame.height) == (width, height)
        assert [plane.line_size for plane in frame.planes] == [32, 16, 16]

    short = numpy.ndarray(
        (height * 3 // 2, width), numpy.uint8, buffer=raw[:-8], strides=(stride, 1)
    )
    with pytest.raises(ValueError, match="bytes of the array's memory"):
        VideoFrame.from_numpy_buffer(short, "yuv420p")


def test_make_writable_read_only_array() -> None:
    array = numpy.zeros((8, 8), dtype=numpy.uint8)
    array.flags.writeable = False
    frame = VideoFrame.from_numpy_buffer(array, "gray")
    with pytest.raises(ValueError, match="not writable"):
        frame.planes[0].update(bytes(frame.planes[0].buffer_size))

    # The frame now has a copy of its own, which can be written.
    frame.make_writable()
    plane = frame.planes[0]
    plane.update(b"\x01" * plane.buffer_size)
    assert not array.any()
    assert frame.to_ndarray().all()


@pytest.mark.parametrize(
    "format, shape, dtype",
    [
        ("rgb24", (0, 0, 3), "uint8"),
        ("rgb24", (0, 8, 3), "uint8"),
        ("rgba", (4, 0, 4), "uint8"),
        ("gray", (0, 0), "uint8"),
        ("gray16le", (0, 0), "uint16"),
        ("gray16be", (0, 0), "uint16"),
        ("gbrp", (0, 0, 3), "uint8"),
        ("gbrap16le", (0, 4, 4), "uint16"),
        ("rgb48le", (0, 0, 3), "uint16"),
        ("yuv444p", (3, 0, 0), "uint8"),
        ("nv12", (0, 0), "uint8"),
    ],
)
def test_ndarray_zero_size(format: str, shape: tuple[int, ...], dtype: str) -> None:
    empty = numpy.empty(shape, dtype=dtype)
    frame = VideoFrame.from_ndarray(empty, format=format)
    assert frame.format.name == format
    array = frame.to_ndarray()
    assert array.dtype == empty.dtype
    assert array.shape == shape


def test_ndarray_pal8_zero_size() -> None:
    empty = numpy.empty((0, 0), dtype=numpy.uint8)
    palette = numpy.zeros((256, 4), dtype=numpy.uint8)
    frame = VideoFrame.from_ndarray((empty, palette), format="pal8")
    image, returned_palette = frame.to_ndarray()
    assert image.shape == (0, 0)
    assert returned_palette.shape == (256, 4)


def test_reformat_to_same_frame() -> None:
    frame = VideoFrame(32, 32, "yuv444p")
    with pytest.raises(ValueError, match="must not be the frame"):
        frame.reformat_to(frame, dst_colorspace=Colorspace.ITU709)


def test_frame_size_over_int_max() -> None:
    with pytest.raises(OverflowError):
        VideoFrame(2**31, 0)
    with pytest.raises(OverflowError):
        VideoFrame(0, 2**31)

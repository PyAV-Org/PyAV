from fractions import Fraction
from re import escape

import numpy as np
import pytest

from av import AudioFrame
from av.audio.plane import AudioPlane
from av.plane import Plane

from .common import assertNdarraysEqual


def test_null_constructor() -> None:
    frame = AudioFrame()
    assert frame.format.name == "s16"
    assert frame.layout.name == "stereo"
    assert len(frame.planes) == 0
    assert frame.samples == 0


@pytest.mark.parametrize(
    "format, layout, samples, align, sizes",
    [
        ("flt", "mono", 160, 1, [640]),
        ("flt", "stereo", 160, 1, [1280]),
        ("fltp", "stereo", 160, 1, [640, 640]),
        ("s16", "mono", 160, 1, [320]),
        ("s16", "mono", 159, 8, [320]),
        ("s16", "stereo", 160, 1, [640]),
        ("s16p", "stereo", 160, 1, [320, 320]),
    ],
)
def test_manual_constructor(
    format: str, layout: str, samples: int, align: int, sizes: list[int]
) -> None:
    frame = AudioFrame(format=format, layout=layout, samples=samples, align=align)
    assert frame.format.name == format
    assert frame.layout.name == layout
    assert [plane.buffer_size for plane in frame.planes] == sizes
    assert frame.samples == samples


def test_copy_props_from() -> None:
    source = AudioFrame(format="s16", layout="stereo", samples=1024)
    source.sample_rate = 48000
    source.pts = 2048
    source.time_base = Fraction(1, 48000)
    source.opaque = "tag"

    frame = AudioFrame(format="fltp", layout="mono", samples=256)
    frame.copy_props_from(source)
    assert frame.pts == 2048
    assert frame.time_base == Fraction(1, 48000)
    assert (frame.sample_rate, frame.opaque) == (48000, "tag")
    assert (frame.format.name, frame.layout.name, frame.samples) == (
        "fltp",
        "mono",
        256,
    )


# With 8 planes, extended_data points at the frame's data[8] array, which is not
# NULL-terminated: the next field is linesize[0]. With more, it is a separate
# heap array of exactly nb_channels pointers.
@pytest.mark.parametrize("layout, channels", [("7.1", 8), ("22.2", 24)])
def test_many_planes(layout: str, channels: int) -> None:
    frame = AudioFrame(format="fltp", layout=layout, samples=160)
    assert len(frame.planes) == channels

    array = np.arange(channels * 160, dtype="f4").reshape(channels, 160)
    frame = AudioFrame.from_ndarray(array, format="fltp", layout=layout)
    assertNdarraysEqual(frame.to_ndarray(), array)


@pytest.mark.parametrize("samples, align", [(160, 1), (159, 8)])
def test_basic_to_ndarray(samples: int, align: int) -> None:
    frame = AudioFrame(format="s16p", layout="stereo", samples=samples, align=align)
    array = frame.to_ndarray()
    assert array.dtype == "i2"
    assert array.shape == (2, samples)


def test_ndarray_copy() -> None:
    frame = AudioFrame("s16", "stereo", samples=16)
    frame.planes[0].update(bytes(frame.planes[0].buffer_size))

    # The default is an array of its own.
    frame.to_ndarray()[0, 0] = 1
    assert np.frombuffer(frame.planes[0], np.int16)[0] == 0

    # Packed audio is one plane, so it can be viewed.
    view = frame.to_ndarray(copy=False)
    assert view.shape == (1, 32)
    view[0, 0] = 2
    assert np.frombuffer(frame.planes[0], np.int16)[0] == 2

    assert AudioFrame("s16p", "mono", samples=16).to_ndarray(copy=False).shape == (
        1,
        16,
    )
    with pytest.raises(ValueError, match="2 planes"):
        AudioFrame("s16p", "stereo", samples=16).to_ndarray(copy=False)


@pytest.mark.parametrize(
    "format, dtype",
    [("dbl", "f8"), ("flt", "f4"), ("s16", "i2"), ("s32", "i4"), ("u8", "u1")],
)
@pytest.mark.parametrize(
    "planar, layout, size",
    [
        ("", "mono", (1, 160)),
        ("", "stereo", (1, 320)),
        ("p", "mono", (1, 160)),
        ("p", "stereo", (2, 160)),
    ],
)
def test_ndarray_round_trip(
    format: str, dtype: str, planar: str, layout: str, size: tuple[int, int]
) -> None:
    scale = 1 if dtype.startswith("f") else 256
    array = (np.random.random_sample(size) * scale).astype(dtype)
    frame = AudioFrame.from_ndarray(array, format=format + planar, layout=layout)
    assert frame.format.name == format + planar
    assert frame.layout.name == layout
    assert frame.samples == 160
    assertNdarraysEqual(frame.to_ndarray(), array)


def test_from_ndarray_value_error() -> None:
    # incorrect dtype
    array = np.zeros(shape=(1, 160), dtype="f2")
    with pytest.raises(
        ValueError, match="Expected numpy array with dtype `float32` but got `float16`"
    ) as cm:
        AudioFrame.from_ndarray(array, format="flt", layout="mono")

    # incorrect number of dimensions
    array2 = np.zeros(shape=(1, 160, 2), dtype="f4")
    with pytest.raises(
        ValueError, match="Expected numpy array with ndim `2` but got `3`"
    ) as cm:
        AudioFrame.from_ndarray(array2, format="flt", layout="mono")

    # incorrect shape
    array = np.zeros(shape=(2, 160), dtype="f4")
    with pytest.raises(
        ValueError,
        match=escape("Expected packed `array.shape[0]` to equal `1` but got `2`"),
    ) as cm:
        AudioFrame.from_ndarray(array, format="flt", layout="mono")


def test_plane_index_out_of_range() -> None:
    # Plane._buffer_ptr() indexes extended_data with this, so an unchecked
    # index reads outside the frame.
    for format, nb_planes in (("fltp", 2), ("s16", 1)):
        frame = AudioFrame(format=format, layout="stereo", samples=1024)
        assert len(frame.planes) == nb_planes
        for bad in (-1, nb_planes, 100000000):
            with pytest.raises(ValueError):
                AudioPlane(frame, bad)


def test_base_plane_index_out_of_range() -> None:
    frame = AudioFrame(format="s16", layout="stereo", samples=4)

    for index in (-1, 8, 2**31 - 1):
        with pytest.raises(ValueError, match="out of range"):
            Plane(frame, index)
    assert Plane(frame, 0).buffer_ptr == frame.planes[0].buffer_ptr

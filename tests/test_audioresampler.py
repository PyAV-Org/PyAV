from fractions import Fraction
from typing import Any

import pytest

import av
from av import AudioFrame, AudioResampler


def test_flush_immediately() -> None:
    """
    If we flush the resampler before passing any input, it returns
    a `None` frame without setting up the graph.
    """

    resampler = AudioResampler()

    # flush
    oframes = resampler.resample(None)
    assert len(oframes) == 0


# If we don't ask it to do anything, or the frames match, it won't.
@pytest.mark.parametrize("args", [(), ("s16", "stereo")])
def test_passthrough(args: Any) -> None:
    resampler = AudioResampler(*args)
    iframe = AudioFrame("s16", "stereo", 1024)
    for pts in (None, 1024):
        iframe.pts = pts
        oframes = resampler.resample(iframe)
        assert len(oframes) == 1
        assert iframe is oframes[0]

    assert resampler.resample(None) == []


def make_frame(
    layout: str = "stereo", rate: int = 48000, time_base: Fraction | None = None
) -> AudioFrame:
    frame = AudioFrame("s16", layout, 1024)
    frame.sample_rate = rate
    frame.time_base = time_base or Fraction(1, rate)
    frame.pts = 0
    return frame


# Each `steps` item is the pts of a frame to resample, or None to flush, and the
# (pts, samples) of the frames that come out.
@pytest.mark.parametrize(
    "args, iframe, steps",
    [
        # The last frame comes after a pts gap, which does not raise.
        (
            ("s16", "mono"),
            make_frame(),
            [
                (0, [(0, 1024)]),
                (1024, [(1024, 1024)]),
                (9999, [(9999, 1024)]),
                (None, []),
            ],
        ),
        (
            ("s16", "mono", 44100),
            make_frame(),
            [(0, [(0, 925)]), (1024, [(925, 941)]), (None, [(925 + 941, 15)])],
        ),
        (
            ("s16", "mono", 48000),
            make_frame(rate=44100),
            [(0, [(0, 1098)]), (1024, [(1098, 1114)]), (None, [(1098 + 1114, 18)])],
        ),
        (
            ("fltp", "mono", 8000, 1024),
            make_frame("mono", 8000, Fraction(1, 1000)),
            [(0, [(0, 1024)]), (8192, [(65536, 1024)]), (None, [])],
        ),
    ],
)
def test_pts(args: Any, iframe: AudioFrame, steps: Any) -> None:
    resampler = AudioResampler(*args)
    rate = args[2] if len(args) > 2 else iframe.sample_rate
    for pts, expected in steps:
        if pts is not None:
            iframe.pts = pts
        oframes = resampler.resample(None if pts is None else iframe)
        assert [(frame.pts, frame.samples) for frame in oframes] == expected
        for frame in oframes:
            assert frame.time_base == Fraction(1, rate)
            assert frame.sample_rate == rate


def test_pts_missing_time_base() -> None:
    resampler = AudioResampler("s16", "mono", 44100)
    iframe = AudioFrame("s16", "stereo", 1024)
    iframe.sample_rate = 48000
    iframe.pts = 0

    for frame, pts, samples in ((iframe, 0, 925), (None, 925, 16)):
        (oframe,) = resampler.resample(frame)
        assert (oframe.pts, oframe.samples) == (pts, samples)
        assert oframe.time_base == Fraction(1, 44100)
        assert oframe.sample_rate == 44100


def test_swr_options() -> None:
    """
    libswresample options are passed through to the underlying aresample filter.
    """
    resampler = AudioResampler(
        "fltp",
        "mono",
        16000,
        options={"filter_size": "32", "phase_shift": "12", "cutoff": "0.95"},
    )
    assert resampler.options == {
        "filter_size": "32",
        "phase_shift": "12",
        "cutoff": "0.95",
    }

    (oframe,) = resampler.resample(make_frame())
    assert oframe.sample_rate == 16000
    assert oframe.format.name == "fltp"
    assert oframe.layout.name == "mono"


def test_swr_options_invalid() -> None:
    """
    An unknown option is reported rather than silently ignored.
    """
    resampler = AudioResampler("s16", "mono", 44100, options={"not_a_real_option": "1"})

    with pytest.raises(ValueError, match="unused config: not_a_real_option"):
        resampler.resample(make_frame())


def test_mismatched_input() -> None:
    """
    Consecutive frames must have the same layout, sample format and sample rate.
    """
    resampler = AudioResampler("s16", "mono", 44100)

    # resample one frame
    iframe = AudioFrame("s16", "stereo", 1024)
    iframe.sample_rate = 48000
    resampler.resample(iframe)

    # resample another frame with a sample format
    iframe = AudioFrame("s16", "mono", 1024)
    iframe.sample_rate = 48000
    with pytest.raises(
        ValueError, match="Frame does not match AudioResampler setup."
    ) as cm:
        resampler.resample(iframe)


def test_mismatched_input_passthrough() -> None:
    """
    A resampler that passes frames through still rejects one it would have
    to convert.
    """
    resampler = AudioResampler("s16", "stereo", 44100)

    iframe = AudioFrame("s16", "stereo", 1024)
    iframe.sample_rate = 44100
    assert resampler.resample(iframe) == [iframe]

    iframe = AudioFrame("fltp", "mono", 1024)
    iframe.sample_rate = 48000
    with pytest.raises(ValueError, match="Frame does not match AudioResampler setup."):
        resampler.resample(iframe)

    assert resampler.resample(None) == []


def test_retry_after_failed_setup() -> None:
    """
    A first frame the graph cannot be built for leaves the resampler usable.
    """
    resampler = AudioResampler("s16", "mono", 44100)

    # No sample rate.
    iframe = AudioFrame("s16", "stereo", 1024)
    with pytest.raises(av.FFmpegError):
        resampler.resample(iframe)

    iframe.sample_rate = 48000
    oframes = resampler.resample(iframe) + resampler.resample(None)
    assert oframes
    assert all(
        (f.format.name, f.layout.name, f.sample_rate) == ("s16", "mono", 44100)
        for f in oframes
    )

import re
import warnings
from fractions import Fraction
from pathlib import Path
from typing import TYPE_CHECKING, Any

import pytest

import av
from av.dictionary import Dictionary

from .common import fate_suite

if TYPE_CHECKING:
    from av.dictionary import OptionValue


def test_values_are_converted() -> None:
    values: "dict[str, OptionValue]" = {
        "i": 1,
        "t": True,
        "f": False,
        "x": 0.5,
        "q": Fraction(1, 25),
        "s": "s",
    }
    d = Dictionary(values)
    assert dict(d) == {"i": "1", "t": "1", "f": "0", "x": "0.5", "q": "1/25", "s": "s"}
    d["r"] = av.AVRational(2, 3)
    assert d["r"] == "2/3"

    with pytest.raises(TypeError, match="not list"):
        d["l"] = [1]  # type: ignore[assignment]


def _encode(
    path: Path,
    open_kwargs: dict[str, Any] | None = None,
    stream_options: "dict[str, OptionValue] | None" = None,
) -> None:
    with av.open(path, "w", **(open_kwargs or {})) as output:
        stream = output.add_stream("mpeg4", rate=24, options=stream_options)
        stream.cctx.width = stream.cctx.height = 64
        stream.cctx.pix_fmt = "yuv420p"
        output.mux(stream.encode(av.VideoFrame(64, 64, "yuv420p")))
        output.mux(stream.encode())


def test_used_options_do_not_warn(tmp_path: Path) -> None:
    with warnings.catch_warnings():
        warnings.simplefilter("error", av.UnusedOptionWarning)
        _encode(
            tmp_path / "out.mp4",
            open_kwargs={
                "options": {"g": 12},
                "container_options": {"movflags": "faststart"},
            },
            stream_options={"qmax": 10},
        )
        av.open(
            fate_suite("h264/interlaced_crop.mp4"),
            container_options={"probesize": 10**6},
        ).close()


def test_unused_encoder_option(tmp_path: Path) -> None:
    with pytest.warns(av.UnusedOptionWarning, match=r"mpeg4 encoder .*'qscalee'"):
        _encode(tmp_path / "out.mp4", stream_options={"qscalee": 3, "qmax": 10})


def test_unused_muxer_option(tmp_path: Path) -> None:
    with pytest.warns(av.UnusedOptionWarning, match=r"muxer .*'movflagz'"):
        _encode(
            tmp_path / "out.mp4", open_kwargs={"container_options": {"movflagz": "x"}}
        )


def test_unused_shared_option(tmp_path: Path) -> None:
    # `options` go to every encoder and the muxer, so only one none of them use
    # is reported, and the encoder does not report it on its own.
    with pytest.warns(av.UnusedOptionWarning) as record:
        _encode(tmp_path / "out.mp4", open_kwargs={"options": {"bogus": 1, "g": 12}})
    assert [str(w.message) for w in record] == [
        "No encoder or the muxer did not use these options: {'bogus': '1'}"
    ]


def test_unused_demuxer_option() -> None:
    with pytest.warns(av.UnusedOptionWarning, match=r"demuxer .*'probesizee'"):
        av.open(
            fate_suite("h264/interlaced_crop.mp4"), container_options={"probesizee": 1}
        ).close()


def test_unused_decoder_option() -> None:
    with av.open(fate_suite("h264/interlaced_crop.mp4")) as container:
        container.streams.video[0].codec_context.options["skip_framee"] = "nokey"
        with pytest.warns(av.UnusedOptionWarning, match=r"h264 decoder .*skip_framee"):
            next(container.decode(video=0))


@pytest.mark.parametrize(
    "key, hint",
    [
        ("qscale", "'qscale' is an ffmpeg command-line flag: for a fixed quantizer"),
        ("q:v", "'q:v' is an ffmpeg command-line flag: for a fixed quantizer"),
        ("b:v", "drop it and use 'b'"),
        ("vf", "av.filter.Graph"),
    ],
)
def test_unused_option_hint(tmp_path: Path, key: str, hint: str) -> None:
    with pytest.warns(av.UnusedOptionWarning, match=re.escape(hint)):
        _encode(tmp_path / "out.mp4", stream_options={key: "1"})

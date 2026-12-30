import pytest

from av import Codec, ContainerFormat, formats_available, open

from .common import fate_suite


@pytest.mark.parametrize(
    "name, long_name, extension, subtitle_codec, codec",
    [
        ("matroska", "Matroska", "mkv", "ass", "ass"),
        ("mov", "QuickTime / MOV", "mov", "none", "h264"),
    ],
)
def test_format(
    name: str, long_name: str, extension: str, subtitle_codec: str, codec: str
) -> None:
    with open(f"test.{extension}", "w") as container:
        assert container.default_video_codec != "none"
        assert container.default_audio_codec != "none"
        assert container.default_subtitle_codec == subtitle_codec
        assert codec in container.supported_codecs

    fmt = ContainerFormat(name)
    assert fmt.is_input and fmt.is_output
    assert fmt.name == name
    assert fmt.long_name == long_name
    assert extension in fmt.extensions
    assert not fmt.no_file


def test_gif() -> None:
    with open("test.gif", "w") as container:
        assert container.default_video_codec == "gif"
        assert container.default_audio_codec == "none"
        assert container.default_subtitle_codec == "none"
        assert "gif" in container.supported_codecs


def test_stream_segment() -> None:
    # This format goes by two names, check both.
    for name in ("stream_segment", "ssegment"):
        fmt = ContainerFormat(name)
        assert not fmt.is_input and fmt.is_output
        assert fmt.name == name
        assert fmt.long_name == "streaming segment muxer"
        assert fmt.extensions == set()
        assert fmt.no_file


def test_video_codec_id() -> None:
    # Regression test for https://github.com/PyAV-Org/PyAV/issues/2243
    # video_codec_id allows overriding the codec used when opening a container.
    AV_CODEC_ID_NONE = 0
    AV_CODEC_ID_H264 = Codec("h264").id

    with open(fate_suite("h264/interlaced_crop.mp4")) as container:
        assert container.video_codec_id == AV_CODEC_ID_NONE
        container.video_codec_id = AV_CODEC_ID_H264
        assert container.video_codec_id == AV_CODEC_ID_H264

    with open("test.mkv", "w") as container:
        assert container.video_codec_id == AV_CODEC_ID_NONE
        container.video_codec_id = AV_CODEC_ID_H264
        assert container.video_codec_id == AV_CODEC_ID_H264


def test_formats_available() -> None:
    assert formats_available

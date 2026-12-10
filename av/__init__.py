# The compiled modules of this package are linked into one binary, av._bundle,
# rather than one shared library each. This finder hands them out under their
# own names, so it has to be installed before any of them is imported.
import importlib.abc as _abc
import importlib.machinery as _machinery
import sys as _sys
from collections.abc import Sequence as _Sequence
from types import ModuleType as _ModuleType

from av import _bundle


class _BundleFinder(_abc.MetaPathFinder, _abc.Loader):
    _names = frozenset(_bundle.names())

    def find_spec(
        self,
        fullname: str,
        path: _Sequence[str] | None = None,
        target: _ModuleType | None = None,
    ) -> _machinery.ModuleSpec | None:
        if fullname not in self._names:
            return None
        spec = _machinery.ModuleSpec(fullname, self, origin=_bundle.__file__)
        spec.has_location = True
        return spec

    def create_module(self, spec: _machinery.ModuleSpec) -> _ModuleType:
        return _bundle.create(spec)

    def exec_module(self, module: _ModuleType) -> None:
        _bundle.exec(module)


_sys.meta_path.insert(0, _BundleFinder())

# MUST import the core before anything else in order to initialize the underlying
# library that is being wrapped.
from av._core import time_base, library_versions, ffmpeg_version_info

# Capture logging (by importing it).
from av import logging

# For convenience, import all common attributes.
from av.about import __version__
from av.audio.codeccontext import AudioCodecContext
from av.audio.fifo import AudioFifo
from av.audio.format import AudioFormat
from av.audio.frame import AudioFrame
from av.audio.layout import AudioLayout
from av.audio.resampler import AudioResampler
from av.audio.stream import AudioStream
from av.bitstream import BitStreamFilterContext, bitstream_filters_available
from av.codec.codec import Codec, codecs_available
from av.codec.context import CodecContext
from av.container import open
from av.device import DeviceInfo, enumerate_input_devices, enumerate_output_devices
from av.format import ContainerFormat, formats_available
from av.packet import Packet
from av.rational import AVRational
from av.error import *  # noqa: F403; This is limited to exception types.
from av.video.codeccontext import VideoCodecContext
from av.video.format import VideoFormat
from av.video.frame import VideoFrame
from av.video.stream import VideoStream

__all__ = (
    "__version__",
    "time_base",
    "ffmpeg_version_info",
    "library_versions",
    "AVRational",
    "AudioCodecContext",
    "AudioFifo",
    "AudioFormat",
    "AudioFrame",
    "AudioLayout",
    "AudioResampler",
    "AudioStream",
    "BitStreamFilterContext",
    "bitstream_filters_available",
    "Codec",
    "codecs_available",
    "CodecContext",
    "open",
    "DeviceInfo",
    "enumerate_input_devices",
    "enumerate_output_devices",
    "ContainerFormat",
    "formats_available",
    "Packet",
    "VideoCodecContext",
    "VideoFormat",
    "VideoFrame",
    "VideoStream",
)


def get_include() -> str:
    """
    Returns the path to the `include` folder to be used when building extensions to av.
    """
    import os

    # Installed package
    include_path = os.path.join(os.path.dirname(__file__), "include")
    if os.path.exists(include_path):
        return include_path
    # Running from source directory
    return os.path.join(os.path.dirname(__file__), os.pardir, "include")

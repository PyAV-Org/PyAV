from av/audio/resampler import AudioResampler
from av/codec/context import CodecContext, assertNotOpen
import libav as lib
from av/audio/format import AudioFormat, get_audio_format
from av/audio/frame import AudioFrame, alloc_audio_frame
from av/audio/layout import AudioLayout, get_audio_layout
from av/error import err_check
from av/frame import Frame
from av/packet import Packet
export AudioResampler, CodecContext

type AudioCodecContext* {.final.} = ref object of CodecContext
  resampler: OrNone[AudioResampler]
  lastLayout: OrNone[AudioLayout]   # shared by decoded frames while it stays the same
  lastFormat: OrNone[AudioFormat]

method prepareFramesForEncode(self: AudioCodecContext, input_frame: OrNone[Frame]): PyListOf[OrNone[Frame]] =
  if input_frame != nil and not (input_frame of AudioFrame):
    raise TypeError("an audio codec context encodes only an AudioFrame")
  let frame = cast[AudioFrame](input_frame)
  let allowVarFrameSize: bool = (self.raw.codec.capabilities and lib.AV_CODEC_CAP_VARIABLE_FRAME_SIZE) != 0
  # Note that the resampler will simply return an input frame if there is
  # no resampling to be done. The control flow was just a little easier this way.
  if self.resampler == nil:
    self.resampler = AudioResampler(format = self.format, layout = self.layout, rate = self.raw.sample_rate, frame_size = (if allowVarFrameSize: nil else: self.raw.frame_size), threads = self.raw.thread_count)
  result = self.resampler.resample(frame)
  if input_frame == nil:
    result.append(nil)  # drain if input frame is None

method allocNextFrame(self: AudioCodecContext): Frame =
  alloc_audio_frame()

method setupDecodedFrame(self: AudioCodecContext, frame: Frame, packet: Packet) =
  CodecContext.setupDecodedFrame(self, frame, packet)
  let aframe = cast[AudioFrame](frame)
  if self.lastLayout == nil or lib.av_channel_layout_compare(addr self.lastLayout.layout, addr frame.raw.ch_layout) != 0:
    self.lastLayout = get_audio_layout(frame.raw.ch_layout)
  if self.lastFormat == nil or cint(self.lastFormat.sample_fmt) != frame.raw.format:
    self.lastFormat = get_audio_format(cast[lib.AVSampleFormat](frame.raw.format))
  aframe.layout = self.lastLayout
  aframe.format = self.lastFormat

proc frame_size(self: AudioCodecContext): cint {.def, property.} =
  ## Number of samples per channel in an audio frame.
  self.raw.frame_size

proc sample_rate(self: AudioCodecContext): cint {.def, property.} =
  ## Sample rate of the audio data, in samples per second.
  self.raw.sample_rate

proc `sample_rate=`(self: AudioCodecContext, value: cint) {.def.} =
  self.assertNotOpen("sample_rate")
  self.raw.sample_rate = value

proc rate(self: AudioCodecContext): cint {.def, property.} =
  ## Another name for :attr:`sample_rate`.
  self.sample_rate

proc `rate=`(self: AudioCodecContext, value: PyObject) {.def.} =
  self.sample_rate = value

proc channels(self: AudioCodecContext): cint {.def, property.} =
  ## Number of audio channels, taken from :attr:`layout`.
  self.layout.nb_channels

proc layout(self: AudioCodecContext): AudioLayout {.def, property.} =
  ## The audio channel layout.
  get_audio_layout(self.raw.ch_layout)

proc `layout=`(self: AudioCodecContext, value: PyObject) {.def.} =
  self.assertNotOpen("layout")
  var layout: AudioLayout = AudioLayout(value)
  err_check(lib.av_channel_layout_copy(addr self.raw.ch_layout, addr layout.layout))

proc format(self: AudioCodecContext): AudioFormat {.def, property.} =
  ## The audio sample format.
  get_audio_format(self.raw.sample_fmt)

proc `format=`(self: AudioCodecContext, value: PyObject) {.def.} =
  self.assertNotOpen("format")
  self.raw.sample_fmt = AudioFormat(value).sample_fmt

proc block_align(self: AudioCodecContext): cint {.def, property.} =
  ## Number of bytes per coded audio frame, for formats with a fixed one.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.block_align`.
  self.raw.block_align

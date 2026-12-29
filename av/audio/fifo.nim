import libav as lib
from av/audio/frame import AudioFrame, setup
from av/frame import copyInternalAttributes
from av/error import err_check
export AudioFrame

type AudioFifo* {.final.} = ref object of RootObj
  ## A simple audio sample FIFO (First In First Out) buffer.
  raw {.exportc: "ptr".}: ptr lib.AVAudioFifo
  `template`: OrNone[AudioFrame]
  samples_written* {.readonly.}: uint64
  samples_read* {.readonly.}: uint64
  pts_per_sample* {.readonly.}: cdouble

proc `=repr`(self: AudioFifo): PyStr =
  try:
    result = &"<av.{self.className} {self.samples} samples of {self.sample_rate}hz {self.layout} {self.format} at 0x{builtins.id(self):x}>"
  except AttributeError:
    result = &"<av.{self.className} uninitialized, use fifo.write(frame), at 0x{builtins.id(self):x}>"

proc `=destroy`(self: AudioFifo) =
  lib.av_audio_fifo_free(self.raw)

proc ptsOf(self: AudioFifo, samples: uint64): int64 {.raises: [].} =
  let sampleTime = lib.AVRational(num: 1, den: self.`template`.raw.sample_rate)
  lib.av_rescale_q_rnd(int64(samples), sampleTime, self.`template`.raw.time_base, lib.AV_ROUND_DOWN)

method write(self: AudioFifo, frame: OrNone[AudioFrame]) {.cpdef.} =
  ## write(frame)
  ##
  ## Push a frame of samples into the queue.
  ##
  ## :param AudioFrame frame: The frame of samples to push.
  ##
  ## The FIFO will remember the attributes from the first frame, and use those
  ## to populate all output frames.
  ##
  ## If there is a :attr:`~.Frame.pts` and :attr:`~.Frame.time_base` and
  ## :attr:`~.AudioFrame.sample_rate`, then the FIFO will assert that the incoming
  ## timestamps are continuous.
  if frame == nil:
    raise TypeError("AudioFifo must be given an AudioFrame.")

  if frame.raw.nb_samples == 0:
    return
  if self.raw == nil:
    # Hold onto a copy of the attributes of the first frame to populate
    # output frames with.
    self.`template` = AudioFrame(raw: lib.av_frame_alloc())
    self.`template`.copyInternalAttributes(frame)
    self.`template`.initUserAttributes()
    # Figure out our "time_base".
    if frame.raw.time_base.num == 0 or frame.raw.sample_rate == 0:
      self.pts_per_sample = 0
    else:
      self.pts_per_sample = frame.raw.time_base.den / PyFloat(frame.raw.time_base.num)
      self.pts_per_sample /= cdouble(frame.raw.sample_rate)
    self.raw = lib.av_audio_fifo_alloc(cast[lib.AVSampleFormat](frame.raw.format), frame.layout.nb_channels, frame.raw.nb_samples * 2)
    # Just a default number of samples; it will adjust.
    if self.raw == nil:
      raise RuntimeError("Could not allocate AVAudioFifo.")

  # Make sure nothing changed.
  elif frame.raw.format != self.`template`.raw.format or frame.raw.sample_rate != self.`template`.raw.sample_rate or lib.av_channel_layout_compare(addr frame.raw.ch_layout, addr self.`template`.raw.ch_layout) != 0 or frame.raw.time_base.num != 0 and self.`template`.raw.time_base.num != 0 and (frame.raw.time_base.num != self.`template`.raw.time_base.num or frame.raw.time_base.den != self.`template`.raw.time_base.den):
    raise ValueError("Frame does not match AudioFifo parameters.")

  # Assert that the PTS are what we expect.
  var expectedPts: int64
  if self.pts_per_sample != 0.0 and frame.raw.pts != lib.AV_NOPTS_VALUE:
    expectedPts = self.ptsOf(self.samples_written)
    if frame.raw.pts != expectedPts:
      raise ValueError(&"Frame.pts ({frame.raw.pts}) != expected ({expectedPts}); fix or set to None.")

  err_check(lib.av_audio_fifo_write(self.raw, cast[ptr pointer](frame.raw.extended_data), frame.raw.nb_samples))
  self.samples_written += uint64(frame.raw.nb_samples)

method read(self: AudioFifo, samples: cint = 0, partial: bool = false): OrNone[AudioFrame] {.cpdef.} =
  ## read(samples=0, partial=False)
  ##
  ## Read samples from the queue.
  ##
  ## :param int samples: The number of samples to pull; 0 gets all.
  ## :param bool partial: Allow returning less than requested.
  ## :returns: New :class:`AudioFrame` or ``None`` (if empty).
  ##
  ## If the incoming frames had valid a :attr:`~.Frame.time_base`,
  ## :attr:`~.AudioFrame.sample_rate` and :attr:`~.Frame.pts`, the returned frames
  ## will have accurate timing.
  var samples = samples
  if self.raw == nil:
    return
  let bufferedSamples = lib.av_audio_fifo_size(self.raw)
  if bufferedSamples < 1:
    return
  samples = pyOr(samples, bufferedSamples)
  if bufferedSamples < samples:
    if partial:
      samples = bufferedSamples
    else:
      return
  result = AudioFrame(raw: lib.av_frame_alloc())
  result.copyInternalAttributes(self.`template`)
  result.setup(cast[lib.AVSampleFormat](self.`template`.raw.format), self.`template`.raw.ch_layout, cuint(samples), 1)
  # Align?
  err_check(lib.av_audio_fifo_read(self.raw, cast[ptr pointer](result.raw.extended_data), samples))
  # These came with the first frame's properties, and describe only it.
  result.raw.pkt_dts = lib.AV_NOPTS_VALUE
  lib.av_buffer_unref(addr result.raw.opaque_ref)
  if self.pts_per_sample == 0.0:
    result.raw.pts = lib.AV_NOPTS_VALUE
    result.raw.duration = 0
  else:
    result.raw.pts = self.ptsOf(self.samples_read)
    result.raw.duration = self.ptsOf(self.samples_read + uint64(samples)) - result.raw.pts
  self.samples_read += uint64(samples)

method read_many(self: AudioFifo, samples: cint, partial: bool = false): PyListOf[AudioFrame] {.cpdef.} =
  ## read_many(samples, partial=False)
  ##
  ## Read as many frames as we can.
  ##
  ## :param int samples: How large for the frames to be.
  ## :param bool partial: If we should return a partial frame.
  ## :returns: A ``list`` of :class:`AudioFrame`.
  var frame: AudioFrame
  while true:
    frame = self.read(samples, partial = partial)
    if frame != nil:
      result.append(frame)
    else:
      break

proc format(self: AudioFifo): PyObject {.def, property.} =
  ## The :class:`.AudioFormat` of this FIFO.
  if self.raw == nil:
    raise AttributeError(&"'{self.classModule}.{self.className}' object has no attribute 'format'")

  self.`template`.format

proc layout(self: AudioFifo): PyObject {.def, property.} =
  ## The :class:`.AudioLayout` of this FIFO.
  if self.raw == nil:
    raise AttributeError(&"'{self.classModule}.{self.className}' object has no attribute 'layout'")

  self.`template`.layout

proc sample_rate(self: AudioFifo): cint {.def, property.} =
  if self.raw == nil:
    raise AttributeError(&"'{self.classModule}.{self.className}' object has no attribute 'sample_rate'")

  self.`template`.sample_rate

proc samples(self: AudioFifo): cint {.def, property.} =
  ## Number of audio samples (per channel) in the buffer.
  if self.raw != nil: lib.av_audio_fifo_size(self.raw) else: 0

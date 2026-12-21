import libav as lib

var container_format_postfix: PyStr = (if cpuEndian == littleEndian: "le" else: "be")
proc get_audio_format*(c_format: lib.AVSampleFormat): OrNone[AudioFormat] =
  ## Get an AudioFormat without going through a string.
  if c_format < 0:
    return nil
  result = new(AudioFormat)
  result.sample_fmt = c_format

type AudioFormat* {.final.} = ref object of RootObj
  ## Descriptor of audio formats.
  sample_fmt*: lib.AVSampleFormat

proc toSampleFmt*(name: PyObject): lib.AVSampleFormat =
  ## The sample format `name` (a str or an AudioFormat) names, without
  ## making an AudioFormat.
  if name of AudioFormat:
    result = cast[AudioFormat](name).sample_fmt
  else:
    result = lib.av_get_sample_fmt(name)
  if result < 0:
    raise ValueError(&"Not a sample format: {name!r}")

proc `=cinit`(self: AudioFormat, name: PyObject) =
  self.sample_fmt = toSampleFmt(name)

proc `=repr`(self: AudioFormat): PyStr =
  &"<av.AudioFormat {self.name}>"

proc name(self: AudioFormat): PyStr {.def, property.} =
  ## Canonical name of the sample format.
  ##
  ## >>> AudioFormat('s16p').name
  ## 's16p'
  lib.av_get_sample_fmt_name(self.sample_fmt)

proc bytes(self: AudioFormat): cint {.def, property.} =
  ## Number of bytes per sample.
  ##
  ## >>> AudioFormat('s16p').bytes
  ## 2
  lib.av_get_bytes_per_sample(self.sample_fmt)

proc bits(self: AudioFormat): cint {.def, property.} =
  ## Number of bits per sample.
  ##
  ## >>> AudioFormat('s16p').bits
  ## 16
  lib.av_get_bytes_per_sample(self.sample_fmt) shl 3

proc is_planar(self: AudioFormat): PyBool {.def, property.} =
  ## Is this a planar format?
  ##
  ## Strictly opposite of :attr:`is_packed`.
  PyBool(lib.av_sample_fmt_is_planar(self.sample_fmt))

proc is_packed(self: AudioFormat): bool {.def, property.} =
  ## Is this a packed format?
  ##
  ## Strictly opposite of :attr:`is_planar`.
  lib.av_sample_fmt_is_planar(self.sample_fmt) == 0

proc planar(self: AudioFormat): AudioFormat {.def, property.} =
  ## The planar variant of this format.
  ##
  ## Is itself when planar:
  ##
  ## >>> fmt = AudioFormat('s16p')
  ## >>> fmt.planar is fmt
  ## True
  if self.is_planar: self
  else: get_audio_format(lib.av_get_planar_sample_fmt(self.sample_fmt))

proc packed(self: AudioFormat): AudioFormat {.def, property.} =
  ## The packed variant of this format.
  ##
  ## Is itself when packed:
  ##
  ## >>> fmt = AudioFormat('s16')
  ## >>> fmt.packed is fmt
  ## True
  if self.is_packed: self
  else: get_audio_format(lib.av_get_packed_sample_fmt(self.sample_fmt))

proc container_name(self: AudioFormat): PyStr {.def, property.} =
  ## The name of a :class:`ContainerFormat` which directly accepts this data.
  ##
  ## :raises ValueError: when planar, since there are no such containers.
  if self.is_planar:
    raise ValueError("no planar container formats")

  if self.sample_fmt == lib.AV_SAMPLE_FMT_U8:
    return "u8"
  elif self.sample_fmt == lib.AV_SAMPLE_FMT_S16:
    return "s16" & container_format_postfix
  elif self.sample_fmt == lib.AV_SAMPLE_FMT_S32:
    return "s32" & container_format_postfix
  elif self.sample_fmt == lib.AV_SAMPLE_FMT_FLT:
    return "f32" & container_format_postfix
  elif self.sample_fmt == lib.AV_SAMPLE_FMT_DBL:
    return "f64" & container_format_postfix
  raise ValueError("unknown layout")

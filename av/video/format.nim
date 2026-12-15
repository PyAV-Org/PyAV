import libav as lib

var cinitBypassSentinel: PyObject = PyObject()
proc get_video_format*(c_format: lib.AVPixelFormat, width, height: cint): OrNone[VideoFormat] =
  if c_format == lib.AV_PIX_FMT_NONE:
    return nil
  result = VideoFormat.`=new`(VideoFormat, cinitBypassSentinel)
  result.setup(c_format, cuint(width), cuint(height))

proc get_pix_fmt*(name: ptr Const[cchar]): lib.AVPixelFormat {.exceptval: lib.AV_PIX_FMT_NONE.} =
  ## Wrapper for lib.av_get_pix_fmt with error checking.
  result = lib.av_get_pix_fmt(name)
  if result == lib.AV_PIX_FMT_NONE:
    raise ValueError(&"not a pixel format: {name!r}")

type VideoFormat* {.final.} = ref object of RootObj
  ## >>> format = VideoFormat('rgb24')
  ## >>> format.name
  ## 'rgb24'
  pix_fmt*: lib.AVPixelFormat
  raw* {.exportc: "ptr".}: ptr Const[lib.AVPixFmtDescriptor]
  width* {.readonly.}: cuint
  height* {.readonly.}: cuint

proc `=cinit`(self: VideoFormat, name: PyObject, width, height: PyObject = 0) =
  if name is cinitBypassSentinel:
    return
  if name of VideoFormat:
    let other = cast[VideoFormat](name)
    self.setup(other.pix_fmt, pyOr(width, other.width), pyOr(height, other.height))
    return
  self.setup(get_pix_fmt(name), width, height)

proc setup(self: VideoFormat, pix_fmt: lib.AVPixelFormat, width, height: cuint) {.raises: [].} =
  self.pix_fmt = pix_fmt
  self.raw = lib.av_pix_fmt_desc_get(pix_fmt)
  self.width = width
  self.height = height

proc `=repr`(self: VideoFormat): PyStr =
  if self.width != 0 or self.height != 0:
    &"<av.{self.className} {self.name}, {self.width}x{self.height}>"
  else:
    &"<av.{self.className} {self.name}>"

proc `=int`(self: VideoFormat): PyInt {.def.} =
  PyInt(self.pix_fmt)

proc name(self: VideoFormat): PyStr {.def, property.} =
  ## Canonical name of the pixel format.
  cast[PyStr](self.raw.name)

proc components(self: VideoFormat): PyTuple {.def, property.} =
  ## A ``tuple`` of :class:`VideoFormatComponent`, one for each color or
  ## alpha component of this pixel format.
  var comps = PyList()
  for i in 0 ..< self.raw.nb_components:
    comps.add VideoFormatComponent(self, i)
  PyTuple(comps)

proc bits_per_pixel(self: VideoFormat): cint {.def, property.} =
  ## Number of bits actually used to store a pixel, not counting padding.
  lib.av_get_bits_per_pixel(self.raw)

proc padded_bits_per_pixel(self: VideoFormat): cint {.def, property.} =
  ## Number of bits used to store a pixel, including any padding.
  lib.av_get_padded_bits_per_pixel(self.raw)

proc is_big_endian(self: VideoFormat): PyBool {.def, property.} =
  ## Pixel format is big-endian.
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_BE)

proc has_palette(self: VideoFormat): PyBool {.def, property.} =
  ## Pixel format has a palette in data[1], values are indexes in this palette.
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_PAL)

proc is_bit_stream(self: VideoFormat): PyBool {.def, property.} =
  ## All values of a component are bit-wise packed end to end.
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_BITSTREAM)

proc is_planar(self: VideoFormat): PyBool {.def, property.} =
  ## At least one pixel component is not in the first data plane.
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_PLANAR)

proc is_rgb(self: VideoFormat): PyBool {.def, property.} =
  ## The pixel format contains RGB-like data (as opposed to YUV/grayscale).
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_RGB)

proc is_bayer(self: VideoFormat): PyBool {.def, property.} =
  ## The pixel format contains Bayer data.
  PyBool(self.raw.flags and lib.AV_PIX_FMT_FLAG_BAYER)

method chroma_width(self: VideoFormat, luma_width: cint = 0): cint {.cpdef.} =
  ## chroma_width(luma_width=0)
  ##
  ## Width of a chroma plane relative to a luma plane.
  ##
  ## :param int luma_width: Width of the luma plane; defaults to ``self.width``.
  var luma_width = pyOr(luma_width, cint(self.width))
  if luma_width: -(-luma_width shr self.raw.log2_chroma_w) else: 0

method chroma_height(self: VideoFormat, luma_height: cint = 0): cint {.cpdef.} =
  ## chroma_height(luma_height=0)
  ##
  ## Height of a chroma plane relative to a luma plane.
  ##
  ## :param int luma_height: Height of the luma plane; defaults to ``self.height``.
  var luma_height = pyOr(luma_height, cint(self.height))
  if luma_height: -(-luma_height shr self.raw.log2_chroma_h) else: 0

proc isChromaComponent(self: VideoFormat, index: cuint): bool {.raises: [].} =
  (index == 1 or index == 2) and (self.raw.log2_chroma_w != 0 or self.raw.log2_chroma_h != 0)

proc componentWidth*(self: VideoFormat, index: cuint): cint =
  ## The width of the plane holding component `index`.
  if self.isChromaComponent(index): self.chroma_width() else: cint(self.width)

proc componentHeight*(self: VideoFormat, index: cuint): cint =
  ## The height of the plane holding component `index`.
  if self.isChromaComponent(index): self.chroma_height() else: cint(self.height)

type VideoFormatComponent* {.final.} = ref object of RootObj
  format: VideoFormat
  index* {.readonly.}: cuint
  raw {.exportc: "ptr".}: ptr Const[lib.AVComponentDescriptor]

proc `=cinit`(self: VideoFormatComponent, format: VideoFormat, index: cuint) =
  if index >= format.raw.nb_components:
    raise ValueError(&"component index {index} out of range for {format!r}, which has {format.raw.nb_components}")

  self.format = format
  self.index = index
  self.raw = addr format.raw.comp[index]

proc plane(self: VideoFormatComponent): cint {.def, property.} =
  ## The index of the plane which contains this component.
  self.raw.plane

proc bits(self: VideoFormatComponent): cint {.def, property.} =
  ## Number of bits in the component.
  self.raw.depth

proc is_alpha(self: VideoFormatComponent): bool {.def, property.} =
  ## Is this component an alpha channel?
  self.index == 1 and self.format.raw.nb_components == 2 or self.index == 3 and self.format.raw.nb_components == 4

proc is_luma(self: VideoFormatComponent): bool {.def, property.} =
  ## Is this component a luma channel?
  self.index == 0 and (self.format.raw.nb_components == 1 or self.format.raw.nb_components == 2 or not self.format.is_rgb)

proc is_chroma(self: VideoFormatComponent): bool {.def, property.} =
  ## Is this component a chroma channel?
  self.format.isChromaComponent(self.index)

proc width(self: VideoFormatComponent): cint {.def, property.} =
  ## The width of this component's plane.
  ##
  ## Requires the parent :class:`VideoFormat` to have a width.
  self.format.componentWidth(self.index)

proc height(self: VideoFormatComponent): cint {.def, property.} =
  ## The height of this component's plane.
  ##
  ## Requires the parent :class:`VideoFormat` to have a height.
  self.format.componentHeight(self.index)

let names = PySet()
var desc: ptr Const[lib.AVPixFmtDescriptor] = nil
while true:
  desc = lib.av_pix_fmt_desc_next(desc)
  if desc == nil:
    break
  names.add(desc.name)

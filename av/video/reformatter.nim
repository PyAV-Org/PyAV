import libav as lib
from av/video/frame import VideoFrame, needsPadding, paddedCopy, setup
from av/frame import copyInternalAttributes
from py/`enum` import IntEnum, IntFlag
from av/error import err_check
from av/video/format import VideoFormat, get_pix_fmt
export VideoFrame

{.push header: "libswscale/swscale.h", importc, nogil.}

type SwsContext* {.importc: "struct SwsContext".} = object
  flags*: cuint
  threads*: cint

var SWS_FAST_BILINEAR*: cint
var SWS_BILINEAR*: cint
var SWS_BICUBIC*: cint
var SWS_X*: cint
var SWS_POINT*: cint
var SWS_AREA*: cint
var SWS_BICUBLIN*: cint
var SWS_GAUSS*: cint
var SWS_SINC*: cint
var SWS_LANCZOS*: cint
var SWS_SPLINE*: cint
var SWS_STRICT*: cint
var SWS_PRINT_INFO*: cint
var SWS_FULL_CHR_H_INT*: cint
var SWS_FULL_CHR_H_INP*: cint
var SWS_DIRECT_BGR*: cint
var SWS_ACCURATE_RND*: cint
var SWS_BITEXACT*: cint
var SWS_UNSTABLE*: cint
var SWS_ERROR_DIFFUSION*: cint
var SWS_CS_ITU709*: cint
var SWS_CS_FCC*: cint
var SWS_CS_ITU601*: cint
var SWS_CS_ITU624*: cint
var SWS_CS_SMPTE170M*: cint
var SWS_CS_SMPTE240M*: cint
var SWS_CS_DEFAULT*: cint
var SWS_CS_BT2020*: cint
proc sws_alloc_context*(): ptr SwsContext
proc sws_free_context*(ctx: ptr ptr SwsContext)
proc sws_is_noop*(dst, src: ptr Const[lib.AVFrame]): cint
proc sws_scale_frame*(c: ptr SwsContext, dst: ptr lib.AVFrame, src: ptr Const[lib.AVFrame]): cint

{.pop.}

type Interpolation {.pyclass.} = ref object of IntFlag
  FAST_BILINEAR {.annotation: "Fast bilinear".} = SWS_FAST_BILINEAR
  BILINEAR {.annotation: "Bilinear".} = SWS_BILINEAR
  BICUBIC {.annotation: "2-tap cubic B-spline".} = SWS_BICUBIC
  X {.annotation: "Experimental".} = SWS_X
  POINT {.annotation: "Nearest neighbor / point".} = SWS_POINT
  AREA {.annotation: "Area averaging".} = SWS_AREA
  BICUBLIN {.annotation: "Bicubic luma / Bilinear chroma".} = SWS_BICUBLIN
  GAUSS {.annotation: "Gaussian approximation".} = SWS_GAUSS
  SINC {.annotation: "Unwindowed Sinc".} = SWS_SINC
  LANCZOS {.annotation: "3-tap sinc/sinc".} = SWS_LANCZOS
  SPLINE {.annotation: "Unwindowed natural cubic spline".} = SWS_SPLINE
  STRICT {.annotation: "Error out on underspecified conversions".} = SWS_STRICT
  PRINT_INFO {.annotation: "Emit verbose scaler info to the log".} = SWS_PRINT_INFO
  FULL_CHR_H_INT {.annotation: "Full chroma interpolation".} = SWS_FULL_CHR_H_INT
  FULL_CHR_H_INP {.annotation: "Full chroma input".} = SWS_FULL_CHR_H_INP
  DIRECT_BGR {.annotation: "Direct BGR".} = SWS_DIRECT_BGR
  ACCURATE_RND {.annotation: "Accurate rounding".} = SWS_ACCURATE_RND
  BITEXACT {.annotation: "Bit-exact output".} = SWS_BITEXACT
  UNSTABLE {.annotation: "Prefer experimental code paths (testing only)".} = SWS_UNSTABLE
  ERROR_DIFFUSION {.annotation: "Error diffusion dither".} = SWS_ERROR_DIFFUSION

type Colorspace {.pyclass.} = ref object of IntEnum
  ITU709 = SWS_CS_ITU709
  FCC = SWS_CS_FCC
  ITU601 = SWS_CS_ITU601
  ITU624 = SWS_CS_ITU624
  SMPTE170M = SWS_CS_SMPTE170M
  SMPTE240M = SWS_CS_SMPTE240M
  DEFAULT = SWS_CS_DEFAULT
  BT2020 = SWS_CS_BT2020
  # Lowercase for b/c.
  itu709 = SWS_CS_ITU709
  fcc = SWS_CS_FCC
  itu601 = SWS_CS_ITU601
  itu624 = SWS_CS_ITU624
  smpte170m = SWS_CS_SMPTE170M
  smpte240m = SWS_CS_SMPTE240M
  default = SWS_CS_DEFAULT
  bt2020 = SWS_CS_BT2020

type ColorRange {.pyclass.} = ref object of IntEnum
  UNSPECIFIED {.annotation: "Unspecified".} = lib.AVCOL_RANGE_UNSPECIFIED
  MPEG {.annotation: "MPEG (limited) YUV range, 219*2^(n-8)".} = lib.AVCOL_RANGE_MPEG
  JPEG {.annotation: "JPEG (full) YUV range, 2^n-1".} = lib.AVCOL_RANGE_JPEG
  NB {.annotation: "Not part of ABI".} = lib.AVCOL_RANGE_NB

type ColorTrc {.pyclass.} = ref object of IntEnum
  ## Transfer characteristic (gamma curve) of a video frame.
  ##
  ## Maps to FFmpeg's ``AVColorTransferCharacteristic``.
  BT709 {.annotation: "BT.709".} = lib.AVCOL_TRC_BT709
  UNSPECIFIED {.annotation: "Unspecified".} = lib.AVCOL_TRC_UNSPECIFIED
  GAMMA22 {.annotation: "Gamma 2.2 (BT.470M)".} = lib.AVCOL_TRC_GAMMA22
  GAMMA28 {.annotation: "Gamma 2.8 (BT.470BG)".} = lib.AVCOL_TRC_GAMMA28
  SMPTE170M {.annotation: "SMPTE 170M".} = lib.AVCOL_TRC_SMPTE170M
  SMPTE240M {.annotation: "SMPTE 240M".} = lib.AVCOL_TRC_SMPTE240M
  LINEAR {.annotation: "Linear".} = lib.AVCOL_TRC_LINEAR
  LOG {.annotation: "Logarithmic (100:1 range)".} = lib.AVCOL_TRC_LOG
  LOG_SQRT {.annotation: "Logarithmic (100*sqrt(10):1 range)".} = lib.AVCOL_TRC_LOG_SQRT
  IEC61966_2_4 {.annotation: "IEC 61966-2-4 (sRGB)".} = lib.AVCOL_TRC_IEC61966_2_4
  BT1361_ECG {.annotation: "BT.1361 extended colour gamut".} = lib.AVCOL_TRC_BT1361_ECG
  IEC61966_2_1 {.annotation: "IEC 61966-2-1 (sYCC)".} = lib.AVCOL_TRC_IEC61966_2_1
  BT2020_10 {.annotation: "BT.2020 10-bit".} = lib.AVCOL_TRC_BT2020_10
  BT2020_12 {.annotation: "BT.2020 12-bit".} = lib.AVCOL_TRC_BT2020_12
  SMPTE2084 {.annotation: "SMPTE 2084 (PQ, HDR10)".} = lib.AVCOL_TRC_SMPTE2084
  SMPTE428 {.annotation: "SMPTE 428-1".} = lib.AVCOL_TRC_SMPTE428
  ARIB_STD_B67 {.annotation: "ARIB STD-B67 (HLG)".} = lib.AVCOL_TRC_ARIB_STD_B67
  V_LOG {.annotation: "Panasonic V-Log (not part of H.273)".} = lib.AVCOL_TRC_V_LOG

type ColorPrimaries {.pyclass.} = ref object of IntEnum
  ## Color primaries of a video frame.
  ##
  ## Maps to FFmpeg's ``AVColorPrimaries``.
  BT709 {.annotation: "BT.709 / sRGB / sYCC".} = lib.AVCOL_PRI_BT709
  UNSPECIFIED {.annotation: "Unspecified".} = lib.AVCOL_PRI_UNSPECIFIED
  BT470M {.annotation: "BT.470M".} = lib.AVCOL_PRI_BT470M
  BT470BG {.annotation: "BT.470BG / BT.601-6 625".} = lib.AVCOL_PRI_BT470BG
  SMPTE170M {.annotation: "SMPTE 170M / BT.601-6 525".} = lib.AVCOL_PRI_SMPTE170M
  SMPTE240M {.annotation: "SMPTE 240M".} = lib.AVCOL_PRI_SMPTE240M
  FILM {.annotation: "Generic film (Illuminant C)".} = lib.AVCOL_PRI_FILM
  BT2020 {.annotation: "BT.2020 / BT.2100".} = lib.AVCOL_PRI_BT2020
  SMPTE428 {.annotation: "SMPTE 428-1 / XYZ".} = lib.AVCOL_PRI_SMPTE428
  SMPTE431 {.annotation: "SMPTE 431-2 (DCI-P3)".} = lib.AVCOL_PRI_SMPTE431
  SMPTE432 {.annotation: "SMPTE 432-1 (Display P3)".} = lib.AVCOL_PRI_SMPTE432
  EBU3213 {.annotation: "EBU 3213-E / JEDEC P22".} = lib.AVCOL_PRI_EBU3213
  V_GAMUT {.annotation: "Panasonic V-Gamut (not part of H.273)".} = lib.AVCOL_PRI_V_GAMUT

type ChromaLocation {.pyclass.} = ref object of IntEnum
  ## Location of the chroma samples relative to the luma samples.
  ##
  ## Maps to FFmpeg's ``AVChromaLocation``.
  UNSPECIFIED {.annotation: "Unspecified".} = lib.AVCHROMA_LOC_UNSPECIFIED
  LEFT {.annotation: "MPEG-2/4 4:2:0, H.264 default for 4:2:0".} = lib.AVCHROMA_LOC_LEFT
  CENTER {.annotation: "MPEG-1 4:2:0, JPEG 4:2:0, H.263 4:2:0".} = lib.AVCHROMA_LOC_CENTER
  TOPLEFT {.annotation: "ITU-R 601, SMPTE 274M/296M, MPEG-2 4:2:2".} = lib.AVCHROMA_LOC_TOPLEFT
  TOP {.annotation: "Top".} = lib.AVCHROMA_LOC_TOP
  BOTTOMLEFT {.annotation: "Bottom left".} = lib.AVCHROMA_LOC_BOTTOMLEFT
  BOTTOM {.annotation: "Bottom".} = lib.AVCHROMA_LOC_BOTTOM

proc resolveEnumValue(value, enum_class: PyObject, default: cint): cint {.inline.} =
  # Helper function to resolve enum values from different input types.
  if value == nil:
    return default
  if isinstance(value, enum_class):
    return value.value
  if value of PyInt:
    return value
  if isinstance(value, PyStr):
    return enum_class[value].value
  raise ValueError(&"Cannot convert {value} to {enum_class.`=name`}")

proc resolveFormat(format: PyObject, default: lib.AVPixelFormat): lib.AVPixelFormat {.inline.} =
  if format == nil:
    return default
  if format of VideoFormat: cast[VideoFormat](format).pix_fmt
  else: get_pix_fmt(format)

proc setFrameColorspace(frame: ptr lib.AVFrame, colorspace, color_range: cint) {.raises: [].} =
  ## Set AVFrame colorspace/range from SWS_CS_* and AVColorRange values.
  ##
  ## A colorspace of -1 leaves the frame's colorspace unchanged.
  if color_range != lib.AVCOL_RANGE_UNSPECIFIED:
    frame.color_range = cast[lib.AVColorRange](color_range)
  # Mapping from SWS_CS_* (swscale colorspace) to AVColorSpace (frame metadata).
  # Note: SWS_CS_ITU601, SWS_CS_ITU624, SWS_CS_SMPTE170M, and SWS_CS_DEFAULT all have
  # the same value (5), so we map 5 -> AVCOL_SPC_SMPTE170M as the most common case.
  # SWS_CS_DEFAULT is handled specially by not setting frame metadata.
  if colorspace == SWS_CS_ITU709:
    frame.colorspace = lib.AVCOL_SPC_BT709
  elif colorspace == SWS_CS_FCC:
    frame.colorspace = lib.AVCOL_SPC_FCC
  elif colorspace == SWS_CS_ITU601:
    frame.colorspace = lib.AVCOL_SPC_SMPTE170M
  elif colorspace == SWS_CS_SMPTE240M:
    frame.colorspace = lib.AVCOL_SPC_SMPTE240M
  elif colorspace == SWS_CS_BT2020:
    frame.colorspace = lib.AVCOL_SPC_BT2020_NCL

type VideoReformatter* {.final.} = ref object of RootObj
  ## An object for reformatting size and pixel format of :class:`.VideoFrame`.
  ##
  ## It is most efficient to have a reformatter object for each set of parameters
  ## you will use as calling :meth:`reformat` will reconfigure the internal object.
  raw {.exportc: "ptr".}: ptr SwsContext

proc `=destroy`(self: VideoReformatter) =
  releaseGil:
    sws_free_context(addr self.raw)

proc reformat(self: VideoReformatter, frame: VideoFrame, width, height, format, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads: PyObject = nil): VideoFrame {.def.} =
  ## Create a new :class:`VideoFrame` with the given width/height/format/colorspace.
  ##
  ## Returns the same frame untouched if nothing needs to be done to it.
  ##
  ## :param int width: New width, or ``None`` for the same width.
  ## :param int height: New height, or ``None`` for the same height.
  ## :param format: New format, or ``None`` for the same format.
  ## :type  format: :class:`.VideoFormat` or ``str``
  ## :param src_colorspace: Current colorspace, or ``None`` for the frame colorspace.
  ## :type  src_colorspace: :class:`Colorspace` or ``str``
  ## :param dst_colorspace: Desired colorspace, or ``None`` for the frame colorspace.
  ## :type  dst_colorspace: :class:`Colorspace` or ``str``
  ## :param interpolation: The scaling algorithm to use, or ``None`` for ``BILINEAR``.
  ##     Option flags such as ``ACCURATE_RND`` or ``BITEXACT`` may be combined with
  ##     the algorithm using ``|``, e.g. ``Interpolation.BILINEAR | Interpolation.ACCURATE_RND``.
  ## :type  interpolation: :class:`Interpolation` or ``str``
  ## :param src_color_range: Current color range, or ``None`` for the ``UNSPECIFIED``.
  ## :type  src_color_range: :class:`ColorRange` or ``str``
  ## :param dst_color_range: Desired color range, or ``None`` for the ``UNSPECIFIED``.
  ## :type  dst_color_range: :class:`ColorRange` or ``str``
  ## :param dst_color_trc: Desired transfer characteristic to tag on the output frame,
  ##     or ``None`` to preserve the source frame's value. This sets frame metadata only;
  ##     it does not perform a pixel-level transfer function conversion.
  ## :type  dst_color_trc: :class:`ColorTrc` or ``int``
  ## :param dst_color_primaries: Desired color primaries to tag on the output frame,
  ##     or ``None`` to preserve the source frame's value.
  ## :type  dst_color_primaries: :class:`ColorPrimaries` or ``int``
  ## :param int threads: How many threads to use for scaling, or ``0`` for automatic
  ##     selection based on the number of available CPUs. Defaults to ``None``: one
  ##     thread for frames under about half a megapixel, where starting threads
  ##     costs more than it saves, and automatic for larger ones.
  # A hardware frame is downloaded first, so it keeps that software format.
  var c_src_format = frame.format.pix_fmt
  if frame.raw.hw_frames_ctx != nil:
    c_src_format = cast[ptr lib.AVHWFramesContext](frame.raw.hw_frames_ctx.data).sw_format
  let c_dst_format = resolveFormat(format, c_src_format)
  let cWidth: cint = (if width != nil: width else: frame.raw.width)
  let cHeight: cint = (if height != nil: height else: frame.raw.height)
  self.resolveAndReformat(frame, cWidth, cHeight, c_dst_format, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads)

proc reformat_to(self: VideoReformatter, frame, `out`: VideoFrame, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads: PyObject = nil) {.def.} =
  ## Convert ``frame`` into ``out``, using its format, width and height.
  ##
  ## :param VideoFrame out: Frame to write into, e.g. from
  ##     :meth:`.VideoFrame.from_numpy_buffer`. Each of its planes must be
  ##     a multiple of 16 pixels wide.
  ##
  ## The other arguments are as in :meth:`reformat`.
  if `out` is frame:
    raise ValueError("out must not be the frame being converted")
  if `out`.raw.hw_frames_ctx != nil or lib.av_frame_is_writable(`out`.raw) == 0:
    raise ValueError("out must be writable and not a hardware frame")
  # swscale may convert rows in 16-pixel blocks, which can overrun shorter rows
  if `out`.raw.width mod 16 != 0 or `out`.format.chroma_width(`out`.raw.width) mod 16 != 0:
    raise ValueError("out's planes must be a multiple of 16 pixels wide")
  discard self.resolveAndReformat(frame, `out`.raw.width, `out`.raw.height, `out`.format.pix_fmt, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads, `out`)

proc resolveAndReformat(self: VideoReformatter, frame: VideoFrame, cWidth, cHeight: cint, c_dst_format: lib.AVPixelFormat, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads: PyObject, dst: OrNone[VideoFrame] = nil): VideoFrame =
  # -1 keeps the frame's colorspace as is. The frame holds an AVColorSpace,
  # which must not be read as a SWS_CS_* value (AVCOL_SPC_BT470BG is 5, the
  # same as SWS_CS_ITU601, so it would come back as SMPTE170M).
  let c_src_colorspace = resolveEnumValue(src_colorspace, Colorspace, -1)
  let c_dst_colorspace = resolveEnumValue(dst_colorspace, Colorspace, -1)
  let c_interpolation = resolveEnumValue(interpolation, Interpolation, SWS_BILINEAR)
  let c_src_color_range = resolveEnumValue(src_color_range, ColorRange, 0)
  let c_dst_color_range = resolveEnumValue(dst_color_range, ColorRange, 0)
  # Default to UNSPECIFIED (not the source's value) so that a transfer /
  # primaries conversion is only performed when explicitly requested. See
  # _reformat for why.
  let c_dst_color_trc = resolveEnumValue(dst_color_trc, ColorTrc, lib.AVCOL_TRC_UNSPECIFIED)
  let c_dst_color_primaries = resolveEnumValue(dst_color_primaries, ColorPrimaries, lib.AVCOL_PRI_UNSPECIFIED)
  var cThreads: cint = 0
  if threads != nil:
    cThreads = threads
  elif builtins.max(int64(frame.raw.width) * frame.raw.height, int64(cWidth) * cHeight) < 500_000:
    cThreads = 1
  self.reformatFrame(frame, cWidth, cHeight, c_dst_format, c_src_colorspace, c_dst_colorspace, c_interpolation, c_src_color_range, c_dst_color_range, c_dst_color_trc, c_dst_color_primaries, cThreads, dst)

proc withoutJ(fmt: lib.AVPixelFormat): lib.AVPixelFormat {.raises: [].} =
  ## The format a deprecated J format shares its layout with. swscale takes a
  ## J format for full range whatever the frame's color_range says.
  case fmt
  of lib.AV_PIX_FMT_YUVJ420P: lib.AV_PIX_FMT_YUV420P
  of lib.AV_PIX_FMT_YUVJ411P: lib.AV_PIX_FMT_YUV411P
  of lib.AV_PIX_FMT_YUVJ422P: lib.AV_PIX_FMT_YUV422P
  of lib.AV_PIX_FMT_YUVJ444P: lib.AV_PIX_FMT_YUV444P
  of lib.AV_PIX_FMT_YUVJ440P: lib.AV_PIX_FMT_YUV440P
  else: fmt

proc isHwFormat(fmt: lib.AVPixelFormat): bool {.raises: [].} =
  let desc: ptr Const[lib.AVPixFmtDescriptor] = lib.av_pix_fmt_desc_get(fmt)
  desc != nil and (desc.flags and lib.AV_PIX_FMT_FLAG_HWACCEL) != 0

proc reformatFrame(self: VideoReformatter, frame: VideoFrame, width, height: cint, dst_format: lib.AVPixelFormat, src_colorspace, dst_colorspace, interpolation, src_color_range, dst_color_range, dst_color_trc, dst_color_primaries, threads: cint, dst: OrNone[VideoFrame] = nil): VideoFrame =
  var frame = frame
  var res: cint
  if frame.raw.hw_frames_ctx != nil:
    let frame_sw = VideoFrame(raw: lib.av_frame_alloc())
    releaseGil:
      res = lib.av_hwframe_transfer_data(frame_sw.raw, frame.raw, 0)

    err_check(res)
    frame_sw.copyInternalAttributes(frame, data_layout = false)
    frame_sw.initUserAttributes()
    frame = frame_sw
  # swscale aborts on a hardware pixel format.
  if isHwFormat(cast[lib.AVPixelFormat](frame.raw.format)):
    raise ValueError(&"Cannot reformat a {frame.format.name} frame that has no hardware frames context")
  if isHwFormat(dst_format):
    raise ValueError("Cannot reformat to a hardware pixel format")

  if dst == nil:
    result = VideoFrame(raw: lib.av_frame_alloc())
  else:
    # a reused out must not keep the previous frame's side data and metadata
    result = dst
    lib.av_frame_side_data_free(addr result.raw.side_data, addr result.raw.nb_side_data)
    lib.av_dict_free(addr result.raw.metadata)

  result.copyInternalAttributes(frame, data_layout = false)
  result.raw.format = dst_format
  result.raw.width = width
  result.raw.height = height
  # The copied crop is in source pixels. It still holds after a pixel
  # format change, but not after a resize, where it could even exceed the
  # new dimensions.
  if width != frame.raw.width or height != frame.raw.height:
    result.raw.crop_top = 0
    result.raw.crop_bottom = 0
    result.raw.crop_left = 0
    result.raw.crop_right = 0
  # A transfer-characteristic / primaries conversion is opt-in. Unlike the
  # pre-17.0 sws_scale, sws_scale_frame inspects color_trc/color_primaries
  # and rejects RESERVED (and other unsupported) values with EOPNOTSUPP,
  # which regressed plain reformats of e.g. VP9 / NVDEC frames (#2208). So
  # only feed these fields to swscale when the caller explicitly requested a
  # destination value; otherwise neutralize them for the scale (as the old
  # sws_scale effectively did) while still preserving the source's tags on
  # the returned frame's metadata.
  let convertTrc = dst_color_trc != lib.AVCOL_TRC_UNSPECIFIED
  let convertPrimaries = dst_color_primaries != lib.AVCOL_PRI_UNSPECIFIED
  let frameSrcColorTrc: lib.AVColorTransferCharacteristic = frame.raw.color_trc
  let frameSrcColorPrimaries: lib.AVColorPrimaries = frame.raw.color_primaries
  let frameSrcColorspace: lib.AVColorSpace = frame.raw.colorspace
  let frameSrcColorRange: lib.AVColorRange = frame.raw.color_range
  let frameSrcFormat = frame.raw.format
  let frameSrcFlags = frame.raw.flags
  # The source frame's tags are changed for swscale below, so restore them
  # however this ends, including when allocation or scaling raises.
  var ret: cint
  try:
    if convertTrc:
      result.raw.color_trc = cast[lib.AVColorTransferCharacteristic](dst_color_trc)
    else:
      frame.raw.color_trc = lib.AVCOL_TRC_UNSPECIFIED
      result.raw.color_trc = lib.AVCOL_TRC_UNSPECIFIED
    if convertPrimaries:
      result.raw.color_primaries = cast[lib.AVColorPrimaries](dst_color_primaries)
    else:
      frame.raw.color_primaries = lib.AVCOL_PRI_UNSPECIFIED
      result.raw.color_primaries = lib.AVCOL_PRI_UNSPECIFIED
    # Translate source and destination colorspace/range from SWS_CS_* to
    # AVCOL_* so sws_is_noop and sws_scale_frame understand them
    setFrameColorspace(frame.raw, src_colorspace, src_color_range)
    setFrameColorspace(result.raw, dst_colorspace, dst_color_range)
    if src_color_range != lib.AVCOL_RANGE_UNSPECIFIED:
      # So that swscale takes the range asked for, not a J format's.
      frame.raw.format = cint(withoutJ(cast[lib.AVPixelFormat](frame.raw.format)))
    # swscale scales the fields of a frame flagged as interlaced one by
    # one, which the scale filter does only when asked (interl=1).
    frame.raw.flags = frame.raw.flags and not lib.AV_FRAME_FLAG_INTERLACED
    result.raw.flags = result.raw.flags and not lib.AV_FRAME_FLAG_INTERLACED
    # Shortcut if sws_scale_frame would be a no-op
    let noop = sws_is_noop(result.raw, frame.raw) != 0
    if noop and dst == nil:
      return frame
    if self.raw == nil:
      self.raw = sws_alloc_context()
      if self.raw == nil:
        raise MemoryError("Could not allocate SwsContext")

    self.raw.threads = threads
    self.raw.flags = cast[cuint](interpolation)
    # Allocate frame buffers and perform the conversion. Let FFmpeg pick
    # the alignment: swscale's SIMD output can write past the row width,
    # and with only 16-byte alignment that spills into the next row, which
    # races with another slice thread (#2431).
    if dst == nil:
      result.setup(dst_format, cuint(width), cuint(height), 0)
    var src = frame
    if not noop and frame.needsPadding():
      src = frame.paddedCopy()
    releaseGil:
      # copy explicitly: swscale's copy can drop chroma rows
      ret = (if noop: lib.av_frame_copy(result.raw, frame.raw) else: sws_scale_frame(self.raw, result.raw, src.raw))
  finally:
    frame.raw.flags = frameSrcFlags
    if result != frame:
      result.raw.flags = result.raw.flags or (frameSrcFlags and lib.AV_FRAME_FLAG_INTERLACED)
    frame.raw.format = frameSrcFormat
    frame.raw.colorspace = frameSrcColorspace
    frame.raw.color_range = frameSrcColorRange
    frame.raw.color_trc = frameSrcColorTrc
    frame.raw.color_primaries = frameSrcColorPrimaries
  # Preserve the source's transfer/primaries on the output when no explicit
  # conversion was requested (the scale ran with neutralized tags).
  if not convertTrc:
    result.raw.color_trc = frameSrcColorTrc
  if not convertPrimaries:
    result.raw.color_primaries = frameSrcColorPrimaries
  err_check(ret)

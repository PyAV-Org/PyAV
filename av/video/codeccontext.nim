import libav as lib
from av/codec/context import CodecContext, assertNotOpen
from av/video/format import VideoFormat, get_pix_fmt, get_video_format
from av/video/frame import VideoFrame
from av/video/reformatter import VideoReformatter
from av/codec/hwaccel import HWAccel
from av/error import err_check
from av/frame import Frame, copyInternalAttributes, rebaseTime
from av/packet import Packet
from av/rational import from_avrational, AVRational
from av/utils import to_avrational
export CodecContext, VideoFormat, VideoFrame, VideoReformatter

type AVCodecPrivateData* = object
  hardware_pix_fmt*: lib.AVPixelFormat
  allow_software_fallback*: bool

proc getHwFormat(ctx: ptr lib.AVCodecContext, pix_fmts: ptr Const[lib.AVPixelFormat]): lib.AVPixelFormat {.cdecl, nogil, raises: [].} =
  # In the case where we requested accelerated decoding, the decoder first calls this function
  # with a list that includes both the hardware format and software formats.
  # First we try to pick the hardware format if it's in the list.
  # However, if the decoder fails to initialize the hardware, it will call this function again,
  # with only software formats in pix_fmts. We return ctx->sw_pix_fmt regardless in this case,
  # because that should be in the candidate list. If not, we are out of ideas anyways.
  let privateData = cast[ptr AVCodecPrivateData](ctx.opaque)
  var i: cint = 0
  while pix_fmts[i] != -1:
    if pix_fmts[i] == privateData.hardware_pix_fmt:
      return pix_fmts[i]
    i += 1
  if privateData.allow_software_fallback: ctx.sw_pix_fmt else: lib.AV_PIX_FMT_NONE

type VideoCodecContext* {.final.} = ref object of CodecContext
  privateData: AVCodecPrivateData
  reformatter* {.readonly.}: OrNone[VideoReformatter]
  lastFormat: OrNone[VideoFormat]   # shared by decoded frames while it stays the same

proc setupHwaccel*(self: VideoCodecContext, hwaccel: OrNone[HWAccel]) =
  if hwaccel == nil:
    return
  if self.is_encoder:
    # Hardware-accelerated encoding. We only attach the device context here;
    # the hardware frames context depends on the final width/height/pixel
    # format (set by the user after add_stream()), so it is built lazily in
    # CodecContext.open() via setupEncodeHwframes().
    self.hwaccel_ctx = hwaccel.create(self.codec, for_encoding = true)
    self.raw.hw_device_ctx = lib.av_buffer_ref(self.hwaccel_ctx.raw)
    return
  try:
    self.hwaccel_ctx = hwaccel.create(self.codec)
    self.raw.hw_device_ctx = lib.av_buffer_ref(self.hwaccel_ctx.raw)
    # Leave pix_fmt alone: the decoder negotiates the hardware format through
    # get_format. FFmpeg's AV1 decoder skips that negotiation, and with it the
    # hwaccel setup, when pix_fmt already holds a hardware format.
    self.raw.get_format = getHwFormat
    # The decoder calls get_format to pick a format out of a list, and
    # the callback has no argument for the one we want. So it is stored
    # in _private_data, which the context's opaque field points at.
    self.privateData.hardware_pix_fmt = self.hwaccel_ctx.config.raw.pix_fmt
    self.privateData.allow_software_fallback = self.hwaccel_ctx.allow_software_fallback
    self.raw.opaque = addr self.privateData
  except NotImplementedError:
    # Some streams may not have a hardware decoder. For example, many action
    # cam videos have a low resolution mjpeg stream, which is usually not
    # compatible with hardware decoders.
    # The user may have passed in a hwaccel because they want to decode the main
    # stream with it, so we shouldn't abort even if we find a stream that can't
    # be HW decoded.
    # If the user wants to make sure hwaccel is actually used, they can check with the
    # is_hwaccel() function on each stream's codec context.
    self.hwaccel_ctx = nil

proc encodeUploadFrame(self: VideoCodecContext, vframe: VideoFrame): VideoFrame =
  var vframe = vframe
  # Upload a software frame onto the device for hardware-accelerated encoding.
  let framesCtx = cast[ptr lib.AVHWFramesContext](self.raw.hw_frames_ctx.data)
  # If the user already handed us a matching hardware frame, pass it through.
  if vframe.raw.format == cint(framesCtx.format):
    return vframe
  # Convert to the frames context's software format and size before uploading,
  # since av_hwframe_transfer_data() does not change pixel format or scale.
  if vframe.raw.format != cint(framesCtx.sw_format) or vframe.raw.width != framesCtx.width or vframe.raw.height != framesCtx.height:
    if self.reformatter == nil:
      self.reformatter = VideoReformatter()
    vframe = self.reformatter.reformat(vframe, framesCtx.width, framesCtx.height, get_video_format(framesCtx.sw_format, framesCtx.width, framesCtx.height), threads = self.reformatThreads())
  result = VideoFrame(raw: lib.av_frame_alloc())
  var res: cint
  var transferRes: cint = 0
  releaseGil:
    res = lib.av_hwframe_get_buffer(self.raw.hw_frames_ctx, result.raw, 0)
    if res == 0:
      transferRes = lib.av_hwframe_transfer_data(result.raw, vframe.raw, 0)

  err_check(res)
  err_check(transferRes)
  result.copyInternalAttributes(vframe, data_layout = false)
  result.initUserAttributes()
  if result.raw.pts == lib.AV_NOPTS_VALUE:
    result.rebaseTime(self.raw.time_base)   # frame_num counts in it
    result.raw.pts = self.raw.frame_num

proc reformatThreads(self: VideoCodecContext): OrNone[PyInt] =
  # The codec's thread count, or None to let the reformatter pick by size
  # when the codec picks its own.
  if self.raw.thread_count == 0: nil else: self.raw.thread_count

method prepareFramesForEncode(self: VideoCodecContext, input: OrNone[Frame]): PyListOf[OrNone[Frame]] =
  if input == nil:
    return [nil]
  if not (input of VideoFrame):
    raise TypeError("a video codec context encodes only a VideoFrame")
  var vframe: VideoFrame = cast[VideoFrame](input)
  # Hardware-accelerated encoding: upload the (software) frame to the device.
  if self.raw.hw_frames_ctx != nil:
    return [self.encodeUploadFrame(vframe)]
  if vframe.raw.format != cint(self.raw.pix_fmt) or vframe.raw.width != self.raw.width or vframe.raw.height != self.raw.height:
    if self.reformatter == nil:
      self.reformatter = VideoReformatter()
    vframe = self.reformatter.reformat(vframe, self.raw.width, self.raw.height, self.format, threads = self.reformatThreads())
  if vframe.raw.pts == lib.AV_NOPTS_VALUE:
    if vframe is input:
      # Stamp a reference, so the caller's frame can be encoded again.
      var newVframe = VideoFrame(raw: lib.av_frame_alloc())
      err_check(lib.av_frame_ref(newVframe.raw, vframe.raw))
      newVframe.itsTimeBase = vframe.itsTimeBase
      vframe = newVframe

    vframe.rebaseTime(self.raw.time_base)   # frame_num counts in it
    vframe.raw.pts = self.raw.frame_num
  [vframe]

method setupDecodedFrame(self: VideoCodecContext, frame: Frame, packet: Packet) =
  CodecContext.setupDecodedFrame(self, frame, packet)
  let vframe = cast[VideoFrame](frame)
  let f = self.lastFormat
  if f == nil or cint(f.pix_fmt) != frame.raw.format or cint(f.width) != frame.raw.width or cint(f.height) != frame.raw.height:
    self.lastFormat = get_video_format(cast[lib.AVPixelFormat](frame.raw.format), frame.raw.width, frame.raw.height)
  vframe.format = self.lastFormat

proc transferHwframe*(self: VideoCodecContext, frame: Frame): Frame =
  if self.hwaccel_ctx == nil:
    return frame
  if frame.raw.format != cint(self.hwaccel_ctx.config.raw.pix_fmt):
    # If we get a software frame, that means we are in software fallback mode, and don't actually
    # need to transfer.
    return frame
  if self.hwaccel_ctx.is_hw_owned:
    cast[VideoFrame](frame).itsDeviceId = self.hwaccel_ctx.device_id
    return frame
  result = VideoFrame(raw: lib.av_frame_alloc())
  var res: cint
  releaseGil:
    res = lib.av_hwframe_transfer_data(result.raw, frame.raw, 0)

  err_check(res)
  result.copyInternalAttributes(frame, data_layout = false)

proc format(self: VideoCodecContext): OrNone[VideoFormat] {.def, property.} =
  ## The pixel :class:`.VideoFormat` of frames encoded/decoded by this context.
  get_video_format(cast[lib.AVPixelFormat](self.raw.pix_fmt), self.raw.width, self.raw.height)

proc `format=`(self: VideoCodecContext, format: OrNone[VideoFormat]) {.def.} =
  if format == nil:
    raise TypeError("format must be a VideoFormat, not None")

  self.assertNotOpen("format")
  self.raw.pix_fmt = format.pix_fmt
  self.raw.width = cint(format.width)
  self.raw.height = cint(format.height)

proc width(self: VideoCodecContext): int {.def, property.} =
  if self.raw is nil: 0 else: self.raw.width

proc `width=`(self: VideoCodecContext, value: cint) {.def.} =
  self.assertNotOpen("width")
  self.raw.width = value

proc height(self: VideoCodecContext): int {.def, property.} =
  if self.raw is nil: 0 else: self.raw.height

proc `height=`(self: VideoCodecContext, value: cint) {.def.} =
  self.assertNotOpen("height")
  self.raw.height = value

proc bits_per_coded_sample(self: VideoCodecContext): cint {.def, property.} =
  ## The number of bits per sample in the codedwords. It's mandatory for this to be set for some formats to decode properly.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.bits_per_coded_sample`.
  self.raw.bits_per_coded_sample

proc `bits_per_coded_sample=`(self: VideoCodecContext, value: cint) {.def.} =
  if self.is_encoder:
    raise ValueError("Not supported for encoders")

  self.raw.bits_per_coded_sample = value

proc pix_fmt(self: VideoCodecContext): OrNone[PyStr] {.def, property.} =
  ## The pixel format's name.
  let desc: ptr Const[lib.AVPixFmtDescriptor] = lib.av_pix_fmt_desc_get(cast[lib.AVPixelFormat](self.raw.pix_fmt))
  if desc == nil: nil else: cast[PyStr](desc.name)

proc `pix_fmt=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.assertNotOpen("pix_fmt")
  self.raw.pix_fmt = get_pix_fmt(value)

proc sw_format(self: VideoCodecContext): OrNone[VideoFormat] {.def, property.} =
  ## For a hardware context (e.g. ``format.name == "cuda"``), the underlying
  ## software pixel format (``nv12``, ``p010le``, ...). ``None`` for a regular
  ## software context.
  if self.raw.hw_frames_ctx == nil:
    if self.raw.sw_pix_fmt != lib.AV_PIX_FMT_NONE:
      return get_video_format(cast[lib.AVPixelFormat](self.raw.sw_pix_fmt), self.raw.width, self.raw.height)
    return nil
  let framesCtx = cast[ptr lib.AVHWFramesContext](self.raw.hw_frames_ctx.data)
  get_video_format(framesCtx.sw_format, self.raw.width, self.raw.height)

proc `sw_format=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.assertNotOpen("sw_format")
  self.raw.sw_pix_fmt = get_pix_fmt(value)

proc framerate(self: VideoCodecContext): AVRational {.def, property.} =
  ## The frame rate, in frames per second.
  from_avrational(self.raw.framerate)

proc `framerate=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.assertNotOpen("framerate")
  to_avrational(value, self.raw.framerate)

proc rate(self: VideoCodecContext): PyObject {.def, property.} =
  ## Another name for :attr:`framerate`.
  self.framerate

proc `rate=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.framerate = value

proc gop_size(self: VideoCodecContext): cint {.def, property.} =
  ## Sets the number of frames between keyframes. Used only for encoding.
  if self.is_decoder:
    raise RuntimeError("Cannot access 'gop_size' as a decoder")

  self.raw.gop_size

proc `gop_size=`(self: VideoCodecContext, value: cint) {.def.} =
  if self.is_decoder:
    raise RuntimeError("Cannot access 'gop_size' as a decoder")

  self.raw.gop_size = value

proc sample_aspect_ratio(self: VideoCodecContext): AVRational {.def, property.} =
  ## The width of a pixel divided by its height (SAR), or ``AVRational(0, 1)``
  ## if unknown.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.sample_aspect_ratio`.
  from_avrational(self.raw.sample_aspect_ratio)

proc `sample_aspect_ratio=`(self: VideoCodecContext, value: PyObject) {.def.} =
  to_avrational(value, self.raw.sample_aspect_ratio)

proc display_aspect_ratio(self: VideoCodecContext): AVRational {.def, property.} =
  ## The display aspect ratio (DAR), computed from :attr:`width`,
  ## :attr:`height` and :attr:`sample_aspect_ratio`.
  var dar: lib.AVRational
  discard lib.av_reduce(addr dar.num, addr dar.den, self.raw.width * self.raw.sample_aspect_ratio.num, self.raw.height * self.raw.sample_aspect_ratio.den, 1024 * 1024)
  from_avrational(dar)

proc has_b_frames(self: VideoCodecContext): PyBool {.def, property.} =
  ## :type: bool
  PyBool(self.raw.has_b_frames)

proc reorder_depth(self: VideoCodecContext): cint {.def, property.} =
  ## Raw ``has_b_frames`` value from FFmpeg (int, not bool).
  ##
  ## After :meth:`flush_buffers`, FFmpeg may reset the internal reorder
  ## heuristic. Set this to the known reorder depth *after* seeking to
  ## avoid dropped hierarchical B-frames.
  self.raw.has_b_frames

proc `reorder_depth=`(self: VideoCodecContext, value: cint) {.def.} =
  self.raw.has_b_frames = value

proc coded_width(self: VideoCodecContext): cint {.def, property.} =
  ## :type: int
  self.raw.coded_width

proc coded_height(self: VideoCodecContext): cint {.def, property.} =
  ## :type: int
  self.raw.coded_height

proc color_range(self: VideoCodecContext): lib.AVColorRange {.def, property.} =
  ## Describes the signal range of the colorspace, as FFmpeg's raw integer
  ## value. :class:`.ColorRange` names the values.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.color_range`.
  ##
  ## :type: int
  self.raw.color_range

proc `color_range=`(self: VideoCodecContext, value: lib.AVColorRange) {.def.} =
  self.raw.color_range = value

proc color_primaries(self: VideoCodecContext): lib.AVColorPrimaries {.def, property.} =
  ## Describes the RGB/XYZ matrix of the colorspace, as FFmpeg's raw integer
  ## value. :class:`.ColorPrimaries` names the values.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.color_primaries`.
  ##
  ## :type: int
  self.raw.color_primaries

proc `color_primaries=`(self: VideoCodecContext, value: lib.AVColorPrimaries) {.def.} =
  self.raw.color_primaries = value

proc color_trc(self: VideoCodecContext): lib.AVColorTransferCharacteristic {.def, property.} =
  ## Describes the linearization function (a.k.a. transformation
  ## characteristics) of the colorspace, as FFmpeg's raw integer value.
  ## :class:`.ColorTrc` names the values.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.color_trc`.
  ##
  ## :type: int
  self.raw.color_trc

proc `color_trc=`(self: VideoCodecContext, value: lib.AVColorTransferCharacteristic) {.def.} =
  self.raw.color_trc = value

proc colorspace(self: VideoCodecContext): lib.AVColorSpace {.def, property.} =
  ## Describes the YUV/RGB transformation matrix of the colorspace, as
  ## FFmpeg's raw integer value. :class:`.Colorspace` names the values.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.colorspace`.
  ##
  ## :type: int
  self.raw.colorspace

proc `colorspace=`(self: VideoCodecContext, value: lib.AVColorSpace) {.def.} =
  self.raw.colorspace = value

proc field_order(self: VideoCodecContext): lib.AVFieldOrder {.def, property.} =
  ## The video field order as FFmpeg's raw integer value.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.field_order`.
  self.raw.field_order

proc `field_order=`(self: VideoCodecContext, value: cint) {.def.} =
  self.raw.field_order = cast[lib.AVFieldOrder](value)

proc max_b_frames(self: VideoCodecContext): cint {.def, property.} =
  ## The maximum run of consecutive B frames when encoding a video.
  self.raw.max_b_frames

proc `max_b_frames=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.raw.max_b_frames = value

proc qmin(self: VideoCodecContext): cint {.def, property.} =
  ## The minimum quantiser value of an encoded stream.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.qmin`.
  self.raw.qmin

proc `qmin=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.raw.qmin = value

proc qmax(self: VideoCodecContext): cint {.def, property.} =
  ## The maximum quantiser value of an encoded stream.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.qmax`.
  self.raw.qmax

proc `qmax=`(self: VideoCodecContext, value: PyObject) {.def.} =
  self.raw.qmax = value

proc chroma_sample_location(self: VideoCodecContext): lib.AVChromaLocation {.def, property.} =
  ## The position of the chroma samples relative to the luma samples, as
  ## FFmpeg's raw integer value. :class:`.ChromaLocation` names the values.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.chroma_sample_location`. FFmpeg spells
  ## the same field ``chroma_location`` on a frame, and so does PyAV: see
  ## :attr:`.VideoFrame.chroma_location`.
  ##
  ## :type: int
  self.raw.chroma_sample_location

proc `chroma_sample_location=`(self: VideoCodecContext, value: cint) {.def.} =
  self.raw.chroma_sample_location = cast[lib.AVChromaLocation](value)

proc refs(self: VideoCodecContext): cint {.def, property.} =
  ## The number of reference frames.
  ##
  ## Wraps :ffmpeg:`AVCodecContext.refs`.
  self.raw.refs

proc `refs=`(self: VideoCodecContext, value: cint) {.def.} =
  self.raw.refs = value

proc mb_decision(self: VideoCodecContext): cint {.def, property.} =
  ## Macroblock decision mode: 0 (simple), 1 (bits) or 2 (rate distortion).
  ##
  ## Wraps :ffmpeg:`AVCodecContext.mb_decision`.
  self.raw.mb_decision

proc `mb_decision=`(self: VideoCodecContext, value: cint) {.def.} =
  self.raw.mb_decision = value

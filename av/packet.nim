import libav as lib
from av/buffer import Buffer, ByteSource, bytesource
from av/stream import Stream
from py/collections/abc import Iterator
from py/types import GenericAlias
from av/error import err_check
from av/opaque import opaque_container, add, get
from av/rational import AVRational, from_avrational
from av/utils import to_avrational
from cpython/`ref` import Py_DECREF, Py_INCREF
from libc/string import memcpy
export Buffer, ByteSource, Stream

# Check https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/packet.h#L41
# for new additions in the future ffmpeg releases
# Note: the order must follow that of the AVPacketSideDataType enum def
let pktSideDataNames: PyTuple = ("palette", "new_extradata", "param_change", "h263_mb_info", "replay_gain", "display_matrix", "stereo_3d", "audio_service_type", "quality_stats", "fallback_track", "cpb_properties", "skip_samples", "jp_dual_mono", "strings_metadata", "subtitle_position", "matroska_block_additional", "webvtt_identifier", "webvtt_settings", "metadata_update", "mpegts_stream_id", "mastering_display_metadata", "spherical", "content_light_level", "a53_cc", "encryption_init_info", "encryption_info", "afd", "prft", "icc_profile", "dovi_conf", "s12m_timecode", "dynamic_hdr10_plus", "iamf_mix_gain_param", "iamf_info_param", "iamf_recon_gain_info_param", "ambient_viewing_environment", "frame_cropping", "lcevc", "3d_reference_displays", "rtcp_sr", "exif", "dynamic_hdr_smpte_2094_app5", "hevc_conf", "gain_map_params")
var pktSideDataT: PyObject = nil

proc `=getattr`(name: PyStr): PyObject {.def.} =
  # ``PktSideDataT``, the ``Literal`` of the names above, is made the first
  # time it is asked for, so importing av doesn't import typing.
  if name == "PktSideDataT":
    if pktSideDataT == nil:
      import py/typing
      pktSideDataT = typing.Literal[pktSideDataNames]
    return pktSideDataT
  raise AttributeError(&"module 'av.packet' has no attribute '{name}'")

proc packet_sidedata_type_to_literal(dtype: lib.AVPacketSideDataType): PyStr {.def.} =
  ## Convert an ``AVPacketSideDataType`` value to its string literal name.
  pktSideDataNames[cast[PyInt](dtype)]

proc packet_sidedata_type_from_literal(dtype: PyObject): lib.AVPacketSideDataType {.def.} =
  ## Convert a side data type literal name back to its ``AVPacketSideDataType`` value.
  lib.AVPacketSideDataType(cint(pktSideDataNames.index(dtype)))

type PacketSideData* {.final.} = ref object of Buffer
  data: ptr uint8
  size: csize_t
  dtype: lib.AVPacketSideDataType
  exports: cint   ## number of live buffer views, which keep the data in use

proc from_packet(_: typedesc[PacketSideData], packet: Packet, data_type: PyObject): PacketSideData {.def.} =
  ## create new PacketSideData by copying an existing packet's side data
  ##
  ## :param packet: Source packet
  ## :type packet: :class:`~av.packet.Packet`
  ## :param data_type: side data type
  ## :return: newly created copy of the side data if the side data of the
  ##          requested type is found in the packet, else an empty object
  ## :rtype: :class:`~av.packet.PacketSideData`
  packetSidedataFromPacket(packet.raw, packet_sidedata_type_from_literal(data_type))

proc `=cinit`(self: PacketSideData, dtype: lib.AVPacketSideDataType, size: csize_t) =
  if lib.av_packet_side_data_name(dtype) == nil:
    raise ValueError(&"{cint(dtype)} is not a packet side data type")
  self.dtype = dtype
  releaseGil:
    if size == 0:
      self.data = nil
    else:
      self.data = cast[ptr cuchar](lib.av_malloc(size))
      if self.data == nil:
        raise MemoryError("Failed to allocate memory")

  self.size = size

proc `=destroy`(self: PacketSideData) =
  releaseGil:
    lib.av_freep(addr self.data)

proc to_packet(self: PacketSideData, packet: Packet, move: bool = false) {.def.} =
  ## copy or move side data to the specified packet
  ##
  ## :param packet: Target packet
  ## :type packet: :class:`~av.packet.Packet`
  ## :param move: True to move the data from this object to the packet,
  ##              defaults to False.
  ## :type move: bool
  if self.size == 0:
    # nothing to add, should clear existing side_data in packet?
    return
  if move and self.exports > 0:
    # The packet would take ownership of the data and free it while views still use it.
    raise BufferError("the side data has buffer views (e.g. a memoryview); release them first")
  var data = self.data
  releaseGil:
    if not move:
      data = cast[ptr cuchar](lib.av_malloc(self.size))
      if data == nil:
        raise MemoryError("Failed to allocate memory")

      memcpy(data, self.data, self.size)
    let res = lib.av_packet_add_side_data(packet.raw, self.dtype, data, self.size)
    if res < 0 and not move:
      lib.av_free(data)   # the packet did not take our copy

  err_check(res)
  if move:
    self.data = nil
    self.size = 0

proc data_type(self: PacketSideData): PyStr {.def, property.} =
  ## The type of this packet side data.
  packet_sidedata_type_to_literal(self.dtype)

proc data_desc(self: PacketSideData): PyStr {.def, property.} =
  ## The description of this packet side data type.
  lib.av_packet_side_data_name(self.dtype)

proc data_size(self: PacketSideData): PyInt {.def, property.} =
  ## The size in bytes of this packet side data.
  self.size

# Buffer protocol implementation
method bufSize(self: PacketSideData): csize_t =
  self.size

method bufPtr(self: PacketSideData): pointer =
  self.data

method bufWriteable(self: PacketSideData): bool =
  true

method bufExported(self: PacketSideData, delta: cint) =
  self.exports += delta

proc `=bool`(self: PacketSideData): PyBool =
  ## True if this object holds side data.
  self.data != nil

proc packetSidedataFromPacket(packet: ptr lib.AVPacket, dtype: lib.AVPacketSideDataType): PacketSideData =
  releaseGil:
    let c_ptr = lib.av_packet_side_data_get(packet.side_data, packet.side_data_elems, dtype)
    let found = c_ptr != nil

  result = PacketSideData(dtype, (if found: c_ptr.size else: 0))
  releaseGil:
    if found:
      memcpy(result.data, c_ptr.data, c_ptr.size)

proc pythonFree(opaque: pointer, data: ptr uint8) {.cdecl, nogil, raises: [].} =
  if opaque != nil:
    acquireGil:
      Py_DECREF(cast[PyObject](opaque))

type Packet* {.final.} = ref object of Buffer
  ## A packet of encoded data within a :class:`~av.format.Stream`.
  ##
  ## This may, or may not include a complete object within a stream.
  ## :meth:`decode` must be called to extract encoded data.
  raw* {.exportc: "ptr".}: ptr lib.AVPacket
  itsStream*: OrNone[Stream]
  readonly: bool
  exports: cint   ## number of live buffer views, which keep the data in use
  unpadded: bool
    ## The data is borrowed Python memory, without the zeroed
    ## AV_INPUT_BUFFER_PADDING_SIZE bytes FFmpeg's readers may read past
    ## its end; `refPadded` gives FFmpeg a padded copy.

proc `=class_getitem`(cls: typedesc[Packet], item: PyObject): PyObject {.def, classmethod, binding.} =
  # Packet is generic over its stream type in the stubs.
  GenericAlias(cls, item)

proc `=cinit`(self: Packet, input: PyObject = nil) =
  self.raw = lib.av_packet_alloc()

  if self.raw == nil:
    raise MemoryError("Could not allocate AVPacket")

proc `=destroy`(self: Packet) =
  lib.av_packet_free(addr self.raw)

proc `=init`(self: Packet, input: PyObject = nil) =
  var size: csize_t = 0
  var source: ByteSource = nil
  var buf: ptr lib.AVBufferRef
  if input == nil:
    return
  # `__init__` may be called again: drop what the packet held first.
  if self.exports > 0:
    # Unreferencing would free the data under those views.
    raise BufferError("the packet's data has buffer views (e.g. a memoryview); release them first")
  lib.av_packet_unref(self.raw)
  self.readonly = false
  self.unpadded = false
  if input of PyInt:
    size = input
    if size > csize_t(high(cint)):
      raise OverflowError("packet size is too large")
    if size != 0:
      err_check(lib.av_new_packet(self.raw, cast[cint](size)))
  else:
    source = bytesource(input)
    size = source.length
    if size > csize_t(high(cint)):
      raise OverflowError("packet size is too large")
    if size != 0:
      # Create a buffer that references the source data directly.
      # _readonly is set when that data is borrowed from a read-only
      # Python object.
      self.readonly = not source.has_view or source.view.readonly != 0
      Py_INCREF(source)
      buf = lib.av_buffer_create(source.raw, size, pythonFree, cast[pointer](source), (if self.readonly: lib.AV_BUFFER_FLAG_READONLY else: 0))
      if buf == nil:
        Py_DECREF(source)
        raise MemoryError("Could not allocate AVBufferRef")

      self.raw.buf = buf
      self.raw.data = source.raw
      self.raw.size = cast[cint](size)
      self.unpadded = true

proc needsPadding*(packet: Packet): bool =
  ## Whether FFmpeg must get a padded copy of the data: see `refPadded`.
  packet.unpadded

proc refPadded*(packet: Packet, dst: ptr lib.AVPacket): cint =
  ## Like av_packet_ref(dst, packet.raw), for handing `packet` to code that
  ## reads its data (a decoder, a bitstream filter, a muxer): FFmpeg needs
  ## the data padded, so a packet borrowing Python memory is copied.
  if not packet.unpadded:
    return lib.av_packet_ref(dst, packet.raw)
  result = lib.av_new_packet(dst, packet.raw.size)   # zeroes the padding
  if result < 0:
    return
  memcpy(dst.data, packet.raw.data, cast[csize_t](packet.raw.size))
  result = lib.av_packet_copy_props(dst, packet.raw)
  if result < 0:
    lib.av_packet_unref(dst)

proc `=repr`(self: Packet): PyStr =
  &"<av.{self.className} of #{self.raw.stream_index}, dts={self.dts}, pts={self.pts}; {self.raw.size} bytes at 0x{builtins.id(self):x}>"

# Buffer protocol.
method bufSize(self: Packet): csize_t =
  csize_t(self.raw.size)

method bufPtr(self: Packet): pointer =
  self.raw.data

method bufWriteable(self: Packet): bool =
  not self.readonly

method bufExported(self: Packet, delta: cint) =
  self.exports += delta

proc rebaseTime*(self: Packet, dst: lib.AVRational) =
  if dst.num == 0:
    raise ValueError("Cannot rebase to zero time.")

  if self.raw.time_base.num == 0:
    self.raw.time_base = dst
    return
  if self.raw.time_base.num == dst.num and self.raw.time_base.den == dst.den:
    return
  lib.av_packet_rescale_ts(self.raw, self.raw.time_base, dst)
  self.raw.time_base = dst

proc rescale_ts(self: Packet, time_base: PyObject) {.def.} =
  ## Rescale the packet timestamps to a new time base.
  ##
  ## This rescales :attr:`pts`, :attr:`dts`, and :attr:`duration`, then updates
  ## :attr:`time_base`. If the current time base is unset, the timestamp values
  ## are unchanged and the new time base is assigned.
  ##
  ## :meth:`~av.container.OutputContainer.mux` already performs this operation
  ## automatically when necessary.
  ##
  ## Wraps :ffmpeg:`av_packet_rescale_ts`.
  if not (time_base of AVRational):
    raise TypeError("time_base must be an AVRational")

  var dst: lib.AVRational
  to_avrational(time_base, dst)
  self.rebaseTime(dst)

proc decode(self: Packet): PyList {.def.} =
  ## Send the packet's data to the decoder and return a list of
  ## :class:`.AudioFrame`, :class:`.VideoFrame`, :class:`.AssSubtitle` or
  ## :class:`.BitmapSubtitle`.
  let stream = self.itsStream
  if stream == nil:
    raise ValueError("Cannot decode a packet that has no stream")
  stream.decode(self)

proc stream_index(self: Packet): cint {.def, property.} =
  ## The index of :attr:`stream`, within its container.
  self.raw.stream_index

proc stream(self: Packet): OrNone[Stream] {.def, property.} =
  ## The :class:`Stream` this packet was demuxed from, or ``None``.
  self.itsStream

proc `stream=`(self: Packet, stream: OrNone[Stream]) {.def.} =
  if stream != nil:
    self.raw.stream_index = stream.index
  self.itsStream = stream

proc time_base(self: Packet): AVRational {.def, property.} =
  ## The unit of time (in fractional seconds) in which timestamps are expressed.
  from_avrational(self.raw.time_base)

proc `time_base=`(self: Packet, value: PyObject) {.def.} =
  to_avrational(value, self.raw.time_base)

proc pts(self: Packet): OrNone[PyInt] {.def, property.} =
  ## The presentation timestamp in :attr:`time_base` units for this packet.
  ##
  ## This is the time at which the packet should be shown to the user.
  if self.raw.pts != lib.AV_NOPTS_VALUE: self.raw.pts else: nil

proc `pts=`(self: Packet, v: PyObject) {.def.} =
  if v == nil:
    self.raw.pts = lib.AV_NOPTS_VALUE
  else:
    self.raw.pts = v

proc dts(self: Packet): OrNone[PyInt] {.def, property.} =
  ## The decoding timestamp in :attr:`time_base` units for this packet.
  if self.raw.dts != lib.AV_NOPTS_VALUE: self.raw.dts else: nil

proc `dts=`(self: Packet, v: PyObject) {.def.} =
  if v == nil:
    self.raw.dts = lib.AV_NOPTS_VALUE
  else:
    self.raw.dts = v

proc pos(self: Packet): OrNone[PyInt] {.def, property.} =
  ## The byte position of this packet within the :class:`.Stream`.
  ##
  ## Returns `None` if it is not known.
  if self.raw.pos != -1: self.raw.pos else: nil

proc size(self: Packet): cint {.def, property.} =
  ## The size in bytes of this packet's data.
  self.raw.size

proc duration(self: Packet): OrNone[PyInt] {.def, property.} =
  ## The duration in :attr:`time_base` units for this packet.
  ##
  ## Returns `None` if it is not known.
  if self.raw.duration != lib.AV_NOPTS_VALUE: self.raw.duration
  else: nil

proc `duration=`(self: Packet, v: PyObject) {.def.} =
  if v == nil:
    self.raw.duration = lib.AV_NOPTS_VALUE
  else:
    self.raw.duration = v

proc is_keyframe(self: Packet): PyBool {.def, property.} =
  ## Whether this packet contains a key frame.
  ##
  ## Wraps :ffmpeg:`AV_PKT_FLAG_KEY`.
  PyBool(self.raw.flags and lib.AV_PKT_FLAG_KEY)

proc `is_keyframe=`(self: Packet, v: PyObject) {.def.} =
  if v:
    self.raw.flags = self.raw.flags or lib.AV_PKT_FLAG_KEY
  else:
    self.raw.flags = self.raw.flags and not lib.AV_PKT_FLAG_KEY

proc is_corrupt(self: Packet): PyBool {.def, property.} =
  ## Whether this packet's content is corrupted.
  ##
  ## Wraps :ffmpeg:`AV_PKT_FLAG_CORRUPT`.
  PyBool(self.raw.flags and lib.AV_PKT_FLAG_CORRUPT)

proc `is_corrupt=`(self: Packet, v: PyObject) {.def.} =
  if v:
    self.raw.flags = self.raw.flags or lib.AV_PKT_FLAG_CORRUPT
  else:
    self.raw.flags = self.raw.flags and not lib.AV_PKT_FLAG_CORRUPT

proc is_discard(self: Packet): PyBool {.def, property.} =
  ## Whether this packet is required to maintain valid decoder state but
  ## is not needed for output, and should be dropped after decoding.
  ##
  ## Wraps :ffmpeg:`AV_PKT_FLAG_DISCARD`.
  PyBool(self.raw.flags and lib.AV_PKT_FLAG_DISCARD)

proc is_trusted(self: Packet): PyBool {.def, property.} =
  ## Whether this packet comes from a trusted source, allowing otherwise-unsafe
  ## constructs such as pointers to data outside the packet to be followed.
  ##
  ## Wraps :ffmpeg:`AV_PKT_FLAG_TRUSTED`.
  PyBool(self.raw.flags and lib.AV_PKT_FLAG_TRUSTED)

proc is_disposable(self: Packet): PyBool {.def, property.} =
  ## Whether this packet's frame can be discarded by the decoder, i.e. it
  ## is a non-reference frame.
  ##
  ## Wraps :ffmpeg:`AV_PKT_FLAG_DISPOSABLE`.
  PyBool(self.raw.flags and lib.AV_PKT_FLAG_DISPOSABLE)

proc opaque(self: Packet): PyObject {.def, property.} =
  ## Arbitrary user data attached to this packet, or ``None``.
  ##
  ## Carried through encoding and decoding when
  ## :attr:`CodecContext.copy_opaque` is set.
  if self.raw.opaque_ref isnot nil:
    opaque_container.get(cast[ptr cchar](self.raw.opaque_ref.data))
  else:
    nil

proc `opaque=`(self: Packet, v: PyObject) {.def.} =
  lib.av_buffer_unref(addr self.raw.opaque_ref)
  if v == nil:
    return
  self.raw.opaque_ref = opaque_container.add(v)

proc has_sidedata(self: Packet, dtype: PyStr): PyBool {.def.} =
  ## True if this packet has the specified side data
  ##
  ## :param dtype: side data type
  ## :type dtype: str
  lib.av_packet_side_data_get(self.raw.side_data, self.raw.side_data_elems, packet_sidedata_type_from_literal(dtype)) != nil

proc get_sidedata(self: Packet, dtype: PyStr): PacketSideData {.def.} =
  ## get a copy of the side data
  ##
  ## :param dtype: side data type (:meth:`~av.packet.PacketSideData.sidedata_types` for the full list of options)
  ## :type dtype: str
  ## :return: newly created copy of the side data if the side data of the
  ##          requested type is found in the packet, else an empty object
  ## :rtype: :class:`~av.packet.PacketSideData`
  PacketSideData.from_packet(self, dtype)

proc set_sidedata(self: Packet, sidedata: PacketSideData, move: bool = false) {.def.} =
  ## copy or move side data to this packet
  ##
  ## :param sidedata: Source packet side data
  ## :type sidedata: :class:`~av.packet.PacketSideData`
  ## :param move: If True, move the data from `sidedata` object, defaults to False
  ## :type move: bool
  sidedata.to_packet(self, move)

iterator iter_sidedata(self: Packet): Iterator[PacketSideData] {.def.} =
  ## iterate over side data of this packet.
  ##
  ## :yield: :class:`~av.packet.PacketSideData` object
  # The packet may change while this is suspended.
  var i: cint = 0
  while i < self.raw.side_data_elems:
    yield packetSidedataFromPacket(self.raw, self.raw.side_data[i].`type`)
    i += 1

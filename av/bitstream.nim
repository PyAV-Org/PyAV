import libav as lib
from av/packet import Packet, refPadded
from av/codec/codec import Codec
from av/error import err_check
from av/stream import Stream, assertOpen
from libc/errno import EAGAIN
export Packet

type BitStreamFilterContext* {.final.} = ref object of RootObj
  ## Initializes a bitstream filter: a way to directly modify packet data.
  ##
  ## Wraps :ffmpeg:`AVBSFContext`
  ##
  ## :param in_stream: Defines the input codec for the bitfilter. A :class:`.Stream`
  ##     copies the full input codec parameters, while a :class:`.Codec` or a codec-name
  ##     ``str`` only pins the input codec, which is all a codec-specific filter (such as
  ##     ``h264_mp4toannexb``) needs to initialize.
  ## :type in_stream: :class:`.Stream`, :class:`.Codec`, str, or None
  ## :param Stream out_stream: A stream whose codec is overwritten using the output parameters from the bitfilter.
  raw* {.exportc: "ptr".}: ptr lib.AVBSFContext

proc `=cinit`(self: BitStreamFilterContext, filter_description: PyObject, in_stream: PyUnion[Stream, Codec, PyStr, NoneType] = nil, out_stream: OrNone[Stream] = nil) =
  var res: cint
  let filterStr: ptr cchar = filter_description
  releaseGil:
    res = lib.av_bsf_list_parse_str(filterStr, addr self.raw)

  err_check(res)
  if in_stream of Stream:
    cast[Stream](in_stream).assertOpen()
    releaseGil:
      res = lib.avcodec_parameters_copy(self.raw.par_in, cast[Stream](in_stream).raw.codecpar)

    err_check(res)
    self.raw.time_base_in = cast[Stream](in_stream).raw.time_base
  elif in_stream != nil:
    # A Codec or codec name only pins the input codec, which is enough for
    # codec-specific filters (e.g. h264_mp4toannexb) to initialize.
    let codec: Codec = (if in_stream of Codec: in_stream else: Codec(in_stream))
    self.raw.par_in.codec_id = codec.raw.id
    self.raw.par_in.codec_type = codec.raw.`type`
  releaseGil:
    res = lib.av_bsf_init(self.raw)

  err_check(res)
  if out_stream != nil:
    out_stream.assertOpen()
    releaseGil:
      res = lib.avcodec_parameters_copy(out_stream.raw.codecpar, self.raw.par_out)

    err_check(res)
    # codecpar carries everything the muxer needs; a mux-only stream
    # (add_mux_stream) has no context to keep in sync.
    if out_stream.cctx != nil:
      discard lib.avcodec_parameters_to_context(out_stream.cctx.raw, out_stream.raw.codecpar)

proc `=destroy`(self: BitStreamFilterContext) =
  lib.av_bsf_free(addr self.raw)

method filter(self: BitStreamFilterContext, packet: OrNone[Packet] = nil): PyListOf[Packet] {.cpdef.} =
  ## Processes a packet based on the filter_description set during initialization.
  ## Multiple packets may be created.
  var res: cint
  var new_packet: Packet
  if packet == nil or (packet.raw.data == nil and packet.raw.side_data_elems == 0):
    # No packet, or an empty one, which FFmpeg reads as the end of the stream
    # (a reference to it would not be empty).
    releaseGil:
      res = lib.av_bsf_send_packet(self.raw, nil)
  else:
    # Send another reference to the packet: the filter takes the one it is
    # given, which would leave the caller's packet empty, and a buffer view
    # of it pointing at data the filter has taken.
    var tmp = lib.av_packet_alloc()
    if tmp == nil:
      raise MemoryError("Failed to allocate a packet")
    res = packet.refPadded(tmp)
    if res >= 0:
      # The filter reads timestamps in its input time base.
      if tmp.time_base.num != 0 and self.raw.time_base_in.num != 0:
        lib.av_packet_rescale_ts(tmp, tmp.time_base, self.raw.time_base_in)
        tmp.time_base = self.raw.time_base_in
      releaseGil:
        res = lib.av_bsf_send_packet(self.raw, tmp)
    lib.av_packet_free(addr tmp)   # unreferences it if the filter did not
  err_check(res)
  var output: PyListOf[Packet] = []
  while true:
    new_packet = Packet()
    releaseGil:
      res = lib.av_bsf_receive_packet(self.raw, new_packet.raw)

    if res == -EAGAIN or res == lib.AVERROR_EOF:
      return output
    err_check(res)
    if res != 0:
      return output
    # A filter can change the time base, but leaves the packet's as it was.
    if self.raw.time_base_out.num != 0:
      new_packet.raw.time_base = self.raw.time_base_out
    output.append(new_packet)

method flush(self: BitStreamFilterContext) {.cpdef, raises: [].} =
  ## Reset the internal state of the filter.
  ## Should be called e.g. when seeking.
  ## Can be used to make the filter usable again after draining it with EOF marker packet.
  lib.av_bsf_flush(self.raw)

proc get_filter_names(): PySetOf[PyStr] =
  var raw: ptr Const[lib.AVBitStreamFilter]
  var opaque: pointer = nil
  while true:
    raw = lib.av_bsf_iterate(addr opaque)
    if raw != nil:
      result.add(raw.name)
    else:
      break

let bitstream_filters_available = get_filter_names()

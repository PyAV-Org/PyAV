import libav as lib
from av/sidedata/sidedata import SideData
from py/`enum` import IntEnum
export SideData

type VideoEncParamsType {.pyclass.} = ref object of IntEnum
  NONE = lib.AV_VIDEO_ENC_PARAMS_NONE
  VP9 = lib.AV_VIDEO_ENC_PARAMS_VP9
  H264 = lib.AV_VIDEO_ENC_PARAMS_H264
  MPEG2 = lib.AV_VIDEO_ENC_PARAMS_MPEG2

type VideoEncParams* {.final.} = ref object of SideData

proc `=repr`(self: VideoEncParams): PyStr =
  &"<av.sidedata.VideoEncParams, nb_blocks={self.nb_blocks}, codec_type={self.codec_type}, qp={self.qp}>"

proc nb_blocks(self: VideoEncParams): cuint {.def, property.} =
  ## Number of blocks in the array
  ## May be 0, in which case no per-block information is present. In this case
  ## the values of blocks_offset / block_size are unspecified and should not
  ## be accessed.
  cast[ptr lib.AVVideoEncParams](self.raw.data).nb_blocks

proc blocks_offset(self: VideoEncParams): csize_t {.def, property.} =
  ## Offset in bytes from the beginning of this structure at which the array of blocks starts.
  cast[ptr lib.AVVideoEncParams](self.raw.data).blocks_offset

proc block_size(self: VideoEncParams): csize_t {.def, property.} =
  ## Size of each block in bytes. May not match sizeof(AVVideoBlockParams).
  cast[ptr lib.AVVideoEncParams](self.raw.data).block_size

proc codec_type(self: VideoEncParams): VideoEncParamsType {.def, property.} =
  ## Type of the parameters (the codec they are used with).
  let t: lib.AVVideoEncParamsType = cast[ptr lib.AVVideoEncParams](self.raw.data).`type`
  VideoEncParamsType(cast[cint](t))

proc qp(self: VideoEncParams): int32 {.def, property.} =
  ## Base quantisation parameter for the frame. The final quantiser for a
  ## given block in a given plane is obtained from this value, possibly
  ## combined with `delta_qp` and the per-block delta in a manner
  ## documented for each type.
  cast[ptr lib.AVVideoEncParams](self.raw.data).qp

proc delta_qp(self: VideoEncParams): PyList {.def, property.} =
  ## Quantisation parameter offset from the base (per-frame) qp for a given
  ## plane (first index) and AC/DC coefficients (second index).
  let p = cast[ptr lib.AVVideoEncParams](self.raw.data)
  result = PyList()
  for i in 0 ..< 4:
    result.add [p.delta_qp[i][0], p.delta_qp[i][1]]

proc block_params(self: VideoEncParams, idx: PyObject): VideoBlockParams {.def.} =
  ## Get the encoding parameters for a given block
  # Validate given index
  if idx < 0 or idx >= self.nb_blocks:
    raise ValueError("Expected idx in range [0, nb_blocks)")

  VideoBlockParams(self, idx)

proc qp_map(self: VideoEncParams): PyObject {.def.} =
  ## Convenience method that creates a 2-D map with the quantization parameters per macroblock.
  ## Only for MPEG2 and H264 encoded videos.
  import py/numpy as np
  let mbH = (self.frame.raw.height + 15) div 16
  let mbW = (self.frame.raw.width + 15) div 16
  let nbMb = mbH * mbW
  var blockIdx, x, y: cint
  var `block`: VideoBlockParams
  if self.nb_blocks != cuint(nbMb):
    raise RuntimeError("Expected frame size to match number of blocks in side data")

  var `type`: lib.AVVideoEncParamsType = cast[ptr lib.AVVideoEncParams](self.raw.data).`type`
  if `type` != lib.AVVideoEncParamsType.AV_VIDEO_ENC_PARAMS_MPEG2 and `type` != lib.AVVideoEncParamsType.AV_VIDEO_ENC_PARAMS_H264:
    raise ValueError("Expected MPEG2 or H264")

  # Create a 2-D map with the number of macroblocks
  result = np.empty((mbH, mbW), dtype = np.int32)
  # Fill map with quantization parameter per macroblock
  for blockIdx in 0 ..< nbMb:
    `block` = VideoBlockParams(self, blockIdx)
    y = `block`.src_y div 16
    x = `block`.src_x div 16
    result[y, x] = self.qp + `block`.delta_qp

type VideoBlockParams* {.final.} = ref object of RootObj
  parent: VideoEncParams
  raw {.exportc: "ptr".}: ptr lib.AVVideoBlockParams

proc `=cinit`(self: VideoBlockParams, video_enc_params: VideoEncParams, idx: cint) =
  if idx < 0 or cuint(idx) >= video_enc_params.nb_blocks:
    raise ValueError("Expected idx in range [0, nb_blocks)")

  # self.ptr points into the parent's side data, so keep it alive.
  self.parent = video_enc_params
  let base = cast[ptr uint8](video_enc_params.raw.data)
  let offset: Py_ssize_t = video_enc_params.blocks_offset + idx * video_enc_params.block_size
  self.raw = cast[ptr lib.AVVideoBlockParams](base + offset)

proc `=repr`(self: VideoBlockParams): PyStr =
  &"<av.sidedata.VideoBlockParams, src=({self.src_x}, {self.src_y}), size={self.w}x{self.h}, delta_qp={self.delta_qp}>"

proc src_x(self: VideoBlockParams): cint {.def, property.} =
  ## Horizontal distance in luma pixels from the top-left corner of the visible frame
  ## to the top-left corner of the block.
  ## Can be negative if top/right padding is present on the coded frame.
  self.raw.src_x

proc src_y(self: VideoBlockParams): cint {.def, property.} =
  ## Vertical distance in luma pixels from the top-left corner of the visible frame
  ## to the top-left corner of the block.
  ## Can be negative if top/right padding is present on the coded frame.
  self.raw.src_y

proc w(self: VideoBlockParams): cint {.def, property.} =
  ## Width of the block in luma pixels
  self.raw.w

proc h(self: VideoBlockParams): cint {.def, property.} =
  ## Height of the block in luma pixels
  self.raw.h

proc delta_qp(self: VideoBlockParams): int32 {.def, property.} =
  ## Difference between this block's final quantization parameter and the
  ## corresponding per-frame value.
  self.raw.delta_qp

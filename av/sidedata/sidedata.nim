import libav as lib
from av/buffer import Buffer
from av/frame import Frame
from py/collections/abc import Mapping
from py/`enum` import Enum
from libc/stdint import uintptr_t
from av/sidedata/encparams import VideoEncParams
from av/sidedata/motionvectors import MotionVectors
export Buffer, Frame

type Type {.pyclass.} = ref object of Enum
  ## Enum class representing different types of frame data in audio/video processing.
  ## Values are mapped to corresponding AV_FRAME_DATA constants from FFmpeg.
  ##
  ## From: https://github.com/FFmpeg/FFmpeg/blob/master/libavutil/frame.h
  PANSCAN = lib.AV_FRAME_DATA_PANSCAN
  A53_CC = lib.AV_FRAME_DATA_A53_CC
  STEREO3D = lib.AV_FRAME_DATA_STEREO3D
  MATRIXENCODING = lib.AV_FRAME_DATA_MATRIXENCODING
  DOWNMIX_INFO = lib.AV_FRAME_DATA_DOWNMIX_INFO
  REPLAYGAIN = lib.AV_FRAME_DATA_REPLAYGAIN
  DISPLAYMATRIX = lib.AV_FRAME_DATA_DISPLAYMATRIX
  AFD = lib.AV_FRAME_DATA_AFD
  MOTION_VECTORS = lib.AV_FRAME_DATA_MOTION_VECTORS
  SKIP_SAMPLES = lib.AV_FRAME_DATA_SKIP_SAMPLES
  AUDIO_SERVICE_TYPE = lib.AV_FRAME_DATA_AUDIO_SERVICE_TYPE
  MASTERING_DISPLAY_METADATA = lib.AV_FRAME_DATA_MASTERING_DISPLAY_METADATA
  GOP_TIMECODE = lib.AV_FRAME_DATA_GOP_TIMECODE
  SPHERICAL = lib.AV_FRAME_DATA_SPHERICAL
  CONTENT_LIGHT_LEVEL = lib.AV_FRAME_DATA_CONTENT_LIGHT_LEVEL
  ICC_PROFILE = lib.AV_FRAME_DATA_ICC_PROFILE
  S12M_TIMECODE = lib.AV_FRAME_DATA_S12M_TIMECODE
  DYNAMIC_HDR_PLUS = lib.AV_FRAME_DATA_DYNAMIC_HDR_PLUS
  REGIONS_OF_INTEREST = lib.AV_FRAME_DATA_REGIONS_OF_INTEREST
  VIDEO_ENC_PARAMS = lib.AV_FRAME_DATA_VIDEO_ENC_PARAMS
  SEI_UNREGISTERED = lib.AV_FRAME_DATA_SEI_UNREGISTERED
  FILM_GRAIN_PARAMS = lib.AV_FRAME_DATA_FILM_GRAIN_PARAMS
  DETECTION_BBOXES = lib.AV_FRAME_DATA_DETECTION_BBOXES
  DOVI_RPU_BUFFER = lib.AV_FRAME_DATA_DOVI_RPU_BUFFER
  DOVI_METADATA = lib.AV_FRAME_DATA_DOVI_METADATA
  DYNAMIC_HDR_VIVID = lib.AV_FRAME_DATA_DYNAMIC_HDR_VIVID
  AMBIENT_VIEWING_ENVIRONMENT = lib.AV_FRAME_DATA_AMBIENT_VIEWING_ENVIRONMENT
  VIDEO_HINT = lib.AV_FRAME_DATA_VIDEO_HINT
  LCEVC = lib.AV_FRAME_DATA_LCEVC
  VIEW_ID = lib.AV_FRAME_DATA_VIEW_ID
  THREE_D_REFERENCE_DISPLAYS = lib.AV_FRAME_DATA_3D_REFERENCE_DISPLAYS
  EXIF = lib.AV_FRAME_DATA_EXIF

proc `_ missing _`(cls: typedesc[Type], value: PyObject): PyObject {.classmethod.} =
  ## Name types added by an FFmpeg newer than the one PyAV was written against.
  ##
  ## The members above only cover what the oldest supported FFmpeg defines,
  ## so a frame decoded by a newer one can carry a type that is not here.
  ## Give it an ``UNKNOWN_<value>`` member instead of raising ``ValueError``
  ## and taking :attr:`av.Frame.side_data` down with it.
  if not (value of PyInt):
    return nil
  let member = PyObject.`=new`(cls)
  member.`_ name _` = &"UNKNOWN_{value}"
  member.`_ value _` = value
  cls.`_ value2member_map _`.setdefault(value, member)

proc wrap_side_data*(frame: Frame, index: cint): SideData =
  if frame.raw.side_data[index].`type` == lib.AV_FRAME_DATA_MOTION_VECTORS:
    result = new(MotionVectors)
  elif frame.raw.side_data[index].`type` == lib.AV_FRAME_DATA_VIDEO_ENC_PARAMS:
    result = new(VideoEncParams)
  else:
    result = new(SideData)
  result.setup(frame, index)

proc get_display_rotation*(frame: Frame): cint =
  for i in 0 ..< frame.raw.nb_side_data:
    if frame.raw.side_data[i].`type` == lib.AV_FRAME_DATA_DISPLAYMATRIX:
      return PyInt(lib.av_display_rotation_get(cast[ptr Const[int32]](frame.raw.side_data[i].data)))
  0

type SideData* {.noPythonNew.} = ref object of Buffer
  frame*: Frame
  raw* {.exportc: "ptr".}: ptr lib.AVFrameSideData
  itsEntry: lib.AVFrameSideData
    ## A copy of the frame's entry, with its own reference to the data:
    ## the frame frees its entries when it is unreferenced or made writable.

proc setup*(self: SideData, frame: Frame, index: cint) =
  self.frame = frame
  self.itsEntry = frame.raw.side_data[index][]
  self.itsEntry.metadata = nil   # the frame's entry owns and frees it
  if self.itsEntry.buf != nil:
    self.itsEntry.buf = lib.av_buffer_ref(self.itsEntry.buf)
    if self.itsEntry.buf == nil:
      raise MemoryError("Could not reference side data")
  self.raw = addr self.itsEntry

proc `=destroy`(self: SideData) =
  lib.av_buffer_unref(addr self.itsEntry.buf)

method bufSize(self: SideData): csize_t =
  self.raw.size

method bufPtr(self: SideData): pointer =
  self.raw.data

method bufWriteable(self: SideData): bool =
  false

proc `=repr`(self: SideData): PyStr =
  &"<av.sidedata.{self.className} {self.raw.size} bytes of {self.`type`} at 0x{cast[uintptr_t](self.raw.data):0x}>"

proc `type`(self: SideData): Type {.def, property.} =
  ## The :class:`Type` identifying what kind of side data this is.
  Type(self.raw.`type`)

type `_ SideDataContainer`* = ref object of RootObj
  frame*: Frame
  byIndex*: PyListOf[SideData]
  byType*: PyDict

proc `=cinit`(self: `_ SideDataContainer`, frame: Frame) =
  self.frame = frame
  self.byIndex = []
  self.byType = {:}
  var data: SideData
  for i in 0 ..< self.frame.raw.nb_side_data:
    data = wrap_side_data(frame, i)
    self.byIndex.append(data)
    self.byType[data.`type`] = data

proc len(self: `_ SideDataContainer`): int =
  len(self.byType)

iterator items(self: `_ SideDataContainer`): PyObject =
  ## Iterate the :class:`Type` keys, as a mapping must.
  ##
  ## The values are reachable positionally too, via an integer or a slice.
  for key in self.byType:
    yield key

proc `[]`(self: `_ SideDataContainer`, key: PyObject): PyObject =
  if isinstance(key, slice):
    # Typed as list[SideData], so slice through an untyped alias.
    let entries: PyObject = self.byIndex
    return entries[key]
  if key of PyInt:
    return self.byIndex[key]
  if isinstance(key, PyStr): self.byType[Type[key]]
  else: self.byType[key]

# Mapping's get() and __contains__ only catch KeyError, but an integer key
# is a position and raises IndexError.
proc contains(self: `_ SideDataContainer`, key: PyObject): bool =
  try:
    discard self[key]
  except KeyError, IndexError:
    return false
  true

proc get(self: `_ SideDataContainer`, key: PyObject, default: PyObject = nil): PyObject {.def.} =
  ## Like :meth:`dict.get`, but also returns `default` for an out-of-range
  ## integer index or slice.
  try:
    return self[key]
  except KeyError, IndexError:
    return default

proc remove(self: `_ SideDataContainer`, key: PyObject) {.def.} =
  ## Remove the side data of a :class:`Type`, or of its name, from the frame.
  ##
  ## Raises :exc:`KeyError` when the frame has none of it. A
  ## :class:`SideData` taken before keeps its data.
  ##
  ## This is a wrapper around :ffmpeg:`av_frame_remove_side_data`.
  let kind: PyObject = if isinstance(key, PyStr): Type[key] else: key
  let entry: SideData = self.byType[kind]
  lib.av_frame_remove_side_data(self.frame.raw, entry.raw.`type`)
  discard self.byType.pop(kind)
  var kept: PyListOf[SideData] = []
  for data in self.byIndex:
    if data.raw.`type` != entry.raw.`type`:
      kept.append(data)
  self.byIndex = kept

type SideDataContainer {.pyclass, bases: [`_ SideDataContainer`, Mapping].} = ref object
  ## The side data of a frame, as :attr:`Frame.side_data <av.frame.Frame.side_data>`
  ## gives it: a mapping from :class:`Type` to :class:`SideData`. A name, an
  ## integer index, or a slice are keys too.

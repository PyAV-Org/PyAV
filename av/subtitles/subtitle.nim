import libav as lib
from cpython import PyBuffer_FillInfo, PyBytes_FromString
from cpython/buffer import Py_buffer
from libc/string import memcpy

type SubtitleProxy* {.final.} = ref object of RootObj
  struct*: lib.AVSubtitle

proc `=destroy`(self: SubtitleProxy) =
  lib.avsubtitle_free(addr self.struct)

var cinitBypassSentinel: PyObject = PyObject()
type SubtitleSet* {.final.} = ref object of RootObj
  ## A :class:`SubtitleSet` can contain many :class:`Subtitle` objects.
  ##
  ## Wraps :ffmpeg:`AVSubtitle`.
  proxy*: SubtitleProxy
  rects* {.readonly.}: PyTuple

proc `=cinit`(self: SubtitleSet, proxy_or_sentinel: PyObject = nil) =
  if proxy_or_sentinel is cinitBypassSentinel:
    # Creating empty SubtitleSet for encoding
    self.proxy = SubtitleProxy()
    self.rects = ()
  elif proxy_or_sentinel of SubtitleProxy:
    # Creating from decoded subtitle
    self.proxy = proxy_or_sentinel
    var rects = PyList()
    for i in 0 ..< self.proxy.struct.num_rects:
      rects.add build_subtitle(self, cint(i))
    self.rects = PyTuple(rects)
  else:
    raise TypeError("SubtitleSet requires a SubtitleProxy or use SubtitleSet.create()")

proc create(_: typedesc[SubtitleSet], text: PyBytes, start, `end`: PyInt, pts: PyInt = 0, subtitle_format: PyInt = 1): SubtitleSet {.def.} =
  ## Create a SubtitleSet for encoding.
  ##
  ## :param text: The subtitle text in ASS dialogue format
  ##     (e.g. ``b"0,0,Default,,0,0,0,,Hello World"``)
  ## :param start: Start display time as offset from pts (typically 0)
  ## :param end: End display time as offset from pts (i.e., duration)
  ## :param pts: Presentation timestamp in stream time_base units
  ## :param subtitle_format: Subtitle format (default 1 for text)
  ## :return: A SubtitleSet ready for encoding
  ##
  ## .. note::
  ##     All timing values should be in stream time_base units.
  ##     For MKV (time_base=1/1000), units are milliseconds.
  ##     For MP4 (time_base=1/1000000), units are microseconds.
  result = SubtitleSet(cinitBypassSentinel)
  result.proxy.struct.format = subtitle_format
  result.proxy.struct.start_display_time = start
  result.proxy.struct.end_display_time = `end`
  result.proxy.struct.pts = pts
  result.proxy.struct.num_rects = 1
  result.proxy.struct.rects = cast[ptr ptr lib.AVSubtitleRect](lib.av_mallocz(sizeof(ptr lib.AVSubtitleRect)))
  if result.proxy.struct.rects == nil:
    raise MemoryError("Failed to allocate subtitle rects array")

  let rect = cast[ptr lib.AVSubtitleRect](lib.av_mallocz(sizeof(lib.AVSubtitleRect)))
  if rect == nil:
    lib.av_free(result.proxy.struct.rects)
    result.proxy.struct.rects = nil
    raise MemoryError("Failed to allocate subtitle rect")

  result.proxy.struct.rects[0] = rect
  rect.x = 0
  rect.y = 0
  rect.w = 0
  rect.h = 0
  rect.nb_colors = 0
  rect.`type` = lib.SUBTITLE_ASS
  rect.text = nil
  rect.flags = 0
  let textLen = len(text)
  rect.ass = cast[ptr cchar](lib.av_malloc(csize_t(textLen + 1)))
  if rect.ass == nil:
    raise MemoryError("Failed to allocate subtitle text")

  memcpy(rect.ass, cast[ptr cchar](text), csize_t(textLen))
  rect.ass[textLen] = 0
  result.rects = (AssSubtitle(result, 0),)

proc `=repr`(self: SubtitleSet): PyStr =
  &"<{self.classModule}.{self.className} at 0x{builtins.id(self):x}>"

proc format(self: SubtitleSet): uint16 {.def, property.} =
  ## ``0`` for graphics-based subtitles.
  ##
  ## Wraps :ffmpeg:`AVSubtitle.format`.
  self.proxy.struct.format

proc `format=`(self: SubtitleSet, value: PyInt) {.def.} =
  self.proxy.struct.format = value

proc start_display_time(self: SubtitleSet): uint32 {.def, property.} =
  ## Time this subtitle should start being shown, in milliseconds relative
  ## to the packet's PTS.
  ##
  ## Wraps :ffmpeg:`AVSubtitle.start_display_time`.
  self.proxy.struct.start_display_time

proc `start_display_time=`(self: SubtitleSet, value: PyInt) {.def.} =
  self.proxy.struct.start_display_time = value

proc end_display_time(self: SubtitleSet): uint32 {.def, property.} =
  ## Time this subtitle should stop being shown, in milliseconds relative
  ## to the packet's PTS.
  ##
  ## Wraps :ffmpeg:`AVSubtitle.end_display_time`.
  self.proxy.struct.end_display_time

proc `end_display_time=`(self: SubtitleSet, value: PyInt) {.def.} =
  self.proxy.struct.end_display_time = value

proc pts(self: SubtitleSet): int64 {.def, property.} =
  ## Same as packet pts, in av.time_base.
  self.proxy.struct.pts

proc `pts=`(self: SubtitleSet, value: PyInt) {.def.} =
  self.proxy.struct.pts = value

proc len(self: SubtitleSet): int =
  len(self.rects)

iterator items(self: SubtitleSet): PyObject =
  for rect in self.rects:
    yield rect

proc `[]`(self: SubtitleSet, i: PyObject): PyObject =
  self.rects[i]

proc build_subtitle(subtitle: SubtitleSet, index: cint): Subtitle =
  ## Build an av.Stream for an existing AVStream.
  ##
  ## The AVStream MUST be fully constructed and ready for use before this is called.
  if index < 0 or cast[cuint](index) >= subtitle.proxy.struct.num_rects:
    raise ValueError("subtitle rect index out of range")

  let raw: ptr lib.AVSubtitleRect = subtitle.proxy.struct.rects[index]
  if raw.`type` == lib.SUBTITLE_BITMAP:
    return BitmapSubtitle(subtitle, index)
  if raw.`type` == lib.SUBTITLE_ASS or raw.`type` == lib.SUBTITLE_TEXT:
    return AssSubtitle(subtitle, index)
  raise ValueError(&"unknown subtitle type {raw.`type`!r}")

type Subtitle* = ref object of RootObj
  ## An abstract base class for each concrete type of subtitle.
  ## Wraps :ffmpeg:`AVSubtitleRect`
  proxy: SubtitleProxy
  raw {.exportc: "ptr".}: ptr lib.AVSubtitleRect
  `type`* {.readonly.}: PyBytes

proc `=cinit`(self: Subtitle, subtitle: SubtitleSet, index: cint) =
  if index < 0 or cast[cuint](index) >= subtitle.proxy.struct.num_rects:
    raise ValueError("subtitle rect index out of range")

  self.proxy = subtitle.proxy
  self.raw = self.proxy.struct.rects[index]
  if self.raw.`type` == lib.SUBTITLE_NONE:
    self.`type` = b"none"
  elif self.raw.`type` == lib.SUBTITLE_BITMAP:
    self.`type` = b"bitmap"
  elif self.raw.`type` == lib.SUBTITLE_TEXT:
    self.`type` = b"text"
  elif self.raw.`type` == lib.SUBTITLE_ASS:
    self.`type` = b"ass"
  else:
    raise ValueError(&"unknown subtitle type {self.raw.`type`!r}")

proc `=repr`(self: Subtitle): PyStr =
  &"<av.{self.className} at 0x{builtins.id(self):x}>"

type BitmapSubtitle* {.final.} = ref object of Subtitle
  planes* {.readonly.}: PyObject

proc `=cinit`(self: BitmapSubtitle, subtitle: SubtitleSet, index: cint) =
  var planes = PyList()
  for i in 0 ..< 4:
    if self.raw.linesize[i]:
      planes.add BitmapSubtitlePlane(self, i)
  self.planes = PyTuple(planes)

proc `=repr`(self: BitmapSubtitle): PyStr =
  &"<{self.classModule}.{self.className} {self.width}x{self.height} at {self.x},{self.y}; at 0x{builtins.id(self):x}>"

proc x(self: BitmapSubtitle): cint {.def, property.} =
  self.raw.x

proc y(self: BitmapSubtitle): cint {.def, property.} =
  self.raw.y

proc width(self: BitmapSubtitle): cint {.def, property.} =
  self.raw.w

proc height(self: BitmapSubtitle): cint {.def, property.} =
  self.raw.h

proc nb_colors(self: BitmapSubtitle): cint {.def, property.} =
  ## Number of colors in the palette, for a paletted bitmap.
  self.raw.nb_colors

proc len(self: BitmapSubtitle): int =
  len(self.planes)

iterator items(self: BitmapSubtitle): PyObject =
  for plane in self.planes:
    yield plane

proc `[]`(self: BitmapSubtitle, i: PyObject): PyObject =
  self.planes[i]

type BitmapSubtitlePlane* {.final.} = ref object of RootObj
  subtitle* {.readonly.}: BitmapSubtitle
  index* {.readonly.}: cint
  buffer_size* {.readonly.}: clong
  buffer: pointer

proc `=cinit`(self: BitmapSubtitlePlane, subtitle: BitmapSubtitle, index: cint) =
  if index < 0 or index >= 4:
    raise ValueError("BitmapSubtitles have only 4 planes")

  if subtitle.raw.linesize[index] == 0:
    raise ValueError("plane does not exist")

  self.subtitle = subtitle
  self.index = index
  self.buffer_size = subtitle.raw.w * subtitle.raw.h
  self.buffer = cast[pointer](subtitle.raw.data[index])

# New-style buffer support.
proc `=getbuffer`(self: BitmapSubtitlePlane, view: ptr Py_buffer, flags: cint) =
  PyBuffer_FillInfo(view, self, self.buffer, self.buffer_size, 0, flags)

type AssSubtitle {.final.} = ref object of Subtitle
  ## Represents an ASS/Text subtitle format, as opposed to a bitmap Subtitle format.

proc `=repr`(self: AssSubtitle): PyStr =
  &"<av.AssSubtitle {self.dialogue!r} at 0x{builtins.id(self):x}>"

proc ass(self: AssSubtitle): PyBytes {.def, property.} =
  ## Returns the subtitle in the ASS/SSA format. Used by the vast majority of subtitle formats.
  if self.raw.ass isnot nil: PyBytes_FromString(self.raw.ass)
  else: b""

proc dialogue(self: AssSubtitle): PyBytes {.def, property.} =
  ## Extract the plain text from the ASS dialogue line.
  ##
  ## Override tags and comments (``{...}`` blocks) are removed, ``\N``
  ## becomes a newline, ``\n`` and ``\h`` become a space, and ``\{``
  ## and ``\}`` become literal braces. A ``{`` with no closing ``}`` is
  ## kept as literal text.
  let assText: PyBytes = self.ass
  let textLen: Py_ssize_t = len(assText)
  let text: ptr cchar = assText
  # A `{` opens an override block only when a `}` follows somewhere; knowing
  # the last one up front avoids searching ahead from every `{`.
  let lastClose: Py_ssize_t = assText.rfind(b"}")
  var resultValue: bytearray = bytearray()
  var
    i: Py_ssize_t = 0
    curChar: cchar
    nextChar: cchar
    commaCount: int8 = 0
    state: bool = false

  while commaCount < 8 and i < textLen:
    if text[i] == ',':
      commaCount += 1
    i += 1

  while i < textLen:
    curChar = text[i]
    nextChar = (if i + 1 >= textLen: '\0' else: text[i + 1])

    if not state and curChar == '\\' and nextChar == 'N':
      # `\N` is a hard line break.
      resultValue.append(cuchar('\n'))
      i += 2
    elif not state and curChar == '\\' and nextChar in {'n', 'h'}:
      # `\n` (soft break) and `\h` (non-breaking space) collapse to a space.
      resultValue.append(cuchar(' '))
      i += 2
    elif not state and curChar == '\\' and nextChar in {'{', '}'}:
      # libass reads `\{` and `\}` as literal braces, never as a block.
      resultValue.append(cuchar(nextChar))
      i += 2
    else:
      if not state:
        if curChar == '{' and i < lastClose:
          state = true
        else:
          resultValue.append(cuchar(curChar))
      elif curChar == '}':
        state = false
      i += 1
  PyBytes(resultValue)

proc text(self: AssSubtitle): PyBytes {.def, property.} =
  ## Rarely used attribute. You're probably looking for dialogue.
  if self.raw.text isnot nil: PyBytes_FromString(self.raw.text) else: b""

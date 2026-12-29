import libav as lib
from av/codec/hwaccel import HWAccel
from av/container/pyio import PyIOFile, heldPyIO, pyio_close_custom_gil, pyio_close_gil
from av/container/streams import StreamContainer
from av/dictionary import Dictionary, value_to_str
from av/format import ContainerFormat, build_container_format
from av/stream import Stream
import py/os
from py/`enum` import Flag, IntEnum
from av/container/core import timeout_info
from av/container/input import InputContainer
from av/container/output import OutputContainer
from av/error import err_check, stash_exception
from av/rational import from_avrational
from av/utils import avdict_to_dict, dict_to_avdict, to_avrational
from py/cython/operator import dereference
from py/av/dictionary import warn_unused_options
from py/av/error import ContainerTimeoutError, ExitError
from py/av/logging import Capture as LogCapture
export HWAccel, PyIOFile, StreamContainer, Dictionary, ContainerFormat, Stream

type timeout_info* {.ctypedef.} = object
  start_time*: cdouble
  timeout*: cdouble

type AVChapterPtrPtr = ptr ptr lib.AVChapter
# FFmpeg's monotonic clock, in seconds. Unlike time.monotonic(), it needs
# no GIL, and FFmpeg calls interrupt_cb many times for each read.
proc monotonic(): cdouble {.nogil, inline.} =
  cdouble(lib.av_gettime_relative()) / 1_000_000.0

proc interrupt_cb(p: pointer): cint {.cdecl, nogil, raises: [].} =
  let info: timeout_info = dereference(cast[ptr timeout_info](p))
  if info.timeout < 0:
    # timeout < 0 means no timeout
    return 0
  if monotonic() > info.start_time + info.timeout: 1 else: 0

proc pyav_io_open(s: ptr lib.AVFormatContext, pb: ptr ptr lib.AVIOContext, url: ptr Const[cchar], flags: cint, options: ptr ptr lib.AVDictionary): cint {.cdecl, nogil, raises: [].} =
  acquireGil:
    return pyav_io_open_gil(s, pb, url, flags, options)

proc pyav_io_open_gil(s: ptr lib.AVFormatContext, pb: ptr ptr lib.AVIOContext, url: ptr Const[cchar], flags: cint, options: ptr ptr lib.AVDictionary): cint {.raises: [].} =
  var container: Container
  var file: PyObject
  var pyio_file: PyIOFile
  try:
    container = cast[Container](dereference(s).opaque)
    var options_dict: PyObject
    if options isnot nil:
      options_dict = avdict_to_dict(dereference(cast[ptr ptr lib.AVDictionary](options)))
    else:
      options_dict = {:}
    file = container.io_open((if url isnot nil: cast[PyStr](url) else: ""), flags, options_dict)
    pyio_file = PyIOFile(file, container.buffer_size, (flags and lib.AVIO_FLAG_WRITE) != 0)
    container.open_files[cast[int64](pyio_file.iocontext.opaque)] = pyio_file
    pyio_file.heldByFFmpeg = true
    pyio_file.heldNext = container.heldFiles
    container.heldFiles = pyio_file
    pb[0] = pyio_file.iocontext
    return 0
  except Exception:
    return stash_exception()

proc pyav_io_close(s: ptr lib.AVFormatContext, pb: ptr lib.AVIOContext): cint {.cdecl, nogil, raises: [].} =
  acquireGil:
    return pyav_io_close_gil(s, pb)

proc pyav_io_close_gil(s: ptr lib.AVFormatContext, pb: ptr lib.AVIOContext): cint {.raises: [].} =
  var container: Container
  try:
    container = cast[Container](dereference(s).opaque)
    let held = heldPyIO(pb)
    if held != nil:
      # (`open_files` may have been emptied by the GC; the container's
      # `heldFiles` kept `held` alive all the same.)
      result = container.closeHeld(held)
    else:
      result = pyio_close_gil(pb)
  except Exception:
    stash_exception()
    result = lib.AVERROR_UNKNOWN  # Or another appropriate error code

proc freeChapterArray(chapters: ptr AVChapterPtrPtr, count: Py_ssize_t) {.nogil, raises: [].} =
  if chapters[0] != nil:
    for i in 0 ..< count:
      if chapters[0][i] != nil:
        if chapters[0][i].metadata != nil:
          lib.av_dict_free(addr chapters[0][i].metadata)
        lib.av_freep(cast[ptr pointer](addr chapters[0][i]))
    lib.av_freep(cast[ptr pointer](chapters))

proc freeChapters(ctx: ptr lib.AVFormatContext) {.nogil, raises: [].} =
  freeChapterArray(addr ctx.chapters, Py_ssize_t(ctx.nb_chapters))
  ctx.nb_chapters = 0

# fmt: off
type Flags {.pyclass.} = ref object of Flag
  gen_pts {.annotation: "Generate missing pts even if it requires parsing future frames.".} = lib.AVFMT_FLAG_GENPTS
  ign_idx {.annotation: "Ignore index.".} = lib.AVFMT_FLAG_IGNIDX
  non_block {.annotation: "Do not block when reading packets from input.".} = lib.AVFMT_FLAG_NONBLOCK
  ign_dts {.annotation: "Ignore DTS on frames that contain both DTS & PTS.".} = lib.AVFMT_FLAG_IGNDTS
  no_fillin {.annotation: "Do not infer any values from other values, just return what is stored in the container.".} = lib.AVFMT_FLAG_NOFILLIN
  no_parse {.annotation: "Do not use AVParsers, you also must set AVFMT_FLAG_NOFILLIN as the fill in code works on frames and no parsing -> no frames. Also seeking to frames can not work if parsing to find frame boundaries has been disabled.".} = lib.AVFMT_FLAG_NOPARSE
  no_buffer {.annotation: "Do not buffer frames when possible.".} = lib.AVFMT_FLAG_NOBUFFER
  custom_io {.annotation: "The caller has supplied a custom AVIOContext, don't avio_close() it.".} = lib.AVFMT_FLAG_CUSTOM_IO
  discard_corrupt {.annotation: "Discard frames marked corrupted.".} = lib.AVFMT_FLAG_DISCARD_CORRUPT
  flush_packets {.annotation: "Flush the AVIOContext every packet.".} = lib.AVFMT_FLAG_FLUSH_PACKETS
  bitexact {.annotation: "When muxing, try to avoid writing any random/volatile data to the output. This includes any random IDs, real-time timestamps/dates, muxer version, etc. This flag is mainly intended for testing.".} = lib.AVFMT_FLAG_BITEXACT
  sort_dts {.annotation: "Try to interleave outputted packets by dts (using this flag can slow demuxing down).".} = lib.AVFMT_FLAG_SORT_DTS
  fast_seek {.annotation: "Enable fast, but inaccurate seeks for some formats.".} = lib.AVFMT_FLAG_FAST_SEEK
  auto_bsf {.annotation: "Add bitstream filters as requested by the muxer.".} = lib.AVFMT_FLAG_AUTO_BSF

type AudioCodec {.pyclass.} = ref object of IntEnum
  ## Enumeration for audio codec IDs.
  none = lib.AV_CODEC_ID_NONE  # No codec.
  pcm_alaw = lib.AV_CODEC_ID_PCM_ALAW  # PCM A-law.
  pcm_bluray = lib.AV_CODEC_ID_PCM_BLURAY  # PCM Blu-ray.
  pcm_dvd = lib.AV_CODEC_ID_PCM_DVD  # PCM DVD.
  pcm_f16le = lib.AV_CODEC_ID_PCM_F16LE  # PCM F16 little-endian.
  pcm_f24le = lib.AV_CODEC_ID_PCM_F24LE  # PCM F24 little-endian.
  pcm_f32be = lib.AV_CODEC_ID_PCM_F32BE  # PCM F32 big-endian.
  pcm_f32le = lib.AV_CODEC_ID_PCM_F32LE  # PCM F32 little-endian.
  pcm_f64be = lib.AV_CODEC_ID_PCM_F64BE  # PCM F64 big-endian.
  pcm_f64le = lib.AV_CODEC_ID_PCM_F64LE  # PCM F64 little-endian.
  pcm_lxf = lib.AV_CODEC_ID_PCM_LXF  # PCM LXF.
  pcm_mulaw = lib.AV_CODEC_ID_PCM_MULAW  # PCM μ-law.
  pcm_s16be = lib.AV_CODEC_ID_PCM_S16BE  # PCM signed 16-bit big-endian.
  pcm_s16be_planar = lib.AV_CODEC_ID_PCM_S16BE_PLANAR  # PCM signed 16-bit big-endian planar.
  pcm_s16le = lib.AV_CODEC_ID_PCM_S16LE  # PCM signed 16-bit little-endian.
  pcm_s16le_planar = lib.AV_CODEC_ID_PCM_S16LE_PLANAR  # PCM signed 16-bit little-endian planar.
  pcm_s24be = lib.AV_CODEC_ID_PCM_S24BE  # PCM signed 24-bit big-endian.
  pcm_s24daud = lib.AV_CODEC_ID_PCM_S24DAUD  # PCM signed 24-bit D-Cinema audio.
  pcm_s24le = lib.AV_CODEC_ID_PCM_S24LE  # PCM signed 24-bit little-endian.
  pcm_s24le_planar = lib.AV_CODEC_ID_PCM_S24LE_PLANAR  # PCM signed 24-bit little-endian planar.
  pcm_s32be = lib.AV_CODEC_ID_PCM_S32BE  # PCM signed 32-bit big-endian.
  pcm_s32le = lib.AV_CODEC_ID_PCM_S32LE  # PCM signed 32-bit little-endian.
  pcm_s32le_planar = lib.AV_CODEC_ID_PCM_S32LE_PLANAR  # PCM signed 32-bit little-endian planar.
  pcm_s64be = lib.AV_CODEC_ID_PCM_S64BE  # PCM signed 64-bit big-endian.
  pcm_s64le = lib.AV_CODEC_ID_PCM_S64LE  # PCM signed 64-bit little-endian.
  pcm_s8 = lib.AV_CODEC_ID_PCM_S8  # PCM signed 8-bit.
  pcm_s8_planar = lib.AV_CODEC_ID_PCM_S8_PLANAR  # PCM signed 8-bit planar.
  pcm_u16be = lib.AV_CODEC_ID_PCM_U16BE  # PCM unsigned 16-bit big-endian.
  pcm_u16le = lib.AV_CODEC_ID_PCM_U16LE  # PCM unsigned 16-bit little-endian.
  pcm_u24be = lib.AV_CODEC_ID_PCM_U24BE  # PCM unsigned 24-bit big-endian.
  pcm_u24le = lib.AV_CODEC_ID_PCM_U24LE  # PCM unsigned 24-bit little-endian.
  pcm_u32be = lib.AV_CODEC_ID_PCM_U32BE  # PCM unsigned 32-bit big-endian.
  pcm_u32le = lib.AV_CODEC_ID_PCM_U32LE  # PCM unsigned 32-bit little-endian.
  pcm_u8 = lib.AV_CODEC_ID_PCM_U8  # PCM unsigned 8-bit.
  pcm_vidc = lib.AV_CODEC_ID_PCM_VIDC  # PCM VIDC.

# fmt: on
type ContainerFlag* = enum
  cfWriteable, cfInputWasOpened, cfStarted, cfDone, cfExtradataPlanned, cfHeaderFailed

proc closeHeld*(self: Container, file: PyIOFile): cint {.raises: [].} =
  ## Closes a file io_open made and drops the container's reference to it,
  ## which may free it, and its AVIOContext with it.
  result = pyio_close_custom_gil(file.iocontext)
  file.heldByFFmpeg = false
  # `next` is unlinked first: dropping the last link may free `file`.
  let next = file.heldNext
  file.heldNext = nil
  try:
    if self.open_files != nil:
      discard self.open_files.pop(cast[int64](file.iocontext.opaque), nil)
    if self.heldFiles is file:
      self.heldFiles = next
    else:
      var prev = self.heldFiles
      while prev != nil and prev.heldNext isnot file:
        prev = prev.heldNext
      if prev != nil:
        prev.heldNext = next
  except Exception:
    discard  # Only identity tests and a dict pop: not reached.

proc closeAllHeld*(self: Container): cint {.raises: [].} =
  ## Closes the files io_open made that FFmpeg left open, once the context
  ## that used them is freed. Returns the first error.
  while self.heldFiles != nil:
    let res = self.closeHeld(self.heldFiles)
    if result == 0:
      result = res

# noGcClear: `=destroy` still frees the context, which uses the
# AVIOContexts of `file` and `heldFiles`.
type Container* {.noGcClear, noPythonNew.} = ref object of RootObj
  raw* {.exportc: "ptr".}: ptr lib.AVFormatContext
  name* {.readonly.}: PyStr
  file* {.readonly.}: OrNone[PyIOFile]
  io_open* {.readonly.}: PyObject
  open_files* {.readonly.}: PyDict
  format* {.readonly.}: OrNone[ContainerFormat]
  options* {.readonly.}: PyDict
  container_options* {.readonly.}: PyDict
  itsMetadata*: PyDict
  streams* {.readonly.}: StreamContainer
  open_timeout* {.readonly.}: PyObject
  read_timeout* {.readonly.}: PyObject
  hwaccel*: OrNone[HWAccel]
  interrupt_callback_info: timeout_info
  buffer_size: cint
  containerFlags*: set[ContainerFlag]
  blockingDepth*: cint
    ## libav calls in flight without the GIL; close() refuses while nonzero.
  heldFiles*: OrNone[PyIOFile]
    ## The files io_open made that FFmpeg hasn't closed yet, linked
    ## through `heldNext`.

proc isPathlibPath(x: PyObject): bool =
  ## Whether `x` is a ``pathlib.Path``. Every Path is path-like, so pathlib
  ## is imported only for path-like objects, not when av is.
  if not isinstance(x, os.PathLike):
    return false
  import py/pathlib
  isinstance(x, pathlib.Path)

proc openContainer(self: Container, `file _`, format_name, options, container_options: PyObject, hwaccel: OrNone[HWAccel], buffer_size, open_timeout, read_timeout, io_open: PyObject) =
  ## What av.open() does for both kinds of container, before their own part.
  var `file _` = `file _`
  var format_name = format_name
  let writeable: bool = self of OutputContainer

  var url: PyStr
  let isPath: bool = isPathlibPath(`file _`)
  if isPath:
    # A Path names a file: keep FFmpeg from reading what comes before a
    # colon as a protocol.
    self.name = os.fspath(`file _`)
    url = "file:" & self.name
    `file _` = self.name
  elif `file _` of PyStr:
    url = `file _`
    self.name = url
  else:
    url = PyStr(getattr(`file _`, "name", "<none>"))
    self.name = url
  let strOptions = PyDict()
  for k, v in PyDict(options or ()):
    strOptions[k] = value_to_str(v)
  self.options = strOptions
  let strContainerOptions = PyDict()
  for k, v in PyDict(container_options or ()):
    strContainerOptions[k] = value_to_str(v)
  self.container_options = strContainerOptions
  self.hwaccel = hwaccel
  self.open_timeout = open_timeout
  self.read_timeout = read_timeout
  self.buffer_size = buffer_size
  self.io_open = io_open
  var acodec: OrNone[PyStr] = nil  # no audio codec specified
  var format: OrNone[ContainerFormat] = nil  # FFmpeg decides
  if format_name != nil:
    if ":" in format_name:
      (format_name, acodec) = format_name.split(":")
    format = ContainerFormat(format_name)
  var res: cint
  let name_obj: PyBytes = os.fsencode(url)
  let name: ptr cchar = name_obj
  var ofmt: ptr Const[lib.AVOutputFormat]
  if writeable:
    self.containerFlags.incl cfWriteable
    ofmt = (if format != nil: format.optr else: lib.av_guess_format(nil, name, nil))
    if ofmt == nil:
      raise ValueError("Could not determine output format")

    releaseGil:
      # This does not actually open the file.
      res = lib.avformat_alloc_output_context2(addr self.raw, ofmt, nil, name)

    self.checkError(res)
  else:
    # We need the context before we open the input AND setup Python IO.
    self.raw = lib.avformat_alloc_context()
    if acodec != nil:
      self.raw.audio_codec_id = lib.AVCodecID(cint(getattr(AudioCodec, acodec)))
  # Setup interrupt callback. Muxing needs it as much as demuxing does,
  # since writing the header to a network URL can block indefinitely.
  if self.open_timeout != nil or self.read_timeout != nil:
    # Start disarmed, so nothing between here and the first
    # start_timeout() can be interrupted by a zeroed deadline.
    self.set_timeout(nil)
    self.raw.interrupt_callback.callback = interrupt_cb
    self.raw.interrupt_callback.opaque = addr self.interrupt_callback_info
  self.raw.flags = self.raw.flags or lib.AVFMT_FLAG_GENPTS
  # FFmpeg's callbacks reach the container through opaque, so it must be
  # whole first; format is only known once avformat_open_input returns.
  self.streams = StreamContainer()
  self.raw.opaque = cast[pointer](self)
  # Setup Python IO.
  self.open_files = {:}
  if not isinstance(`file _`, basestring):
    self.file = PyIOFile(`file _`, buffer_size, writeable)
    self.raw.pb = self.file.iocontext
  if io_open != nil:
    self.raw.io_open = pyav_io_open
    self.raw.io_close2 = pyav_io_close
    self.raw.flags = self.raw.flags or lib.AVFMT_FLAG_CUSTOM_IO
  var ifmt: ptr Const[lib.AVInputFormat]
  var c_options: Dictionary
  if not writeable:
    ifmt = (if format != nil: format.iptr else: nil)
    c_options = Dictionary(self.options, self.container_options)
    if isPath and "pattern_type" notin c_options:
      # A Path is one file, not an image sequence numbered by `%d`.
      c_options["pattern_type"] = "none"
    self.set_timeout(self.open_timeout)
    self.start_timeout()
    releaseGil:
      res = lib.avformat_open_input(addr self.raw, name, ifmt, addr c_options.raw)

    self.set_timeout(nil)
    if res < 0:
      # FFmpeg freed the context, but not the files io_open made for it.
      discard self.closeAllHeld()
    self.checkError(res)
    self.containerFlags.incl cfInputWasOpened
    # `options` also go to the streams' decoders, so only these can be
    # known to be unused now.
    let unused = PyDict()
    for k, v in self.container_options:
      if k in c_options:
        unused[k] = v
    warn_unused_options("The demuxer", unused)
  self.format = (if format != nil: format else: build_container_format(self.raw.iformat, self.raw.oformat))

proc closeOwnFile*(self: Container) =
  ## Close the file avio_open2 opened for an output, if it is still open.
  if self.raw != nil and cfWriteable in self.containerFlags and self.file == nil and self.raw.pb != nil and heldPyIO(self.raw.pb) == nil and (self.raw.oformat.flags and lib.AVFMT_NOFILE) == 0:
    releaseGil:
      discard lib.avio_closep(addr self.raw.pb)

proc `=destroy`(self: Container) =
  self.closeOwnFile()   # an output dropped without close()
  releaseGil:
    lib.avformat_free_context(self.raw)
  if self.closeAllHeld() < 0:
    try:
      self.checkError(-1)
    except Exception:
      discard  # Nowhere to raise to; don't leave the exception stashed.

proc `=enter`(self: Container): Container {.def.} =
  self

proc `=exit`(self: Container, exc_type, exc_val, exc_tb: PyObject) {.def.} =
  self.close()

method close(self: Container) {.cpdef.} =
  ## Close the container and release the underlying resources.
  ##
  ## Implemented by :class:`.InputContainer` and :class:`.OutputContainer`.
  raise NotImplementedError

proc `=repr`(self: Container): PyStr =
  &"<av.{self.className} {self.file or self.name!r}>"

proc checkError*(self: Container, value: cint): cint {.exceptval: -1, discardable.} =
  if value >= 0:
    # Still raises an exception a callback stashed.
    return err_check(value)
  try:
    return err_check(value, filename = self.name)
  except ExitError as e:
    # With a timeout set, the interrupt callback is the only source of
    # an exit, and it only asks for one once the deadline has passed.
    if self.open_timeout == nil and self.read_timeout == nil:
      raise

    raise ContainerTimeoutError(e.errno, "Operation timed out", e.filename, e.log) from nil

proc dumps_format(self: Container): PyStr {.def.} =
  ## Return the information :ffmpeg:`av_dump_format` would print, as a string
  ## instead of writing it to stderr.
  self.assertOpen()
  with LogCapture() as logs:
    lib.av_dump_format(self.raw, 0, "", cint(self of OutputContainer))
  var lines = PyList()
  for log in logs:
    lines.add log[2]
  "".join(lines)

proc set_timeout*(self: Container, timeout: PyObject) =
  # interrupt_callback_info holds its times in seconds.
  if timeout == nil:
    self.interrupt_callback_info.timeout = -1.0
  else:
    self.interrupt_callback_info.timeout = timeout

proc start_timeout*(self: Container) =
  if self.interrupt_callback_info.timeout >= 0:
    self.interrupt_callback_info.start_time = monotonic()

proc assertOpen*(self: Container) =
  if self.raw == nil:
    raise AssertionError("Container is not open")

proc video_codec_id(self: Container): lib.AVCodecID {.def, property.} =
  ## Force the demuxer to use this video codec, overriding format detection.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.video_codec_id`.
  self.assertOpen()
  self.raw.video_codec_id

proc `video_codec_id=`(self: Container, value: lib.AVCodecID) {.def.} =
  self.assertOpen()
  self.raw.video_codec_id = value

proc flags(self: Container): cint {.def, property.} =
  ## Bitmask of :class:`Flags` controlling demuxer/muxer behavior.
  ##
  ## Wraps :ffmpeg:`AVFormatContext.flags`.
  self.assertOpen()
  self.raw.flags

proc assertIdle*(self: Container) =
  ## Before a libavformat call that reads or writes. The container's own
  ## file object or another thread may get here while one is running.
  if self.blockingDepth != 0:
    raise RuntimeError("Cannot use a container while it is already reading or writing")

proc `flags=`(self: Container, value: cint) {.def.} =
  self.assertOpen()
  # FFmpeg would close the AVIOContext of a file object as its own.
  self.raw.flags = (value and not lib.AVFMT_FLAG_CUSTOM_IO) or (self.raw.flags and lib.AVFMT_FLAG_CUSTOM_IO)

proc input_was_opened(self: Container): bool {.def, property.} =
  ## Whether this container opened an input with
  ## :ffmpeg:`avformat_open_input` that has not been closed yet.
  cfInputWasOpened in self.containerFlags

proc metadata(self: Container): PyDict {.def, property.} =
  # Lazily created so output containers that never touch metadata don't
  # allocate a dict. Input containers populate ``_metadata`` eagerly.
  if self.itsMetadata == nil:
    self.itsMetadata = {:}
  self.itsMetadata

proc chapters(self: Container): PyListOf[PyDict] {.def.} =
  ## The chapters in this container, each as a ``dict`` with keys ``id``,
  ## ``start``, ``end``, ``time_base`` and ``metadata``.
  self.assertOpen()
  for i in 0 ..< self.raw.nb_chapters:
    let ch = self.raw.chapters[i]
    result.append({"id": ch.id, "start": ch.start, "end": ch.`end`, "time_base": from_avrational(ch.time_base), "metadata": avdict_to_dict(ch.metadata)})

proc set_chapters(self: Container, chapters: PyObject) {.def.} =
  ## Replace the container's chapters.
  ##
  ## :param chapters: An iterable of ``dict``, with the same keys as
  ##     :attr:`chapters` returns.
  self.assertOpen()
  let count = len(chapters)
  var chArray: AVChapterPtrPtr
  var ch: ptr lib.AVChapter
  var entry: PyDict
  chArray = nil
  if count != 0:
    chArray = cast[AVChapterPtrPtr](lib.av_mallocz(csize_t(count * sizeof(ptr lib.AVChapter))))
    if chArray == nil:
      raise MemoryError("av_malloc failed for chapters")

  # Build the new chapters before freeing the old ones, so a bad entry
  # leaves the container's chapters as they were.
  try:
    for i in 0 ..< count:
      entry = chapters[i]
      ch = cast[ptr lib.AVChapter](lib.av_mallocz(csize_t(sizeof(lib.AVChapter))))
      if ch == nil:
        raise MemoryError("av_malloc failed for chapter")

      chArray[i] = ch
      ch.id = entry["id"]
      ch.start = cast[int64](entry["start"])
      ch.`end` = cast[int64](entry["end"])
      to_avrational(entry["time_base"], ch.time_base)
      if "metadata" in entry:
        dict_to_avdict(addr ch.metadata, entry["metadata"])
  except BaseException:
    freeChapterArray(addr chArray, count)
    raise

  releaseGil:
    freeChapters(self.raw)

  self.raw.nb_chapters = cast[cuint](count)
  self.raw.chapters = chArray

proc open(file: PyObject, mode, format, options, container_options: PyObject = nil, buffer_size: PyObject = 32768, timeout, io_open: PyObject = nil, hwaccel: OrNone[HWAccel] = nil): Container {.def.} =
  ## open(file, mode='r', **kwargs)
  ##
  ## Main entrypoint to opening files/streams.
  ##
  ## :param file: The file to open: a URL string, a :class:`~pathlib.Path`, or a
  ##     file-like object. A string is passed to FFmpeg as is, so a prefix like
  ##     ``http:`` or ``pipe:`` picks a protocol, and ``%d`` in an input name opens
  ##     an image sequence. A ``Path`` is always opened as the file it names.
  ## :param str mode: ``"r"`` for reading and ``"w"`` for writing.
  ## :param str format: Specific format to use. Defaults to autodect.
  ## :param dict options: Options to pass to the container and all streams.
  ## :param dict container_options: Options to pass to the container.
  ##     Input containers set the ``genpts`` flag, which fills in missing packet PTS.
  ##     Pass ``{"fflags": "-genpts"}`` to turn it off. See also
  ##     :attr:`.Frame.best_effort_timestamp`.
  ## :param int buffer_size: Size of buffer for Python input/output operations in bytes.
  ##     Honored only when ``file`` is a file-like object. Defaults to 32768 (32k).
  ## :param timeout: How many seconds to wait for data before giving up, as a float, or a
  ##     ``(open timeout, read timeout)`` tuple. The open timeout covers both connecting
  ##     and reading or writing the header. The read timeout covers each subsequent
  ##     demux, mux, or close, so a stalled peer gives up rather than blocking forever.
  ##     Each demux and mux gets the full timeout; a close shares one across writing
  ##     the trailer and flushing, so it cannot outlast the timeout either. On output,
  ##     it applies only where the destination is unseekable, such as a socket or a
  ##     pipe. A seekable file is left alone, since the time a write takes there scales
  ##     with the file rather than with a peer, and giving up part-way would leave it
  ##     unreadable. A mux that does time out leaves the error on the I/O context, so
  ##     every later mux and the trailer fail at once. There is no retrying after one.
  ## :param callable io_open: Custom I/O callable for opening files/streams.
  ##     This option is intended for formats that need to open additional
  ##     file-like objects to ``file`` using custom I/O.
  ##     The callable signature is ``io_open(url: str, flags: int, options: dict)``, where
  ##     ``url`` is the url to open, ``flags`` is a combination of AVIO_FLAG_* and
  ##     ``options`` is a dictionary of additional options. The callable should return a
  ##     file-like object.
  ## :param HWAccel hwaccel: Optional settings for hardware-accelerated decoding.
  ## :rtype: Container
  ##
  ## For devices (via ``libavdevice``), pass the name of the device to ``format``,
  ## e.g.::
  ##
  ##     >>> # Open webcam on MacOS.
  ##     >>> av.open('0', format='avfoundation') # doctest: +SKIP
  ##
  ## For DASH and custom I/O using ``io_open``, add a protocol prefix to the ``file`` to
  ## prevent the DASH encoder defaulting to the file protocol and using temporary files.
  ## The custom I/O callable can be used to remove the protocol prefix to reveal the actual
  ## name for creating the file-like object. E.g.::
  ##
  ##     >>> av.open("customprotocol://manifest.mpd", "w", io_open=custom_io) # doctest: +SKIP
  ##
  ## A string from an untrusted source can make FFmpeg connect to the network or
  ## read other files. Pass it as a ``Path``, and limit the protocols any nested
  ## open may use, e.g.::
  ##
  ##     >>> av.open(Path(name), options={"protocol_whitelist": "file"}) # doctest: +SKIP
  ##
  ## .. seealso:: :ref:`garbage_collection`
  ##
  ## More information on using input and output devices is available on the
  ## `FFmpeg website <https://www.ffmpeg.org/ffmpeg-devices.html>`_.
  var mode = mode
  if not (mode == nil or (isinstance(mode, PyStr) and mode == "r" or mode == "w")):
    raise ValueError(&"mode must be 'r', 'w', or None, got: {mode}")
  if buffer_size < 1:
    raise ValueError(&"buffer_size must be at least 1, got: {buffer_size}")

  if file of PyStr or isPathlibPath(file):
    discard
  elif mode == nil:
    mode = getattr(file, "mode", nil)
    if not (mode of PyStr):
      mode = nil  # e.g. the int that a GzipFile has before Python 3.13
  if mode == nil:
    mode = "r"
  var open_timeout, read_timeout: PyObject
  if timeout of PyTuple:
    if not (len(timeout) == 2):
      raise ValueError("timeout must be `float` or `tuple[float, float]`")

    (open_timeout, read_timeout) = timeout
  else:
    open_timeout = timeout
    read_timeout = timeout
  if mode.startswith("r"):
    let input = new(InputContainer)
    input.openContainer(file, format, options, container_options, hwaccel, buffer_size, open_timeout, read_timeout, io_open)
    input.openInput()
    result = input
  else:
    let output = new(OutputContainer)
    output.openContainer(file, format, options, container_options, nil, buffer_size, open_timeout, read_timeout, io_open)
    output.openOutput()
    result = output

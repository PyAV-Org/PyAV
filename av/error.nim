import py/`enum`
import py/errno
import py/os
import py/sys
import py/traceback
from py/threading import local
import libav as lib
from av/logging import get_last_error
from libc/stdio import fprintf, stderr

let PyDunderAll = [
  "ErrorType", "FFmpegError", "LookupError", "HTTPError", "HTTPClientError",
  "UndefinedError", "ArgumentError", "ContainerTimeoutError",
  "UnusedOptionWarning",
  # One per `errno` family.
  "PermissionError", "BlockingIOError", "ChildProcessError",
  "ConnectionAbortedError", "ConnectionRefusedError", "ConnectionResetError",
  "FileExistsError", "InterruptedError", "IsADirectoryError",
  "FileNotFoundError", "NotADirectoryError", "BrokenPipeError",
  "ProcessLookupError", "TimeoutError", "MemoryError", "NotImplementedError",
  "OverflowError", "OSError",
  # One per FFmpeg error code.
  "BSFNotFoundError", "BugError", "BufferTooSmallError",
  "DecoderNotFoundError", "DemuxerNotFoundError", "EncoderNotFoundError",
  "EOFError", "ExitError", "ExternalError", "FilterNotFoundError",
  "InvalidDataError", "MuxerNotFoundError", "OptionNotFoundError",
  "PatchWelcomeError", "ProtocolNotFoundError", "UnknownError",
  "ExperimentalError", "InputChangedError", "OutputChangedError",
  "HTTPBadRequestError", "HTTPUnauthorizedError", "HTTPForbiddenError",
  "HTTPNotFoundError", "HTTPTooManyRequestsError", "HTTPOtherClientError",
  "HTTPServerError", "PyAVCallbackError",
]

proc mktag(tag: string): cint {.compileTime.} =
  ## `tag_to_code`, evaluated when translating.
  cint(ord(tag[0]) + ord(tag[1]) shl 8 + ord(tag[2]) shl 16 + ord(tag[3]) shl 24)

# Our own error code, returned by callbacks that stashed a Python exception.
let stashedErrorCode: cint = mktag("PyAV")
let stashedErrorMessage: PyStr = "Error in PyAV callback"

proc code_to_tag(code: cint): PyBytes {.cpdef.} =
  ## Convert an integer error code into 4-byte tag.
  ##
  ## >>> code_to_tag(1953719668)
  ## b'test'
  PyBytes((code and 255, (code shr 8) and 255, (code shr 16) and 255, (code shr 24) and 255))

proc tag_to_code(tag: PyBytes): cint {.cpdef.} =
  ## Convert a 4-byte error tag into an integer code.
  ##
  ## >>> tag_to_code(b'test')
  ## 1953719668
  if len(tag) != 4:
    raise ValueError("Error tags are 4 bytes.")

  tag[0] + tag[1] shl 8 + tag[2] shl 16 + tag[3] shl 24


type FFmpegError {.pyclass.} = ref object of Exception
  ## Exception class for errors from within FFmpeg.
  ##
  ## .. attribute:: errno
  ##
  ##     FFmpeg's integer error code.
  ##
  ## .. attribute:: strerror
  ##
  ##     FFmpeg's error message.
  ##
  ## .. attribute:: filename
  ##
  ##     The filename that was being operated on (if available).
  ##
  ## .. attribute:: log
  ##
  ##     The tuple from :func:`av.logging.get_last_log`, or ``None``.

proc `=init`(self: FFmpegError, code, message: PyObject, filename, log: PyObject = nil) =
  var args = [code, message]
  if filename or log:
    args.append(filename)
    if log:
      args.append(log)
  super().`=init`(*args)
  self.errno = code
  self.strerror = message
  self.args = PyTuple(args)


proc filename(self: FFmpegError): PyObject {.property.} =
  ## The filename that was being operated on, or ``None`` if not available.
  if len(self.args) > 2: self.args[2] else: nil

proc log(self: FFmpegError): PyObject {.property.} =
  ## The tuple from :func:`av.logging.get_last_log`, or ``None``.
  if len(self.args) > 3: self.args[3] else: nil

proc `$`(self: FFmpegError): PyStr =
  if self.errno != nil:
    result &= &"[Errno {self.errno}] "
  if self.strerror != nil:
    result &= &"{self.strerror}"
  if self.filename:
    result &= &": {self.filename!r}"
  if self.log:
    result &= &"; last error log: [{self.log[1].strip()}] {self.log[2].strip()}"

type ArgumentError {.pyclass, bases: [FFmpegError, ValueError].} = ref object

proc `$`(self: ArgumentError): PyStr =
  if self.strerror != nil:
    result &= &"{self.strerror}"
  if self.filename:
    result &= &": {self.filename!r}"
  if self.errno != nil:
    result &= &" returned {self.errno}"
  if self.log:
    result &= &"; last error log: [{self.log[1].strip()}] {self.log[2].strip()}"

type UndefinedError {.pyclass.} = ref object of FFmpegError
  ## Fallback exception type in case FFmpeg returns an error we don't know about.

type UnusedOptionWarning {.pyclass.} = ref object of UserWarning
  ## FFmpeg did not use some of the options it was given.
  ##
  ## Usually the option is misspelled, or meant for a different codec or format.
  ## ``warnings.simplefilter("error", av.UnusedOptionWarning)`` makes it an error.

# An FFmpegError for each family of `errno` codes, which is also the builtin
# exception of the same name.
type
  PermissionError {.pyclass, bases: [FFmpegError, PermissionError].} = ref object
  BlockingIOError {.pyclass, bases: [FFmpegError, BlockingIOError].} = ref object
  ChildProcessError {.pyclass, bases: [FFmpegError, ChildProcessError].} = ref object
  ConnectionAbortedError {.pyclass, bases: [FFmpegError, ConnectionAbortedError].} = ref object
  ConnectionRefusedError {.pyclass, bases: [FFmpegError, ConnectionRefusedError].} = ref object
  ConnectionResetError {.pyclass, bases: [FFmpegError, ConnectionResetError].} = ref object
  FileExistsError {.pyclass, bases: [FFmpegError, FileExistsError].} = ref object
  InterruptedError {.pyclass, bases: [FFmpegError, InterruptedError].} = ref object
  IsADirectoryError {.pyclass, bases: [FFmpegError, IsADirectoryError].} = ref object
  FileNotFoundError {.pyclass, bases: [FFmpegError, FileNotFoundError].} = ref object
  NotADirectoryError {.pyclass, bases: [FFmpegError, NotADirectoryError].} = ref object
  BrokenPipeError {.pyclass, bases: [FFmpegError, BrokenPipeError].} = ref object
  ProcessLookupError {.pyclass, bases: [FFmpegError, ProcessLookupError].} = ref object
  TimeoutError {.pyclass, bases: [FFmpegError, TimeoutError].} = ref object
  MemoryError {.pyclass, bases: [FFmpegError, MemoryError].} = ref object
  NotImplementedError {.pyclass, bases: [FFmpegError, NotImplementedError].} = ref object
  OverflowError {.pyclass, bases: [FFmpegError, OverflowError].} = ref object
  OSError {.pyclass, bases: [FFmpegError, OSError].} = ref object

# Bases for the FFmpeg-based exceptions.
type
  LookupError {.pyclass, bases: [FFmpegError, LookupError].} = ref object
  HTTPError {.pyclass.} = ref object of FFmpegError
  HTTPClientError {.pyclass.} = ref object of FFmpegError

# An exception for each FFmpeg error code.
type
  BSFNotFoundError {.pyclass.} = ref object of LookupError
  BugError {.pyclass, bases: [FFmpegError, RuntimeError].} = ref object
  BufferTooSmallError {.pyclass, bases: [FFmpegError, ValueError].} = ref object
  DecoderNotFoundError {.pyclass.} = ref object of LookupError
  DemuxerNotFoundError {.pyclass.} = ref object of LookupError
  EncoderNotFoundError {.pyclass.} = ref object of LookupError
  EOFError {.pyclass, bases: [FFmpegError, EOFError].} = ref object
  ExitError {.pyclass.} = ref object of FFmpegError
  ExternalError {.pyclass.} = ref object of FFmpegError
  FilterNotFoundError {.pyclass.} = ref object of LookupError
  InvalidDataError {.pyclass, bases: [FFmpegError, ValueError].} = ref object
  MuxerNotFoundError {.pyclass.} = ref object of LookupError
  OptionNotFoundError {.pyclass.} = ref object of LookupError
  PatchWelcomeError {.pyclass.} = ref object of FFmpegError
  ProtocolNotFoundError {.pyclass.} = ref object of LookupError
  UnknownError {.pyclass.} = ref object of FFmpegError
  ExperimentalError {.pyclass.} = ref object of FFmpegError
  InputChangedError {.pyclass.} = ref object of FFmpegError
  OutputChangedError {.pyclass.} = ref object of FFmpegError
  HTTPBadRequestError {.pyclass.} = ref object of HTTPClientError
  HTTPUnauthorizedError {.pyclass.} = ref object of HTTPClientError
  HTTPForbiddenError {.pyclass.} = ref object of HTTPClientError
  HTTPNotFoundError {.pyclass.} = ref object of HTTPClientError
  HTTPTooManyRequestsError {.pyclass.} = ref object of HTTPClientError
  HTTPOtherClientError {.pyclass.} = ref object of HTTPClientError
  HTTPServerError {.pyclass.} = ref object of HTTPError
  PyAVCallbackError {.pyclass, bases: [FFmpegError, RuntimeError].} = ref object

type ContainerTimeoutError {.pyclass, bases: [ExitError, TimeoutError].} = ref object
  ## A container's ``timeout`` ran out.
  # FFmpeg reports it as an exit, so this is an ExitError as well as a
  # TimeoutError.

# (ErrorType member, error code, exception class)
let ffmpegSpecs = (
  ("BSF_NOT_FOUND", -lib.AVERROR_BSF_NOT_FOUND, BSFNotFoundError),
  ("BUG", -lib.AVERROR_BUG, BugError),
  ("BUFFER_TOO_SMALL", -lib.AVERROR_BUFFER_TOO_SMALL, BufferTooSmallError),
  ("DECODER_NOT_FOUND", -lib.AVERROR_DECODER_NOT_FOUND, DecoderNotFoundError),
  ("DEMUXER_NOT_FOUND", -lib.AVERROR_DEMUXER_NOT_FOUND, DemuxerNotFoundError),
  ("ENCODER_NOT_FOUND", -lib.AVERROR_ENCODER_NOT_FOUND, EncoderNotFoundError),
  ("EOF", -lib.AVERROR_EOF, EOFError),
  ("EXIT", -lib.AVERROR_EXIT, ExitError),
  ("EXTERNAL", -lib.AVERROR_EXTERNAL, ExternalError),
  ("FILTER_NOT_FOUND", -lib.AVERROR_FILTER_NOT_FOUND, FilterNotFoundError),
  ("INVALIDDATA", -lib.AVERROR_INVALIDDATA, InvalidDataError),
  ("MUXER_NOT_FOUND", -lib.AVERROR_MUXER_NOT_FOUND, MuxerNotFoundError),
  ("OPTION_NOT_FOUND", -lib.AVERROR_OPTION_NOT_FOUND, OptionNotFoundError),
  ("PATCHWELCOME", -lib.AVERROR_PATCHWELCOME, PatchWelcomeError),
  ("PROTOCOL_NOT_FOUND", -lib.AVERROR_PROTOCOL_NOT_FOUND, ProtocolNotFoundError),
  ("UNKNOWN", -lib.AVERROR_UNKNOWN, UnknownError),
  ("EXPERIMENTAL", -lib.AVERROR_EXPERIMENTAL, ExperimentalError),
  ("INPUT_CHANGED", -lib.AVERROR_INPUT_CHANGED, InputChangedError),
  ("OUTPUT_CHANGED", -lib.AVERROR_OUTPUT_CHANGED, OutputChangedError),
  ("HTTP_BAD_REQUEST", -lib.AVERROR_HTTP_BAD_REQUEST, HTTPBadRequestError),
  ("HTTP_UNAUTHORIZED", -lib.AVERROR_HTTP_UNAUTHORIZED, HTTPUnauthorizedError),
  ("HTTP_FORBIDDEN", -lib.AVERROR_HTTP_FORBIDDEN, HTTPForbiddenError),
  ("HTTP_NOT_FOUND", -lib.AVERROR_HTTP_NOT_FOUND, HTTPNotFoundError),
  ("HTTP_TOO_MANY_REQUESTS", -lib.AVERROR_HTTP_TOO_MANY_REQUESTS, HTTPTooManyRequestsError),
  ("HTTP_OTHER_4XX", -lib.AVERROR_HTTP_OTHER_4XX, HTTPOtherClientError),
  ("HTTP_SERVER_ERROR", -lib.AVERROR_HTTP_SERVER_ERROR, HTTPServerError),
  ("PYAV_CALLBACK", stashedErrorCode, PyAVCallbackError),
)

var errorTypeMembers = PyList()
for spec in ffmpegSpecs:
  errorTypeMembers.add((spec[0], spec[1]))
let ErrorType = `enum`.IntEnum("ErrorType", errorTypeMembers, module = `=name`)
ErrorType.`=doc` = "An enumeration of FFmpeg's error types."

proc `_ error_type_tag`(self: PyObject): PyBytes {.def.} =
  ## The FFmpeg byte tag for the error.
  code_to_tag(self.value)

proc `_ error_type_strerror`(self: PyObject): PyStr {.def.} =
  ## The error message that would be returned.
  if self.value == stashedErrorCode: stashedErrorMessage
  else: lib.av_err2str(-self.value)

ErrorType.tag = property(`_ error_type_tag`)
ErrorType.strerror = property(`_ error_type_strerror`)

# The exception class for each error code: `errno` values first.
var classes: PyDict = {
  errno.EACCES: PermissionError, errno.EPERM: PermissionError,
  errno.EAGAIN: BlockingIOError, errno.EALREADY: BlockingIOError,
  errno.EINPROGRESS: BlockingIOError, errno.EWOULDBLOCK: BlockingIOError,
  errno.ECHILD: ChildProcessError,
  errno.ECONNABORTED: ConnectionAbortedError,
  errno.ECONNREFUSED: ConnectionRefusedError,
  errno.ECONNRESET: ConnectionResetError,
  errno.EEXIST: FileExistsError,
  errno.EINTR: InterruptedError,
  errno.EISDIR: IsADirectoryError,
  errno.ENOENT: FileNotFoundError,
  errno.ENOTDIR: NotADirectoryError,
  errno.EPIPE: BrokenPipeError, errno.ESHUTDOWN: BrokenPipeError,
  errno.ESRCH: ProcessLookupError,
  errno.ETIMEDOUT: TimeoutError,
  errno.ENOMEM: MemoryError,
  errno.ENOSYS: NotImplementedError,
  errno.ERANGE: OverflowError,
  errno.EINVAL: ArgumentError,
}

# Every other `errno` value is a plain OSError.
for code in errno.errorcode:
  if code notin classes:
    classes[code] = OSError

for spec in ffmpegSpecs:
  classes[spec[1]] = spec[2]

del ffmpegSpecs, spec

# Storage for stashing.
var excState: PyObject = local()
var errCount: cint = 0
var lastLogCount: cint = 0

proc stash_exception*(exc_info: PyObject = nil): cint {.discardable, raises: [].} =
  ## Keeps an exception for `err_check` to raise once back in Python. It runs
  ## in the `except` branches of callbacks that FFmpeg calls, which must not
  ## raise, so it is vouched for: printing the exception it drops may fail
  ## (a closed `sys.stderr`), so that is caught; nothing else fails short of
  ## running out of memory.
  {.cast(raises: []).}:
    var exc_info = exc_info
    global errCount
    let existing = getattr(excState, "exc_info", nil)
    if existing != nil:
      fprintf(stderr, "PyAV library exception being dropped:\n")
      try:
        traceback.print_exception(*existing)
      except Exception:
        discard
      errCount -= 1  # Balance out the +=1 that is coming.
    exc_info = exc_info or sys.exc_info()
    excState.exc_info = exc_info
    if exc_info:
      errCount += 1
  -stashedErrorCode

proc err_check*(res: cint, filename: PyObject = nil): cint {.cpdef, exceptval: -1, discardable.} =
  ## Raise appropriate exceptions from library return code.
  global errCount
  global lastLogCount
  # Check for stashed exceptions.
  if errCount:
    let exc_info = getattr(excState, "exc_info", nil)
    if exc_info != nil:
      errCount -= 1
      excState.exc_info = nil
      raise exc_info[1].with_traceback(exc_info[2])

  if res >= 0:
    return res
  # Grab details from the last log, if it is new.
  let (log_count, last_log) = get_last_error()
  var log: PyObject = nil
  if log_count > lastLogCount:
    lastLogCount = log_count
    log = last_log
  let code: cint = -res
  var message: PyStr
  if code == stashedErrorCode:
    message = stashedErrorMessage
  else:
    # Fallback to OS error string if no message
    message = lib.av_err2str(res) or os.strerror(code)
  raise classes.get(code, UndefinedError)(code, message, filename, log)

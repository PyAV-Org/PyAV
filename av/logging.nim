## FFmpeg has a logging system that it uses extensively. It's very noisy, so PyAV turns it
## off by default. This unfortunately has the effect of making raised errors have less
## detailed messages. It's therefore recommended to use VERBOSE when developing.
##
## .. _enable_logging:
##
## Enabling Logging
## ~~~~~~~~~~~~~~~~~
##
## You can hook into the logging system with Python by setting the log level::
##
##     import av
##
##     av.logging.set_level(av.logging.VERBOSE)
##
##
## PyAV hooks into that system to translate FFmpeg logs into Python's
## `logging system <https://docs.python.org/3/library/logging.html#logging.basicConfig>`_.
##
## If you are not already using Python's logging system, you can initialize it
## quickly with::
##
##     import logging
##     logging.basicConfig()
##
##
## Note that handling logs with Python sometimes doesn't play nicely with multi-threaded workflows.
## An alternative is :func:`restore_default_callback`.
##
## This restores FFmpeg's default logging system, which prints to the terminal.
## Like with setting the log level to ``None``, this may also result in raised errors
## having less detailed messages.
##
##
## API Reference
## ~~~~~~~~~~~~~

import libav as lib
import py/sys
from py/threading import Lock, get_ident
from libc/stdio import fprintf, stderr
from libc/stdlib import free, malloc

{.push header: "Python.h", importc, nogil.}

proc PyErr_PrintEx*(set_sys_last_vars: cint)
proc Py_IsInitialized*(): cint
proc PyErr_Display*(arg0, arg1, arg2: PyObject)

{.pop.}
{.push header: "stdio.h", importc, nogil.}

proc vsnprintf*(output: ptr cchar, n: cint, format: ptr Const[cchar], args: lib.va_list): cint

{.pop.}

# type: ignore
# Library levels.
let PANIC = lib.AV_LOG_PANIC  # 0
let FATAL = lib.AV_LOG_FATAL  # 8
let ERROR = lib.AV_LOG_ERROR
let WARNING = lib.AV_LOG_WARNING
let INFO = lib.AV_LOG_INFO
let VERBOSE = lib.AV_LOG_VERBOSE
let DEBUG = lib.AV_LOG_DEBUG
let TRACE = lib.AV_LOG_TRACE
# Mimicking stdlib.
let CRITICAL = FATAL
proc adapt_level(level: cint): int {.cpdef, raises: [].} =
  ## Convert a library log level to a Python log level.
  if level <= lib.AV_LOG_FATAL:
    # Includes PANIC
    50  # logging.CRITICAL
  elif level <= lib.AV_LOG_ERROR:
    40  # logging.ERROR
  elif level <= lib.AV_LOG_WARNING:
    30  # logging.WARNING
  elif level <= lib.AV_LOG_INFO:
    20  # logging.INFO
  elif level <= lib.AV_LOG_VERBOSE:
    10  # logging.DEBUG
  elif level <= lib.AV_LOG_DEBUG:
    5  # Lower than any logging constant.
  else:
    # lib.AV_LOG_TRACE
    1

var level_threshold: PyObject = nil
var c_level_threshold: cint = lib.AV_LOG_QUIET
# Python's logging is imported for the first log it gets, which also
# limits the "libav" logger to WARNING (unless someone set it up already).
var loggingImported = false
# Whether restore_default_callback() is in effect.
var usingDefaultCallback = false

proc get_level(): PyObject {.def.} =
  ## Returns the current log level. See :func:`set_level`.
  level_threshold

proc set_level(level: PyObject) {.def.} =
  ## set_level(level)
  ##
  ## Sets PyAV's log level. It can be set to constants available in this
  ## module: ``PANIC``, ``FATAL``, ``ERROR``, ``WARNING``, ``INFO``,
  ## ``VERBOSE``, ``DEBUG``, or ``None`` (the default).
  ##
  ## PyAV defaults to totally ignoring all ffmpeg logs. This has the side effect of
  ## making certain Exceptions have no messages. It's therefore recommended to use:
  ##
  ##      av.logging.set_level(av.logging.VERBOSE)
  ##
  ## When developing your application.
  global level_threshold
  global c_level_threshold
  global usingDefaultCallback
  if level == nil:
    level_threshold = level
    lib.av_log_set_callback(nolog_callback)
  elif builtins.type(level) is PyInt:
    level_threshold = level
    c_level_threshold = level
    lib.av_log_set_callback(log_callback)
  else:
    raise ValueError("level must be: int | None")
  usingDefaultCallback = false

proc set_libav_level(level: PyObject) {.def.} =
  ## Set libav's log level.  It can be set to constants available in this
  ## module: ``PANIC``, ``FATAL``, ``ERROR``, ``WARNING``, ``INFO``,
  ## ``VERBOSE``, ``DEBUG``.
  ##
  ## When PyAV logging is disabled, setting this will change the level of
  ## the logs printed to the terminal.
  lib.av_log_set_level(level)

proc restore_default_callback() {.def.} =
  ## Revert back to FFmpeg's log callback, which prints to the terminal.
  global usingDefaultCallback
  lib.av_log_set_callback(lib.av_log_default_callback)
  usingDefaultCallback = true

proc restoreCallback*() =
  ## Install the callback the user chose again, after borrowing FFmpeg's
  ## single log callback (as loudnorm does).
  if usingDefaultCallback:
    lib.av_log_set_callback(lib.av_log_default_callback)
  elif level_threshold == nil:
    lib.av_log_set_callback(nolog_callback)
  else:
    lib.av_log_set_callback(log_callback)

var skip_repeated: bool = true
var skip_lock: PyObject = Lock()
var last_log: PyObject = nil
var last_log_dest: PyObject = nil   # the Capture list last_log went to, if any
var skip_count: cint = 0
proc get_skip_repeated(): bool {.def.} =
  ## Will identical logs be emitted?
  skip_repeated

proc set_skip_repeated(v: PyObject) {.def.} =
  ## Set if identical logs will be emitted
  global skip_repeated
  skip_repeated = PyBool(v)

# For error reporting.
var last_error: PyObject = nil
var error_count: cint = 0
proc get_last_error*(): PyTuple {.cpdef.} =
  ## Get the last log that was at least ``ERROR``.
  if error_count == 0:
    result = (0, nil)
  else:
    with skip_lock:
      result = (error_count, last_error)

var global_captures: PyList = []
var thread_captures: PyDict = {:}
type Capture {.final, decorator: cython.auto_pickle(true).} = ref object of RootObj
  ## A context manager for capturing logs.
  ##
  ## :param bool local: Should logs from all threads be captured, or just one
  ##     this object is constructed in?
  ##
  ## e.g.::
  ##
  ##     with Capture() as logs:
  ##         # Do something.
  ##     for log in logs:
  ##         print(log.message)
  logs {.readonly.}: PyList
  captures: PyObject   ## the stack of lists the log callback appends to (shared)

proc `=init`(self: Capture, local: bool = true) =
  self.logs = []
  if local:
    self.captures = thread_captures.setdefault(get_ident(), [])
  else:
    self.captures = global_captures

proc `=enter`(self: Capture): lent PyList {.def.} =
  self.captures.append(self.logs)
  self.logs

proc `=exit`(self: Capture, `type _`, value, traceback: PyObject) {.def.} =
  global skip_count
  # A repeat still held back belongs here, not to whatever logs next, if
  # the log it repeats is here.
  var repeat_log: PyObject = nil
  with skip_lock:
    if skip_count != 0 and last_log_dest is self.logs:
      if skip_count == 1:
        repeat_log = last_log
      else:
        repeat_log = (last_log[0], last_log[1], &"{last_log[2]} (repeated {skip_count} more times)")
      skip_count = 0
  if repeat_log != nil:
    self.logs.append(repeat_log)
  self.captures.pop()

let log_context = cython.struct(`class _` = cython.pointer[lib.AVClass], name = ptr cchar)
let item_name_func = cython.typedef("const char *(*item_name_func)(void *) noexcept nogil")
proc log_context_name(raw: pointer): ptr cchar {.nogil, raises: [].} =
  let obj: ptr log_context = cast[ptr log_context](raw)
  obj.name

var log_class: lib.AVClass
log_class.item_name = cast[item_name_func](log_context_name)
proc log(level: cint, name, message: PyStr) {.cpdef.} =
  ## Send a log through the library logging system.
  ##
  ## This is mostly for testing.
  let message_bytes: PyBytes = message.encode("utf-8")
  let obj: ptr log_context = cast[ptr log_context](malloc(csize_t(sizeof(log_context))))
  if obj == nil:
    raise MemoryError("Failed to allocate a log context")
  try:
    obj.`class _` = addr log_class
    obj.name = name   # may raise, for a str that is not valid UTF-8
    lib.av_log(cast[pointer](obj), level, "%s", cast[ptr cchar](message_bytes))
  finally:
    free(obj)

proc log_callback_gil(level: cint, c_name: ptr Const[cchar], c_message: ptr cchar) =
  global error_count
  global skip_count
  global last_log
  global last_log_dest
  global last_error
  let name = (if c_name isnot nil: cast[PyStr](c_name) else: "")
  let message = cast[PyBytes](c_message).decode("utf8", "backslashreplace")
  let log = (level, name, message)
  # We have to filter it ourselves, but we will still process it in general so
  # it is available to our error handling.
  # Note that FFmpeg's levels are backwards from Python's.
  let isInteresting = level <= level_threshold
  # Skip messages which are identical to the previous.
  # TODO: Be smarter about threads.
  var isRepeated: bool = false
  var repeat_log: PyObject = nil
  with skip_lock:
    if isInteresting:
      isRepeated = skip_repeated and last_log == log
      if isRepeated:
        skip_count += 1
      elif skip_count != 0:
        # Now that we have hit the end of the repeat cycle, tally up how many.
        if skip_count == 1:
          repeat_log = last_log
        else:
          repeat_log = (last_log[0], last_log[1], &"{last_log[2]} (repeated {skip_count} more times)")
        skip_count = 0
      last_log = log
    # Hold onto errors for err_check.
    if level == lib.AV_LOG_ERROR:
      error_count += 1
      last_error = log
  if repeat_log != nil:
    discard log_callback_emit(repeat_log)
  if isInteresting and not isRepeated:
    last_log_dest = log_callback_emit(log)

proc log_callback_emit(log: PyObject): PyObject =
  ## Returns the Capture list the log went to, or nil for the logger.
  let (lib_level, name, message) = log
  let captures = thread_captures.get(get_ident()) or global_captures
  if captures:
    captures[-1].append(log)
    return captures[-1]
  let py_level = adapt_level(lib_level)
  let logger_name = (if name: "libav." & name else: "libav.generic")
  import py/logging
  if not loggingImported:
    loggingImported = true
    if "libav" notin logging.Logger.manager.loggerDict:
      logging.getLogger("libav").setLevel(logging.WARNING)
  let logger = logging.getLogger(logger_name)
  logger.log(py_level, message.strip())
  nil

proc log_callback(raw: pointer, level: cint, format: ptr Const[cchar], args: lib.va_list) {.cdecl, nogil, raises: [].} =
  let inited: bool = Py_IsInitialized() != 0
  if not inited:
    return
  if level > c_level_threshold and level != lib.AV_LOG_ERROR:
    return
  # Format the message.
  var message: array[1024, cchar]
  discard vsnprintf(message, 1023, format, args)
  # Get the name.
  var name: ptr Const[cchar] = nil
  let cls: ptr lib.AVClass = (if raw != nil: cast[ptr ptr lib.AVClass](raw)[0] else: nil)
  if cls != nil and cls.item_name != nil:
    name = cls.item_name(raw)
  acquireGil:
    try:
      log_callback_gil(level, name, message)
    except Exception:
      fprintf(stderr, "av.logging: exception while handling %s[%d]: %s\n", name, level, message)
      # For some reason PyErr_PrintEx(0) won't work. Reading the exception
      # being handled does not fail.
      {.cast(raises: []).}:
        let (exc, `type _`, tb) = sys.exc_info()
        PyErr_Display(exc, `type _`, tb)

proc nolog_callback(raw: pointer, level: cint, format: ptr Const[cchar], args: lib.va_list) {.cdecl, nogil, raises: [].} =
  discard

lib.av_log_set_callback(nolog_callback)

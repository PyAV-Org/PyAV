import libav as lib
from av/error import err_check

type DeviceInfo {.pyclass.} = ref object
  ## Information about an input or output device.
  ##
  ## :param str name: The device identifier, for use as the first argument to :func:`av.open`.
  ## :param str description: Human-readable description of the device.
  ## :param bool is_default: Whether this is the default device.
  ## :param list media_types: Media types this device provides, e.g. ``["video"]``, ``["audio"]``,
  ##     or ``["video", "audio"]``.
  name: PyStr
  description: PyStr
  is_default: PyBool
  media_types: PyListOf[PyStr]

proc `=repr`(self: DeviceInfo): PyStr =
  let default = (if self.is_default: " (default)" else: "")
  &"<av.DeviceInfo {self.name!r} {self.description!r}{default}>"

proc buildDeviceList(device_list: ptr lib.AVDeviceInfoList): PyListOf[DeviceInfo] =
  var deviceInfo: ptr lib.AVDeviceInfo
  var mt: lib.AVMediaType
  var s: ptr Const[cchar]
  for i in 0 ..< device_list.nb_devices:
    deviceInfo = device_list.devices[i]
    var media_types: PyListOf[PyStr] = []
    for j in 0 ..< deviceInfo.nb_media_types:
      mt = deviceInfo.media_types[j]
      s = lib.av_get_media_type_string(mt)
      if s != nil:
        media_types.append(s)
    result.append(DeviceInfo(name = deviceInfo.device_name or "", description = deviceInfo.device_description or "", is_default = i == device_list.default_device, media_types = media_types))

proc `_ enumerate_via_log_fallback`(format_name: PyStr): PyListOf[DeviceInfo] {.def.} =
  ## Fallback for formats (e.g. avfoundation) that log devices instead of
  ## implementing get_device_list. Opens the format with list_devices=1 and
  ## parses the INFO log output.
  from py/av import logging as avlogging

  let fmt: ptr Const[lib.AVInputFormat] = lib.av_find_input_format(format_name)
  var opts: ptr lib.AVDictionary = nil
  discard lib.av_dict_set(addr opts, "list_devices", "1", 0)
  var ctx: ptr lib.AVFormatContext = nil
  # Temporarily enable INFO logging so Capture receives device list messages.
  let old_level = avlogging.get_level()
  avlogging.set_level(avlogging.INFO)
  try:
    with avlogging.Capture() as logs:
      releaseGil:
        discard lib.avformat_open_input(addr ctx, "", fmt, addr opts)
        if ctx != nil:
          lib.avformat_close_input(addr ctx)

    var current_media_type = "video"
    for _, _, message in logs:
      var message = message.strip()
      if "video devices" in message.lower():
        current_media_type = "video"
      elif "audio devices" in message.lower():
        current_media_type = "audio"
      else:
        # A device line: "[index] description".
        let (head, sep, rest) = message.partition("] ")
        let index = head.removeprefix("[")
        let description = rest.partition("\n")[0]
        if sep and head.startswith("[") and index.isascii() and index.isdecimal() and description:
          result.append(DeviceInfo(name = index, description = description, is_default = false, media_types = [current_media_type]))
  finally:
    avlogging.set_level(old_level)
    lib.av_dict_free(addr opts)

proc enumerate_input_devices(format_name: PyStr): PyListOf[DeviceInfo] {.def.} =
  ## List the available input devices for a given format.
  ##
  ## :param str format_name: The format name, e.g. ``"avfoundation"``, ``"dshow"``, ``"v4l2"``.
  ## :rtype: list[DeviceInfo]
  ## :raises ValueError: If *format_name* is not a known input format.
  ## :raises av.FFmpegError: If the device does not support enumeration.
  ##
  ## Example::
  ##
  ##     for device in av.enumerate_input_devices("avfoundation"):
  ##         print(device.name, device.description)
  let fmt: ptr Const[lib.AVInputFormat] = lib.av_find_input_format(format_name)
  if fmt == nil:
    raise ValueError(&"no such input format: {format_name!r}")

  var deviceList: ptr lib.AVDeviceInfoList = nil
  var ret: cint
  try:
    releaseGil:
      ret = lib.avdevice_list_input_sources(fmt, nil, nil, addr deviceList)

    err_check(ret)
    return buildDeviceList(deviceList)
  except NotImplementedError:
    # Format doesn't implement get_device_list (e.g. avfoundation).
    # Fall back to opening with list_devices=1 and parsing the log output.
    return `_ enumerate_via_log_fallback`(format_name)
  finally:
    lib.avdevice_free_list_devices(addr deviceList)

proc enumerate_output_devices(format_name: PyStr): PyListOf[DeviceInfo] {.def.} =
  ## List the available output devices for a given format.
  ##
  ## :param str format_name: The format name, e.g. ``"audiotoolbox"``.
  ## :rtype: list[DeviceInfo]
  ## :raises ValueError: If *format_name* is not a known output format.
  ## :raises av.FFmpegError: If the device does not support enumeration.
  let fmt: ptr Const[lib.AVOutputFormat] = lib.av_guess_format(format_name, nil, nil)
  if fmt == nil:
    raise ValueError(&"no such output format: {format_name!r}")

  var deviceList: ptr lib.AVDeviceInfoList = nil
  var ret: cint
  releaseGil:
    ret = lib.avdevice_list_output_sinks(fmt, nil, nil, addr deviceList)

  err_check(ret)
  try:
    return buildDeviceList(deviceList)
  finally:
    lib.avdevice_free_list_devices(addr deviceList)

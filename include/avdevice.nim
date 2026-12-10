{.push header: "libavdevice/avdevice.h", importc, nogil.}

proc avdevice_version*(): cuint
proc avdevice_configuration*(): ptr Const[cchar]
proc avdevice_license*(): ptr Const[cchar]
proc avdevice_register_all*()

type AVDeviceInfo* {.importc: "struct AVDeviceInfo".} = object
  device_name*: ptr cchar
  device_description*: ptr cchar
  nb_media_types*: cint
  media_types*: ptr AVMediaType

type AVDeviceInfoList* {.importc: "struct AVDeviceInfoList".} = object
  devices*: ptr ptr AVDeviceInfo
  nb_devices*: cint
  default_device*: cint

proc avdevice_list_input_sources*(device: ptr Const[AVInputFormat]; device_name: ptr Const[cchar]; device_options: ptr AVDictionary; device_list: ptr ptr AVDeviceInfoList): cint
proc avdevice_list_output_sinks*(device: ptr Const[AVOutputFormat]; device_name: ptr Const[cchar]; device_options: ptr AVDictionary; device_list: ptr ptr AVDeviceInfoList): cint
proc avdevice_free_list_devices*(device_list: ptr ptr AVDeviceInfoList)

{.pop.}

import libav as lib

{.push header: "libswscale/swscale.h", importc, nogil.}

proc swscale_version*(): cuint
proc swscale_configuration*(): ptr Const[cchar]
proc swscale_license*(): ptr Const[cchar]

{.pop.}
{.push header: "libswresample/swresample.h", importc, nogil.}

proc swresample_version*(): cuint
proc swresample_configuration*(): ptr Const[cchar]
proc swresample_license*(): ptr Const[cchar]

{.pop.}

lib.avdevice_register_all()
# Exports.
let time_base = lib.AV_TIME_BASE
proc decode_version(v: cint): PyTuple =
  if v < 0:
    return (-1, -1, -1)
  let major = (v shr 16) and 255
  let minor = (v shr 8) and 255
  let micro = v and 255
  (major, minor, micro)

# Return an informative version string.
# This usually is the actual release version number or a git commit
# description. This string has no fixed format and can change any time. It
# should never be parsed by code.
let ffmpeg_version_info = lib.av_version_info()
let library_meta = {"libavutil": PyDict(version = decode_version(lib.avutil_version()), configuration = lib.avutil_configuration(), license = lib.avutil_license()), "libavcodec": PyDict(version = decode_version(lib.avcodec_version()), configuration = lib.avcodec_configuration(), license = lib.avcodec_license()), "libavformat": PyDict(version = decode_version(lib.avformat_version()), configuration = lib.avformat_configuration(), license = lib.avformat_license()), "libavdevice": PyDict(version = decode_version(lib.avdevice_version()), configuration = lib.avdevice_configuration(), license = lib.avdevice_license()), "libavfilter": PyDict(version = decode_version(lib.avfilter_version()), configuration = lib.avfilter_configuration(), license = lib.avfilter_license()), "libswscale": PyDict(version = decode_version(swscale_version()), configuration = swscale_configuration(), license = swscale_license()), "libswresample": PyDict(version = decode_version(swresample_version()), configuration = swresample_configuration(), license = swresample_license())}
let library_versions = {for name, meta in library_meta: {name: meta["version"]}}

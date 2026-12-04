import os

import av
import av.datasets
from av.bitstream import BitStreamFilterContext

# We want an H.264 stream in the Annex B byte-stream format.
h264_path = "night-sky.h264"
if not os.path.exists(h264_path):
    with (
        av.open(
            av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")
        ) as container,
        open(h264_path, "wb") as out,
    ):
        stream = container.streams.video[0]
        bsf = BitStreamFilterContext("h264_mp4toannexb", stream)
        for packet in container.demux(stream):
            for filtered in bsf.filter(packet):
                out.write(bytes(filtered))


fh = open(h264_path, "rb")

codec = av.CodecContext.create("h264", "r")

while True:
    chunk = fh.read(1 << 16)

    packets = codec.parse(chunk)
    print(f"Parsed {len(packets)} packets from {len(chunk)} bytes:")

    for packet in packets:
        print("   ", packet)

        frames = codec.decode(packet)
        for frame in frames:
            print("       ", frame)

    # We wait until the end to bail so that the last empty `buf` drains
    # the parser.
    if not chunk:
        break

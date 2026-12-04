import av
import av.datasets
from av.subtitles.subtitle import AssSubtitle

av.logging.set_level(av.logging.VERBOSE)

input_ = av.open(av.datasets.fate("sub/WebVTT_capability_tester.vtt"))
output = av.open("remuxed.vtt", "w")

in_stream = input_.streams.subtitles[0]
out_stream = output.add_stream_from_template(in_stream)

for packet in input_.demux(in_stream):
    if packet.size == 0:
        continue
    packet.stream = out_stream
    output.mux(packet)

input_.close()
output.close()

print("Remuxing done")

with av.open("remuxed.vtt") as f:
    for sub in f.decode(subtitles=0):
        if isinstance(sub, AssSubtitle):
            print(sub.ass)

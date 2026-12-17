from itertools import chain

import av
import av.datasets

av.logging.set_level(av.logging.VERBOSE)

input_file = av.open(av.datasets.fate("audio-reference/chorusnoise_2ch_44kHz_s16.wav"))
output_file = av.open("output.wav", mode="w")

input_stream = input_file.streams.audio[0]
output_stream = output_file.add_stream("pcm_s16le", rate=input_stream.cctx.rate)

graph = av.filter.Graph()
graph.link_nodes(
    graph.add_abuffer(template=input_stream),
    graph.add("atempo", "2.0"),
    graph.add("abuffersink"),
).configure()

# Signal EOF to atempo so it releases buffered audio before we drain the encoder.
for frame in chain(input_file.decode(input_stream), (None,)):
    graph.push(frame)
    while True:
        try:
            for packet in output_stream.encode(graph.pull()):
                output_file.mux(packet)
        except (av.BlockingIOError, av.EOFError):
            break

# Mux what the encoder still holds
output_file.mux(output_stream.drain())

input_file.close()
output_file.close()

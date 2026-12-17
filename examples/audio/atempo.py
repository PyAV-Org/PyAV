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


def mux_available_audio():
    while True:
        try:
            for packet in output_stream.encode(graph.pull()):
                output_file.mux(packet)
        except (av.BlockingIOError, av.EOFError):
            break


for frame in input_file.decode(input_stream):
    graph.push(frame)
    mux_available_audio()

# Signal EOF to atempo so it releases buffered audio before we drain the encoder.
graph.push(None)
mux_available_audio()

# Mux what the encoder still holds
output_file.mux(output_stream.drain())

input_file.close()
output_file.close()

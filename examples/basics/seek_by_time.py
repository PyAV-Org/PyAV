"""Decode the first frame at or after an elapsed presentation time."""

from argparse import ArgumentParser
from fractions import Fraction

import av
import av.datasets


def main() -> None:
    parser = ArgumentParser(description=__doc__)
    parser.add_argument(
        "video", nargs="?", help="Path to a seekable video file (default: sample video)"
    )
    parser.add_argument(
        "seconds",
        nargs="?",
        type=Fraction,
        default=Fraction(1),
        help="Elapsed seconds from stream start (default: %(default)s)",
    )
    args = parser.parse_args()
    if args.seconds < 0:
        parser.error("seconds must be non-negative")

    video = args.video
    if video is None:
        video = av.datasets.curated("pexels/time-lapse-video-of-night-sky-857195.mp4")

    with av.open(video) as container:
        if not container.streams.video:
            raise SystemExit("The input has no video stream.")

        stream = container.streams.video[0]
        base = stream.time_base
        if not base:
            raise SystemExit("The video stream has no time base.")

        tick = Fraction(base.numerator, base.denominator)
        start = (stream.start_time or 0) * tick
        target = start + args.seconds

        # A seek with a stream uses that stream's timestamp units.
        container.seek(target // tick, stream=stream, backward=True)

        for frame in container.decode(stream):
            pts, frame_base = frame.pts, frame.time_base
            if pts is None or not frame_base:
                continue

            frame_time = pts * Fraction(frame_base.numerator, frame_base.denominator)
            if frame_time >= target:
                print(f"Frame at {float(frame_time - start):.6f} s (PTS={pts})")
                return

    raise SystemExit("No decoded video frame at or after the requested time.")


if __name__ == "__main__":
    main()

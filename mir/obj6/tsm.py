"""cli for trying out the obj6 stuff.

  python tsm.py in.wav out.wav --stretch 1.5        time stretch
  python tsm.py in.wav out.wav --semitones -3       pitch shift, same length
  python tsm.py in.wav out.wav --stretch 1.5 --ola  plain ola instead of wsola
  python tsm.py --demo demo.wav --semitones 5       makes a test tone + clicks

wav io is just stdlib wave so 16 bit pcm only, stereo gets squashed to mono.
"""

import argparse
import wave

import numpy as np

from pitch_shift import pitch_shift
from wsola import ola_stretch, wsola


def read_wav(path):
    with wave.open(path) as f:
        n_ch, sw, sr, n = (
            f.getnchannels(),
            f.getsampwidth(),
            f.getframerate(),
            f.getnframes(),
        )
        raw = f.readframes(n)
    if sw != 2:
        raise ValueError(f"{path}: only 16-bit PCM wavs are supported (got {sw*8}-bit)")
    x = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    if n_ch > 1:
        x = x.reshape(-1, n_ch).mean(axis=1)
    return x, sr


def write_wav(path, x, sr):
    x = np.clip(x, -1.0, 1.0)
    with wave.open(path, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(sr)
        f.writeframes((x * 32767).astype(np.int16).tobytes())


def demo_signal(sr=44100, seconds=4.0):
    """440hz tone plus a click every quarter second so theres tonal and
    transient stuff to hear the artifacts on."""
    t = np.arange(int(sr * seconds)) / sr
    x = 0.4 * np.sin(2 * np.pi * 440 * t)
    x[(t % 0.25) * sr < 16] = 0.9
    return x.astype(np.float32), sr


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("input", nargs="?")
    p.add_argument("output", nargs="?")
    p.add_argument("--stretch", type=float, help="time-stretch ratio (>1 slower)")
    p.add_argument("--semitones", type=float, help="pitch shift in semitones")
    p.add_argument("--ola", action="store_true", help="use plain OLA instead of WSOLA")
    p.add_argument("--demo", action="store_true", help="synthesize the input signal")
    p.add_argument("--N", type=int, default=2048, help="frame size")
    args = p.parse_args()

    if args.demo:
        x, sr = demo_signal()
        if args.input:
            write_wav(args.input, x, sr)
            print(f"wrote demo input -> {args.input}")
    else:
        if not args.input:
            p.error("need an input wav (or --demo)")
        x, sr = read_wav(args.input)

    if not args.output:
        p.error("need an output path")

    if args.stretch:
        fn = ola_stretch if args.ola else wsola
        y = fn(x, args.stretch, N=args.N)
    elif args.semitones:
        y = pitch_shift(x, args.semitones, N=args.N)
    else:
        p.error("pass --stretch or --semitones")

    write_wav(args.output, y, sr)
    print(f"{len(x)/sr:.2f}s -> {len(y)/sr:.2f}s   wrote {args.output}")


if __name__ == "__main__":
    main()

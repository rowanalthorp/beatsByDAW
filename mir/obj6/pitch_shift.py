"""pitch shift = resample for the pitch, then stretch back to the same length.

r = 2^(semitones/12)

varispeed gives pitch x r but also shrinks/grows the length by r, so we stretch
it back with wsola and the pitch stays where we put it.
"""

import numpy as np
from wsola import wsola


def varispeed(x, r):
    """resamples by r so the output is len(x)/r samples. played back at the same
    sample rate thats pitch x r and length / r. just linear interp for now, good
    enough for a prototype."""
    n_out = int(round(len(x) / r))
    idx = np.linspace(0, len(x) - 1, n_out)
    return np.interp(idx, np.arange(len(x)), x).astype(np.float32)


def pitch_shift(x, semitones, N=2048):
    """shift by semitones (positive = up) while keeping the original length."""
    r = 2 ** (semitones / 12)
    return wsola(varispeed(x, r), r, N=N)

"""Time stretching stuff for obj 6.

ola = overlap add. chop the audio into frames, space them differently and blend
them back together.
wsola = same thing but each frame gets to slide around a little to line up with
what we already wrote into the output.

alpha > 1 makes it longer/slower, alpha < 1 makes it shorter/faster
"""

import numpy as np
from numpy.lib.stride_tricks import sliding_window_view


def hann(N):
    return 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(N) / N)


def ola_stretch(x, alpha, N=2048):
    """basic overlap-add stretcher. works but periodic stuff gets doubled and
    warbly cause the frames land wherever the hop puts them and dont line up."""
    Ha, Hs = N // 4, max(1, int(round(N // 4 * alpha)))
    w = hann(N)
    n_frames = int(np.ceil(len(x) / Ha))
    y = np.zeros(n_frames * Hs + N)
    norm = np.zeros_like(y)
    xp = np.concatenate([x, np.zeros(N)])  # pad so the last frame can read past the end
    for m in range(n_frames):
        a, s = m * Ha, m * Hs
        y[s : s + N] += xp[a : a + N] * w
        norm[s : s + N] += w
    out = y[: n_frames * Hs] / np.maximum(norm[: n_frames * Hs], 1e-8)
    return out


def wsola(x, alpha, N=2048, delta=None):
    """same spacing as ola but each frame can move +/- delta around m*Ha and we
    pick the spot that best matches whats already written in the output."""
    if delta is None:
        delta = N // 4
    Ha, Hs = N // 4, max(1, int(round(N // 4 * alpha)))
    w = hann(N)
    n_frames = int(np.ceil(len(x) / Ha))
    y = np.zeros(n_frames * Hs + N)
    norm = np.zeros_like(y)
    xp = np.concatenate([x, np.zeros(N)])

    for m in range(n_frames):
        t_nom, s = m * Ha, m * Hs
        if m == 0:
            tau = t_nom
        else:
            # the new frame at s overlaps what we already wrote by N - Hs samples
            O = N - Hs
            if O <= 0:  # alpha >= 4, frames dont overlap so nothing to match to
                tau = min(t_nom, len(xp) - N)
                y[s : s + N] += xp[tau : tau + N] * w
                norm[s : s + N] += w
                continue
            lo = max(0, t_nom - delta)
            hi = min(len(x) - O, t_nom + delta)
            if hi <= lo:
                tau = min(t_nom, len(xp) - N)
            else:
                # every candidate window of length O in the search range
                cands = sliding_window_view(x[lo : hi + O], O)
                prev = y[s : s + O]
                denom = np.linalg.norm(cands, axis=1) * np.linalg.norm(prev) + 1e-8
                corr = (cands @ prev) / denom
                tau = lo + int(np.argmax(corr))
        y[s : s + N] += xp[tau : tau + N] * w
        norm[s : s + N] += w

    out = y[: n_frames * Hs] / np.maximum(norm[: n_frames * Hs], 1e-8)
    return out


# back-compat / convenience
stretch = wsola

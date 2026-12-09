#pragma once

#include <vector>

// stretches a mono signal by alpha (>1 = longer, <1 = shorter) without changing pitch.
// wsola = ola but each frame slides +/- a bit to line up with what we already wrote.
// audio_clip handles de-interleaving, this only sees one channel at a time
std::vector<float> wsola_stretch(const std::vector<float> &x, double alpha, int N = 2048);

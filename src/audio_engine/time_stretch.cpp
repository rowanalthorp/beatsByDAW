#include "time_stretch.h"

#include <algorithm>
#include <cmath>

static constexpr double PI = 3.14159265358979323846;

static std::vector<float> hann(int N) {
    std::vector<float> w(N);
    for (int n = 0; n < N; ++n) {
        w[n] = 0.5f - 0.5f * std::cos(2.0 * PI * n / N);
    }
    return w;
}

// normalized dot product of x[a..a+O) against y[b..b+O)
static float corr(const float *a, const float *b, int O) {
    double dot = 0.0, na = 0.0, nb = 0.0;
    for (int i = 0; i < O; ++i) {
        dot += static_cast<double>(a[i]) * b[i];
        na += static_cast<double>(a[i]) * a[i];
        nb += static_cast<double>(b[i]) * b[i];
    }
    return static_cast<float>(dot / (std::sqrt(na) * std::sqrt(nb) + 1e-8));
}

// wsola as per Verhelst & Roelands "Waveform Similarity Based Overlap-Add" [19],
// implementation follows the FMP notebooks [17]
std::vector<float> wsola_stretch(const std::vector<float> &x, double alpha, int N) {
    if (x.empty() || alpha <= 0.0) return {};
    if (alpha == 1.0) return x;

    const int Ha = N / 4;
    const int Hs = std::max(1, static_cast<int>(std::lround(Ha * alpha)));
    const int delta = N / 4;
    const std::vector<float> w = hann(N);

    const int n_frames = static_cast<int>((x.size() + Ha - 1) / Ha);
    std::vector<float> y(static_cast<size_t>(n_frames) * Hs + N, 0.0f);
    std::vector<float> norm(y.size(), 0.0f);

    // pad so the last frame can read past the end
    std::vector<float> xp(x.begin(), x.end());
    xp.resize(x.size() + N, 0.0f);

    for (int m = 0; m < n_frames; ++m) {
        const int t_nom = m * Ha;
        const int s = m * Hs;
        int tau = t_nom;
        if (m > 0) {
            // the new frame at s overlaps what we already wrote by N - Hs samples
            const int O = N - Hs;
            if (O > 0) {
                const int lo = std::max(0, t_nom - delta);
                const int hi = std::min(static_cast<int>(x.size()) - O, t_nom + delta);
                if (hi > lo) {
                    const float *prev = y.data() + s;
                    float best = -1.0f;
                    for (int cand = lo; cand <= hi; ++cand) {
                        const float c = corr(x.data() + cand, prev, O);
                        if (c > best) {
                            best = c;
                            tau = cand;
                        }
                    }
                }
            }
            tau = std::min(tau, static_cast<int>(xp.size()) - N);
        }
        for (int n = 0; n < N; ++n) {
            y[s + n] += xp[tau + n] * w[n];
            norm[s + n] += w[n];
        }
    }

    const size_t out_len = static_cast<size_t>(n_frames) * Hs;
    y.resize(out_len);
    for (size_t i = 0; i < out_len; ++i) {
        y[i] /= std::max(norm[i], 1e-8f);
    }
    return y;
}

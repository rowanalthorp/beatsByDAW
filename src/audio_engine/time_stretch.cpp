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

// normalized dot product of x[a..a+O) against prev (whose norm is precomputed).
// stride > 1 subsamples both for a cheaper rough score
static float corr(const float *a, const float *prev, int O, double prev_norm, int stride = 1) {
    double dot = 0.0, na = 0.0;
    for (int i = 0; i < O; i += stride) {
        dot += static_cast<double>(a[i]) * prev[i];
        na += static_cast<double>(a[i]) * a[i];
    }
    return static_cast<float>(dot / (std::sqrt(na) * prev_norm + 1e-8));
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

    // pad so the last frame plus the correlation overlap can read past the end
    std::vector<float> xp(x.begin(), x.end());
    xp.resize(x.size() + N + Ha, 0.0f);

    for (int m = 0; m < n_frames; ++m) {
        const int t_nom = m * Ha;
        const int s = m * Hs;
        int tau = t_nom;
        if (m > 0) {
            // the new frame at s overlaps what we already wrote by N - Hs samples
            const int O = N - Hs;
            if (O > 0) {
                const float *prev = y.data() + s;
                double nb = 0.0;
                for (int i = 0; i < O; ++i) nb += static_cast<double>(prev[i]) * prev[i];
                const double prev_norm = std::sqrt(nb);

                const int lo = std::max(0, t_nom - delta);
                const int hi = std::min(static_cast<int>(x.size()) - O, t_nom + delta);
                if (hi > lo) {
                    // corr reads go through the padded copy - t_nom can point past
                    // the real end on the last frames
                    if (corr(xp.data() + t_nom, prev, O, prev_norm) >= 0.97f) {
                        tau = t_nom;
                    } else {
                        // coarse pass: every 2nd candidate scored on every 4th sample
                        int best_tau = t_nom;
                        float best = -1.0f;
                        for (int cand = lo; cand <= hi; cand += 2) {
                            const float c = corr(xp.data() + cand, prev, O, prev_norm, 4);
                            if (c > best) {
                                best = c;
                                best_tau = cand;
                            }
                        }
                        // fine pass: full-res scores around the coarse winner
                        const int flo = std::max(lo, best_tau - 3);
                        const int fhi = std::min(hi, best_tau + 3);
                        for (int cand = flo; cand <= fhi; ++cand) {
                            const float c = corr(xp.data() + cand, prev, O, prev_norm);
                            if (c > best) {
                                best = c;
                                best_tau = cand;
                            }
                        }
                        tau = best_tau;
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

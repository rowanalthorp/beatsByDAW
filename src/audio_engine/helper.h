#pragma once

#include <miniaudio.h>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <limits>

constexpr ma_uint64 maxInt64 = std::numeric_limits<ma_uint64>::max();

// Rounds to the nearest frame. Returns false for NaN, infinity, negative or too large.
inline bool seconds_to_frames(double seconds, ma_uint32 sample_rate, ma_uint64 &out_frames) {
    if (!std::isfinite(seconds) || seconds < 0.0 || sample_rate == 0) return false;
    const long double frames = std::round(static_cast<long double>(seconds) * sample_rate);
    if (frames >= static_cast<long double>(std::numeric_limits<ma_uint64>::max())) return false;
    out_frames = static_cast<ma_uint64>(frames);
    return true;
}

// Number of interleaved samples in a block of frames.
inline std::size_t to_sample_count(ma_uint64 frames, ma_uint32 channels) {
    return static_cast<std::size_t>(frames) * channels;
}

inline void clear_samples(float *buffer, std::size_t sample_count) {
    std::memset(buffer, 0, sample_count * sizeof(float));
}
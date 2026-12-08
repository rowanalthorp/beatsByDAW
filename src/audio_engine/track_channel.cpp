#include "track_channel.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

TrackChannel::TrackChannel(int track_id) : id(track_id) {}

TrackChannel::~TrackChannel() {
    if (delay_initialized) ma_delay_uninit(&delay, nullptr);
}

void TrackChannel::add_clip(std::unique_ptr<AudioClip> clip) {
    if (clip != nullptr) {
        clips.push_back(std::move(clip));
    }
}

void TrackChannel::mix_frames(
    float *output,
    float *clip_buffer,
    ma_uint64 timeline_start_frame,
    ma_uint32 frame_count,
    ma_uint32 channels
) {
    const std::size_t sample_count = static_cast<std::size_t>(frame_count) * channels;
    std::memset(output, 0, sample_count * sizeof(float));

    const bool clips_finished = std::all_of(
        clips.begin(),
        clips.end(),
        [](const std::unique_ptr<AudioClip> &clip) {
            return clip == nullptr || clip->is_finished();
        }
    );
    for (const std::unique_ptr<AudioClip> &clip : clips) {
        if (clip != nullptr) {
            clip->mix_frames(output, clip_buffer, timeline_start_frame, frame_count, channels);
        }
    }

    if (!delay_initialized) return;
    if (!clips_finished) {
        delay_tail_frames = get_delay_tail_frames();
    } else {
        delay_tail_frames = delay_tail_frames > frame_count
            ? delay_tail_frames - frame_count
            : 0;
    }

    ma_delay_process_pcm_frames(&delay, clip_buffer, output, frame_count);
    for (std::size_t sample = 0; sample < sample_count; ++sample) {
        output[sample] = output[sample] * (1.0f - delay_mix) + clip_buffer[sample] * delay_mix;
    }
}

bool TrackChannel::seek_to_timeline_frame(ma_uint64 timeline_frame) {
    for (const std::unique_ptr<AudioClip> &clip : clips) {
        if (clip != nullptr && !clip->seek_to_timeline_frame(timeline_frame)) {
            return false;
        }
    }
    if (delay_initialized) {
        const std::size_t sample_count =
            static_cast<std::size_t>(delay.bufferSizeInFrames) * delay.config.channels;
        std::fill(delay.pBuffer, delay.pBuffer + sample_count, 0.0f);
        delay.cursor = 0;
    }
    delay_tail_frames = 0;
    return true;
}

bool TrackChannel::is_loaded() const {
    return std::any_of(clips.begin(), clips.end(), [](const std::unique_ptr<AudioClip> &clip) {
        return clip != nullptr && clip->is_loaded();
    });
}

bool TrackChannel::is_finished() const {
    return delay_tail_frames == 0 &&
        std::all_of(clips.begin(), clips.end(), [](const std::unique_ptr<AudioClip> &clip) {
            return clip == nullptr || clip->is_finished();
        });
}

void TrackChannel::set_volume(float value) { volume = std::clamp(value, 0.0f, 2.0f); }
void TrackChannel::set_pan(float value) { pan = std::clamp(value, -1.0f, 1.0f); }

bool TrackChannel::set_delay(
    bool enabled,
    float time,
    float feedback,
    float mix,
    ma_uint32 sample_rate,
    ma_uint32 channels
) {
    if (!std::isfinite(time) || !std::isfinite(feedback) || !std::isfinite(mix)) return false;
    if (delay_initialized) {
        ma_delay_uninit(&delay, nullptr);
        delay_initialized = false;
    }
    delay_frames = 0;
    delay_tail_frames = 0;
    if (!enabled) return true;
    if (sample_rate == 0 || channels == 0) return false;

    const float delay_seconds = 0.05f + std::clamp(time, 0.0f, 1.0f) * 0.95f;
    delay_frames = static_cast<ma_uint64>(std::lround(delay_seconds * sample_rate));
    ma_delay_config config = ma_delay_config_init(
        channels,
        sample_rate,
        static_cast<ma_uint32>(delay_frames),
        std::clamp(feedback, 0.0f, 0.8f)
    );
    config.delayStart = MA_TRUE;
    if (ma_delay_init(&config, nullptr, &delay) != MA_SUCCESS) {
        delay_frames = 0;
        return false;
    }
    delay_initialized = true;
    delay_mix = std::clamp(mix, 0.0f, 1.0f);
    return true;
}

ma_uint64 TrackChannel::get_delay_tail_frames() const {
    return delay_frames * echo_tail_repeats;
}

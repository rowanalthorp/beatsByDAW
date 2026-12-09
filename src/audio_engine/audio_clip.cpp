#include "audio_clip.h"

#include "time_stretch.h"

#include <algorithm>
#include <cstddef>
#include <cstring>
#include <limits>
#include <utility>

AudioClip::AudioClip(
    std::unique_ptr<AudioDecoder> p_decoder,
    ma_uint64 p_timeline_start_frame,
    ma_uint64 p_source_offset_frame,
    ma_uint64 p_duration_frames,
    bool p_reversed,
    ma_uint64 p_fade_in_frames,
    ma_uint64 p_fade_out_frames,
    double p_stretch
) : decoder(std::move(p_decoder)),
      timeline_start_frame(p_timeline_start_frame),
      source_offset_frame(p_source_offset_frame),
      duration_frames(p_duration_frames),
      reversed(p_reversed),
      fade_in_frames(p_fade_in_frames),
      fade_out_frames(p_fade_out_frames),
      stretch(p_stretch) {}

AudioClip::~AudioClip() {}

ma_uint64 AudioClip::read_frames(void *buffer, ma_uint64 frame_count) {
    if (!is_loaded() || finished) return 0;
    const ma_uint64 remaining_frames = duration_frames == std::numeric_limits<ma_uint64>::max()
        ? std::numeric_limits<ma_uint64>::max()
        : duration_frames - position_frames;
    const ma_uint64 frames_to_read = std::min(frame_count, remaining_frames);
    if (frames_to_read == 0) {
        finished = true;
        return 0;
    }

    const ma_uint64 frames_read = decoder->read_frames(buffer, frames_to_read);
    position_frames += frames_read;
    if (frames_read < frames_to_read ||
        (duration_frames != std::numeric_limits<ma_uint64>::max() &&
            position_frames == duration_frames)) finished = true;
    return frames_read;
}

bool AudioClip::prepare_transform(ma_uint32 channels) {
    if (!needs_prepare() || channels == 0 ||
        duration_frames > prepared_samples.max_size() / channels ||
        !decoder->seek_to_frame(source_offset_frame)) {
        return false;
    }

    prepared_samples.resize(static_cast<std::size_t>(duration_frames) * channels);
    ma_uint64 frames_read = decoder->read_frames(prepared_samples.data(), duration_frames);
    prepared_samples.resize(static_cast<std::size_t>(frames_read) * channels);

    if (reversed) {
        for (ma_uint64 frame = 0; frame < frames_read / 2; ++frame) {
            const ma_uint64 opposite_frame = frames_read - frame - 1;
            for (ma_uint32 channel = 0; channel < channels; ++channel) {
                std::swap(
                    prepared_samples[static_cast<std::size_t>(frame) * channels + channel],
                    prepared_samples[static_cast<std::size_t>(opposite_frame) * channels + channel]
                );
            }
        }
    }

    if (stretch != 1.0) {
        // wsola per Verhelst & Roelands [19]. its mono so we de-interleave and
        // stretch each channel on its own
        std::vector<std::vector<float>> stretched_channels(channels);
        ma_uint64 stretched_frames = 0;
        for (ma_uint32 channel = 0; channel < channels; ++channel) {
            std::vector<float> mono(static_cast<std::size_t>(frames_read));
            for (ma_uint64 frame = 0; frame < frames_read; ++frame) {
                mono[static_cast<std::size_t>(frame)] =
                    prepared_samples[static_cast<std::size_t>(frame) * channels + channel];
            }
            stretched_channels[channel] = wsola_stretch(mono, stretch);
            stretched_frames = std::max<ma_uint64>(
                stretched_frames, stretched_channels[channel].size()
            );
        }
        prepared_samples.assign(static_cast<std::size_t>(stretched_frames) * channels, 0.0f);
        for (ma_uint32 channel = 0; channel < channels; ++channel) {
            const std::vector<float> &mono = stretched_channels[channel];
            for (std::size_t frame = 0; frame < mono.size(); ++frame) {
                prepared_samples[frame * channels + channel] = mono[frame];
            }
        }
        frames_read = stretched_frames;
    }

    duration_frames = frames_read;
    fade_in_frames = std::min(fade_in_frames, duration_frames);
    fade_out_frames = std::min(fade_out_frames, duration_frames);
    return true;
}

ma_uint64 AudioClip::read_prepared_frames(
    float *buffer,
    ma_uint64 source_frame,
    ma_uint64 frame_count,
    ma_uint32 channels
) {
    const ma_uint64 frames_read = std::min(frame_count, duration_frames - source_frame);
    const std::size_t sample_count = static_cast<std::size_t>(frames_read) * channels;
    const std::size_t sample_offset = static_cast<std::size_t>(source_frame) * channels;
    std::memcpy(buffer, prepared_samples.data() + sample_offset, sample_count * sizeof(float));

    position_frames = source_frame + frames_read;
    if (frames_read < frame_count ||
        (duration_frames != std::numeric_limits<ma_uint64>::max() &&
            position_frames == duration_frames)) {
        finished = true;
    }
    return frames_read;
}

void AudioClip::mix_frames(
    float *output,
    float *scratch,
    ma_uint64 block_start_frame,
    ma_uint32 frame_count,
    ma_uint32 channels
) {
    if (finished) return;

    const ma_uint64 block_end_frame =
        frame_count > std::numeric_limits<ma_uint64>::max() - block_start_frame
        ? std::numeric_limits<ma_uint64>::max()
        : block_start_frame + frame_count;
    if (block_end_frame <= timeline_start_frame) return;

    const ma_uint64 overlap_start_frame = std::max(block_start_frame, timeline_start_frame);
    const ma_uint64 source_frame = overlap_start_frame - timeline_start_frame;
    if (duration_frames != std::numeric_limits<ma_uint64>::max() &&
        source_frame >= duration_frames) {
        return;
    }

    ma_uint64 frames_to_read = block_end_frame - overlap_start_frame;
    if (duration_frames != std::numeric_limits<ma_uint64>::max()) {
        frames_to_read = std::min(frames_to_read, duration_frames - source_frame);
    }
    if (frames_to_read == 0) return;

    ma_uint64 frames_read = 0;
    if (needs_prepare()) {
        frames_read = read_prepared_frames(scratch, source_frame, frames_to_read, channels);
    } else {
        if (position_frames != source_frame &&
            !seek_to_timeline_frame(overlap_start_frame)) {
            return;
        }
        frames_read = read_frames(scratch, frames_to_read);
    }

    const std::size_t output_offset =
        static_cast<std::size_t>(overlap_start_frame - block_start_frame) * channels;
    for (ma_uint64 frame = 0; frame < frames_read; ++frame) {
        const ma_uint64 clip_frame = source_frame + frame;
        float gain = 1.0f;
        if (fade_in_frames > 0 && clip_frame < fade_in_frames) {
            gain *= static_cast<float>(clip_frame) / static_cast<float>(fade_in_frames);
        }
        if (fade_out_frames > 0 && duration_frames != std::numeric_limits<ma_uint64>::max()) {
            const ma_uint64 frames_remaining = duration_frames - clip_frame;
            if (frames_remaining < fade_out_frames) {
                gain *= static_cast<float>(frames_remaining) / static_cast<float>(fade_out_frames);
            }
        }
        for (ma_uint32 channel = 0; channel < channels; ++channel) {
            const std::size_t sample = static_cast<std::size_t>(frame) * channels + channel;
            output[output_offset + sample] += scratch[sample] * gain;
        }
    }
}

bool AudioClip::seek_to_timeline_frame(ma_uint64 timeline_frame) {
    if (!is_loaded()) return false;

    const ma_uint64 frame_index = timeline_frame > timeline_start_frame
        ? timeline_frame - timeline_start_frame
        : 0;
    if (duration_frames != std::numeric_limits<ma_uint64>::max() &&
        frame_index >= duration_frames) {
        position_frames = duration_frames;
        finished = true;
        return true;
    }

    if (needs_prepare()) {
        position_frames = frame_index;
        finished = false;
        return true;
    }

    if (frame_index > std::numeric_limits<ma_uint64>::max() - source_offset_frame) return false;
    if (!decoder->seek_to_frame(source_offset_frame + frame_index)) return false;
    position_frames = frame_index;
    finished = false;
    return true;
}

bool AudioClip::is_loaded() const {return decoder != nullptr && decoder->is_loaded(); }

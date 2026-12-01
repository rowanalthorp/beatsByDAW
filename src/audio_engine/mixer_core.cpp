#include "mixer_core.h"
#include <algorithm>
#include <cstring>

MixerCore::MixerCore(ma_uint32 p_channels, ma_uint32 p_max_chunk_frames)
    : channels(p_channels),
        max_chunk_frames(std::max<ma_uint32>(1, p_max_chunk_frames)),
        track_buffer(static_cast<std::size_t>(p_channels) * max_chunk_frames),
        clip_buffer(static_cast<std::size_t>(p_channels) * max_chunk_frames) {
}
MixerCore::~MixerCore() { clear_tracks(); }

void MixerCore::add_track(TrackChannel *track) { if (track != nullptr) { tracks.push_back(track); } }
void MixerCore::clear_tracks() {
    tracks.clear();
    timeline_frame_cursor.store(0);
}

bool MixerCore::set_track_volume(int track_id, float volume) {
    for (TrackChannel *track : tracks) {
        if (track != nullptr && track->get_id() == track_id) {
            track->set_volume(volume);
            return true;
        }
    }
    return false;
}

bool MixerCore::set_track_pan(int track_id, float pan) {
    for (TrackChannel *track : tracks) {
        if (track != nullptr && track->get_id() == track_id) {
            track->set_pan(pan);
            return true;
        }
    }
    return false;
}

void MixerCore::set_master_volume(float volume) {
    master_volume = std::clamp(volume, 0.0f, 2.0f);
}

bool MixerCore::seek_to_timeline_frame(ma_uint64 frame) {
    for (TrackChannel *track : tracks) {
        if (track != nullptr && !track->seek_to_timeline_frame(frame)) {
            return false;
        }
    }

    timeline_frame_cursor.store(frame);
    return true;
}

bool MixerCore::mix_it_groovy_style(float *output, ma_uint32 frame_count) {
    const std::size_t sample_count = static_cast<std::size_t>(frame_count) * channels;
    std::memset(output, 0, sample_count * sizeof(float));
    const ma_uint64 block_start_frame = timeline_frame_cursor.load();

    const bool all_tracks_finished = std::all_of(
        tracks.begin(),
        tracks.end(),
        [](const TrackChannel *track) { return track == nullptr || track->is_finished(); }
    );
    if (all_tracks_finished) return true;

    ma_uint32 offset_frames = 0;
    while (offset_frames < frame_count) {
        const ma_uint32 chunk_frames = std::min(max_chunk_frames, frame_count - offset_frames);
        const std::size_t output_offset = static_cast<std::size_t>(offset_frames) * channels;
        const ma_uint64 chunk_start_frame = block_start_frame + offset_frames;

        for (TrackChannel *track : tracks) {
            if (track == nullptr || track->is_finished()) continue;

            track->mix_frames(
                track_buffer.data(),
                clip_buffer.data(),
                chunk_start_frame,
                chunk_frames,
                channels
            );
            const float volume = track->get_volume();
            const float pan = track->get_pan();
            // Balance the stereo signal while preserving the louder side's original level.
            const float left_gain = pan > 0.0f ? 1.0f - pan : 1.0f;
            const float right_gain = pan < 0.0f ? 1.0f + pan : 1.0f;
            std::size_t frame = 0;
            for (; frame < chunk_frames; ++frame) {
                const std::size_t sample_offset = frame * channels;
                output[output_offset + sample_offset] += track_buffer[sample_offset] * volume * left_gain;
                if (channels > 1) {
                    output[output_offset + sample_offset + 1] +=
                        track_buffer[sample_offset + 1] * volume * right_gain;
                    ma_uint32 channel = 2;
                    for (; channel < channels; ++channel) {
                        output[output_offset + sample_offset + channel] +=
                            track_buffer[sample_offset + channel] * volume;
                    }
                }
            }
        }
        offset_frames += chunk_frames;
    }
    std::size_t sample = 0;
    for (; sample < sample_count; ++sample) {
        output[sample] *= master_volume;
    }
    timeline_frame_cursor.store(block_start_frame + frame_count);

    for (const TrackChannel *track : tracks) {
        if (track != nullptr && !track->is_finished()) {
            return false; // we are returning false if any source is not yet finished playing
        }
    }
    return true;
}
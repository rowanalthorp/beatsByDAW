#pragma once

#include "audio_clip.h"
#include <memory>
#include <vector>

class TrackChannel {
    public:
        explicit TrackChannel(int track_id);
        ~TrackChannel();

        int get_id() const { return id; }
        void add_clip(std::unique_ptr<AudioClip> clip);
        bool has_clips() const { return !clips.empty(); }
        void mix_frames(
            float *output,
            float *clip_buffer,
            ma_uint64 timeline_start_frame,
            ma_uint32 frame_count,
            ma_uint32 channels
        );
        bool seek_to_timeline_frame(ma_uint64 timeline_frame);
        bool is_loaded() const;
        bool is_finished() const;
        float get_volume() const { return volume; }
        void set_volume(float value);
        float get_pan() const { return pan; }
        void set_pan(float value);
        bool set_delay(bool enabled, float time, float feedback, float mix, ma_uint32 sample_rate, ma_uint32 channels);
        ma_uint64 get_delay_tail_frames() const;

    private:
        int id;
        std::vector<std::unique_ptr<AudioClip>> clips;
        float volume = 1.0;
        float pan = 0.0;
        ma_delay delay{};
        bool delay_initialized = false;
        ma_uint64 delay_frames = 0;
        ma_uint64 delay_tail_frames = 0;
        float delay_mix = 0.0f;
        static constexpr ma_uint64 echo_tail_repeats = 8;
};

#include "audio_device.h"

#include <cstddef>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <algorithm>
#include <vector>

AudioDevice::AudioDevice() = default;

AudioDevice::~AudioDevice() {
    stop();
}

void AudioDevice::add_track(TrackChannel *track) { mixer.add_track(track); }
void AudioDevice::clear_tracks() { mixer.clear_tracks(); }
bool AudioDevice::set_track_volume(int track_id, float volume) { return mixer.set_track_volume(track_id, volume); }
bool AudioDevice::set_track_pan(int track_id, float pan) { return mixer.set_track_pan(track_id, pan); }
void AudioDevice::set_master_volume(float volume) { mixer.set_master_volume(volume); }

ma_result AudioDevice::render_to_wav(const std::string &path, ma_uint64 frame_count) { // file for this method doesn't really fit, but it already has a lot of stuff needed for this, so I don't want to make a new file just for this one method
    if (initialized || frame_count == 0 || !mixer.seek_to_timeline_frame(0)) {
        return MA_INVALID_ARGS;
    }

    ma_encoder_config config = ma_encoder_config_init(
        ma_encoding_format_wav,
        ma_format_s16,
        output_channels,
        sample_rate
    );
    ma_encoder encoder{};
    ma_result result = ma_encoder_init_file(path.c_str(), &config, &encoder);
    if (result != MA_SUCCESS) return result;

    constexpr ma_uint32 max_chunk_frames = 1024;
    std::vector<float> output(static_cast<std::size_t>(max_chunk_frames) * output_channels);
    std::vector<std::int16_t> pcm_output(output.size());
    ma_uint64 rendered_frames = 0;
    while (rendered_frames < frame_count) {
        const ma_uint32 chunk_frames = static_cast<ma_uint32>(std::min<ma_uint64>(
            max_chunk_frames,
            frame_count - rendered_frames
        ));
        mixer.mix_it_groovy_style(output.data(), chunk_frames);
        const std::size_t sample_count = static_cast<std::size_t>(chunk_frames) * output_channels;
        for (std::size_t sample = 0; sample < sample_count; ++sample) {
            const float value = std::clamp(output[sample], -1.0f, 1.0f);
            const float scale = value < 0.0f ? 32768.0f : 32767.0f;
            pcm_output[sample] = static_cast<std::int16_t>(std::lround(value * scale));
        }
        ma_uint64 frames_written = 0;
        result = ma_encoder_write_pcm_frames(&encoder, pcm_output.data(), chunk_frames, &frames_written);
        if (result != MA_SUCCESS || frames_written != chunk_frames) {
            if (result == MA_SUCCESS) result = MA_ERROR;
            break;
        }
        rendered_frames += frames_written;
    }

    ma_encoder_uninit(&encoder);
    if (!mixer.seek_to_timeline_frame(0) && result == MA_SUCCESS) return MA_ERROR;
    return result;
}

ma_result AudioDevice::start() {
    if (initialized) {
        return MA_SUCCESS;
    }

    finished.store(false);

    ma_device_config config =
        ma_device_config_init(ma_device_type_playback);
    config.playback.format = ma_format_f32;
    config.playback.channels = output_channels; // NOTE: Make this dynamic later
    config.sampleRate = sample_rate; // NOTE: Make this dynamic later
    config.dataCallback = data_callback;
    config.pUserData = this; // this is so that static callback has access to AudioDevice instance
    
    ma_result result = ma_device_init(nullptr, &config, &device);
    if (result != MA_SUCCESS) {
        return result;
    }

    result = ma_device_start(&device);
    if (result != MA_SUCCESS) {
        ma_device_uninit(&device);
        return result;
    }

    initialized = true;
    return MA_SUCCESS;
}

ma_result AudioDevice::stop() {
    if (!initialized) {
        return MA_SUCCESS;
    }

    ma_result result = MA_SUCCESS;
    if (!paused) { result = ma_device_stop(&device); }

    ma_device_uninit(&device);
    initialized = false;
    paused = false;
    return result;
}

ma_result AudioDevice::pause() {
    if (!initialized || paused) {
        return MA_SUCCESS;
    }

    const ma_result result = ma_device_stop(&device);
    if (result == MA_SUCCESS) {
        paused = true;
    }
    return result;
}

ma_result AudioDevice::resume() {
    if (!initialized || !paused) {
        return MA_SUCCESS;
    }

    const ma_result result = ma_device_start(&device);
    if (result == MA_SUCCESS) {
        paused = false;
    }
    return result;
}

bool AudioDevice::seek_to_frame(ma_uint64 frame) {
    if (initialized && !paused) return false;
    if (!mixer.seek_to_timeline_frame(frame)) return false;
    finished.store(false);
    return true;
}

void AudioDevice::data_callback(
    ma_device *device,
    void *output,
    const void *input,
    ma_uint32 frame_count
) {
    (void)input; // so the compiler does not go cray cray 

    auto *audio_device = static_cast<AudioDevice *>(device->pUserData); // Imma be real this line some AI magic 🙏

    const std::size_t channels = device -> playback.channels;
    const std::size_t sample_count = static_cast<std::size_t>(frame_count) * channels;
    float *cast_output_float = static_cast<float *>(output);

    if (audio_device == nullptr) {
        std::memset(output, 0, sample_count * sizeof(float));
        return;
    }

    if (audio_device->finished.load()) {
        std::memset(output, 0, sample_count * sizeof(float));
        return;
    }

    const bool all_sources_finished = audio_device->mixer.mix_it_groovy_style(cast_output_float, frame_count);
    audio_device->finished.store(all_sources_finished);
}
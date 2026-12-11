#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>
#include <complex>
#include <vector>

namespace godot {
    // obj 5 PI1 + PI2: onsets and tempo of an audio file, ported from mir/onsets.py and mir/tempo.py
    class TempoDetector : public RefCounted {
        GDCLASS(TempoDetector, RefCounted);
        protected:
            static void _bind_methods();
        private:
            // settings. all from rhythm slide 11 and the paper, same numbers as the top of tempo.py
            static constexpr double srate = 44100.0; // same as librosa.load(sr=44100) in the python version
            static constexpr int win_size = 1024; // samples per slice, from rhythm slide 11 (the paper uses 256)
            static constexpr int hop_size = 128; // samples between slice starts, same as the paper
            static constexpr double oss_rate = srate / hop_size; // onset strength values per second (~344.5)
            static constexpr int oss_win_size = 2048; // ~6s windows over the onset curve (paper sec 2.2)
            static constexpr int oss_hop_size = 128; // ~0.37s between windows (same section)
            // histogram goes down to 25 instead of the papers 50 so the half tempo of 50-100 still exists
            static constexpr double bpm_min = 25.0;
            static constexpr double bpm_max = 200.0;
            static constexpr double bpm_step = 0.25;
            static constexpr int bpm_count = 701; // (200 - 25) / 0.25 steps +1 so both 25 and 200 get a bin
            static const std::vector<double> bpms; // the BPM of each histogram bin

            using Complex = std::complex<double>; // the fft needs real + imaginary parts, this just saves typing

            // the two numbers pulse_train_scores gives back, like the tuple in the python
            struct PulseScores {
                double best; // how well the best phase lines up
                double variance; // how much that phase stands out from the others (a steady beat only lines up at one phase)
            };
        public:
            // {bpm, first_guess, onsets (seconds)}. bpm is 0 if the file is under ~6s or cant be read
            static Dictionary analyze(const String &path);

        private:
            static std::vector<double> make_bpms();
            static double sum(const std::vector<double> &values);
            static int argmax(const std::vector<double> &values);
            static int round_half_even(double value);
            static double max_between(const std::vector<double> &values, int from, int to);
            static double mean_between(const std::vector<double> &values, int from, int to);
            static double interp(double x, const std::vector<double> &xs, const std::vector<double> &ys);
            static std::vector<Complex> rfft(const std::vector<double> &samples);
            static std::vector<double> irfft(const std::vector<Complex> &spectrum, size_t n);

            static std::vector<double> load_mono(const String &path);
            static std::vector<double> onset_strength(const std::vector<double> &audio);
            static std::vector<double> detect_onsets(std::vector<double> curve);

            static std::vector<double> generalized_autocorrelation(const std::vector<double> &window);
            static std::vector<double> lags_to_histogram(const std::vector<double> &autocorr);
            static std::vector<double> beat_histogram(const std::vector<double> &curve);
            static std::vector<double> enhance_harmonics(const std::vector<double> &histogram);
            static std::vector<double> find_peaks(
                const std::vector<double> &histogram,
                double low = 50.0,
                double high = 180.0,
                int count = 8
            );
            static PulseScores pulse_train_scores(const std::vector<double> &window, int period);
            static std::vector<double> pulse_histogram(const std::vector<double> &curve);
            static double octave_rule(const std::vector<double> &enhanced, const std::vector<double> &pulses);
    };
}

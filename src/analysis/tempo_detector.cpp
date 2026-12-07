#include "tempo_detector.h"

#include "../audio_engine/audio_decoder.h" // rowans decoder, reusing it to read the file

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#define POCKETFFT_NO_EXCEPTIONS // godot-cpp builds with c++ exceptions turned off, so pocketfft cant use them either
#define POCKETFFT_NO_MULTITHREADING // only ever does one fft at a time, so it doesnt need its thread pool
#include <pocketfft_hdronly.h> // the same fft code numpy and scipy use

#include <algorithm>
#include <cmath>
#include <complex>
#include <vector>

using namespace godot; // use everything from the godot namespace so I dont have to type godot:: every time

// c++ is one of the languages im least familiar with, but its MUCH faster than gdscript for this kind
// of number crunching. this is also way more complicated than the ui and timeline stuff, so theres a lot
// more comments in here while I try to work out wtf is happening
//
// this is my python from mir/onsets.py and mir/tempo.py converted to c++, so it runs way faster and gdscript can
// call it straight from the app. each function is named after the python function it comes from and does the same
// steps with the same numbers, so the app gets the same answers as the python version that got evaluated on ballroom.
// paper: https://webhome.csc.uvic.ca/~gtzan/output/icassp2013tempo_gtzan.pdf
namespace {

const double SRATE = 44100.0; // same as librosa.load(sr=44100) in the python version
const int WIN_SIZE = 1024; // samples per slice, from rhythm slide 11 (the paper uses 256)
const int HOP_SIZE = 128; // samples between slice starts, same as the paper
const double CURVE_RATE = SRATE / HOP_SIZE; // onset strength values per second (~344.5)
const double PI = Math::PI;

using Complex = std::complex<double>; // the fft needs real + imaginary parts, this just saves typing

// the whole file as one channel at 44.1 kHz
std::vector<double> load_mono(const String &path) {
    AudioDecoder decoder;
    std::vector<double> audio;
    // asking for 1 channel makes miniaudio mix stereo down to mono, and it resamples too, like librosa.load.
    // utf8().get_data() turns the godot String into a plain c string, since thats what the decoder wants
    if (!decoder.load(path.utf8().get_data(), static_cast<ma_uint32>(SRATE), 1)) return audio;
    std::vector<float> chunk(65536); // reads a chunk at a time since theres no way to know how long the file is
    while (true) {
        const ma_uint64 read = decoder.read_frames(chunk.data(), chunk.size());
        if (read == 0) break; // nothing left, end of the file
        for (ma_uint64 i = 0; i < read; ++i) audio.push_back(chunk[i]); // adds this chunk onto the end
    }
    return audio;
}

// np.fft.rfft(samples) using pocketfft. n samples in, n / 2 + 1 frequencies out
std::vector<Complex> rfft(const std::vector<double> &samples) {
    const size_t n = samples.size();
    std::vector<Complex> spectrum(n / 2 + 1);
    // pocketfft can also do 2D and 3D arrays, which is why the size and spacing go in as lists. this is just 1D
    pocketfft::r2c({n}, {sizeof(double)}, {sizeof(Complex)}, 0, pocketfft::FORWARD, samples.data(), spectrum.data(), 1.0);
    return spectrum;
}

// onsets.py onset_strength(): spectral flux of the log spectrum, then a light low pass.
// this is the onset strength signal (OSS) from section 2.1 of the paper
std::vector<double> onset_strength(const std::vector<double> &audio) {
    // librosa.stft adds half a slice of silence to both ends, so slice s is centered on sample s * HOP_SIZE
    const int slices = 1 + static_cast<int>(audio.size()) / HOP_SIZE;
    std::vector<double> padded(WIN_SIZE / 2, 0.0);
    padded.insert(padded.end(), audio.begin(), audio.end());
    padded.resize(padded.size() + WIN_SIZE / 2, 0.0);
    // the paper puts a hamming window on each slice before the fft. it fades the slice in and out so the hard cut
    // at the edges doesnt show up as fake frequencies. divides by WIN_SIZE (not WIN_SIZE - 1) so its the exact
    // same window librosa uses
    std::vector<double> window(WIN_SIZE);
    for (int i = 0; i < WIN_SIZE; ++i) window[i] = 0.54 - 0.46 * std::cos(2.0 * PI * i / WIN_SIZE);

    std::vector<double> flux(slices, 0.0); // slice 0 has nothing before it so it stays 0, same as the python pad
    std::vector<double> slice(WIN_SIZE), magnitudes, last_magnitudes;
    for (int s = 0; s < slices; ++s) {
        for (int i = 0; i < WIN_SIZE; ++i) slice[i] = padded[s * HOP_SIZE + i] * window[i]; // one slice with the window on it
        const std::vector<Complex> spectrum = rfft(slice);
        // abs of a complex number is its length, which is how loud that frequency is
        magnitudes.resize(spectrum.size());
        for (size_t b = 0; b < spectrum.size(); ++b) magnitudes[b] = std::abs(spectrum[b]);
        if (s > 0) {
            // paper eq 1: only bins that got louder since the last slice count, since thats new sound starting (the I_PF part).
            // log1p(1000 * x) is LP = ln(1 + 1000|X|), the log squishes loud and quiet together so quieter hits still show up
            double total = 0.0;
            for (size_t b = 0; b < magnitudes.size(); ++b) {
                if (magnitudes[b] > last_magnitudes[b]) {
                    total += std::log1p(1000.0 * magnitudes[b]) - std::log1p(1000.0 * last_magnitudes[b]);
                }
            }
            flux[s] = total;
        }
        std::swap(magnitudes, last_magnitudes); // this slice turns into the last slice, swapping is cheaper than copying
    }

    // the paper smooths the curve with a 7th order low pass filter, 30 Hz cutoff, hamming design (sec 2.1). 7th order means
    // 8 numbers, printed straight out of scipy from firwin(8, 30.0, fs=44100/128, window="hamming") in the python.
    // they add up to 1 so the overall level stays the same
    const int taps = 8;
    const double lowpass[taps] = {0.011328411817344149, 0.05222526425612435, 0.16494447741342116, 0.2715018465131103,
                                  0.2715018465131103, 0.16494447741342116, 0.05222526425612435, 0.011328411817344149};
    // same as lfilter(lowpass, [1.0], flux): each value is a weighted mix of the flux there and the 7 values before it
    std::vector<double> curve(slices, 0.0);
    for (int n = 0; n < slices; ++n) {
        for (int k = 0; k < taps && k <= n; ++k) curve[n] += lowpass[k] * flux[n - k];
    }
    return curve;
}

// biggest value from values[from] up to (but not including) values[to]
double max_between(const std::vector<double> &values, int from, int to) {
    double biggest = values[from];
    for (int i = from + 1; i < to; ++i) biggest = std::max(biggest, values[i]);
    return biggest;
}

// average from values[from] up to (but not including) values[to]
double mean_between(const std::vector<double> &values, int from, int to) {
    double total = 0.0;
    for (int i = from; i < to; ++i) total += values[i];
    return total / (to - from);
}

// onsets.py detect_onsets(): librosa.onset.onset_detect with its default settings, in seconds.
// the paper never picks out onsets, the tempo part uses the whole curve. this is just so the app can show them (PI1).
// takes a copy of the curve since it gets squished to 0-1 first
std::vector<double> detect_onsets(std::vector<double> curve) {
    std::vector<double> onsets;
    const int size = static_cast<int>(curve.size());
    if (size == 0) return onsets;
    // librosa squishes the curve to 0-1 first, so delta means the same thing for quiet and loud songs
    double lowest = curve[0];
    for (double value : curve) lowest = std::min(lowest, value);
    for (double &value : curve) value -= lowest;
    const double highest = max_between(curve, 0, size);
    if (highest <= 0.0) return onsets; // totally flat, so no peaks
    for (double &value : curve) value /= highest;

    // librosas default settings, in curve steps (each step is about 3 ms):
    const int pre_max = 10; // looks back 30 ms for a bigger value
    const int post_max = 1; // and 0 ms ahead. the +1 is librosa making the range include the spot itself I think
    const int pre_avg = 34; // the average uses 100 ms back
    const int post_avg = 35; // and 100 ms ahead (+1 again)
    const int wait = 10; // after an onset, skips 30 ms before looking for the next one
    const double delta = 0.07; // how far above the average a peak has to stick out

    // librosas peak picker: walks along the curve, and a spot counts as an onset if its the biggest value around it
    // AND sticks out above the average around it by delta
    int n = 0;
    while (n < size) {
        const double nearby_max = max_between(curve, std::max(0, n - pre_max), std::min(n + post_max, size));
        const double nearby_mean = mean_between(curve, std::max(0, n - pre_avg), std::min(n + post_avg, size));
        if (curve[n] == nearby_max && curve[n] >= nearby_mean + delta) {
            onsets.push_back(n * HOP_SIZE / SRATE); // curve step -> seconds
            n += wait + 1;
        } else {
            n += 1;
        }
    }
    return onsets;
}

} // namespace

void TempoDetector::_bind_methods() {
    // tells godot about analyze. static so gdscript can call TempoDetector.analyze() without making one first
    ClassDB::bind_static_method("TempoDetector", D_METHOD("analyze", "path"), &TempoDetector::analyze);
}

Dictionary TempoDetector::analyze(const String &path) {
    Dictionary result; // what gdscript gets back
    result["bpm"] = 0.0;
    result["first_guess"] = 0.0;
    result["onsets"] = PackedFloat32Array();
    const std::vector<double> audio = load_mono(path);
    if (audio.empty()) return result; // couldnt read it, so everything stays at 0

    const std::vector<double> curve = onset_strength(audio);
    PackedFloat32Array onsets; // godot array so gdscript can read it
    for (double time : detect_onsets(curve)) onsets.push_back(static_cast<float>(time));
    result["onsets"] = onsets;
    return result;
}
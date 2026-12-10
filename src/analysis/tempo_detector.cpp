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

// settings. all from rhythm slide 11 and the paper, same numbers as the top of tempo.py

const double SRATE = 44100.0; // same as librosa.load(sr=44100) in the python version
const int WIN_SIZE = 1024; // samples per slice, from rhythm slide 11 (the paper uses 256)
const int HOP_SIZE = 128; // samples between slice starts, same as the paper
const double OSS_RATE = SRATE / HOP_SIZE; // onset strength values per second (~344.5)
const double PI = Math::PI;
const int OSS_WIN_SIZE = 2048; // ~6s windows over the onset curve (paper sec 2.2)
const int OSS_HOP_SIZE = 128; // ~0.37s between windows (same section)
// histogram goes down to 25 instead of the papers 50 so the half tempo of 50-100 still exists
const double BPM_MIN = 25.0;
const double BPM_MAX = 200.0;
const double BPM_STEP = 0.25;
const int BPM_COUNT = 701; // (200 - 25) / 0.25 steps +1 so both 25 and 200 get a bin

// small helpers that stand in for numpy functions the python used. Basically just cheating python stuff in
// the "real" code is later on

using Complex = std::complex<double>; // the fft needs real + imaginary parts, this just saves typing

// np.arange(25, 200.25, 0.25) from the python, the BPM of each histogram bin
std::vector<double> make_bpms() {
    std::vector<double> bpms(BPM_COUNT);
    for (int i = 0; i < BPM_COUNT; ++i) bpms[i] = BPM_MIN + i * BPM_STEP;
    return bpms;
}
const std::vector<double> bpms = make_bpms();

// np.sum
double sum(const std::vector<double> &values) {
    double total = 0.0;
    for (double value : values) total += value;
    return total;
}

// np.argmax, the index of the biggest value (the first one if theres a tie)
int argmax(const std::vector<double> &values) {
    int best = 0;
    for (int i = 1; i < static_cast<int>(values.size()); ++i) {
        if (values[i] > values[best]) best = i;
    }
    return best;
}

// np.round and pythons round() both round halves to the nearest even number (2.5 -> 2), and nearbyint does
// the same. If I used plain std::round would round 2.5 up to 3 instead and land in a different bin
int round_half_even(double value) { return static_cast<int>(std::nearbyint(value)); }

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

// np.interp(x, xs, ys): draws straight lines between the (xs, ys) points and reads off the height at x.
// xs has to go from small to big, and past either end it just uses the end value
double interp(double x, const std::vector<double> &xs, const std::vector<double> &ys) {
    if (x <= xs.front()) return ys.front();
    if (x >= xs.back()) return ys.back();
    // walks along until xs[right] is past x, so x sits between xs[left] and xs[right]
    size_t right = 1;
    while (xs[right] <= x) ++right;
    const size_t left = right - 1;
    const double t = (x - xs[left]) / (xs[right] - xs[left]); // how far along from left to right, 0 to 1
    return ys[left] + t * (ys[right] - ys[left]);
}

// np.fft.rfft(samples) using pocketfft. n samples in, n / 2 + 1 frequencies out
std::vector<Complex> rfft(const std::vector<double> &samples) {
    const size_t n = samples.size();
    std::vector<Complex> spectrum(n / 2 + 1);
    // pocketfft can also do 2D and 3D arrays, which is why the size and spacing go in as lists. this is just 1D
    pocketfft::r2c({n}, {sizeof(double)}, {sizeof(Complex)}, 0, pocketfft::FORWARD, samples.data(), spectrum.data(), 1.0);
    return spectrum;
}

// np.fft.irfft(spectrum, n) using pocketfft, turns rfft output back into n samples.
// the 1.0 / n is the same scaling numpy does
std::vector<double> irfft(const std::vector<Complex> &spectrum, size_t n) {
    std::vector<double> samples(n);
    pocketfft::c2r({n}, {sizeof(Complex)}, {sizeof(double)}, 0, pocketfft::BACKWARD, spectrum.data(), samples.data(), 1.0 / n);
    return samples;
}

// onsets (obj 5 PI1): audio -> onset strength curve -> onset times. paper sec 2.1, rhythm slides 11-12

// load_mono: reads the whole file into one list of samples, one channel at 44.1kHz.
// librosa.load(path, sr=44100, mono=True) in the python. everything later assumes 44.1kHz, since thats
// what makes a 1024 slice ~23ms and the curve 344.5 values a second (slide 11), so every song gets
// turned into that first no matter what it was saved as.
// out: a list of samples, each between -1 and 1, or an empty list if the file cant be read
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

// onset_strength: the onset strength signal (OSS), a curve that jumps up whenever a new sound starts.
// onsets.py onset_strength(). paper sec 2.1 + rhythm slide 12, in 4 parts:
//   1. cut the audio into 1024-sample slices, a new one every 128 samples, and fft each one (the stft)
//   2. log of each frequencys loudness, ln(1 + 1000|X|), so quiet hits still count next to loud ones
//   3. spectral flux: add up how much each frequency got LOUDER since the last slice (paper eq 1)
//   4. smooth that with an 8 number low pass filter so one hit is one bump, not a jagged cluster
// out: one value per slice, 344.5 values a second. tempo and onsets both work off this curve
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

// detect_onsets: picks the peaks of the onset curve, which are the onsets (where each note or hit starts).
// onsets.py detect_onsets(), which handed the curve to librosa.onset.onset_detect with its default settings,
// so this copies librosas peak picking rules. the paper never picks out onsets since the tempo part uses the
// whole curve, so this is only so the app can show them (View > Show Onsets).
// in: a copy of the curve (it gets squished to 0-1 first). out: onset times in seconds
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

    // librosas default settings, in curve steps (each step is about 3ms):
    const int pre_max = 10; // looks back 30ms for a bigger value
    const int post_max = 1; // and 0ms ahead. the +1 is librosa making the range include the spot itself I think
    const int pre_avg = 34; // the average uses 100ms back
    const int post_avg = 35; // and 100ms ahead (+1 again)
    const int wait = 10; // after an onset, skips 30ms before looking for the next one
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

// tempo, first guess: onset curve -> beat histogram. paper sec 2.2, rhythm slide 13.
// this is the "self-similarity" idea from rhythm slide 9: which gaps between hits keep repeating

// generalized_autocorrelation: compares one ~6s window of the curve with shifted copies of itself. if hits repeat
// every 172 values, shifting by 172 lines the bumps up, so the result at 172 is big. tempo.py generalized_autocorrelation().
// paper eq 2: A = DFT^-1(|DFT(OSS)|^k) with k = 0.5. normal autocorrelation is k = 2, but the paper found smaller k
// gives narrower peaks (easier to tell lags apart) and gets noisy if it goes too low, so the paper went with 0.5.
// in: 2048 curve values. out: 2048 scores, one per shift (lag)
std::vector<double> generalized_autocorrelation(const std::vector<double> &window) {
    // zero padded to double length like the paper says, I think so the shifts dont wrap round and hit the start again
    std::vector<double> padded = window;
    padded.resize(2 * OSS_WIN_SIZE, 0.0);
    std::vector<Complex> spectrum = rfft(padded);
    for (Complex &value : spectrum) value = std::sqrt(std::abs(value)); // the ^0.5 part
    std::vector<double> result = irfft(spectrum, 2 * OSS_WIN_SIZE);
    result.resize(OSS_WIN_SIZE); // only the first half is needed, same as [:len(window)] in the python
    return result;
}

// lags_to_histogram: turns the autocorrelation scores (one per lag) into scores per BPM.
// tempo.py lags_to_histogram(). paper eq 3: a gap of lag curve values is 60 * 344.5 / lag BPM (lag 172 = 120 BPM),
// snapped to 0.25 BPM bins from 25 to 200. eq 4: lags that land in the same bin get averaged, and bins
// no lag landed in get filled in from their neighbours (sec 2.2).
// out: 701 values, one per BPM bin
std::vector<double> lags_to_histogram(const std::vector<double> &autocorr) {
    std::vector<double> sums(BPM_COUNT, 0.0), counts(BPM_COUNT, 0.0);
    for (int lag = 1; lag < static_cast<int>(autocorr.size()); ++lag) {
        const double bpm = 60.0 * OSS_RATE / lag; // a gap of lag curve values, as beats per minute
        if (bpm < BPM_MIN || bpm > BPM_MAX) continue;
        const int bin = round_half_even((bpm - BPM_MIN) / BPM_STEP);
        sums[bin] += autocorr[lag];
        counts[bin] += 1.0;
    }
    // paper eq 4: lags that land in the same bin get averaged. bins with no lags get filled in from their neighbours (sec 2.2)
    std::vector<double> filled_bpms, filled_values;
    for (int bin = 0; bin < BPM_COUNT; ++bin) {
        if (counts[bin] > 0.0) {
            filled_bpms.push_back(bpms[bin]);
            filled_values.push_back(sums[bin] / counts[bin]);
        }
    }
    std::vector<double> histogram(BPM_COUNT);
    for (int bin = 0; bin < BPM_COUNT; ++bin) histogram[bin] = interp(bpms[bin], filled_bpms, filled_values);
    return histogram;
}

// beat_histogram: the beat histogram (BH), the per BPM scores of every ~6s window added up over the whole song.
// tempo.py beat_histogram(), paper eq 5. tall bars = gaps that keep repeating all song long
// (beat histograms are on rhythm slides 28-29 too).
// out: 701 values, one per BPM bin
std::vector<double> beat_histogram(const std::vector<double> &curve) {
    std::vector<double> histogram(BPM_COUNT, 0.0);
    for (int start = 0; start + OSS_WIN_SIZE <= static_cast<int>(curve.size()); start += OSS_HOP_SIZE) {
        const std::vector<double> window(curve.begin() + start, curve.begin() + start + OSS_WIN_SIZE);
        const std::vector<double> beats = lags_to_histogram(generalized_autocorrelation(window));
        for (int bin = 0; bin < BPM_COUNT; ++bin) histogram[bin] += beats[bin];
    }
    return histogram;
}

// enhance_harmonics: boosts each BPM by the score of half that BPM. tempo.py enhance_harmonics().
// paper eq 6: EBH(b) = BH(b) + BH(0.5 * b). a real tempo also shows up at half speed (every other beat), so tempos
// whose half is strong too get pushed up. this is why the histogram starts at 25 instead of 50. after, anything
// under 50 is cut. the tallest bar of this is the first guess
std::vector<double> enhance_harmonics(const std::vector<double> &histogram) {
    std::vector<double> enhanced(BPM_COUNT);
    for (int bin = 0; bin < BPM_COUNT; ++bin) {
        if (bpms[bin] < 50.0) {
            enhanced[bin] = 0.0;
        } else {
            enhanced[bin] = histogram[bin] + interp(0.5 * bpms[bin], bpms, histogram);
        }
    }
    return enhanced;
}

// tempo, final answer: candidates -> pulse trains -> octave rule. paper sec 2.3-2.4, rhythm slides 14-15 + 20.
// this is the "regularity" idea from rhythm slide 9: does a steady beat grid actually line up with the hits

// find_peaks: the tallest peaks of a histogram, tallest first. tempo.py find_peaks(). end of paper sec 2.2:
// the top 8 peaks between 50 and 180 BPM are the tempo candidates. a bin only counts as a peak if it beats every
// bin within 1.5 BPM, so one wide bump cant take all 8 spots. octave_rule reuses it to get the top 2 of the pulse histogram
std::vector<double> find_peaks(const std::vector<double> &histogram, double low = 50.0, double high = 180.0, int count = 8) {
    const int reach = 6; // 1.5 BPM in 0.25 steps
    std::vector<int> peaks;
    for (int i = 0; i < BPM_COUNT; ++i) {
        if (bpms[i] < low || bpms[i] > high || histogram[i] <= 0.0) continue;
        // biggest neighbour within reach on either side, not counting itself
        double neighbours = -INFINITY; // starts as low as possible so any real value beats it
        for (int j = std::max(0, i - reach); j <= std::min(BPM_COUNT - 1, i + reach); ++j) {
            if (j != i) neighbours = std::max(neighbours, histogram[j]);
        }
        if (histogram[i] > neighbours) peaks.push_back(i);
    }
    // tallest first, like peaks.sort(key=lambda i: histogram[i], reverse=True) in the python. the [&](int a, int b)
    // part is c++s version of that lambda. stable_sort keeps peaks that tie in their old order, same as python
    std::stable_sort(peaks.begin(), peaks.end(), [&](int a, int b) { return histogram[a] > histogram[b]; });
    std::vector<double> result;
    for (int i = 0; i < std::min(count, static_cast<int>(peaks.size())); ++i) result.push_back(bpms[peaks[i]]);
    return result;
}

// the two numbers pulse_train_scores gives back, like the tuple in the python
struct PulseScores {
    double best; // how well the best phase lines up
    double variance; // how much that phase stands out from the others (a steady beat only lines up at one phase)
};

// pulse_train_scores: how well one candidate tempo fits one ~6s window. tempo.py pulse_train_scores(), paper sec 2.3.
// builds a perfect beat at this period (12 pulses, see below), slides it over the window starting at every
// possible offset (phase), and adds up the curve under the pulses each time. rhythm slide 20 shows the same thing.
// in: the window and the candidates period in curve values. out: the best phases score and how much it stands out
PulseScores pulse_train_scores(const std::vector<double> &window, int period) {
    std::vector<double> match(period, 0.0);
    // paper eq 7: 4 full pulses one period apart. plus half weight ones 2 and 1.5 periods apart, which the paper says
    // "capture the common integer relations based on meter". it doesnt say how many, so 4 of each like essentia does
    const double spacings[3] = {1.0 * period, 2.0 * period, 1.5 * period};
    const double weights[3] = {1.0, 0.5, 0.5};
    // tries every start offset in one period since theres no way to know where the beat starts
    for (int phase = 0; phase < period; ++phase) {
        for (int k = 0; k < 4; ++k) {
            for (int p = 0; p < 3; ++p) {
                const int index = static_cast<int>(phase + k * spacings[p]); // rounds down like int() in python
                if (index < OSS_WIN_SIZE) match[phase] += weights[p] * window[index]; // pulses past the end count as 0
            }
        }
    }
    // paper eq 8: the score is the max and the variance over every phase
    PulseScores scores;
    scores.best = match[argmax(match)];
    // np.var: the average of how far each value is from the mean, squared
    const double mean = sum(match) / period;
    scores.variance = 0.0;
    for (double value : match) scores.variance += (value - mean) * (value - mean);
    scores.variance /= period;
    return scores;
}

// pulse_histogram: the pulse histogram (PBH, paper eq 10). tempo.py pulse_histogram().
// for every ~6s window, the 8 candidates (from the beat histogram summed up to that window, the papers fig 1)
// race their pulse trains against the curve, and the winner gets a vote in its BPM bin. so the final pick comes from
// "which beat grid actually lines up with the hits" instead of only the autocorrelation.
// out: 701 values, one per BPM bin, mostly 0 with spikes where candidates won
std::vector<double> pulse_histogram(const std::vector<double> &curve) {
    std::vector<double> histogram(BPM_COUNT, 0.0), running_beats(BPM_COUNT, 0.0);
    for (int start = 0; start + OSS_WIN_SIZE <= static_cast<int>(curve.size()); start += OSS_HOP_SIZE) {
        const std::vector<double> window(curve.begin() + start, curve.begin() + start + OSS_WIN_SIZE);
        // candidates come from the beat histogram added up over every window so far (the cumulative BH in the papers fig 1)
        const std::vector<double> beats = lags_to_histogram(generalized_autocorrelation(window));
        for (int bin = 0; bin < BPM_COUNT; ++bin) running_beats[bin] += beats[bin];
        const std::vector<double> candidates = find_peaks(enhance_harmonics(running_beats));
        if (candidates.empty()) continue;

        std::vector<double> max_scores(candidates.size()), var_scores(candidates.size());
        for (size_t i = 0; i < candidates.size(); ++i) {
            const int period = round_half_even(60.0 * OSS_RATE / candidates[i]); // BPM back to curve values
            const PulseScores scores = pulse_train_scores(window, period);
            max_scores[i] = scores.best;
            var_scores[i] = scores.variance;
        }
        if (sum(max_scores) == 0.0 || sum(var_scores) == 0.0) continue; // silent window, nothing to vote on

        // paper eq 9: max and variance are on totally different scales, so each gets scaled to add up to 1 before adding
        std::vector<double> combined(candidates.size());
        for (size_t i = 0; i < candidates.size(); ++i) {
            combined[i] = max_scores[i] / sum(max_scores) + var_scores[i] / sum(var_scores);
        }
        const int best = argmax(combined);
        // winners score goes into its 0.25 BPM bin, same bin math as lags_to_histogram
        histogram[round_half_even((candidates[best] - BPM_MIN) / BPM_STEP)] += combined[best] / sum(combined);
    }
    return histogram;
}

// octave_rule: the final BPM. tempo.py octave_rule(), the doubling heuristic from paper sec 2.4 (eq 11).
// fixes "right beat, wrong octave" mixups (like 200 instead of 100) by comparing the beat histograms top pick with
// the pulse histograms top 2. if two of them are 2x apart its a mixup, and a 68 BPM cutoff decides which one to keep
// (rhythm slide 15 is the same octave decision idea). if theres no mixup, the pulse histograms top pick wins
double octave_rule(const std::vector<double> &enhanced, const std::vector<double> &pulses) {
    const double beat_pick = bpms[argmax(enhanced)];
    const std::vector<double> pulse_picks = find_peaks(pulses, BPM_MIN, BPM_MAX, 2);
    if (pulse_picks.empty()) return beat_pick;
    std::vector<double> picks = {beat_pick};
    for (double pick : pulse_picks) picks.push_back(pick);
    // checks every pair. if two are 2x apart (the paper allows 4% either way) its an octave mixup
    for (size_t i = 0; i < picks.size(); ++i) {
        for (size_t j = i + 1; j < picks.size(); ++j) {
            const double lower = std::min(picks[i], picks[j]);
            const double higher = std::max(picks[i], picks[j]);
            if (std::abs(higher / (2.0 * lower) - 1.0) <= 0.04) {
                // at or under 68 the lower one is probably half the real beat so its doubled, otherwise its kept.
                // the paper got 68 from a tiny decision tree trained on the right answers
                if (lower <= 68.0) return 2.0 * lower;
                return lower;
            }
        }
    }
    return pulse_picks[0]; // no mixup, so the PBH top pick, which the paper found is usually the best guess
}

} // namespace

// what godot sees

void TempoDetector::_bind_methods() {
    // tells godot about analyze. static so gdscript can call TempoDetector.analyze() without making one first
    ClassDB::bind_static_method("TempoDetector", D_METHOD("analyze", "path"), &TempoDetector::analyze);
}

// analyze: the one function gdscript calls (from ClipTempo, on a background thread). runs everything above in
// order, same as main() in tempo.py: load -> onset curve -> onsets -> beat histogram -> pulse histogram -> octave rule.
// out: {bpm, first_guess, onsets}. first_guess is the beat histograms pick before the pulse trains and octave rule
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
    if (static_cast<int>(curve.size()) < OSS_WIN_SIZE) return result; // too short for even one ~6s window, so bpm stays 0

    // same steps as main() in tempo.py
    const std::vector<double> enhanced = enhance_harmonics(beat_histogram(curve));
    const std::vector<double> pulses = pulse_histogram(curve);
    result["first_guess"] = bpms[argmax(enhanced)];
    result["bpm"] = octave_rule(enhanced, pulses);
    return result;
}

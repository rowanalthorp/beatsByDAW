#include "tempo_detector.h"

#include "../audio_engine/audio_decoder.h" // rowans decoder, reusing it to read the file

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include <vector>

using namespace godot; // use everything from the godot namespace so I dont have to type godot:: every time

// c++ is one of the languages im least familiar with, but its MUCH faster than gdscript for this kind
// of number crunching. this is also way more complicated than the ui and timeline stuff, so theres a lot
// more comments in here while I try to work out wtf is happening
//
// everything here follows my mir/onsets.py and mir/tempo.py step by step, same numbers, so the app gets
// the same answers as the python version that got evaluated on ballroom.
// paper: https://webhome.csc.uvic.ca/~gtzan/output/icassp2013tempo_gtzan.pdf
namespace {

const double SRATE = 44100.0; // same as librosa.load(sr=44100) in the python version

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
        // sticks the chunk on the end, the floats turn into doubles on the way in
        audio.insert(audio.end(), chunk.begin(), chunk.begin() + static_cast<std::ptrdiff_t>(read));
    }
    return audio;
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
    return result;
}
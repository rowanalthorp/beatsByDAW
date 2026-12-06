#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>

namespace godot {
    // obj 5 PI1 + PI2: onsets and tempo of an audio file, ported from my mir/onsets.py and mir/tempo.py
    class TempoDetector : public RefCounted { // RefCounted so it frees itself when nothing uses it anymore
        GDCLASS(TempoDetector, RefCounted); // godot macro that hooks the class up so gdscript can see it
    protected:
        static void _bind_methods(); // where the c++ functions get handed over to godot
    public:
        // {bpm, first_guess, onsets (seconds)}. bpm is 0 if the file is too short (under ~6 s) or cant be read
        static Dictionary analyze(const String &path);
    };
}
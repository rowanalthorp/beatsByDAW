#include "test_cpp.h"
#include "audio_engine/audio_engine.h"

#include <gdextension_interface.h>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "instrument/piano_renderer.h"
#include "instrument/guitar_renderer.h"
#include "instrument/drum_renderer.h"

#include "analysis/tempo_detector.h"

using namespace godot;

void initialize_daw_module(ModuleInitializationLevel p_level) {
    if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
        return;
    }
    

    UtilityFunctions::print("--- C++ GDExtension INITIALIZED SUCCESSFULLY ---");
    GDREGISTER_RUNTIME_CLASS(TestCPP);
    GDREGISTER_RUNTIME_CLASS(AudioEngine);
    GDREGISTER_RUNTIME_CLASS(PianoRenderer);
    GDREGISTER_RUNTIME_CLASS(GuitarRenderer);
    GDREGISTER_RUNTIME_CLASS(DrumRenderer);
    GDREGISTER_RUNTIME_CLASS(TempoDetector);
}

void uninitialize_daw_module(ModuleInitializationLevel p_level) {
    if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
        return;
    }
}

extern "C" {
// Initialization.
GDExtensionBool GDE_EXPORT daw_library_init(GDExtensionInterfaceGetProcAddress p_get_proc_address, const GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
    godot::GDExtensionBinding::InitObject init_obj(p_get_proc_address, p_library, r_initialization);

    init_obj.register_initializer(initialize_daw_module);
    init_obj.register_terminator(uninitialize_daw_module);
    init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);

    return init_obj.init();
}
}

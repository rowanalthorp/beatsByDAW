extends SceneTree

## engine-level check that stretch actually stretches: 3s of source at stretch 2.0 should
## fill 6s of the export, and 4s at stretch 0.5 should fill only 2s. run headless:
## godot --headless -s scripts/test_time_stretch.gd
func _initialize() -> void:
	if not ClassDB.class_exists("AudioEngine"):
		push_error("AudioEngine not built")
		quit(1)
		return
	var engine = ClassDB.instantiate("AudioEngine")
	root.add_child(engine)

	var track: int = engine.add_track()
	var path := ProjectSettings.globalize_path("res://test_audio.wav")

	# control: 3s of source at normal speed, occupying 3s of timeline
	print("control clip: ", engine.add_audio_clip_to_track(track, path, 0.0, 0.0, 3.0, false, 0.0, 0.0, 1.0))
	# 3s of source stretched 2x, should occupy 6s (4.0 -> 10.0)
	print("2x clip: ", engine.add_audio_clip_to_track(track, path, 4.0, 0.0, 3.0, false, 0.0, 0.0, 2.0))
	# 4s of source compressed 0.5x, should occupy 2s (11.0 -> 13.0)
	print("0.5x clip: ", engine.add_audio_clip_to_track(track, path, 11.0, 0.0, 4.0, false, 0.0, 0.0, 0.5))

	var out := ProjectSettings.globalize_path("res://mir/obj6/engine_stretch_test.wav")
	var result: int = engine.export_wav(out, 15.0)
	print("export result (0 = ok): ", result)
	print("wrote ", out)

	# timing check: stretch a big chunk of source on a fresh engine
	var t0 := Time.get_ticks_msec()
	var engine2 = ClassDB.instantiate("AudioEngine")
	root.add_child(engine2)
	var track2: int = engine2.add_track()
	engine2.add_audio_clip_to_track(track2, path, 0.0, 0.0, 20.0, false, 0.0, 0.0, 2.0)
	print("20s source at 2x prep+add took %d ms" % (Time.get_ticks_msec() - t0))

	# regression: big stretch ratios used to read past the source buffer and crash.
	# ends of the clip are the danger zone so stretch the whole file
	var engine3 = ClassDB.instantiate("AudioEngine")
	root.add_child(engine3)
	var track3: int = engine3.add_track()
	for ratio in [3.0, 4.0, 0.25]:
		print("stretch %s: " % ratio, engine3.add_audio_clip_to_track(
			track3, path, 0.0, 0.0, 45.0, false, 0.0, 0.0, ratio))
	quit(0 if result == 0 else 1)

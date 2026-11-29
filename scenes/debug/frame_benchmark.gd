extends Node
## obj 1 pi5: how long frames take as the timeline gets more tracks and clips.
## run this scene on its own (F6). it opens the real main window, fills it with audio clips,
## scrolls and zooms for a bit and prints the frame times. also saves them as a csv

const MAIN_SCENE := preload("res://scenes/ui/main/main.tscn")
const AUDIO_FILE := "res://test_audio.wav"
const CLIP_SECONDS := 4.0 # each clip is trimmed to this so lots of them fit
const HALF_FRAMES := 120 # frames spent scrolling, then the same again zooming
## [tracks, clips per track]. first half grows tracks, second half grows clips
const RUNS := [
	[1, 4], [5, 4], [10, 4], [20, 4], [40, 4],
	[4, 1], [4, 10], [4, 25], [4, 50], [4, 100],
]

var _rows: Array[String] = ["tracks,clips_per_track,total_clips,avg_ms,p95_ms,worst_ms"]


func _ready() -> void:
	add_child(MAIN_SCENE.instantiate())
	# vsync caps every frame at the screen refresh rate, which hides the real cost. off while testing
	var old_vsync := DisplayServer.window_get_vsync_mode()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	await _frames(10)
	print("tracks  clips/track  total  avg ms  p95 ms  worst ms")
	for run: Array in RUNS:
		await _run(run[0], run[1])
	DisplayServer.window_set_vsync_mode(old_vsync)
	_save_csv()
	get_tree().quit()


func _run(track_count: int, clips_per_track: int) -> void:
	var project := ProjectData.new()
	var path := ProjectSettings.globalize_path(AUDIO_FILE)
	var first_clip: AudioClipData
	for t in track_count:
		var track := Session.make_track(TrackData.Kind.AUDIO)
		for c in clips_per_track:
			var clip := AudioClipData.from_file(path)
			clip.length = CLIP_SECONDS
			clip.start = c * (CLIP_SECONDS + 0.5) # small gap between clips
			track.add_clip(clip)
			if first_clip == null:
				first_clip = clip
		project.add_track(track)
	Session.open_project(project)
	# every clip uses the same file so theres only one waveform to wait for
	var ready := [false] # array so the lambda can change it
	if WaveformPeaks.for_clip(first_clip, func() -> void: ready[0] = true) == null:
		while not ready[0]:
			await get_tree().process_frame
	Session.zoom_to_fit()
	await _frames(10) # let everything settle before timing

	var song_length := project.get_length()
	var fit_zoom := Session.pixels_per_second
	var times := PackedFloat32Array()
	var last := Time.get_ticks_usec()
	for i in HALF_FRAMES * 2:
		var progress := float(i % HALF_FRAMES) / HALF_FRAMES
		if i < HALF_FRAMES:
			# zoomed in 4x and scrolling across the song
			Session.pixels_per_second = fit_zoom * 4.0
			Session.scroll_seconds = progress * song_length * 0.75
		else:
			# zooming from the whole song in to 20x
			Session.scroll_seconds = 0.0
			Session.pixels_per_second = fit_zoom * lerpf(1.0, 20.0, progress)
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		times.append((now - last) / 1000.0)
		last = now

	times.sort()
	var total := 0.0
	for ms in times:
		total += ms
	var avg := total / times.size()
	var p95 := times[int(times.size() * 0.95)] # 95% of frames were this fast or faster
	var worst := times[-1]
	print("%6d  %11d  %5d  %6.2f  %6.2f  %8.2f" % [track_count, clips_per_track, track_count * clips_per_track, avg, p95, worst])
	_rows.append("%d,%d,%d,%.3f,%.3f,%.3f" % [track_count, clips_per_track, track_count * clips_per_track, avg, p95, worst])


func _save_csv() -> void:
	DirAccess.make_dir_recursive_absolute("user://benchmarks")
	var file := FileAccess.open("user://benchmarks/frame_times.csv", FileAccess.WRITE)
	file.store_string("\n".join(_rows) + "\n")
	print("saved to ", ProjectSettings.globalize_path("user://benchmarks/frame_times.csv"))


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame

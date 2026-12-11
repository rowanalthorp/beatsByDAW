class_name WaveformPeaks
extends RefCounted
## the loudest sample in every 256 frame block of an audio file, so clips can draw their waveform
## without going through the whole file every time (same idea as the kadenze visualizations notebook)

const BLOCK_FRAMES := 256 # about 5 ms, same as the notebook

## levels[0] is one peak per block, and each level after is half as long (pairs merged), kinda like mipmaps.
## zoomed out, drawing uses a smaller level so it isnt checking hundreds of blocks per pixel
var levels: Array[PackedFloat32Array] = []
## level 0 blocks per second of audio
var blocks_per_second := 0.0

static var _measured: Dictionary[String, WaveformPeaks] = {} # done files by path, null if it couldnt be read
static var _waiting: Dictionary[String, Array] = {} # files still measuring -> what to call when done
static var _tasks: Dictionary[String, int] = {} # files still measuring -> their thread task


## the clips waveform, or null if it isnt ready yet. the first ask loads the sound and measures it on a
## background thread, then calls on_ready (the clips redraw) when its done. measured once per file path,
## so split and copied clips share it
static func for_clip(clip: AudioClipData, on_ready: Callable) -> WaveformPeaks:
	var path := clip.file_path
	if path.is_empty():
		return null # still recording, no file yet
	if _measured.has(path):
		return _measured[path]
	if _waiting.has(path):
		# already measuring, just wait for it (once per clip, not every redraw)
		if not _waiting[path].has(on_ready):
			_waiting[path].append(on_ready)
		return null
	_waiting[path] = [on_ready]
	var stream := clip.get_stream() # load here, only the measuring goes on the other thread
	_tasks[path] = WorkerThreadPool.add_task(func() -> void:
		var peaks := _measure(stream)
		_finish.call_deferred(path, peaks)) # back on the main thread
	return null


## background thread. plays the sound into an array (not the speakers) 256 frames at a time and keeps
## each blocks loudest sample, the max absolute value per block from the kadenze notebook. then makes the
## smaller levels: each one keeps the louder of every 2 blocks from the level before, so zoomed out
## drawing can pick a level where one pixel is only 1 or 2 blocks. mix_audio does the decoding
static func _measure(stream: AudioStream) -> WaveformPeaks:
	if stream == null:
		return null
	var playback := stream.instantiate_playback()
	playback.start(0.0)
	# mix_audio gives frames at the outputs sample rate, not the files
	var blocks_per_second := AudioServer.get_mix_rate() / BLOCK_FRAMES
	var max_blocks := ceili(stream.get_length() * blocks_per_second) # in case a looping file never stops
	var peaks := PackedFloat32Array()
	while playback.is_playing() and peaks.size() < max_blocks:
		var block := playback.mix_audio(1.0, BLOCK_FRAMES) # Vector2 per frame (left, right)
		if block.is_empty():
			break
		# flatten to floats and sort, so the lowest is first and highest is last. peak is whichever is
		# further from 0. sort is c++ so its way faster than looping in gdscript
		var samples := block.to_byte_array().to_float32_array()
		samples.sort()
		peaks.append(minf(maxf(-samples[0], samples[-1]), 1.0))

	var waveform := WaveformPeaks.new()
	waveform.blocks_per_second = blocks_per_second
	waveform.levels.append(peaks)
	# keep halving till theres one left
	while peaks.size() > 1:
		var half := PackedFloat32Array()
		half.resize(ceili(peaks.size() / 2.0))
		for i in half.size():
			# odd one out at the end just compares with itself
			half[i] = maxf(peaks[i * 2], peaks[mini(i * 2 + 1, peaks.size() - 1)])
		waveform.levels.append(half)
		peaks = half
	return waveform


## runs back on the main thread once measuring is done (call_deferred). saves the waveform for this
## file and tells every clip that was waiting on it
static func _finish(path: String, waveform: WaveformPeaks) -> void:
	WorkerThreadPool.wait_for_task_completion(_tasks[path]) # already done, this just lets godot clean it up
	_tasks.erase(path)
	_measured[path] = waveform
	for on_ready: Callable in _waiting[path]:
		if on_ready.is_valid(): # clip mightve been deleted while measuring
			on_ready.call()
	_waiting.erase(path)

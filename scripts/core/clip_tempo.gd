class_name ClipTempo
extends RefCounted
## the tempo and onsets of an audio file (obj 5 PI1 + PI2), found by my c++ TempoDetector.
## works the same way as WaveformPeaks: found once per file on a background thread so the app doesnt
## freeze, then every clip using that file (splits, copies) shares the answer

## 0 if the file is too short to find one (under ~6s)
var bpm := 0.0
## when each note or hit starts, in seconds into the file
var onsets := PackedFloat32Array()

static var _found: Dictionary[String, ClipTempo] = {} # done files by path
static var _waiting: Dictionary[String, Array] = {} # files still being looked at -> what to call when done
static var _tasks: Dictionary[String, int] = {} # files still being looked at -> their thread task


## the clips tempo, or null if it isnt ready yet. first ask starts looking in the background and calls
## on_ready when done
static func for_clip(clip: AudioClipData, on_ready: Callable) -> ClipTempo:
	var path := clip.file_path
	if path.is_empty():
		return null # still recording, no file yet
	if _found.has(path):
		return _found[path]
	if _waiting.has(path):
		# already looking, just wait for it (once per clip, not every redraw)
		if not _waiting[path].has(on_ready):
			_waiting[path].append(on_ready)
		return null
	_waiting[path] = [on_ready]
	# the c++ reads files straight off the disk, so res:// paths get turned into full ones first
	var full_path := ProjectSettings.globalize_path(path)
	_tasks[path] = WorkerThreadPool.add_task(func() -> void:
		var found := TempoDetector.analyze(full_path)
		_finish.call_deferred(path, found)) # back on the main thread
	return null


## save it and tell the waiting clips
static func _finish(path: String, found: Dictionary) -> void:
	WorkerThreadPool.wait_for_task_completion(_tasks[path]) # already done, this just lets godot clean it up
	_tasks.erase(path)
	var tempo := ClipTempo.new()
	tempo.bpm = found.bpm
	tempo.onsets = found.onsets
	_found[path] = tempo
	for on_ready: Callable in _waiting[path]:
		if on_ready.is_valid(): # clip mightve been deleted while looking, or nothing asked to be called
			on_ready.call()
	_waiting.erase(path)

class_name AudioClipData
extends ClipData
## a clip on an audio track that plays (part of) an audio file from the computer: wav.
## only the file's path gets saved with the clip, the sound itself is loaded from that path when needed

## full path to the audio file, like C:/Users/me/Music/kick.wav
@export var file_path: String = ""
## plays its part of the file backwards. offset and length still pick the same part of the file
@export var reversed: bool = false:
	set(value):
		reversed = value
		emit_changed()

## time stretch: 2.0 plays length/2 of the file over the clip's whole length (slower), 0.5
## plays length*2 (faster). pitch stays put thanks to the wsola prep in the engine
@export var stretch: float = 1.0:
	set(value):
		stretch = maxf(value, 0.05)
		emit_changed()

# sounds already loaded, by file path. split, copy/paste and duplicate all make new clips that point
# at the same file, so they share one loaded copy instead of each loading the whole file again
static var _loaded_streams: Dictionary[String, AudioStream] = {}


## loads the file and makes a clip as long as the whole thing. null if godot couldnt read it
static func from_file(path: String) -> AudioClipData:
	var stream := _load_stream(path)
	if stream == null:
		return null
	var clip := AudioClipData.new()
	clip.file_path = path
	clip.name = path.get_file().get_basename() # "C:/Music/kick.wav" -> "kick"
	clip.length = stream.get_length()
	return clip


## backwards, the left edge is where the clips part of the file ends, so trimming it leaves offset alone
func trim_start_to(new_start: float, min_length: float = 0.01) -> void:
	if not reversed:
		# same as ClipData, except offset is in seconds of the file, so a stretched clip moves it slower
		# or faster than the edge moves
		new_start = clampf(new_start, maxf(start - offset * stretch, 0.0), end - min_length)
		var moved := new_start - start
		offset += moved / stretch
		length -= moved
		start = new_start
		return
	var old_end := end
	start = clampf(new_start, 0.0, old_end - min_length)
	length = old_end - start


## backwards, the right edge is where the clips part of the file starts, so trimming it moves offset.
## it cant go past the start of the file
func trim_end_to(new_end: float, min_length: float = 0.01) -> void:
	if not reversed:
		super(new_end, min_length)
		return
	new_end = clampf(new_end, start + min_length, end + offset * stretch)
	offset += (end - new_end) / stretch
	length = new_end - start


## the sound this clip plays. the whole file, offset and length decide which part of it gets heard
func get_stream() -> AudioStream:
	return _load_stream(file_path)


## files outside the project (res://) cant go through load(), since godot only imports what's in the
## project folder. each format has its own load_from_file instead
static func _load_stream(path: String) -> AudioStream:
	if _loaded_streams.has(path):
		return _loaded_streams[path]
	var stream: AudioStream = null
	match path.get_extension().to_lower():
		"wav":
			stream = AudioStreamWAV.load_from_file(path)
	if stream == null:
		push_error("couldnt load audio file: " + path)
		return null
	_loaded_streams[path] = stream
	return stream

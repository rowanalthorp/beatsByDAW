extends Node
## turns the clips on the timeline into sound, through rowan's c++ audio engine (AudioEngine).
## the engine wants everything it'll play (tracks, clips, volumes) handed over before it starts, and
## can't take changes once it's running. so when something about the song changes during playback
## (a clip moved, a track muted, a jump somewhere else) the engine's copy gets thrown away and built
## again from the playhead. while it plays, the engine also keeps the clock, Transport reads it from here

## how long the song has to stay unchanged before the engine gets rebuilt. while a clip is dragged or a
## volume slider moves, it changes every frame, and rebuilding that often would just stutter
var rebuild_delay_msec := 150

# rowan's AudioEngine, or null when the c++ part isn't built on this computer. left untyped since
# the AudioEngine class only exists when it is built
var _engine = null
var _running := false # true while the engine is playing something
var _built_from: Array = [] # the song as it was last handed to the engine, from _mix()
var _waiting_mix: Array = [] # a newer version of the song that's waiting to settle before the rebuild
var _waiting_since := 0 # when _waiting_mix last changed, in msec
var _clips_added := 0 # how many clips _load_song gave the engine


func _ready() -> void:
	# made through ClassDB instead of AudioEngine.new() so this script still loads without the engine
	# built. the timeline then just plays silent instead of the whole autoload failing
	if ClassDB.class_exists("AudioEngine"):
		_engine = ClassDB.instantiate("AudioEngine")
		add_child(_engine)
	else:
		push_warning("AudioEngine not found (c++ part not built?), playing without sound")
	Transport.playing_changed.connect(_on_playing_changed)
	Transport.seeked.connect(_on_seeked)


## checks every frame if the song changed since the engine got it. comparing against a snapshot
## catches every kind of edit (move, trim, split, delete, mute, solo, volume, tempo) without
## needing a signal for each one. a change only rebuilds once its stayed the same for
## rebuild_delay_msec, so dragging a clip doesnt rebuild the engine every frame
func _process(_delta: float) -> void:
	if not Transport.playing:
		return
	var mix := _mix()
	if mix == _built_from:
		return
	if mix != _waiting_mix:
		_waiting_mix = mix
		_waiting_since = Time.get_ticks_msec()
	elif Time.get_ticks_msec() - _waiting_since >= rebuild_delay_msec:
		_rebuild()


## the engine's clock in seconds, or -1 when it isn't playing anything (nothing to play, or it all
## played to the end). its clock stops once the last clip ends, so Transport counts on its own then
func get_engine_time() -> float:
	if not _running or _engine.is_audio_finished():
		return -1.0
	return _engine.get_playback_time_seconds()


## pausing throws away the engine's copy of the song instead of pausing it, so play always starts
## fresh from wherever the playhead is by then. it also means no sound file is held open while
## paused, so instrument clips can render over their old file
func _on_playing_changed(playing: bool) -> void:
	if playing:
		_rebuild()
	else:
		_stop_engine()


## the engine can only jump while paused, so a jump during playback just builds it again from the new spot
func _on_seeked(_seconds: float) -> void:
	if Transport.playing:
		_rebuild()


## a snapshot of everything about the song the engine cares about. _process makes one every frame and
## compares it with the last one the engine got, so no files get loaded or rendered here.
## layout: [bpm, master volume, then one entry per track that can be heard]
##   track: [volume_db, pan, clips, echo settings]
##   clip:  [clip, start, offset, length, fades, reversed, stretch]
## bpm is in there since instrument clips get rendered at it. the clip object only says which clip it is
## (objects compare as the same object, not by their values), so the numbers next to it are what catch a
## clip being moved, trimmed, faded, reversed or stretched
func _mix() -> Array:
	# solo on any track means only the soloed tracks get heard
	var any_solo := Session.project.tracks.any(func(track: TrackData) -> bool: return track.solo)
	var mix: Array = [Session.project.bpm, Session.project.master_volume_db]
	for track: TrackData in Session.project.tracks:
		if track.muted or (any_solo and not track.solo):
			continue # tracks that can't be heard just don't get handed to the engine
		var clips: Array = []
		for clip: ClipData in track.clips:
			clips.append([clip, clip.start, clip.offset, clip.length, clip.get_fades(),
					clip is AudioClipData and clip.reversed,
					clip.stretch if clip is AudioClipData else 1.0])
		mix.append([track.volume_db, track.pan, clips, _echo_settings(track)])
	return mix


## the tracks Delay effect from the effects sidebar, in the shape rowans set_track_echo wants:
## [on, time, feedback, mix], each setting 0 to 1. the first Delay thats turned on is the one used,
## and its [false, 0, 0, 0] (off) if the track doesnt have one
func _echo_settings(track: TrackData) -> Array:
	for effect: EffectData in track.effects:
		if effect.kind == "Delay" and effect.enabled:
			return [true, effect.params["Time"], effect.params["Feedback"], effect.params["Mix"]]
	return [false, 0.0, 0.0, 0.0]


## throws away the engines copy of the song, hands it the song as it is now and starts it from the playhead.
## runs when play is pressed, after a jump, and from _process once an edit has settled.
## _built_from keeps what was handed over, so _process can tell when the song changes again
func _rebuild() -> void:
	_stop_engine() # first, so no file is still open in the engine when an instrument clip renders over it
	_built_from = _mix()
	_waiting_mix = _built_from
	if _engine == null:
		return
	_load_song(_built_from)
	# the engine refuses to seek or start with nothing in it. the playhead still moves on its own then
	if _clips_added == 0:
		return
	_engine.seek_audio(Transport.position)
	_running = _engine.start_audio_sources() == 0 # 0 means it worked


## saves the song as a wav that sounds like playback does, so muted tracks are left out.
## false if it didnt work, or theres nothing to hear
func export_wav(path: String) -> bool:
	Transport.pause() # the engine cant export while its playing
	if _engine == null:
		return false
	_stop_engine()
	var worked: bool = _load_song(_mix()) and _clips_added > 0 \
			and _engine.export_wav(path, Session.project.get_length()) == 0
	_stop_engine() # closes the audio files
	return worked


## gives the engine everything in a _mix(): the master volume, then for each track a new engine track with
## its volume, pan and echo, then each clip with its file, where it starts, how far into the file, how
## long, its fades, reversed and stretch. shared by _rebuild and export_wav.
## false if any clip couldnt be loaded
func _load_song(mix: Array) -> bool:
	_clips_added = 0
	var all_loaded := true
	_engine.set_master_volume(db_to_linear(mix[1]))
	for heard: Array in mix.slice(2): # slice skips the tempo and master volume
		var track_id: int = _engine.add_track()
		# the engine takes volume as a plain multiplier (1 = unchanged), not dB
		_engine.set_track_volume(track_id, db_to_linear(heard[0]))
		_engine.set_track_pan(track_id, heard[1])
		var echo: Array = heard[3]
		_engine.set_track_echo(track_id, echo[0], echo[1], echo[2], echo[3])
		for part: Array in heard[2]:
			var clip: ClipData = part[0]
			var path := _sound_file(clip)
			if path.is_empty():
				continue
			var fades := clip.get_fades()
			var reversed: bool = part[5]
			var stretch: float = part[6]
			# always passing the length (never the engine's -1 "to the end of the file") keeps it to the
			# part of the file the clip shows, same as offset does at the front. a stretched clip still
			# occupies clip.length on the timeline, so it consumes clip.length / stretch of the source
			if _engine.add_audio_clip_to_track(
					track_id, path, clip.start, clip.offset,
					clip.length / stretch, reversed, fades.x, fades.y, stretch):
				_clips_added += 1
			else:
				all_loaded = false
				push_error("engine couldnt load " + path)
	return all_loaded


## the file on disk the engine reads for this clip. audio clips point at the file that was imported,
## instrument clips get their notes rendered to a wav first (get_stream only re-renders if something
## changed). empty when there's nothing to play
func _sound_file(clip: ClipData) -> String:
	if clip is AudioClipData:
		return clip.file_path
	if clip is NoteClipData:
		clip.get_stream()
		return clip.wav_path
	return "" # plain clips have no sound behind them


func _stop_engine() -> void:
	if _engine != null:
		_engine.stop_audio() # also throws away every track and clip it was given
	_running = false

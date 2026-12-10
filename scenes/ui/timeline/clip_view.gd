class_name ClipView
extends Panel
## draws one ClipData as a block in a tracks lane

enum DragMode { NONE, MOVE, TRIM_LEFT, TRIM_RIGHT, FADE_IN, FADE_OUT }

const EDGE_GRAB := 6.0 # px in from each edge that grabs the edge (trim) instead of the middle (move)
const MIN_CLIP_WIDTH := 20.0 # px. trimming stops here, any thinner and the clip is too hard to grab again
const WAVEFORM_TOP := 22.0 # px. waveform starts under the clip name
const WAVEFORM_BOTTOM_GAP := 2.0 # px under the waveform
const MAX_NOTE_HEIGHT := 8.0 # px. so a clip with only a few pitches doesnt get huge blocks
const FADE_HANDLE := 8.0 # px. size of the squares you drag to fade
const FADE_GRAB := 10.0 # px from the middle of a fade handle that still grabs it
const MIN_FADE_WIDTH := 60.0 # px. no fade handles on clips thinner than this, theyd cover the trim edges

var clip: ClipData

var _drag_mode := DragMode.NONE
var _grab_x := 0.0 # px from the thing being dragged (clips left edge for move, the edge or end of the fade for the rest) to the mouse
var _before_drag: Dictionary # song at mouse down, so the whole drag is one undo step


## mouse input on the clip. a click selects it, works out what part was grabbed (_mode_at: move, trim or
## fade) and takes a snapshot for undo. letting go saves the whole drag as one undo step through
## Session.report_clip_moved. a double click opens the clips editor (piano roll for instrument clips)
func _gui_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion:
		_on_mouse_moved(motion)
		return
	var click := event as InputEventMouseButton
	if not click or click.button_index != MOUSE_BUTTON_LEFT:
		return
	# eat the click so the lane behind the clip doesnt also get it and deselect
	accept_event()
	if not click.pressed:
		if _drag_mode != DragMode.NONE:
			# clean up overlaps and save the drag as one undo step
			var action_name := "Trim Clip"
			if _drag_mode == DragMode.MOVE:
				action_name = "Move Clip"
			elif _drag_mode in [DragMode.FADE_IN, DragMode.FADE_OUT]:
				action_name = "Change Fade"
			Session.report_clip_moved(clip, _before_drag, action_name)
		_drag_mode = DragMode.NONE # let go, drags done
		return
	# double_click is godots own flag for a quick second click, so we dont have to time clicks ourselves
	if click.double_click:
		Session.request_open_clip(clip)
		return
	_drag_mode = _mode_at(click.position) # before selecting, since the fade handles only work once its selected
	Session.selected_clip = clip
	_before_drag = Session.snapshot()
	# remember where on the dragged thing we grabbed, so it doesnt jump to line up with the mouse
	_grab_x = click.position.x
	match _drag_mode:
		DragMode.TRIM_RIGHT:
			_grab_x -= size.x
		DragMode.FADE_IN:
			_grab_x -= clip.get_fades().x * Session.pixels_per_second
		DragMode.FADE_OUT:
			_grab_x -= size.x - clip.get_fades().y * Session.pixels_per_second


## selected clip gets an outline. uses the label text colour so it flips with light/dark mode
## (white got lost against the white lanes in light mode)
func _draw() -> void:
	_draw_waveform() # first so the outline goes on top of it
	_draw_notes()
	_draw_fades()
	_draw_onsets()
	if Session.selected_clip == clip:
		var outline_colour := get_theme_color(&"font_color", &"Label")
		# a dark outline (light mode) blends into the blue clip, so it needs to be thicker to look
		# the same as the white one. .v is brightness, so a dark colour means were in light mode
		var width := 4.0 if outline_colour.v < 0.5 else 2.0
		# the line is centered on the rect edge, so pull it in half the width or half of it gets clipped off
		draw_rect(Rect2(Vector2.ONE * width / 2.0, size - Vector2.ONE * width), outline_colour, false, width)
		if _has_fade_handles():
			for spot: Vector2 in _fade_handle_spots(): # after the outline so it doesnt cover them
				draw_rect(Rect2(spot - Vector2.ONE * FADE_HANDLE / 2.0, Vector2.ONE * FADE_HANDLE), Color.WHITE)


## hooks the block up to its clip. it redraws or moves whenever the clip changes, the view zooms or
## scrolls, the selection changes (outline), the window resizes or the tempo changes (notes are in beats)
func setup(new_clip: ClipData) -> void:
	clip = new_clip
	clip.changed.connect(_refresh)  # redraw when start/length/name change
	Session.view_changed.connect(_refresh) # zoom or scroll changed, so move/resize the block
	Session.selection_changed.connect(queue_redraw) # outline on/off
	get_parent_control().resized.connect(queue_redraw) # window resized, different amount of waveform on screen
	Session.project.changed.connect(queue_redraw) # tempo changed, notes are in beats so they move
	_refresh()


## updates the name text (plus "(reversed)" and the found BPM for audio clips) and puts the block where
## the clip sits: left edge = (start - scroll) * pixels_per_second, width = length * pixels_per_second
func _refresh() -> void:
	%ClipName.text = clip.name
	if clip is AudioClipData and clip.reversed:
		%ClipName.text += " (reversed)"
	if clip is AudioClipData:
		var tempo := ClipTempo.for_clip(clip, _refresh) # null till its found, then this runs again
		if tempo and tempo.bpm > 0.0:
			%ClipName.text += " (%s BPM)" % (tempo.bpm / clip.stretch) # slowed down means fewer beats a minute
	# Only touch the left/right edges. Top/bottom stay anchored 4 px inside the lane.
	# minus the scroll so clips slide left as you scroll right
	offset_left = (clip.start - Session.scroll_seconds) * Session.pixels_per_second
	offset_right = offset_left + clip.length * Session.pixels_per_second
	queue_redraw() # waveform changes when scrolling, zooming or trimming


## hovering just changes the cursor so you can tell what a spot does. while dragging, turns the mouse x into
## song time (snapped to the beat if snap is on) and moves the clip, trims an edge or sets a fade
func _on_mouse_moved(motion: InputEventMouseMotion) -> void:
	if _drag_mode == DragMode.NONE:
		# just hovering. resize arrows over the edges so you can tell they trim, a hand over the fade handles
		match _mode_at(motion.position):
			DragMode.MOVE:
				mouse_default_cursor_shape = CURSOR_ARROW
			DragMode.FADE_IN, DragMode.FADE_OUT:
				mouse_default_cursor_shape = CURSOR_POINTING_HAND
			_:
				mouse_default_cursor_shape = CURSOR_HSIZE
		return
	# song time the dragged thing should be at. motion.position is from the clips left edge, so add start
	var target := Session.snap(clip.start + (motion.position.x - _grab_x) / Session.pixels_per_second)
	var min_length := MIN_CLIP_WIDTH / Session.pixels_per_second # that width in seconds at the current zoom
	var fades := clip.get_fades()
	match _drag_mode:
		DragMode.MOVE:
			clip.start = target
		DragMode.TRIM_LEFT:
			clip.trim_start_to(target, min_length)
		DragMode.TRIM_RIGHT:
			clip.trim_end_to(target, min_length)
		# a fade stops where the other one starts. the other one gets set too, in case it was shrunk to fit
		DragMode.FADE_IN:
			clip.fade_in = clampf(target - clip.start, 0.0, clip.length - fades.y)
			clip.fade_out = fades.y
		DragMode.FADE_OUT:
			clip.fade_out = clampf(clip.end - target, 0.0, clip.length - fades.x)
			clip.fade_in = fades.x
	accept_event()


## draws the waveform from WaveformPeaks: one bar per pixel column, as tall as the loudest sound in it.
## picks the level where a pixel is only 1 or 2 blocks, then for each column on screen works out which part
## of the file it covers (offset skips what a left trim hid, reversed clips read it backwards, stretched clips
## spread it over more or fewer pixels). only draws columns on screen so long zoomed in clips stay fast
func _draw_waveform() -> void:
	var audio_clip := clip as AudioClipData
	if audio_clip == null:
		return # note clips dont have a file
	var waveform := WaveformPeaks.for_clip(audio_clip, queue_redraw)
	if waveform == null:
		return # still measuring, it calls queue_redraw when done
	# pixels per second of the file. a stretched clip spreads each second of the file over more or less pixels
	var pps := Session.pixels_per_second * audio_clip.stretch
	# zoomed out, use a smaller level so a pixel is only 1 or 2 blocks
	var level := 0
	var blocks_per_second := waveform.blocks_per_second
	while blocks_per_second / pps >= 2.0 and level < waveform.levels.size() - 1:
		blocks_per_second /= 2.0
		level += 1
	var peaks := waveform.levels[level]

	# first and last columns on screen. position.x goes negative when the clips scrolled past the left
	var first_x := maxi(0, floori(-position.x))
	var last_x := mini(ceili(size.x), ceili(get_parent_control().size.x - position.x))
	var middle := (WAVEFORM_TOP + size.y - WAVEFORM_BOTTOM_GAP) / 2.0
	var half_height := middle - WAVEFORM_TOP
	var lines := PackedVector2Array() # top and bottom of each bar
	for x in range(first_x, last_x):
		# where this column starts in the file. offset skips what a left trim hid
		var file_time := clip.offset + x / pps
		if audio_clip.reversed:
			file_time = clip.offset + clip.length / audio_clip.stretch - (x + 1) / pps # backwards, the left edge is the end
		var first_block := maxi(int(file_time * blocks_per_second), 0)
		if first_block >= peaks.size():
			continue # past the end of the file
		var last_block := clampi(int((file_time + 1.0 / pps) * blocks_per_second), first_block + 1, peaks.size())
		var loudest := 0.0
		for i in range(first_block, last_block):
			loudest = maxf(loudest, peaks[i])
		var height := maxf(loudest * half_height, 0.5) # silence still shows a line
		lines.append(Vector2(x + 0.5, middle - height)) # + 0.5 centers it on the pixel
		lines.append(Vector2(x + 0.5, middle + height))
	if lines.is_empty():
		return
	# lighter clip blue. it doesnt flip with the theme so works in both
	var colour := (get_theme_stylebox(&"panel") as StyleBoxFlat).bg_color.lightened(0.6)
	# width 1 not -1, -1 stays 1 screen pixel so the bars had gaps when the window scaled up
	draw_multiline(lines, colour, 1.0)


## which part of the clip is under at: fade handles fade, edges trim, the middle moves.
## zoomed way out a clip can be only a few px wide, so each edge zone is at most a third of it
func _mode_at(at: Vector2) -> DragMode:
	if _has_fade_handles():
		var handles := _fade_handle_spots()
		# only check the closer one, so they can still be pulled apart when theyre touching
		var fading_in := at.x < (handles[0].x + handles[1].x) / 2.0
		if at.distance_to(handles[0] if fading_in else handles[1]) <= FADE_GRAB:
			return DragMode.FADE_IN if fading_in else DragMode.FADE_OUT
	var edge := minf(EDGE_GRAB, size.x / 3.0)
	if at.x < edge:
		return DragMode.TRIM_LEFT
	if at.x > size.x - edge:
		return DragMode.TRIM_RIGHT
	return DragMode.MOVE


## only the selected clip has handles, so they dont clutter everything
func _has_fade_handles() -> bool:
	return Session.selected_clip == clip and size.x >= MIN_FADE_WIDTH


## the middle of the fade in and fade out handles, right under the name. kept inside the clip so theyre never cut off
func _fade_handle_spots() -> Array[Vector2]:
	var fades := clip.get_fades() * Session.pixels_per_second
	var half := FADE_HANDLE / 2.0
	return [
		Vector2(clampf(fades.x, half, size.x - half), WAVEFORM_TOP + half),
		Vector2(clampf(size.x - fades.y, half, size.x - half), WAVEFORM_TOP + half),
	]


## shades the part each fade makes quieter, with a line for the volume going up or down
func _draw_fades() -> void:
	var fades := clip.get_fades() * Session.pixels_per_second
	if fades.x >= 1.0:
		_draw_fade(Vector2(0.0, size.y), Vector2(fades.x, WAVEFORM_TOP))
	if fades.y >= 1.0:
		_draw_fade(size, Vector2(size.x - fades.y, WAVEFORM_TOP))


## silent is the bottom corner of the clip, full is where its at normal volume
func _draw_fade(silent: Vector2, full: Vector2) -> void:
	draw_colored_polygon([silent, Vector2(silent.x, full.y), full], Color(0.0, 0.0, 0.0, 0.35))
	draw_line(silent, full, Color.WHITE, 1.5, true)

## a faint line where each note or hit starts (from ClipTempo), when its turned on in the View menu.
## onsets are seconds into the file, so they go through the same offset, reverse and stretch math as the waveform
func _draw_onsets() -> void:
	var audio_clip := clip as AudioClipData
	if audio_clip == null or not Session.show_onsets:
		return
	var tempo := ClipTempo.for_clip(audio_clip, queue_redraw)
	if tempo == null:
		return # still looking, it calls queue_redraw when done
	var lines := PackedVector2Array() # top and bottom of each line
	for onset: float in tempo.onsets:
		# onsets are seconds into the file, same flip as the waveform for reversed clips
		var seconds := onset - clip.offset
		if audio_clip.reversed:
			seconds = clip.offset + clip.length / audio_clip.stretch - onset
		var x := seconds * Session.pixels_per_second * audio_clip.stretch # same pixels per second as the waveform
		if x >= 0.0 and x <= size.x: # skips the ones a trim hid
			lines.append(Vector2(x, WAVEFORM_TOP))
			lines.append(Vector2(x, size.y - WAVEFORM_BOTTOM_GAP))
	if not lines.is_empty():
		draw_multiline(lines, Color(1.0, 1.0, 1.0, 0.35))


## tiny piano roll of the notes, like fl studio. lowest note at the bottom, highest at the top
func _draw_notes() -> void:
	var note_clip := clip as NoteClipData
	if note_clip == null or note_clip.notes.is_empty():
		return
	var lowest := 127
	var highest := 0
	for note: Dictionary in note_clip.notes:
		lowest = mini(lowest, int(note.pitch))
		highest = maxi(highest, int(note.pitch))
	var rows := highest - lowest + 1
	var area_height := size.y - WAVEFORM_TOP - WAVEFORM_BOTTOM_GAP # same space as the waveform
	# the window scales everything up, so a row of 2.4 px could land on 2 or 3 real pixels and notes
	# looked different sizes. so work in real screen pixels and keep every row a whole number of them
	var screen_scale := get_viewport().get_final_transform().get_scale().y * get_global_transform_with_canvas().get_scale().y
	var row_pixels := clampi(floori(area_height * screen_scale / rows), 1, floori(MAX_NOTE_HEIGHT * screen_scale))
	var note_pixels := maxi(row_pixels - 1, 1) # 1 px gap between rows if theres room
	var row_height := row_pixels / screen_scale # back to the clips own units
	var note_height := note_pixels / screen_scale
	var top := WAVEFORM_TOP + (area_height - row_height * rows) / 2.0 # centered if rows dont fill it
	var px_per_beat := 60.0 / Session.project.bpm * Session.pixels_per_second
	var colour := (get_theme_stylebox(&"panel") as StyleBoxFlat).bg_color.lightened(0.6) # same as the waveform
	for note: Dictionary in note_clip.notes:
		var x: float = note.start * px_per_beat
		if x >= size.x:
			continue # hidden by a right trim
		var width := minf(note.length * px_per_beat, size.x - x) # cut off at the right edge
		var y := top + (highest - int(note.pitch)) * row_height
		# minus 1 so notes next to each other dont merge
		draw_rect(Rect2(x, y, maxf(width - 1.0, 1.0), note_height), colour)

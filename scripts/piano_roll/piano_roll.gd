class_name PianoRoll
extends Control
## Piano roll, LMB places a note and RMB deletes it.
## Clicking the keyboard previews the pitch through the instrument.
## Notes are stored as { pitch, start, length, velocity } in beats.

signal preview_note_on(pitch: int)
signal preview_note_off(pitch: int)
signal notes_changed

const KEY_WIDTH := 56.0
const ROW_HEIGHT := 14.0
const BEAT_WIDTH := 48.0
var bars := 8:
	set(value):
		bars = maxi(value, 1)
		_refresh_size()
var beats_per_bar := 4:
	set(value):
		beats_per_bar = maxi(value, 1)
		_refresh_size()
const SNAP := 0.5
const RESIZE_MARGIN := 7.0
const PITCH_LOW := 36 ## C2
const PITCH_HIGH := 96 ## C7
const BLACK_PITCHES := [1, 3, 6, 8, 10]

var notes: Array[Dictionary] = []
var show_playhead := false
var playhead_beat := 0.0

## how much of the grid the clip actually owns, in beats. 0 = the whole grid.
## past this the grid is shaded dead space, so a clip shorter than a bar shows its real size
var usable_beats := 0.0

var _preview_pitch := -1
var _resize_note := -1
var _move_note := -1
var _grab_beat_offset := 0.0
var _erasing := false # right mouse held, erases every note it passes over

## Drum lanes to match the current drum sounds
# hihat, snare and kick
const DRUM_LANES: Array[int] = [42, 38, 36]
const DRUM_NAMES: Array[String] = ["Hihat", "Snare", "Kick"]
const DRUM_ROW_HEIGHT := 64.0

var drum_mode := false:
	set(value):
		drum_mode = value
		_refresh_size()

## scale tones as pitch-class offsets from the root. placed and dragged pitches
## snap to these when scale_type names one
const SCALES := {
	"major": [0, 2, 4, 5, 7, 9, 11],
	"minor": [0, 2, 3, 5, 7, 8, 10],
}
var scale_root := 0   # pitch class, 0 = C
var scale_type := "none":
	set(value):
		scale_type = value
		queue_redraw()

func _ready() -> void:
	_refresh_size()
	# the scroll container never stretches us past our minimum, so the grid has to
	# claim the viewport itself when the window is bigger than the content
	if get_parent() is ScrollContainer:
		get_parent().resized.connect(_refresh_size)


func _refresh_size() -> void:
	var rows := DRUM_LANES.size() if drum_mode else PITCH_HIGH - PITCH_LOW + 1
	var grid := Vector2(
		KEY_WIDTH + bars * beats_per_bar * BEAT_WIDTH,
		rows * _row_h()
	)
	var view: Vector2 = get_parent().size if get_parent() is ScrollContainer else Vector2.ZERO
	custom_minimum_size = grid.max(view)
	queue_redraw()


func clear_notes() -> void:
	notes.clear()
	notes_changed.emit()
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb:
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			accept_event()
			var pos := mb.position
			if pos.x < KEY_WIDTH:
				_preview_pitch = _pitch_at(pos.y)
				preview_note_on.emit(_preview_pitch)
				return
			# dead space can't take notes: past the clip's end, or below the drum lanes
			if pos.x >= KEY_WIDTH + _limit_beats() * BEAT_WIDTH:
				return
			if drum_mode and pos.y >= DRUM_LANES.size() * DRUM_ROW_HEIGHT:
				return
			var idx := _note_at(pos)
			if idx == -1:
				var pitch := _pitch_at(pos.y)
				if not _in_scale(pitch):
					return # out of key row, nothing gets placed
				idx = _add_note(_beat_at(pos.x), pitch)
				notes_changed.emit()
				_move_note = idx
				_grab_beat_offset = _beat_at(pos.x) - notes[idx].start
				queue_redraw()
			elif _near_right_edge(notes[idx], pos.x):
				_resize_note = idx
			else:
				_move_note = idx
				_grab_beat_offset = _beat_at(pos.x) - notes[idx].start
			preview_note_on.emit(notes[idx].pitch)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			accept_event()
			_erasing = true
			_erase_at(mb.position)
	elif event is InputEventMouseMotion:
		# Cursor hints, resize on the right edge and move on the body
		var idx := _note_at(event.position)
		if idx == -1:
			mouse_default_cursor_shape = CURSOR_ARROW
		elif _near_right_edge(notes[idx], event.position.x):
			mouse_default_cursor_shape = CURSOR_HSIZE
		else:
			mouse_default_cursor_shape = CURSOR_MOVE


# Drag and release handled here instead of _gui_input so they still work
# when the cursor leaves the control.
func _input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb and mb.button_index == MOUSE_BUTTON_RIGHT and not mb.pressed:
		_erasing = false
		return
	if mb and mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
		if _preview_pitch != -1:
			preview_note_off.emit(_preview_pitch)
			_preview_pitch = -1
		if _resize_note != -1 or _move_note != -1:
			notes_changed.emit()
		_resize_note = -1
		_move_note = -1
		return
	if event is InputEventMouseMotion:
		var pos := get_local_mouse_position()
		if _erasing:
			_erase_at(pos)
			return
		if _resize_note != -1:
			if _resize_note >= notes.size():
				_resize_note = -1
				return
			var n := notes[_resize_note]
			var end := clampf(
				snappedf(_beat_at(pos.x), SNAP), 0.0, _limit_beats())
			n.length = clampf(end - n.start, SNAP, _limit_beats() - n.start)
			queue_redraw()
		elif _move_note != -1:
			if _move_note >= notes.size():
				_move_note = -1
				return
			var n := notes[_move_note]
			n.start = _snap_floor(_beat_at(pos.x) - _grab_beat_offset)
			n.start = minf(n.start, _limit_beats() - n.length)
			# _snap_pitch no-ops in drum mode, so both modes land here
			n.pitch = _snap_pitch(_pitch_at(pos.y))
			queue_redraw()
		elif _preview_pitch != -1 and pos.x < KEY_WIDTH:
			var p := _pitch_at(pos.y)
			if p != _preview_pitch:
				preview_note_off.emit(_preview_pitch)
				_preview_pitch = p
				preview_note_on.emit(p)


func _draw() -> void:
	# grid fills whatever space the control gets, so a resized window shows shaded dead
	# space instead of grey
	var grid_w := maxf(bars * beats_per_bar * BEAT_WIDTH, size.x - KEY_WIDTH)
	var rows := DRUM_LANES.size() if drum_mode else PITCH_HIGH - PITCH_LOW + 1
	var h := maxf(rows * _row_h(), size.y)
	var font := get_theme_default_font()

	# Grid background, black-key rows shaded darker.
	draw_rect(Rect2(0, 0, KEY_WIDTH + grid_w, h), Color(0.13, 0.13, 0.16))
	if not drum_mode:
		for pitch in range(PITCH_LOW, PITCH_HIGH + 1):
			var out: bool = not _in_scale(pitch) if SCALES.has(scale_type) else _is_black(pitch)
			if out:
				draw_rect(
					Rect2(KEY_WIDTH, _y_of(pitch), grid_w, ROW_HEIGHT),
					Color(0.0, 0.0, 0.0, 0.22))
	# Row separators, stronger line at the top of the C row.

	for r in range(rows + 1):
		var y := r * _row_h()
		var strong := not drum_mode and r > 0 and (PITCH_HIGH - r) % 12 == 0
		draw_line(
			Vector2(0, y), Vector2(KEY_WIDTH + grid_w, y),
			Color(1, 1, 1, 0.22 if strong else 0.07))

	# Beat, half-beat, and bar lines + bar numbers
	for b in range(bars * beats_per_bar + 1):
		var x := KEY_WIDTH + b * BEAT_WIDTH
		var is_bar := b % beats_per_bar == 0
		draw_line(
			Vector2(x, 0), Vector2(x, h),
			Color(1, 1, 1, 0.3 if is_bar else 0.12))
		if b < bars * beats_per_bar:
			var xh := x + BEAT_WIDTH * SNAP
			draw_line(Vector2(xh, 0), Vector2(xh, h), Color(1, 1, 1, 0.05))
		if is_bar and b < bars * beats_per_bar:
			draw_string(
				font, Vector2(x + 4, 12), "Bar %d" % (b / beats_per_bar + 1),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1, 1, 1, 0.5))

	# dead space: everything past the clip's length, and below the last row
	draw_rect(
		Rect2(KEY_WIDTH + _limit_beats() * BEAT_WIDTH, 0,
			grid_w - _limit_beats() * BEAT_WIDTH, h),
		Color(0, 0, 0, 0.35))
	var rows_h := rows * _row_h()
	if h > rows_h:
		draw_rect(Rect2(0, rows_h, KEY_WIDTH + grid_w, h - rows_h), Color(0, 0, 0, 0.35))

	# Keyboard or drum columns
	if drum_mode:
		for i in DRUM_LANES.size():
			var y := i * DRUM_ROW_HEIGHT
			draw_rect(Rect2(0, y, KEY_WIDTH, DRUM_ROW_HEIGHT), Color(0.2, 0.2, 0.24))
			draw_string(font, Vector2(6, y + DRUM_ROW_HEIGHT - 3.0), DRUM_NAMES[i],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.9, 0.9, 0.9))
			draw_line(
				Vector2(0, y + DRUM_ROW_HEIGHT), Vector2(KEY_WIDTH, y + DRUM_ROW_HEIGHT),
				Color(0, 0, 0, 0.35))
	else:
		for pitch in range(PITCH_LOW, PITCH_HIGH + 1):
			var y := _y_of(pitch)
			if _is_black(pitch):
				draw_rect(Rect2(0, y, KEY_WIDTH, ROW_HEIGHT), Color(0.1, 0.1, 0.12))
			else:
				draw_rect(Rect2(0, y, KEY_WIDTH, ROW_HEIGHT), Color(0.85, 0.85, 0.88))
				if pitch % 12 == 0:
					draw_string(
						font, Vector2(6, y + ROW_HEIGHT - 3.0), "C%d" % (pitch / 12 - 1),
						HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.25, 0.25, 0.3))
			draw_line(
				Vector2(0, y + ROW_HEIGHT), Vector2(KEY_WIDTH, y + ROW_HEIGHT),
				Color(0, 0, 0, 0.35))
	draw_line(Vector2(KEY_WIDTH, 0), Vector2(KEY_WIDTH, h), Color(0, 0, 0, 0.6))

	for i in notes.size():
		var rect := _note_rect(notes[i])
		var col := Color(0.35, 0.65, 0.98)
		if i == _resize_note or i == _move_note:
			col = col.lightened(0.25)
		draw_rect(rect, col)
		draw_rect(rect, col.darkened(0.45), false, 1.5)

	if show_playhead:
		var x := KEY_WIDTH + playhead_beat * BEAT_WIDTH
		draw_line(Vector2(x, 0), Vector2(x, h), Color(1.0, 0.35, 0.35), 2.0)


## drum lanes are drawn taller than piano rows
func _row_h() -> float:
	return DRUM_ROW_HEIGHT if drum_mode else ROW_HEIGHT


## beat limit for placing and resizing notes — the clip's length, or the whole grid when unset
func _limit_beats() -> float:
	return usable_beats if usable_beats > 0.0 else float(bars * beats_per_bar)


func _is_black(pitch: int) -> bool:
	return pitch % 12 in BLACK_PITCHES


## drums and "none" treat every pitch as in-scale
func _in_scale(pitch: int) -> bool:
	if drum_mode or not SCALES.has(scale_type):
		return true
	return SCALES[scale_type].has(posmod(pitch - scale_root, 12))


## nearest scale tone, preferring the lower pitch on ties
func _snap_pitch(pitch: int) -> int:
	for step in range(0, 6):
		if _in_scale(pitch - step):
			return clampi(pitch - step, PITCH_LOW, PITCH_HIGH)
		if _in_scale(pitch + step):
			return clampi(pitch + step, PITCH_LOW, PITCH_HIGH)
	return clampi(pitch, PITCH_LOW, PITCH_HIGH)

## nearest lane for pitches that don't match one exactly
func _lane_of(pitch: int) -> int:
	var best := 0
	var best_dist := 1000000
	for i in DRUM_LANES.size():
		var d := absi(pitch - DRUM_LANES[i])
		if d < best_dist:
			best = i
			best_dist = d
	return best

func _y_of(pitch: int) -> float:
	if drum_mode:
		return _lane_of(pitch) * DRUM_ROW_HEIGHT
	return (PITCH_HIGH - pitch) * ROW_HEIGHT


func _pitch_at(y: float) -> int:
	if drum_mode:
		return DRUM_LANES[clampi(int(y / DRUM_ROW_HEIGHT), 0, DRUM_LANES.size() - 1)]
	return clampi(PITCH_HIGH - int(y / ROW_HEIGHT), PITCH_LOW, PITCH_HIGH)


func _beat_at(x: float) -> float:
	return clampf((x - KEY_WIDTH) / BEAT_WIDTH, 0.0, _limit_beats())


func _snap_floor(b: float) -> float:
	return clampf(floor(b / SNAP) * SNAP, 0.0, _limit_beats())


func _near_right_edge(n: Dictionary, x: float) -> bool:
	var edge: float = KEY_WIDTH + (n.start + n.length) * BEAT_WIDTH
	return edge - x <= RESIZE_MARGIN


func _add_note(beat: float, pitch: int) -> int:
	notes.append({
		"pitch": pitch,
		"start": _snap_floor(beat),
		"length": 1.0,
		"velocity": 1.0,
	})
	return notes.size() - 1


func _erase_at(pos: Vector2) -> void:
	var idx := _note_at(pos)
	if idx != -1:
		notes.remove_at(idx)
		notes_changed.emit()
		queue_redraw()


func _note_at(pos: Vector2) -> int:
	for i in range(notes.size() - 1, -1, -1):
		if _note_rect(notes[i]).has_point(pos):
			return i
	return -1


func _note_rect(n: Dictionary) -> Rect2:
	return Rect2(
		KEY_WIDTH + n.start * BEAT_WIDTH,
		_y_of(n.pitch) + 1.0,
		n.length * BEAT_WIDTH - 1.0,
		_row_h() - 2.0
	)

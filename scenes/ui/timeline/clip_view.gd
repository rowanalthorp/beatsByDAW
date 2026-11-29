class_name ClipView
extends Panel
## draws one ClipData as a block in a tracks lane

enum DragMode { NONE, MOVE, TRIM_LEFT, TRIM_RIGHT }

const EDGE_GRAB := 6.0 # px in from each edge that grabs the edge (trim) instead of the middle (move)
const MIN_CLIP_WIDTH := 20.0 # px. trimming stops here, any thinner and the clip is too hard to grab again
const WAVEFORM_TOP := 22.0 # px. waveform starts under the clip name
const WAVEFORM_BOTTOM_GAP := 2.0 # px under the waveform

var clip: ClipData

var _drag_mode := DragMode.NONE
var _grab_x := 0.0 # px from the thing being dragged (clips left edge for move, the edge itself for trims) to the mouse
var _before_drag: Dictionary # song at mouse down, so the whole drag is one undo step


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
			var action_name := "Move Clip" if _drag_mode == DragMode.MOVE else "Trim Clip"
			Session.report_clip_moved(clip, _before_drag, action_name)
		_drag_mode = DragMode.NONE # let go, drags done
		return
	# double_click is godots own flag for a quick second click, so we dont have to time clicks ourselves
	if click.double_click:
		Session.request_open_clip(clip)
		return
	Session.selected_clip = clip
	_drag_mode = _mode_at(click.position.x)
	_before_drag = Session.snapshot()
	# remember where on the dragged thing we grabbed, so it doesnt jump to line up with the mouse
	_grab_x = click.position.x - (size.x if _drag_mode == DragMode.TRIM_RIGHT else 0.0)


## selected clip gets an outline. uses the label text colour so it flips with light/dark mode
## (white got lost against the white lanes in light mode)
func _draw() -> void:
	_draw_waveform() # first so the outline goes on top of it
	if Session.selected_clip == clip:
		var outline_colour := get_theme_color(&"font_color", &"Label")
		# a dark outline (light mode) blends into the blue clip, so it needs to be thicker to look
		# the same as the white one. .v is brightness, so a dark colour means were in light mode
		var width := 4.0 if outline_colour.v < 0.5 else 2.0
		# the line is centered on the rect edge, so pull it in half the width or half of it gets clipped off
		draw_rect(Rect2(Vector2.ONE * width / 2.0, size - Vector2.ONE * width), outline_colour, false, width)


func setup(new_clip: ClipData) -> void:
	clip = new_clip
	clip.changed.connect(_refresh)  # redraw when start/length/name change
	Session.view_changed.connect(_refresh) # zoom or scroll changed, so move/resize the block
	Session.selection_changed.connect(queue_redraw) # outline on/off
	get_parent_control().resized.connect(queue_redraw) # window resized, different amount of waveform on screen
	_refresh()


func _refresh() -> void:
	%ClipName.text = clip.name
	# Only touch the left/right edges. Top/bottom stay anchored 4 px inside the lane.
	# minus the scroll so clips slide left as you scroll right
	offset_left = (clip.start - Session.scroll_seconds) * Session.pixels_per_second
	offset_right = offset_left + clip.length * Session.pixels_per_second
	queue_redraw() # waveform changes when scrolling, zooming or trimming


func _on_mouse_moved(motion: InputEventMouseMotion) -> void:
	if _drag_mode == DragMode.NONE:
		# just hovering. resize arrows over the edges so you can tell they trim
		mouse_default_cursor_shape = CURSOR_ARROW if _mode_at(motion.position.x) == DragMode.MOVE else CURSOR_HSIZE
		return
	# song time the dragged thing should be at. motion.position is from the clips left edge, so add start
	var target := Session.snap(clip.start + (motion.position.x - _grab_x) / Session.pixels_per_second)
	var min_length := MIN_CLIP_WIDTH / Session.pixels_per_second # that width in seconds at the current zoom
	match _drag_mode:
		DragMode.MOVE:
			clip.start = target
		DragMode.TRIM_LEFT:
			clip.trim_start_to(target, min_length)
		DragMode.TRIM_RIGHT:
			clip.length = maxf(target - clip.start, min_length)
	accept_event()


## one bar per pixel column, as tall as the loudest sound in it. only draws columns on screen so
## long clips zoomed in dont draw thousands of bars nobody sees
func _draw_waveform() -> void:
	var audio_clip := clip as AudioClipData
	if audio_clip == null:
		return # note clips dont have a file
	var waveform := WaveformPeaks.for_clip(audio_clip, queue_redraw)
	if waveform == null:
		return # still measuring, it calls queue_redraw when done
	var pps := Session.pixels_per_second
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
		# blocks in this column. offset skips what a left trim hid
		var first_block := int((clip.offset + x / pps) * blocks_per_second)
		if first_block >= peaks.size():
			break # clip is longer than the file
		var last_block := clampi(int((clip.offset + (x + 1) / pps) * blocks_per_second), first_block + 1, peaks.size())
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


## which part of the clip is under x (px from its left edge): edges trim, the middle moves.
## zoomed way out a clip can be only a few px wide, so each edge zone is at most a third of it
func _mode_at(x: float) -> DragMode:
	var edge := minf(EDGE_GRAB, size.x / 3.0)
	if x < edge:
		return DragMode.TRIM_LEFT
	if x > size.x - edge:
		return DragMode.TRIM_RIGHT
	return DragMode.MOVE

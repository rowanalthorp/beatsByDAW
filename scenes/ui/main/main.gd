extends Control

enum FileMenuId { NEW, OPEN, SAVE, IMPORT_AUDIO, EXPORT }
enum EditMenuId { UNDO, REDO, CUT, COPY, PASTE, REVERSE, STRETCH, USE_CLIP_TEMPO }
enum ViewMenuId { LIGHT_THEME, RULER_SECONDS, SHOW_ONSETS }

const MIN_WINDOW_SIZE := Vector2i(1024, 576)
# StringName instead of String because actions are converted to StringNames anyways, and this is technically more efficient
const SHORTCUT_ACTIONS: Array[StringName] = [
	&"play_pause", &"go_to_start", &"go_to_end",
	&"delete_selected", &"zoom_in", &"zoom_out",
	&"zoom_fit", &"split", &"copy", &"cut", &"paste",
	&"duplicate", &"redo", &"undo", &"save", &"open",
	&"reverse"
]
const PIANO_ROLL_WINDOW := preload("res://scenes/piano_roll/piano_roll_window.tscn")

var _dark_theme: Theme
var _light_theme: Theme # built the first time it's turned on
var _piano_window: PianoRollWindow # made the first time an instrument clip is opened, then reused
var _open_note_clip: NoteClipData # clip the piano roll is showing
var _piano_roll: PianoRoll # the roll inside _piano_window
var _import_dialog: FileDialog # made the first time Import Audio is pressed, then reused
var _export_dialog: FileDialog # made the first time Export is pressed, then reused
var _project_dialog: FileDialog # open and save share one, made the first time either is used
var _project_path := "" # where the project was last opened or saved, so save doesnt ask every time
var _stretch_dialog: ConfirmationDialog # made the first time Stretch Clip is pressed, then reused
var _stretch_spin: SpinBox # the value box inside _stretch_dialog


func _ready() -> void:
	get_window().min_size = MIN_WINDOW_SIZE
	_dark_theme = theme # set dark theme to the default start up theme

	Session.open_clip_requested.connect(_on_open_clip_requested)
	Session.import_requested.connect(_on_import_requested)
	Session.export_requested.connect(_on_export_requested)
	%File.id_pressed.connect(_on_file_menu_id_pressed)
	%Edit.id_pressed.connect(_on_edit_menu_id_pressed)
	Session.history.version_changed.connect(_update_edit_menu) # an edit, undo or redo happened
	%View.id_pressed.connect(_on_view_menu_id_pressed)
	%Tracks.id_pressed.connect(_on_add_track_id_pressed)

	Session.open_project(DemoProject.create())
	_update_edit_menu() # greyed out to start with, nothing to undo yet


## runs whenever any input is pressed
func _input(event: InputEvent) -> void:
	# if the input is not one being looked for, or its done while typing, ignore
	if not event is InputEventKey or _is_typing():
		return
	for action: StringName in SHORTCUT_ACTIONS:
		if event.is_action_pressed(action):
			# stop the input from being used for anything else than shortcut
			get_viewport().set_input_as_handled()
			_on_shortcut(action)
			return


## returns if the user is currently typing in a text box
func _is_typing() -> bool:
	return get_viewport().gui_get_focus_owner() is LineEdit


## func for when shortcuts are pressed
func _on_shortcut(action: StringName) -> void:
	match action:
		&"play_pause":
			Transport.toggle_play()
		&"go_to_start":
			Transport.seek(0.0)
		&"go_to_end":
			Transport.seek(Session.project.get_length())
		&"zoom_in":
			Session.zoom_in()
		&"zoom_out":
			Session.zoom_out()
		&"zoom_fit":
			Session.zoom_to_fit()
		&"delete_selected":
			Session.delete_selected()
		&"split":
			Session.split_selected()
		&"cut":
			Session.cut_selected()
		&"copy":
			Session.copy_selected()
		&"paste":
			Session.paste()
		&"duplicate":
			Session.duplicate_selected()
		&"undo":
			Session.undo()
		&"redo":
			Session.redo()
		&"save":
			if _project_path.is_empty():
				_show_project_dialog(FileDialog.FILE_MODE_SAVE_FILE)
			else:
				_save_project(_project_path)
		&"open":
			_show_project_dialog(FileDialog.FILE_MODE_OPEN_FILE)
		&"reverse":
			Session.reverse_selected()
		_:
			print("Shortcut: ", action) # catch everything with no handler


## New doesnt do anything yet
func _on_file_menu_id_pressed(id: int) -> void:
	match id:
		FileMenuId.OPEN:
			_show_project_dialog(FileDialog.FILE_MODE_OPEN_FILE)
		FileMenuId.SAVE:
			if _project_path.is_empty():
				_show_project_dialog(FileDialog.FILE_MODE_SAVE_FILE)
			else:
				_save_project(_project_path)
		FileMenuId.IMPORT_AUDIO:
			Session.request_import()
		FileMenuId.EXPORT:
			Session.request_export()


func _on_edit_menu_id_pressed(id: int) -> void:
	match id:
		EditMenuId.UNDO:
			Session.undo()
		EditMenuId.REDO:
			Session.redo()
		EditMenuId.CUT:
			Session.cut_selected()
		EditMenuId.COPY:
			Session.copy_selected()
		EditMenuId.PASTE:
			Session.paste()
		EditMenuId.REVERSE:
			Session.reverse_selected()
		EditMenuId.STRETCH:
			_show_stretch_dialog()
		EditMenuId.USE_CLIP_TEMPO:
			_use_clip_tempo()


## undo/redo say what they'll undo/redo, like "Undo Move Clip", and grey out when there's nothing to
func _update_edit_menu() -> void:
	var edit_menu: PopupMenu = %Edit
	var history := Session.history
	var undo_index := edit_menu.get_item_index(EditMenuId.UNDO)
	var redo_index := edit_menu.get_item_index(EditMenuId.REDO)
	edit_menu.set_item_disabled(undo_index, not history.has_undo())
	edit_menu.set_item_disabled(redo_index, not history.has_redo())
	edit_menu.set_item_text(undo_index, "Undo " + history.get_current_action_name() if history.has_undo() else "Undo")
	# the step redo would bring back is the one right after the current one
	edit_menu.set_item_text(redo_index, "Redo " + history.get_action_name(history.get_current_action() + 1) if history.has_redo() else "Redo")


func _on_view_menu_id_pressed(id: int) -> void:
	var view_menu: PopupMenu = %View
	var index := view_menu.get_item_index(id)
	# PopupMenu doesnt tick its own checkboxes, so toggle it here
	var checked := not view_menu.is_item_checked(index)
	view_menu.set_item_checked(index, checked)
	match id:
		ViewMenuId.LIGHT_THEME:
			_toggle_light_theme(checked)
		ViewMenuId.RULER_SECONDS:
			Session.show_seconds = checked
		ViewMenuId.SHOW_ONSETS:
			Session.show_onsets = checked


## sets the song tempo to the one found in the selected audio clip (obj 5 PI2)
func _use_clip_tempo() -> void:
	var clip := Session.selected_clip as AudioClipData
	if clip == null:
		%ProjectBar.show_result("Select an audio clip first", false)
		return
	var tempo := ClipTempo.for_clip(clip, Callable()) # empty Callable since this only checks if its ready
	if tempo == null:
		%ProjectBar.show_result("Still finding the tempo", false)
	elif tempo.bpm == 0.0:
		%ProjectBar.show_result("Clip is too short to find a tempo", false)
	else:
		# same as typing it in the tempo box (project_bar.gd)
		var before := Session.snapshot()
		var bpm := tempo.bpm / clip.stretch # slowed down means fewer beats a minute
		Session.project.bpm = bpm
		Session.save_undo_step("Use Clip Tempo", before)
		%ProjectBar.show_result("Tempo set to %s BPM" % bpm, true)


# toggle between light and dark mode
func _toggle_light_theme(on: bool) -> void:
	if on and _light_theme == null:
		_light_theme = ThemeTools.make_light(_dark_theme)
	theme = _light_theme if on else _dark_theme
	# the window background behind the panels isn't part of the theme (and we gotta change that too)
	var clear: Color = ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color")
	RenderingServer.set_default_clear_color(ThemeTools.flip(clear) if on else clear)


## item ids match TrackData.Kind: 0 = audio, 1 = instrument.
func _on_add_track_id_pressed(id: int) -> void:
	Session.add_new_track(id as TrackData.Kind)


## a clip was double-clicked: instrument clips open the piano roll, audio clip shenanigans come in later
func _on_open_clip_requested(clip: ClipData) -> void:
	var note_clip := clip as NoteClipData
	if note_clip == null:
		return
	if _piano_window == null:
		_piano_window = PIANO_ROLL_WINDOW.instantiate()
		# its own real OS window instead of being drawn inside the main one, so it can go anywhere on screen
		_piano_window.force_native = true
		add_child(_piano_window)
		# the roll edits notes in place without telling the clip, so tell it so the preview redraws
		_piano_roll = _piano_window.find_child("PianoRoll")
		_piano_roll.notes_changed.connect(func() -> void: _open_note_clip.emit_changed())
	# stop following the last clip, or trimming it would still move the roll
	if _open_note_clip and _open_note_clip.changed.is_connected(_fit_roll_to_clip):
		_open_note_clip.changed.disconnect(_fit_roll_to_clip)
	_open_note_clip = note_clip
	_open_note_clip.changed.connect(_fit_roll_to_clip)
	_piano_window.open_clip(note_clip)


## the clip got trimmed on the timeline with the roll open, so move where the roll shades off.
## same math the roll window does when it opens a clip
func _fit_roll_to_clip() -> void:
	var beats := _open_note_clip.length / (60.0 / Session.project.bpm)
	if is_equal_approx(beats, _piano_roll.usable_beats):
		return # something else changed (like the notes), length is the same
	_piano_roll.usable_beats = beats
	_piano_roll.bars = maxi(1, ceili(beats / _piano_roll.beats_per_bar))
	_piano_roll.queue_redraw()


## the stretch amount box for the selected audio clip. same lazy dialog pattern as the file pickers
func _show_stretch_dialog() -> void:
	var clip := Session.selected_clip as AudioClipData
	if clip == null:
		return # only audio clips stretch, instrument clips have transpose in the piano roll
	if _stretch_dialog == null:
		_stretch_dialog = ConfirmationDialog.new()
		_stretch_dialog.title = "Stretch Clip"
		_stretch_spin = SpinBox.new()
		_stretch_spin.min_value = 0.25
		_stretch_spin.max_value = 4.0
		_stretch_spin.step = 0.05
		_stretch_dialog.add_child(_stretch_spin)
		_stretch_dialog.confirmed.connect(_on_stretch_confirmed)
		add_child(_stretch_dialog)
	_stretch_spin.value = clip.stretch
	_stretch_dialog.popup_centered()


func _on_stretch_confirmed() -> void:
	Session.set_stretch_selected(_stretch_spin.value)


## opens the file picker. picking a file hands its path to Session.import_audio
func _on_import_requested() -> void:
	if _import_dialog == null:
		_import_dialog = FileDialog.new()
		_import_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_import_dialog.access = FileDialog.ACCESS_FILESYSTEM # anywhere on the computer, not just inside the project
		_import_dialog.filters = ["*.wav ; Audio Files"]
		_import_dialog.force_native = true # its own window, same as the piano roll
		_import_dialog.file_selected.connect(Session.import_audio)
		add_child(_import_dialog)
	_import_dialog.popup_file_dialog()


## picks where the exported wav goes
func _on_export_requested() -> void:
	if _export_dialog == null:
		_export_dialog = FileDialog.new()
		_export_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_export_dialog.filters = ["*.wav ; WAV Audio"]
		_export_dialog.force_native = true
		_export_dialog.file_selected.connect(_on_export_file_selected)
		add_child(_export_dialog)
	_export_dialog.popup_file_dialog()


func _on_export_file_selected(path: String) -> void:
	var worked := Playback.export_wav(path)
	%ProjectBar.show_result("Exported" if worked else "Export failed", worked)

## the open/save picker. same setup as the import one, just for project files
func _show_project_dialog(mode: FileDialog.FileMode) -> void:
	if _project_dialog == null:
		_project_dialog = FileDialog.new()
		_project_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_project_dialog.filters = ["*.%s ; beatsByDAW Projects" % ProjectFile.EXTENSION]
		_project_dialog.force_native = true
		_project_dialog.file_selected.connect(_on_project_file_selected)
		add_child(_project_dialog)
	_project_dialog.file_mode = mode
	_project_dialog.popup_file_dialog()


func _on_project_file_selected(path: String) -> void:
	if _project_dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE:
		_save_project(path)
		return
	var project := ProjectFile.load_file(path)
	if project == null:
		push_error("couldnt open project: " + path)
		return
	_project_path = path
	Session.open_project(project)


func _save_project(path: String) -> void:
	var worked := ProjectFile.save(Session.project, path) == OK
	if worked:
		_project_path = path
	%ProjectBar.show_result("Saved" if worked else "Save failed", worked)

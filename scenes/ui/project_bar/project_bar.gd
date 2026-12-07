extends PanelContainer
## bottom bar: tempo, snap, the playback time, master volume and play state

var _project: ProjectData # the project whose changed signal is connected
var _save_fade: Tween # fades out the save message

func _ready() -> void:
	Transport.position_changed.connect(_on_position_changed)
	Transport.playing_changed.connect(_on_playing_changed)
	Session.project_changed.connect(_on_project_changed)
	%TempoSpin.value_changed.connect(_on_tempo_changed)
	# enter in the tempo box drops focus, same as the track name box, so shortcuts work again
	%TempoSpin.get_line_edit().text_submitted.connect(_on_tempo_submitted)
	%SnapCheck.toggled.connect(_on_snap_toggled)
	%MasterSlider.value_changed.connect(_on_master_volume_changed)

	_on_position_changed(Transport.position)
	_on_project_changed(Session.project)
	Session.snap_to_beat = %SnapCheck.button_pressed # start matching however the box is set in the scene


## shows a message like "Saved", then fades it out. a failed one stays up longer so you dont miss it
func show_result(message: String, worked: bool) -> void:
	if _save_fade:
		_save_fade.kill() # the last message was still showing
	%SaveLabel.text = message
	%SaveLabel.modulate.a = 1.0
	_save_fade = create_tween()
	_save_fade.tween_interval(1.5 if worked else 5.0)
	_save_fade.tween_property(%SaveLabel, "modulate:a", 0.0, 0.5)


## shows minutes:seconds.milliseconds, like 01:05.250.
func _on_position_changed(seconds: float) -> void:
	%TimeLabel.text = "%02d:%06.3f" % [floori(seconds / 60.0), fmod(seconds, 60.0)]
	_update_state()


func _on_playing_changed(_playing: bool) -> void:
	_update_state()


func _update_state() -> void:
	if Transport.playing:
		%StateLabel.text = "Playing"
	elif Transport.position == 0.0:
		%StateLabel.text = "Stopped"
	else:
		%StateLabel.text = "Paused"


## same swap as timeline.gd and ruler.gd: stop listening to the old project, listen to the new one
func _on_project_changed(project: ProjectData) -> void:
	if _project:
		_project.changed.disconnect(_show_settings)
	_project = project
	_project.changed.connect(_show_settings) # changed somewhere else (like undo or the piano roll)
	_show_settings()


func _show_settings() -> void:
	# no_signal so filling these in doesnt fire value_changed and set them all over again
	%TempoSpin.set_value_no_signal(_project.bpm)
	%MasterSlider.set_value_no_signal(db_to_linear(_project.master_volume_db))


## typing in the box sets the song tempo. the ruler already redraws on project.changed so it follows on its own
func _on_tempo_changed(value: float) -> void:
	var before := Session.snapshot()
	_project.bpm = value
	Session.save_undo_step("Change Tempo", before, true) # true so holding the arrows is one step
	# clicking the up/down arrows focuses the box too, so let go after those as well
	%TempoSpin.get_line_edit().release_focus()


func _on_tempo_submitted(_text: String) -> void:
	%TempoSpin.get_line_edit().release_focus()


## same as the track volume sliders: plain volume on the slider, dB in the project, stops at -60
func _on_master_volume_changed(value: float) -> void:
	var before := Session.snapshot()
	_project.master_volume_db = maxf(linear_to_db(value), -60.0)
	Session.save_undo_step("Change Master Volume", before, true) # true = one step per slider drag


func _on_snap_toggled(on: bool) -> void:
	Session.snap_to_beat = on

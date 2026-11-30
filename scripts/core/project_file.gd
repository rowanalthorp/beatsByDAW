class_name ProjectFile
## saves and loads a whole project as a file. goes through every saved (@export)
## property on the project, its tracks, clips and effects, so new fields get saved without
## touching this file

const EXTENSION := "bdaw" # beatsByDAW project files end in .bdaw. just thought it'd be neat.


## writes the project to path, then loads it back and checks nothing changed on the way (pi4 round trip).
## OK if it all worked
static func save(project: ProjectData, path: String) -> Error:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_var(_to_dict(project))
	file.close()
	var loaded := load_file(path)
	if loaded == null or _to_dict(loaded) != _to_dict(project):
		push_error("project didnt load back the same as it was saved: " + path)
		return ERR_FILE_CORRUPT
	return OK


## reads a project from path. null if the file cant be read or isnt a project
static func load_file(path: String) -> ProjectData:
	if not FileAccess.file_exists(path):
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var saved: Variant = file.get_var()
	if not saved is Dictionary:
		return null
	return _from_dict(saved) as ProjectData


## a resource as a dictionary: its type plus every saved property. resources inside it
## (tracks, clips, effects) turn into dictionaries too
static func _to_dict(resource: Resource) -> Dictionary:
	var values := {type = resource.get_script().get_global_name()}
	for property: Dictionary in resource.get_property_list():
		# only the @export vars from our own scripts, not godots built in resource stuff
		if not (property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE) or not (property.usage & PROPERTY_USAGE_STORAGE):
			continue
		values[property.name] = _value_to_save(resource.get(property.name))
	return values


static func _value_to_save(value: Variant) -> Variant:
	if value is Resource:
		return _to_dict(value)
	if value is Array:
		return value.map(_value_to_save)
	if value is Dictionary:
		return value.duplicate(true)
	return value


## the other way round from _to_dict
static func _from_dict(values: Dictionary) -> Resource:
	var resource := _make(values.get("type", ""))
	if resource == null:
		return null
	for property_name: String in values:
		if property_name == "type" or not property_name in resource:
			continue # skip anything this version doesnt know about
		var value: Variant = _value_to_load(values[property_name])
		if value is Array:
			# typed arrays (like Array[TrackData]) wont take a plain array, assign copies it in instead
			resource.get(property_name).assign(value)
		else:
			resource.set(property_name, value)
	return resource


static func _value_to_load(value: Variant) -> Variant:
	if value is Dictionary and value.has("type"):
		return _from_dict(value)
	if value is Array:
		return value.map(_value_to_load)
	return value


## a new empty resource of that type. only our own data types, so a weird file cant make random objects
static func _make(type_name: String) -> Resource:
	match type_name:
		"ProjectData": return ProjectData.new()
		"TrackData": return TrackData.new()
		"ClipData": return ClipData.new()
		"AudioClipData": return AudioClipData.new()
		"NoteClipData": return NoteClipData.new()
		"EffectData": return EffectData.new()
	return null

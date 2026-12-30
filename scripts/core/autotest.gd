extends Node
## Scripted test / screenshot runner.
##   godot --path . -- --autotest=<name> [--out=<dir>] [--time=18.0]
## Tests are coroutines registered by main.gd via register().

var main: Node
var out_dir := ""
var prefix := "shot"
var index := 0
var cam: Camera3D
var tests := {}


func register(test_name: String, callable: Callable) -> void:
	tests[test_name] = callable


func start(main_node: Node, test_name: String) -> void:
	main = main_node
	prefix = test_name
	out_dir = Game.get_arg("out", ProjectSettings.globalize_path("user://shots"))
	DirAccess.make_dir_recursive_absolute(out_dir)
	cam = Camera3D.new()
	cam.near = 0.15
	cam.far = 7000.0
	cam.fov = 60.0
	main.add_child(cam)
	await get_tree().process_frame
	await get_tree().process_frame
	if not tests.has(test_name):
		push_error("Unknown autotest: " + test_name)
		get_tree().quit(2)
		return
	print("AUTOTEST START ", test_name)
	await tests[test_name].call(self)
	print("AUTOTEST DONE ", test_name)
	get_tree().quit()


func shot(label: String, settle := 24) -> void:
	if DisplayServer.get_name() == "headless":
		return
	for i in settle:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	index += 1
	var path := "%s/%s_%02d_%s.png" % [out_dir, prefix, index, label]
	img.save_png(path)
	print("SHOT ", path, " fps=", Engine.get_frames_per_second())


## Place the free camera.
func view(pos: Vector3, target: Vector3, fov := 60.0) -> void:
	cam.global_position = pos
	var dir := (target - pos).normalized()
	cam.look_at(target, Vector3.UP if absf(dir.y) < 0.995 else Vector3.FORWARD)
	cam.fov = fov
	cam.make_current()


## Average frame time in ms with vsync off (GPU cost estimate).
func bench(n := 90) -> float:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	for i in 20:
		await get_tree().process_frame
	var t0 := Time.get_ticks_usec()
	for i in n:
		await get_tree().process_frame
	var ms := float(Time.get_ticks_usec() - t0) / n / 1000.0
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	return ms


func frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func wait(seconds: float) -> void:
	await get_tree().create_timer(seconds, false).timeout


func set_time(hours: float) -> void:
	Game.set_time(hours)


func press(action: String) -> void:
	Input.action_press(action)


func release(action: String) -> void:
	Input.action_release(action)

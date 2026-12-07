extends SceneTree
## First ten minutes, as a new player (lane/first10): Quick Start, then follow whatever the screen asks (spotlit control, or
## the advisor's button), for N turns. Every step is a frame; every turn prints each colony's food, workers and queue.
##   Godot --path remaster/godot --audio-driver Dummy --resolution 1920x1080 -s res://scenes/ui/tools/first10_capture.gd -- <out_dir> [turns]
## Exit code 0 always: the frames and the log are the evidence, read them.

var app: App
var out_dir := "user://first10"
var turns := 15
var shot_n := 0

func _initialize() -> void:
	var args := Array(OS.get_cmdline_user_args())
	if args.size() > 0:
		out_dir = args[0]
	if args.size() > 1:
		turns = int(args[1])
	DirAccess.make_dir_recursive_absolute(out_dir)
	OS.set_environment("BOTF_TITLE_EMPIRE", "1")
	app = load("res://scenes/ui/app.tscn").instantiate()
	root.add_child(app)
	_run.call_deferred()

func _wait(n: int = 8) -> void:
	for k in n:
		await process_frame

func _shot(label: String) -> void:
	await _wait(6)
	app.advisor_panel.update()
	await _wait(6)
	shot_n += 1
	var name_ := "f10-%03d-t%d-%s" % [shot_n, _turn(), label.validate_filename().left(40)]
	if DisplayServer.get_name() != "headless":
		root.get_viewport().get_texture().get_image().save_png("%s/%s.png" % [out_dir, name_])
	print("SHOT ", name_, " | ", str(app.advisor_panel.current.get("title", "")), " | ", str(app.advisor_panel.current.get("text", "")))

func _turn() -> int:
	return 0 if app.view.is_empty() else int(app.view["meta"]["turn"])

func _click_at(at: Vector2) -> void:
	var mm := InputEventMouseMotion.new()
	mm.position = at
	mm.global_position = at
	root.push_input(mm, true)
	await _wait(3)
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		e.position = at
		e.global_position = at
		e.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
		root.push_input(e, true)
		await _wait(3)
	await _wait(6)

func _click(c: Control) -> void:
	await _click_at(c.get_global_transform_with_canvas() * (c.size * 0.5))

func _economy() -> void:
	for c in app.view.get("colonies", []):
		if int(c.get("owner", app.player())) != app.player():
			continue
		var e: Dictionary = c["economy"]
		print("  ECON t%d %s pop=%s/%s food=%s/%s deficit=%s workers=%s queue=%s gov=%s" % [_turn(), c["name"], str(c.get("population", "?")),
			str(c.get("maxPopulation", "?")), str(e.get("foodProduced", e.get("food", "?"))), str(e.get("foodConsumed", "?")), str(e.get("foodDeficit", 0)),
			JSON.stringify(c.get("workers", {})), str(c.get("queueLength", 0)), JSON.stringify(c.get("governor", {}))])
		for q in c.get("queue", []):
			print("    Q ", JSON.stringify(q).left(200))

func _run() -> void:
	await _wait(12)
	await _shot("title")
	var title: Control = app.current_screen()
	if "quick_seed" in title:
		title.quick_seed = 31337
	await _click(title.find_child("QuickStart", true, false) as Button)
	await _wait(20)
	await _shot("start")
	_economy()
	var steps := 0
	var last_turn := _turn()
	while _turn() < turns and steps < 400:
		steps += 1
		app.advisor_panel.update()
		await _wait(2)
		var g: Dictionary = app.advisor_panel.current
		var label := "%s-%s" % [str(g.get("id", "none")), app.screen]
		if g.is_empty():
			var et := app.find_child("EndTurn", true, false) as Button
			if app.has_modal():
				var ack := app._modals.back().find_child("Acknowledge", true, false) as Button
				if ack == null:
					ack = app._modals.back().find_child("EndTurnAnyway", true, false) as Button
				if ack != null:
					await _click(ack)
					continue
				app.close_all_modals()
				continue
			await _click(et)
		elif g.get("beat", false):
			var rects: Array = app.advisor_panel.target_rects()
			if rects.is_empty():
				print("  beat with no target: ", g.get("id"))
				app.advisor.perform(g)
			else:
				await _click_at(rects[0].get_center())
		else:
			var btn := app.advisor_panel.find_child("AdvisorAct", true, false) as Button
			if btn == null or not btn.is_visible_in_tree():
				var rr: Array = app.advisor_panel.target_rects()
				if rr.is_empty():
					app.advisor.perform(g)
				else:
					await _click_at(rr[0].get_center())   # the ringed control: what the player is shown to use
			else:
				await _click(btn)
		await _wait(6)
		await _shot(label)
		if _turn() != last_turn:
			last_turn = _turn()
			_economy()
	print("DONE turn ", _turn(), " steps ", steps)
	quit(0)

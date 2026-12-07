extends SceneTree
## Colony focus frames (7 Dec 2026): a Quick Start colony with no orders at all, the Workforce panel at the start and after a few
## turns of citizens joining by themselves, then a hand-made assignment and what the next new citizens do around it.
##   Godot --path remaster/godot --audio-driver Dummy --resolution 1920x1080 -s res://scenes/ui/tools/auto_assign_capture.gd -- <out_dir>
## The Dummy audio driver plays nothing. Exit code 0 always: the frames and the printed lines are the evidence.

var app: App
var out_dir := "user://auto-assign"
var n := 0

func _initialize() -> void:
	var args := Array(OS.get_cmdline_user_args())
	if args.size() > 0:
		out_dir = args[0]
	DirAccess.make_dir_recursive_absolute(out_dir)
	app = load("res://scenes/ui/app.tscn").instantiate()
	root.add_child(app)
	_run.call_deferred()

func _wait(k: int = 8) -> void:
	for i in k:
		await process_frame

func _home() -> Dictionary:
	return app.view["colonies"][0]

func _line(tag: String) -> void:
	var c := _home()
	print("LINE %s | turn %d | pop %d | workers %s | focus %s | override %s | food %d" % [tag, int(app.view["meta"]["turn"]), int(c["population"]),
		JSON.stringify(c["workers"]), str(c["governor"]["workforce"]), str(c["governor"].get("override", false)), int(c["economy"]["food"])])

func _shot(label: String) -> void:
	app.goto("system")
	await _wait(4)
	app.current_screen().refresh()
	await _wait_ms(2500)   # planet globes load their textures on first use
	n += 1
	var f := "%s/aa-%02d-%s.png" % [out_dir, n, label]
	root.get_viewport().get_texture().get_image().save_png(f)
	print("SHOT ", f)
	_line(label)

func _wait_ms(ms: int) -> void:
	var t := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t < ms:
		await _wait(4)

func _turn() -> void:
	app.close_all_modals()
	app.end_turn()
	await _wait(6)
	app.close_all_modals()
	await _wait(3)

func _run() -> void:
	await _wait(6)
	var q := NewCampaignVM.quick(app.session, 1)
	q.seed_value = 31337
	app.start_campaign(q.quick_options())
	app.advisor_panel.advisor.skip_tutorial()
	app.close_all_modals()
	await _wait(6)
	app.select_system(int(_home()["systemId"]))
	await _shot("turn0-default-balanced")
	for t in 3:
		await _turn()
	await _shot("turn3-citizens-placed")
	for t in 6:
		await _turn()
	await _shot("turn9-no-idle")
	# a hand-made assignment: 8 food, 18 industry, 8 research out of everyone, then see where the next citizens go
	var c := _home()
	var pop := int(c["population"])
	app.session.issue({"type": "AssignWorkers", "systemId": int(c["systemId"]), "foodWorkers": 20, "industryWorkers": 4, "researchWorkers": 4}, [], "")
	await _wait(4)
	await _shot("hand-assigned-before-turn")
	for t in 2:
		await _turn()
	await _shot("hand-assigned-after-two-turns")
	print("done pop was %d" % pop)
	quit(0)

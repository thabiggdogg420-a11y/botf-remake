extends SceneTree
## -mudd proof run on a real GPU window with the native core (docs/design/MUDD-CHEATS.md): starts a campaign, shows the MUDD marker, presses
## F10 (credits), F11 (reveal map) and F9 (research) as key events, checks each effect in the draft, ends a turn, saves into a sandbox
## and reads the save back for the cheated mark. Saves go to user://capture_sandbox, never the player's own saves.
##   Godot_v4.5-stable_win64_console.exe --path remaster/godot --resolution 1920x1080 --audio-driver Dummy -s res://tools/mudd_capture.gd -- <out_dir> [-mudd]
## The flag is read from the whole command line: run once with -mudd and once without it.
var app: App
var out_dir := ""
var failures := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		failures += 1
	print("MUDD ", "ok   " if cond else "FAIL ", what)

func wait(n: int = 6) -> void:
	for k in n:
		await process_frame

func shot(name_: String) -> void:
	await wait(8)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("%s/%s.png" % [out_dir, name_])
	print("MUDD wrote ", name_)

func key(code: Key, shift := false) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.shift_pressed = shift
		e.pressed = pressed
		Input.parse_input_event(e)
		await process_frame
	await wait(4)

func find(n: Node, name_: String) -> Node:
	if n.name == name_:
		return n
	for c in n.get_children():
		var r := find(c, name_)
		if r != null:
			return r
	return null

func credits() -> int:
	return int(app.view["empire"]["credits"])

func explored_systems() -> int:
	var n := 0
	for s in app.view.get("systems", []):
		if s.get("explored", false):
			n += 1
	return n

func levels() -> int:
	var r: Dictionary = app.session.core.request("research")
	var total := 0
	for f in r.get("fields", []):
		total += int(f["level"])
	return total

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	out_dir = args[0] if args.size() > 0 and not args[0].begins_with("-") else OS.get_user_data_dir() + "/mudd-capture"
	DirAccess.make_dir_recursive_absolute(out_dir)
	AppSaves.sandbox("user://capture_sandbox/mudd/%d" % int(Time.get_unix_time_from_system()))
	DisplayServer.window_set_size(Vector2i(1920, 1080))
	root.size = Vector2i(1920, 1080)
	app = load("res://scenes/ui/app.tscn").instantiate()
	root.add_child(app)
	_run.call_deferred()

func _run() -> void:
	await wait(30)
	var on := App.mudd
	print("MUDD flag read: ", on)
	await shot("mudd-00-title")
	app.goto("new")
	await wait(4)
	var nc := app.current_screen()
	nc.faction = 1
	nc.preset = "remastered"
	if nc.has_method("refresh"):
		nc.refresh()
	nc.start()
	await wait(10)
	app.close_all_modals()
	check(app.screen == "galaxy", "campaign started on the galaxy screen")
	check((find(app, "MuddMarker") != null) == on, "MUDD marker in the top bar iff the flag is on")
	check(not bool(app.view["meta"].get("cheated", false)), "a new game is not marked cheated")
	await shot("mudd-01-galaxy-" + ("on" if on else "off"))
	var c0 := credits()
	var x0 := explored_systems()
	var l0 := levels()
	await key(KEY_F10)
	if on:
		check(credits() == c0 + 10000, "F10: draft credits %d -> %d (+10,000)" % [c0, credits()])
		check(bool(app.view["meta"].get("cheated", false)), "the game is marked cheated")
	else:
		check(credits() == c0 and app.screen != "galaxy" or credits() == c0, "flag off: F10 gives no credits (it opens Settings)")
	await shot("mudd-02-after-f10-" + ("on" if on else "off"))
	app.close_all_modals()
	await key(KEY_F11)
	if on:
		check(explored_systems() > x0, "F11: explored systems %d -> %d" % [x0, explored_systems()])
	await shot("mudd-03-after-f11-" + ("on" if on else "off"))
	await key(KEY_F9)
	if on:
		check(levels() > l0, "F9: technology levels %d -> %d" % [l0, levels()])
		await key(KEY_F9, true)
		check(app.screen == "saves", "Shift+F9 still opens Saves")
		app.goto("galaxy")
		await wait(4)
	else:
		check(app.screen == "saves", "flag off: F9 opens Saves as before")
		app.goto("galaxy")
	await shot("mudd-04-after-f9-" + ("on" if on else "off"))
	if on:
		await key(KEY_ENTER)
		await wait(40)
		app.close_all_modals()
		check(app.screen == "galaxy" or app.screen == "combat", "the turn ended with the cheats applied")
		check(bool(app.view["meta"].get("cheated", false)), "still marked cheated after the turn")
		await shot("mudd-05-after-turn")
		var blob := app.session.save_blob()
		check(str(blob.get("data", "")).contains("\nMUDD 1\n"), "the save text carries the MUDD section")
		check(app.save_game("mudd-proof"), "saved into the sandbox")
	print("MUDD summary: ", failures, " failure(s)")
	quit(1 if failures > 0 else 0)

extends SceneTree
## Colony focus (7 Dec 2026, Simon's rule change): new citizens are placed automatically by the colony's focus, Balanced by default.
##   default   every colony of a Quick Start is on the Balanced focus
##   untouched a colony left alone for 50 turns stays fed (never shrinks), grows, and has nobody idle while a job slot is free
##   advisor   the "idle citizens" hint never fires on that colony, in 50 turns
##   hands     a hand-made assignment is not moved: only the new citizen is placed, on top of it
##   prompt    the idle prompt fires only for Manual, or when citizens have nowhere useful to go (every job filled)
##   panel     the Workforce panel of the System screen shows Balanced as the chosen focus
##   godot --headless --path remaster/godot --audio-driver Dummy -s res://scenes/ui/tests/test_auto_assign.gd
## Exit code 0 on success, 1 on any failure. Needs the native core. Silent: the Dummy audio driver plays nothing.

var failures := 0
var checks := 0
var app: App

func _initialize() -> void:
	_run.call_deferred()

func check(cond: bool, what: String) -> void:
	checks += 1
	if cond:
		print("  ok  ", what)
	else:
		failures += 1
		printerr("  FAIL ", what)

func frames(n: int = 2) -> void:
	for k in n:
		await process_frame

func _quick() -> void:
	if app:
		app.queue_free()
		await frames()
	App.forced_backend = ""
	root.size = Vector2i(1920, 1080)
	app = load("res://scenes/ui/app.tscn").instantiate()
	root.add_child(app)
	await frames(4)
	var q := NewCampaignVM.quick(app.session, 1)
	q.seed_value = 31337
	app.start_campaign(q.quick_options())
	app.advisor_panel.advisor.skip_tutorial()
	app.close_all_modals()
	await frames(4)

func _end_turn() -> void:
	app.close_all_modals()
	app.end_turn()
	await frames(4)
	app.close_all_modals()
	await frames(2)

func _home() -> Dictionary:
	return app.view["colonies"][0]

func _idle(c: Dictionary) -> int:
	return int(c["workers"].get("unassigned", 0))

func _workers_warning(sid: int) -> Dictionary:
	for w in EndTurnVM.build(app.session)["warnings"]:
		if str(w["kind"]) == "workers" and int(w["system"]) == sid:
			return w
	return {}

func _run() -> void:
	if not Engine.has_singleton("BotfCore"):
		print("auto-assign: native core missing, SKIP")
		quit(0)
		return
	print("auto-assign (native backend)")
	await _quick()
	var sid := int(_home()["systemId"])
	# default
	var all_balanced := true
	for c in app.view["colonies"]:
		all_balanced = all_balanced and str(c["governor"]["workforce"]) == "Balanced"
	check(all_balanced, "every colony of a Quick Start is on the Balanced focus (%s)" % str(_home()["governor"]["workforce"]))
	check(str(_home()["governor"]["queue"]) == "Manual", "the build queue stays Manual: the rule change is about citizens only")
	# untouched: 50 turns with no orders
	var pop0 := int(_home()["population"])
	var pop := pop0
	var shrank := false
	var idle_turns := 0
	var unfed_turns := 0
	var idle_warn := 0
	var idle_hint := 0
	var max_idle := 0
	for t in 50:
		await _end_turn()
		var c := _home()
		var p := int(c["population"])
		shrank = shrank or p < pop
		pop = p
		var st: Dictionary = c["structures"]
		var eco: Dictionary = c["economy"]
		var wk: Dictionary = c["workers"]
		var jobs := int(st["farms"]) * 10 + (int(st["factories"]) - int(eco.get("inactiveFactories", 0))) * 10 + (int(st["laboratories"]) - int(eco.get("inactiveLabs", 0))) * 10
		var idle := _idle(c)
		max_idle = maxi(max_idle, idle)
		if idle > 0 and p < jobs:
			idle_turns += 1
		if int(eco.get("food", 0)) < p and int(wk["food"]) < mini(p, int(st["farms"]) * 10):
			unfed_turns += 1   # short of food while a farm job was still open
		if not _workers_warning(sid).is_empty():
			idle_warn += 1
		var h: Dictionary = app.advisor_panel.advisor._hint()
		if str(h.get("id", "")).begins_with("workers"):
			idle_hint += 1
	var c50 := _home()
	print("  after 50 turns: pop %d -> %d, workers %s, food %d" % [pop0, int(c50["population"]), JSON.stringify(c50["workers"]), int(c50["economy"]["food"])])
	check(not shrank, "the untouched colony never shrinks in 50 turns")
	check(unfed_turns == 0, "it is never short of food while a farm job is open (%d turns short)" % unfed_turns)
	check(int(c50["population"]) > pop0, "it grew (%d -> %d)" % [pop0, int(c50["population"])])
	check(idle_turns == 0, "nobody idles while a job slot is free (%d turns with idle citizens, worst %d)" % [idle_turns, max_idle])
	check(idle_warn == 0 and idle_hint == 0, "the idle-citizens prompt never fired in 50 turns (warning %d, advisor hint %d)" % [idle_warn, idle_hint])
	# panel
	app.select_system(sid)
	app.goto("system")
	await frames(4)
	var panel := app.current_screen().find_child("Workforce", true, false)
	check(panel != null, "the System screen has its Workforce panel")
	var gov_text := ""
	for l in app.current_screen().find_children("*", "Label", true, false):
		gov_text += (l as Label).text + "|"
	check(gov_text.contains("Balanced"), "the screen names the Balanced focus")
	# hands
	await _quick()
	sid = int(_home()["systemId"])
	var c0 := _home()
	var w0: Dictionary = c0["workers"]
	app.session.issue({"type": "AssignWorkers", "systemId": sid, "foodWorkers": int(w0["food"]), "industryWorkers": int(w0["industry"]), "researchWorkers": int(w0["research"])}, [], "")
	await frames(2)
	await _end_turn()
	var c1 := _home()
	var w1: Dictionary = c1["workers"]
	check(int(c1["population"]) >= int(c0["population"]), "(the colony did not shrink)")
	check(int(w1["food"]) >= int(w0["food"]) and int(w1["research"]) >= int(w0["research"]) and int(w1["industry"]) >= int(w0["industry"]), "the hand-assigned workers were not moved (%s -> %s)" % [JSON.stringify(w0), JSON.stringify(w1)])
	check(_idle(c1) == 0, "the new citizen was placed, not left idle")
	# prompt: Manual fires, a free-job colony under focus does not, a full colony does
	var cv: Dictionary = app.view["colonies"][0]
	var saved_gov: Variant = cv["governor"].duplicate(true)
	var saved_workers: Variant = cv["workers"].duplicate(true)
	var st2: Dictionary = cv["structures"]
	var eco2: Dictionary = cv["economy"]
	var full_farms := int(st2["farms"]) * 10
	var full_ind := (int(st2["factories"]) - int(eco2.get("inactiveFactories", 0))) * 10
	var full_res := (int(st2["laboratories"]) - int(eco2.get("inactiveLabs", 0))) * 10
	cv["governor"]["workforce"] = "Balanced"
	cv["workers"] = {"food": 5, "industry": 5, "research": 5, "unassigned": 4}
	check(_workers_warning(sid).is_empty(), "Balanced focus with free jobs and citizens waiting: no idle prompt (the core places them next turn)")
	cv["governor"]["workforce"] = "Manual"
	check(not _workers_warning(sid).is_empty(), "Manual focus with idle citizens: the prompt fires, the player runs it by hand")
	cv["governor"]["workforce"] = "Balanced"
	cv["workers"] = {"food": full_farms, "industry": full_ind, "research": full_res, "unassigned": 3}
	var nj := _workers_warning(sid)
	check(not nj.is_empty() and bool(nj.get("no_jobs", false)), "Balanced focus with every job filled and citizens idle: the prompt fires, saying every job is filled")
	cv["governor"] = saved_gov
	cv["workers"] = saved_workers
	print("%d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)

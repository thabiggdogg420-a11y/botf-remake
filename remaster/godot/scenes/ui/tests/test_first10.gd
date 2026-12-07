extends SceneTree
## First ten minutes (lane/first10, The Indie Feedback Lab playtest 6 Dec and OrgMartok 4-5 Dec). Each check failed on 0.1.612:
##   queue    a Quick Start opened with three builds the player never chose (bridge starter queue)
##   food     a small food shortfall said "its population will shrink"; the core only stops growth there
##   ready    after "Not now" on idle citizens the advisor said "every colony is busy" with the citizens still idle
##   jobs     idle citizens with every job filled were sent to Balance, which cannot place them; the hint never cleared
##   balance  Balance fed only today's population, so the next turn's growth was short of food again
##   hands    the advisor's colony buttons issued orders for the player ("everything is done for me")
##   spend    the header "Drafted spending" showed the projected balance, not the amount spent
##   buy      once Buy was ordered the projected balance was gone (only in the Buy tooltip)
##   remove   Remove on a partly built item gave no warning of the industry lost
##   godot --headless --path remaster/godot --audio-driver Dummy -s res://scenes/ui/tests/test_first10.gd
## Exit code 0 on success, 1 on any failure. Needs the native core (the bridge decides the starter queue).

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

## The first-ten checks below describe a colony staffed by hand. Since 7 Dec 2026 every colony starts on the Balanced focus, which
## places new citizens itself (test_auto_assign.gd covers that), so these sections set the focus to Manual first.
func _manual() -> void:
	for c in app.view["colonies"]:
		app.session.issue({"type": "SetColonyGovernor", "systemId": int(c["systemId"]), "governorWorkforce": "Manual", "governorQueue": "Manual"}, [], "")
	await frames(2)

func _end_turn() -> void:
	app.close_all_modals()
	app.end_turn()
	await frames(4)
	app.close_all_modals()
	await frames(2)

func _home() -> Dictionary:
	return app.view["colonies"][0]

func _warn(kind: String) -> Dictionary:
	for w in EndTurnVM.build(app.session)["warnings"]:
		if str(w["kind"]) == kind and int(w["system"]) == int(_home()["systemId"]):
			return w
	return {}

func _run() -> void:
	if not Engine.has_singleton("BotfCore"):
		print("first10: native core missing, SKIP")
		quit(0)
		return
	print("first10 (native backend)")
	await _quick()
	# queue
	check(int(_home().get("queueLength", -1)) == 0 and app.view.get("pending", []).is_empty(), "Quick Start opens with an empty queue and no orders the player did not give (queue %d)" % int(_home().get("queueLength", -1)))
	check(NewCampaignVM.new(app.session).options().get("starterQueue", true), "Custom games keep the starter queue")
	# food: leave the farms as they are and let it grow into a shortfall
	await _manual()
	var w := {}
	for t in 6:
		await _end_turn()
		w = _warn("food")
		if not w.is_empty():
			break
	check(not w.is_empty(), "the home system runs short of food within six turns with no farm built (the early crunch)")
	if not w.is_empty():
		var shrinks := int(_home()["growth"]["min"]) < 0
		check(str(w["text"]).contains("shrink") == shrinks, "the food warning says shrink only when the core shrinks the colony (min growth %d): %s" % [int(_home()["growth"]["min"]), w["text"]])
		var g: Dictionary = app.advisor_panel.advisor._hint()
		check(str(g.get("act", "")) == "show" and str(g.get("panel", "")) == ("build" if w.get("farms_full", false) else "workforce"), "food hint: build a farm when every farm job is filled, else the workforce (%s, %s)" % [g.get("panel", ""), g.get("text", "")])
		if w.get("farms_full", false):
			check(str(g.get("text", "")).contains("Build a farm"), "food hint names the cure: %s" % g.get("text", ""))
	# hands: a hint takes the player to the screen and issues nothing
	var before := (app.view.get("pending", []) as Array).size()
	var hg: Dictionary = app.advisor_panel.advisor._hint()
	app.advisor_panel.advisor.perform(hg)
	await frames(2)
	check((app.view.get("pending", []) as Array).size() == before and app.screen == "system", "a colony hint opens the System screen and gives no order itself (%s)" % hg.get("id", ""))
	app.advisor_panel.update()
	await frames(2)
	check(app.advisor_panel.find_child("AdvisorAct", true, false) == null and not app.advisor_panel.advisor.targets(app.advisor_panel.current).is_empty(), "on that screen the card has no button and rings the control to use")
	# ready: set every warning aside, then the closing line must not claim every colony is busy
	for k in 12:
		var h: Dictionary = app.advisor_panel.advisor._hint()
		if str(h["id"]).begins_with("ready"):
			break
		app.advisor_panel.advisor.dismiss(h)
	var rg: Dictionary = app.advisor_panel.advisor._hint()
	check(not str(rg.get("text", "")).contains("every colony is busy") and not str(rg.get("text", "")).contains("Every colony is busy"), "with warnings set aside the advisor does not say every colony is busy: %s" % rg.get("text", ""))
	# balance: next turn's growth is fed
	await _quick()
	await _manual()
	for t in 2:
		await _end_turn()
	var vm := SystemVM.new(app.session)
	vm.fetch(int(_home()["systemId"]))
	vm.auto_balance(false)
	await frames(2)
	vm.fetch(int(_home()["systemId"]))
	var c := _home()
	var lim := int(vm.detail["capacityLimits"]["food"])
	var need := int(c["population"]) + maxi(0, int(c["growth"]["max"]))
	var fed := int(c["economy"]["food"]) >= need or int(c["workers"]["food"]) >= lim
	var jobs := lim + int(vm.detail["capacityLimits"]["industry"]) + int(vm.detail["capacityLimits"]["research"])
	check(int(c["workers"].get("unassigned", 0)) == maxi(0, int(c["population"]) - jobs), "Balance leaves no citizen idle while a job is free (idle %d)" % int(c["workers"].get("unassigned", 0)))
	check(fed, "Balance feeds next turn's population where farm jobs allow (food %d, need %d, farm workers %d/%d)" % [int(c["economy"]["food"]), need, int(c["workers"]["food"]), lim])
	# jobs: Vega-like colony with no free jobs -> build, and quiet once a build is queued
	var saw_nojob := false
	for t in 8:
		for x in EndTurnVM.build(app.session)["warnings"]:
			if x["kind"] == "workers" and x.get("no_jobs", false):
				saw_nojob = true
				var col := app.find_by_id("colonies", int(x["system"]), "systemId")
				check(bool(x["in_hand"]) == (int(col.get("queueLength", 0)) > 0), "no-jobs warning is in hand exactly when a build is queued")
				check(str(x["text"]).contains("every job is filled"), "no-jobs warning says why: %s" % x["text"])
		if saw_nojob:
			break
		await _end_turn()
	if not saw_nojob:
		print("  (no colony ran out of jobs in eight turns on this seed; the no-jobs text was not exercised)")
	# spend
	await _quick()
	var sh := ShellVM.new(app.session)
	var credits := int(app.view["empire"]["credits"])
	var vm2 := SystemVM.new(app.session)
	vm2.fetch(int(_home()["systemId"]))
	var ch: Dictionary = vm2.choices(false).filter(func(x): return str(x.get("blocker", "")) == "")[0]
	vm2.enqueue(ch)
	vm2.fetch(int(_home()["systemId"]))
	var bought := vm2.buy()
	await frames(2)
	var draft := int(app.view["empire"].get("draftCredits", credits))
	var tip := str(sh.stats()[1]["tip"])
	check(bought and sh.drafted_spend() == credits - draft and draft < credits, "Buy drafts spending: spent %d = %d - %d" % [sh.drafted_spend(), credits, draft])
	check(tip.contains("Drafted spending ¢%s" % Fmt.fmt(credits - draft)) and tip.contains("Projected balance ¢%s" % Fmt.fmt(draft)), "the Credits tooltip labels the amount spent and the projected balance: %s" % tip)
	# buy
	app.select_system(int(_home()["systemId"]))
	app.goto("system")
	await frames(4)
	check(app.current_screen().find_child("ProjectedBalance", true, false) != null, "with Buy ordered the projected balance shows beside Ordered and Cancel")
	# remove: a fresh game, one build, one turn so it has work, then press its Remove
	await _quick()
	var vm4 := SystemVM.new(app.session)
	vm4.fetch(int(_home()["systemId"]))
	vm4.enqueue(vm4.choices(false).filter(func(x): return str(x.get("blocker", "")) == "")[0])
	await _end_turn()
	app.select_system(int(_home()["systemId"]))
	app.goto("system")
	await frames(4)
	var q: Array = []
	var vm3 := SystemVM.new(app.session)
	vm3.fetch(int(_home()["systemId"]))
	q = vm3.queue()
	var partly := q.size() > 0 and int(q[0]["work"]) > 0
	check(partly, "the head item is partly built after a turn (%s)" % (JSON.stringify(q[0]).left(80) if q.size() > 0 else "empty"))
	var rm := app.current_screen().find_child("Remove_0", true, false) as Button
	check(rm != null and rm.tooltip_text.contains("industry is lost"), "Remove's tooltip names the industry lost: %s" % (rm.tooltip_text if rm else "missing"))
	if rm and partly:
		var n0 := (app.view.get("pending", []) as Array).size()
		rm.pressed.emit()
		await frames(3)
		var dlg := app.find_child("RemoveConfirm", true, false)
		check(dlg != null and (app.view.get("pending", []) as Array).size() == n0, "Remove on a partly built item asks first and orders nothing yet")
		var body := ""
		if dlg:
			for l in dlg.find_children("*", "Label", true, false):
				body += (l as Label).text + " "
		check(body.contains("%s / %s industry" % [Lcars.fmt(int(q[0]["work"])), Lcars.fmt(int(q[0]["cost"]))]), "the warning shows invested / needed industry: %s" % body.strip_edges())
	print("%d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)

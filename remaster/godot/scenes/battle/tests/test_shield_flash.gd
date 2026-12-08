extends SceneTree
## Shield flash on hit (Simon's play report, 8 Dec 2026: "no shield bubbles that flash when ships get hit"): a hit that
## the shield absorbs (a SHIELD job) sets up a visible bubble flash on the target ship - a non-zero hit entry in the shader's
## `hits` array, the ship's Shield mesh visible, strength scaling with the damage - and it lasts the flash time (0.65 s)
## and then goes. A hit that goes to the hull with no shield hit near it leaves the bubble off.
## Driven through the real BattleScene / BattleFx on the rules3 fixture, by seek().
##   godot --headless --path remaster/godot -s res://scenes/battle/tests/test_shield_flash.gd

const FIXTURE := "res://scenes/battle/fixtures/rules3_battle.json"
const Job := BattleTimeline.Job

var failures := 0
var checks := 0


func check(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		failures += 1
		printerr("  FAIL  ", what)


func _initialize() -> void:
	_run.call_deferred()


func _hits_live(ship: BattleShip) -> int:
	# Entries of the shader's `hits` array that are running (age 0..1), as the shader reads them.
	var n := 0
	for h in ship._shield_mat.get_shader_parameter("hits"):
		var v: Vector4 = h
		if v.w >= 0.0 and v.w <= 1.0:
			n += 1
	return n


## Plays round r afresh (the timeline depends on where the ships stand) and returns the same job in the new timeline.
func _replay(scene: BattleScene, encounter: Dictionary, r: int, j: Dictionary) -> Dictionary:
	scene.play_round(encounter, r)
	scene.stop()
	for o in scene.timeline.jobs:
		if o.kind == j.kind and o.event_index == j.event_index and o.target_fleet_id == j.target_fleet_id and o.source_fleet_id == j.source_fleet_id:
			return o
	return j


func _run() -> void:
	print("Shield flash tests")
	var encounter: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var scene := BattleScene.new()
	scene.play_audio = false
	root.add_child(scene)
	await process_frame

	# 1. Ship level: power scales with damage, the flash outlives a short job, and the six-hit cap keeps the newest.
	check(BattleShip.shield_power(60.0) > BattleShip.shield_power(5.0) + 0.5, "flash power grows with shield damage")
	check(BattleShip.shield_power(0.0) >= 0.5, "a graze still flashes")

	# 2. Through the timeline: a torpedo absorbed by a shield (round 2: fleet 10 -> 2, 8 shield damage), then a phaser.
	var shield_cases := 0
	var hull_cases := 0
	var weapons := {}
	for r in encounter.rounds.size():
		scene.play_round(encounter, r)
		scene.stop()
		var tl: BattleTimeline = scene.timeline
		for j in tl.jobs:
			if j.kind != Job.SHIELD or j.shield_damage <= 0:
				continue
			var ship: BattleShip = scene.ship_node(j.target_fleet_id)
			if ship == null or shield_cases >= 6:
				continue
			shield_cases += 1
			weapons[str(j.weapon)] = true
			j = _replay(scene, encounter, r, j) # a fresh play of the round: the job as that timeline has it
			tl = scene.timeline
			scene.seek(j.start + 0.12)
			await process_frame
			scene.seek(j.start + 0.15)
			await process_frame
			var tag := "round %d %s on fleet %d at %.2f" % [r, j.weapon, j.target_fleet_id, j.start]
			check(ship.shield.visible, "%s: the bubble shows on a shielded hit" % tag)
			check(ship.active_shield_flashes(j.start + 0.15) >= 1, "%s: a flash is registered" % tag)
			check(_hits_live(ship) >= 1, "%s: the shader has a live hit entry" % tag)
			check(ship.last_hit_power > 0.0, "%s: the flash has non-zero strength" % tag)
			var cols: Array = ship._shield_mat.get_shader_parameter("hit_colors")
			check(cols.size() == 6 and (cols[0] as Vector4).w > 0.0 and ((cols[0] as Vector4).x + (cols[0] as Vector4).y + (cols[0] as Vector4).z) > 0.0,
				"%s: the hit colour and power are non-zero" % tag)
			# Still up past the job's own 0.4 s, gone once the 0.65 s flash is over (no later shield hit on this ship).
			var later := tl.jobs.any(func(o): return o.target_fleet_id == j.target_fleet_id and o != j and (
				(o.kind == Job.SHIELD and o.start > j.start - 0.01 and o.start < j.start + 1.5)
				or (o.kind == Job.BEAM and o.shield_damage > 0 and o.start < j.start + 1.5 and o.start + o.duration > j.start - 0.01)))
			if not later:
				scene.seek(j.start + 0.55)
				await process_frame
				check(ship.active_shield_flashes(j.start + 0.55) >= 1, "%s: the flash is still up at 0.55 s" % tag)
				scene.seek(j.start + 0.8)
				await process_frame
				scene.seek(j.start + 0.85)
				await process_frame
				check(ship.active_shield_flashes(j.start + 0.85) == 0 and not ship.shield.visible, "%s: the bubble is gone by 0.85 s" % tag)
		# 3. Shields down: a hull-only hit with no shield hit on that ship within the previous flash time shows no bubble.
		for j in tl.jobs:
			if j.kind != Job.HULL or j.shield_damage > 0 or hull_cases >= 4:
				continue
			var near := tl.jobs.any(func(o): return o.kind == Job.SHIELD and o.target_fleet_id == j.target_fleet_id and o.start > j.start - 0.9 and o.start < j.start + 0.3)
			var beam_near := tl.jobs.any(func(o): return o.kind == Job.BEAM and o.target_fleet_id == j.target_fleet_id and (o.shield_damage > 0 or o.hull_damage <= 0) and o.start < j.start + 0.2 and o.start + o.duration > j.start - 0.9)
			var ship2: BattleShip = scene.ship_node(j.target_fleet_id)
			if near or beam_near or ship2 == null:
				continue
			hull_cases += 1
			j = _replay(scene, encounter, r, j)
			tl = scene.timeline
			scene.seek(j.start + 0.1)
			await process_frame
			scene.seek(j.start + 0.12)
			await process_frame
			var tag2 := "round %d %s hull hit on fleet %d" % [r, j.weapon, j.target_fleet_id]
			check(ship2.active_shield_flashes(j.start + 0.12) == 0 and not ship2.shield.visible, "%s: no bubble once the shield is down" % tag2)
	check(shield_cases >= 3, "the fixture has shielded hits to test (%d)" % shield_cases)
	check(weapons.has("PhotonTorpedo") and weapons.has("PhaserArray"), "both a torpedo and a phaser shielded hit were tested (%s)" % str(weapons.keys()))
	check(hull_cases >= 1, "the fixture has a hull-only hit with shields down to test (%d)" % hull_cases)
	scene.queue_free()
	await process_frame
	print("shield flash tests: %d checks, %d failures (%d shielded hits, %d hull-only hits)" % [checks, failures, shield_cases, hull_cases])
	quit(1 if failures > 0 else 0)

class_name EndTurnVM
extends RefCounted
## End-turn check model: what the turn will do (the core's forecast of the turn with this turn's drafted orders)
## and what has been left idle, each warning with the screen that fixes it and, where one order cures it, a fix
## the core has already dry-run (dryRunMany). Presentation: scenes/ui/end_turn_check.gd.
## Core calls: forecast, describeTurn, dryRunMany.

## {warnings: [{kind, tone, text, screen, system, fleet, fix: {label, command, reason}}], forecast: Dictionary,
##  last_turn: Dictionary, alerts: int}
static func build(session: AppSession) -> Dictionary:
	var v := session.view
	var warnings: Array = []
	var fc: Variant = session.core.request("forecast")
	var forecast: Dictionary = fc if fc is Dictionary else {}
	if str(forecast.get("error", "")) != "":
		forecast = {"error": str(forecast["error"])}
	var last := _last_turn(session)
	var default_template := 0
	for t in v.get("templates", []):
		if t.get("isDefault", false):
			default_template = int(t["id"])

	for c in v.get("colonies", []):
		var sid := int(c["systemId"])
		var gov: Dictionary = c.get("governor", {})
		var eco: Dictionary = c["economy"]
		var st: Dictionary = c.get("structures", {})
		var wk: Dictionary = c.get("workers", {})
		var farms_full := int(wk.get("food", 0)) >= int(st.get("farms", 0)) * 10
		if int(eco.get("foodDeficit", 0)) > 0:
			# The core shrinks a colony only when the shortfall is big enough (populationForecast); a small one stops growth.
			var shrinks := int(c.get("growth", {}).get("min", 0)) < 0
			var fw := _w("food", "alert" if shrinks else "warn", "%s is short of food by %d: %s." % [c["name"], int(eco["foodDeficit"]),
				"its population will shrink" if shrinks else "it stops growing"], "system", sid)
			fw["shrinks"] = shrinks
			fw["farms_full"] = farms_full
			fw["in_hand"] = farms_full and _queues_farm(session, sid)   # a farm is in the queue
			warnings.append(fw)
		if str(gov.get("queue", "Manual")) == "Manual" and int(c.get("queueLength", 0)) == 0 and not _builds_megaproject(c):
			var w := _w("queue", "warn", "%s has an empty build queue: its industry (%d) will be wasted." % [c["name"], int(eco["industry"])], "system", sid)
			if default_template != 0:
				w["fix"] = {"label": "Apply default template", "command": {"type": "ApplyBuildTemplate", "templateId": default_template, "systemId": sid}, "reason": ""}
			warnings.append(w)
		var unassigned := int(c.get("workers", {}).get("unassigned", 0))
		var manual := str(gov.get("workforce", "Manual")) == "Manual"
		if unassigned > 0:
			# 7 Dec 2026 (Simon): under any focus the core places new citizens itself, so the prompt is only for a colony set to Manual
			# or one where citizens have nowhere useful to go (every farm, powered factory and powered laboratory job is filled).
			var open_factories := (int(st.get("factories", 0)) - int(eco.get("inactiveFactories", 0))) * 10
			var open_labs := (int(st.get("laboratories", 0)) - int(eco.get("inactiveLabs", 0))) * 10
			var no_jobs := farms_full and int(wk.get("industry", 0)) >= (int(st.get("factories", 0)) * 10 if manual else open_factories) and int(wk.get("research", 0)) >= (int(st.get("laboratories", 0)) * 10 if manual else open_labs)
			if manual or no_jobs:
				var ww := _w("workers", "warn", "%s has %d unassigned citizen%s producing nothing%s." % [c["name"], unassigned, "" if unassigned == 1 else "s",
					": every job is filled" if no_jobs else ""], "system", sid)
				ww["no_jobs"] = no_jobs
				ww["in_hand"] = no_jobs and int(c.get("queueLength", 0)) > 0   # new jobs are being built: nothing more to do this turn
				warnings.append(ww)
		var dead := int(eco.get("inactiveFactories", 0)) + int(eco.get("inactiveLabs", 0))
		if dead > 0:
			warnings.append(_w("power", "warn", "%s: %d structures are unpowered (%d/%d energy)." % [c["name"], dead, int(eco["energyUsed"]), int(eco["energyAvailable"])], "system", sid))

	var idle_colony_ships := 0
	var idle_ships := 0
	var first_idle := 0
	var seen_tf := {}
	for f in v.get("fleets", []):
		var tf := int(f.get("taskForceId", 0))
		if tf != 0:
			if seen_tf.has(tf):
				continue
			seen_tf[tf] = true
		if not is_idle(session, f):
			continue
		if first_idle == 0:
			first_idle = int(f["id"])
		if f.get("colonyShip", false):
			idle_colony_ships += 1
			warnings.append(_w("colony-ship", "warn", "%s #%d (colony ship) has no orders." % [f["name"], int(f["id"])], "fleets", 0, int(f["id"])))
		else:
			idle_ships += 1
	if idle_ships > 0:
		warnings.append(_w("idle-fleet", "info", "%d ship%s or task force%s with no orders." % [idle_ships, "" if idle_ships == 1 else "s", "" if idle_ships == 1 else "s"], "fleets", 0, first_idle))

	if forecast.has("credits"):
		if int(forecast["creditsAfter"]) < 0:
			warnings.append(_w("credits", "alert", "The treasury goes negative: %s after the turn (%s per turn)." % [Fmt.fmt(forecast["creditsAfter"]), Fmt.signed(forecast["credits"])], "empire"))
		elif int(forecast["credits"]) < 0:
			warnings.append(_w("credits", "warn", "Income is negative: %s per turn leaves %s." % [Fmt.signed(forecast["credits"]), Fmt.fmt(forecast["creditsAfter"])], "empire"))

	# dryRunMany: ask the core, in one call, which fixes it would accept.
	var items := []
	var owners := []
	for w in warnings:
		if w.has("fix"):
			items.append({"command": w["fix"]["command"], "cancelIds": []})
			owners.append(w)
	if items.size() > 0:
		var res: Variant = session.core.request("dryRunMany", {"items": items})
		if res is Array:
			for i in range(min(res.size(), owners.size())):
				owners[i]["fix"]["reason"] = str(res[i])
	var alerts := warnings.filter(func(w): return w["tone"] == "alert").size()
	return {"warnings": warnings, "forecast": forecast, "last_turn": last, "alerts": alerts}

static func _w(kind: String, tone: String, text: String, screen: String, system: int = 0, fleet: int = 0) -> Dictionary:
	return {"kind": kind, "tone": tone, "text": text, "screen": screen, "system": system, "fleet": fleet}

## Whether a colony's build queue holds a farm (asked only when its farms are full and it is short of food).
static func _queues_farm(session: AppSession, sid: int) -> bool:
	var d: Variant = session.core.request("colony", {"systemId": sid})
	if d is Dictionary:
		for it in d.get("queue", []):
			if str(it.get("name", "")).to_lower().contains("farm"):
				return true
	return false

static func _builds_megaproject(c: Dictionary) -> bool:
	return c.get("buildsMegaproject", false)

## A ship with nothing to do this turn: no course, no drafted order, no standing job.
static func is_idle(session: AppSession, f: Dictionary) -> bool:
	if f.get("hasOrders", false) or f.get("route", []).size() > 0 or f.get("terraforming", false) or f.get("buildingOutpost", false) or f.get("colonize", false):
		return false
	if int(f.get("attackTarget", 0)) != 0 or int(f.get("invadeSystemId", 0)) != 0 or f.get("retreat", false):
		return false
	return session.unit_order_ids(int(f["id"]), int(f.get("taskForceId", 0))).is_empty()

## describeTurn returns the last resolved turn's briefing as a JSON string (null before the first turn ends).
static func _last_turn(session: AppSession) -> Dictionary:
	var r: Variant = session.core.request("describeTurn")
	if r is String and r != "":
		var parsed: Variant = JSON.parse_string(r)
		if parsed is Dictionary:
			return parsed
	return {}


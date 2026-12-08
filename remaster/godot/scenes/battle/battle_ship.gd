class_name BattleShip
extends Node3D
## One ship in the battle scene: a model (imported by asset key, else a procedural faction hull), its shield bubble,
## hardpoints and scorch decals. The local frame is x forward, y up, z starboard; the ship is `length` units long.
##
## True scale (BotfAssetCatalog.h displayLengthForLength): a hull is drawn at its class's canon length, 350 m = 120
## Unreal units with a 60 m floor (runabouts and fighters stay visible) and a 1000-unit cap, on Unreal's 170-unit cell,
## mapped to this scene's BattleScene.CELL. A 642 m Galaxy spans 1.3 cells.

const UE_UNITS_PER_METER := 120.0 / 350.0
const UE_CELL_UNITS := 170.0       ## ABotfCombatScene::CellUnits.
const MIN_DISPLAY_METERS := 60.0
const MAX_DISPLAY_UE_UNITS := 1000.0
const UNKNOWN_DISPLAY_METERS := 470.0 ## Unknown class: Unreal's interim 80-unit bounding radius (about a 470 m cruiser).
const STATION_CELLS := 2.0         ## Stations: Unreal's 170-unit-radius disc footprint.

const HULL_SHADER := preload("res://scenes/battle/shaders/hull.gdshader")
const SHIELD_SHADER := preload("res://scenes/battle/shaders/shield.gdshader")
const CLOAK_SHADER := preload("res://scenes/battle/shaders/cloak.gdshader")
const BLINK_SHADER := preload("res://scenes/battle/shaders/blink.gdshader")

var fleet_id := 0
var owner_id := 0
var ship_name := ""
var length := 4.0
var length_meters := 0.0   ## Canon length of the shown class (0 = unknown): flight style, wings and true scale.
var is_station := false
var spacing := Vector3.ZERO  ## Eased presentation offset that keeps true-scale hulls apart (world units).
var model: Node3D          ## Holds the hull (scaled to `length`); tumbles and stretches for explosions / warp-outs.
var shield: MeshInstance3D
var half_extents := Vector3(0.5, 0.15, 0.3) ## In ship units (after scaling to `length`).
var sockets: Array[Node3D] = []            ## WPN_* nodes of an imported model (a hero glb names them SOCKET_WPN_*).
var engine_sockets: Array[Node3D] = []     ## ENG_* nodes of an imported model.
var imported := false
var hero_key := ""                         ## The godot-hero-manifest.json key this ship's model came from.
var canon_length_m := 0.0                  ## The hero model's canon length in metres (0 for other models).
var model_scale := 1.0                     ## World units per model unit (metres for a hero glb).

var _meshes: Array[GeometryInstance3D] = []
var _shield_mat: ShaderMaterial
var _cloak_mat: ShaderMaterial
var _hits: Array = []      ## [{dir: Vector3, start: float, duration: float, color: Color}]
var _decals: Array[Node3D] = []  ## Scorch decals (Forward+) or scorch quads (Compatibility), oldest first.
var _socket_pick := {}   ## (family, mount, emitter) key -> index into sockets (-1 = none): see hardpoint()
var _center: Node3D

static var _scorch_tex: Texture2D
static var _ember_tex: Texture2D
static var _materials := {}


# ------------------------------------------------------------------------------------------------------------------
# Construction
# ------------------------------------------------------------------------------------------------------------------

## ship: a tactical ship Dictionary (botf_call "tactical" ships[] entry). assets: optional BattleAssets.
func setup(ship: Dictionary, assets: BattleAssets = null) -> void:
	fleet_id = int(ship.get("id", 0))
	owner_id = int(ship.get("owner", 0))
	ship_name = str(ship.get("name", ""))
	max_facings = ship.get("wego", {}).get("maxFacings", [])
	is_station = BattleShip.is_station_ship(ship)
	length_meters = BattleShip.length_meters_for(ship, assets)
	if not is_station and assets != null:
		# A hero model's own canon length wins: the hull is drawn at the size its glb was built for.
		var hero_m := assets.hero_length(BattleShip.asset_keys_for(ship))
		if hero_m > 0.0:
			length_meters = hero_m
	if float(ship.get("displayLength", 0.0)) > 0.0:
		length = float(ship.displayLength) # explicit override (the title fleet, tests)
	else:
		length = STATION_CELLS * BattleScene.CELL if is_station else BattleShip.display_length(length_meters)
	name = "Ship_%d" % fleet_id
	model = Node3D.new()
	model.name = "Model"
	add_child(model)
	var hull: Node3D = null
	if assets != null:
		hull = assets.instantiate_ship(BattleShip.asset_keys_for(ship))
	if hull != null:
		imported = true
		if hull.has_meta("botf_hero"):
			_fit_hero(hull)
		else:
			_fit_imported(hull)
	else:
		hull = ShipFactory.build(owner_id, is_station, ship)
		hull.scale = Vector3.ONE * length
	_center = Node3D.new()
	_center.name = "Center"
	model.add_child(_center)
	_center.add_child(hull)
	_collect(hull)
	_measure()
	if hull.has_meta("botf_hero"):
		_show_look(hull)
	elif is_station and not imported:
		_show_look_station(hull)
	is_flagship = bool(ship.get("flagship", false))
	if is_flagship:
		_add_flagship_marking()
	_build_shield()
	_cloak_mat = ShaderMaterial.new()
	_cloak_mat.shader = CLOAK_SHADER


static func is_station_ship(ship: Dictionary) -> bool:
	return int(ship.get("id", 0)) >= 2000000 or int(ship.get("referenceShipId", 0)) < 0 or bool(ship.get("station", false))


## Hull length in world units at true scale (stations: their footprint), from the catalogue only.
## A ship Dictionary may set "displayLength" (world units) to override it (the title fleet does).
static func length_for(ship: Dictionary) -> float:
	if float(ship.get("displayLength", 0.0)) > 0.0:
		return float(ship.displayLength)
	if BattleShip.is_station_ship(ship):
		return STATION_CELLS * BattleScene.CELL
	return BattleShip.display_length(ShipFactory.canon_length_meters(ship))


## Displayed length in Unreal scene units (BotfAssetCatalog.h displayLengthForLength): canon metres at 120 units per
## 350 m, never below a 60 m ship, never above 1000 units.
static func display_length_ue(meters: float) -> float:
	return clampf(meters, MIN_DISPLAY_METERS, MAX_DISPLAY_UE_UNITS / UE_UNITS_PER_METER) * UE_UNITS_PER_METER


## Displayed length in this scene's world units (0 or less = unknown class).
static func display_length(meters: float) -> float:
	var m := meters if meters > 0.0 else UNKNOWN_DISPLAY_METERS
	return BattleShip.display_length_ue(m) / UE_CELL_UNITS * BattleScene.CELL


## Canon length in metres of the class shown for `ship`, as the Unreal client gets lengthMeters (the catalogue's
## targetLengthMeters for the class): the local asset manifest's value for the class key when one is loaded and
## carries it, else the catalogue (ShipFactory.canon_length_meters). 0 = unknown.
static func length_meters_for(ship: Dictionary, assets: BattleAssets = null) -> float:
	if BattleShip.is_station_ship(ship):
		return 0.0
	if assets != null and assets.has_manifest():
		for key in BattleShip.asset_keys_for(ship):
			var rec = assets.assets.get(key)
			if rec is Dictionary and rec.get("targetLengthMeters") != null and float(rec.targetLengthMeters) > 0.0:
				return float(rec.targetLengthMeters)
	return ShipFactory.canon_length_meters(ship)


## Asset keys to try: the core's assetKey when present, then ship.<fac>.<class slug>, then the faction study.
static func asset_keys_for(ship: Dictionary) -> PackedStringArray:
	var keys := PackedStringArray()
	var fac := BattleTimeline.faction_prefix(int(ship.get("owner", 0)))
	if str(ship.get("assetKey", "")) != "":
		keys.append(str(ship.assetKey))
	# Hull-look lane (25 Nov 2026): a station in a real battle is named "Starbase 1" / "Outpost 3" (slug starbase_1), which matched
	# no hero model, so every battle starbase was drawn as the procedural spindle (its aliased window grid: Simon's "starbases in the
	# battles ... little white specs"), on the PC too. The station's type picks the faction's own station model.
	if fac != "" and BattleShip.is_station_ship(ship):
		var kind := str(ship.get("stationType", "")).to_lower()
		if kind == "":
			kind = str(ship.get("name", "")).strip_edges().to_lower().split(" ")[0]
		if kind in ["starbase", "outpost"]:
			keys.append("ship.%s.%s" % [fac, kind])
	var klass := str(ship.get("name", "")).split(" — ")[0].split(" - ")[0].strip_edges()
	if fac != "" and klass != "":
		keys.append("ship.%s.%s" % [fac, _slug(klass)])
	if fac != "":
		keys.append("study." + fac)
	return keys


## Asset-key slug (assets/check_asset_keys.py slug): lower-case, apostrophes dropped, other separators one '_'.
static func _slug(s: String) -> String:
	var out := ""
	var sep := false
	for c in s.to_lower():
		if c == "'":
			continue
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9"):
			if sep and out != "":
				out += "_"
			out += c
			sep = false
		else:
			sep = true
	return out if out != "" else "unknown"


func _fit_imported(hull: Node3D) -> void:
	# Normalise: longest horizontal axis forward (+x), centred, scaled to `length`.
	var box := _aabb_of(hull, Transform3D.IDENTITY)
	var rot := Basis.IDENTITY
	if box.size.z > box.size.x:
		rot = Basis(Vector3.UP, PI * 0.5)
	var longest := maxf(box.size.x, box.size.z)
	var s := length / maxf(longest, 1e-3)
	hull.transform = Transform3D(rot.scaled(Vector3.ONE * s), -(rot * box.get_center()) * s)
	_collect_sockets(hull)


## A hero glb (BattleAssets.instantiate_hero): already nose +X, up +Y, in metres, so it is scaled by its canon length
## (lengthMeters -> `length` world units) rather than by its bounds, and its WPN_* sockets scale with it.
func _fit_hero(hull: Node3D) -> void:
	var hero: Dictionary = hull.get_meta("botf_hero")
	hero_key = str(hull.get_meta("botf_hero_key", ""))
	var box := _aabb_of(hull, Transform3D.IDENTITY)
	canon_length_m = float(hero.get("lengthMeters", 0.0))
	if canon_length_m <= 0.0:
		canon_length_m = maxf(box.size.x, 1e-3)
	model_scale = length / canon_length_m
	hull.transform = Transform3D(Basis.from_scale(Vector3.ONE * model_scale), -box.get_center() * model_scale)
	HeroLook.apply(hull, hero, str(hull.get_meta("botf_hero_root", "")))
	HeroLook.apply_lods(hull, hero, length)
	_collect_sockets(hull)


func _collect_sockets(hull: Node3D) -> void:
	for n in hull.find_children("*", "Node3D", true, false):
		var socket := BattleShip.socket_name(str(n.name))
		if socket.begins_with("WPN_"):
			sockets.append(n)
		elif socket.begins_with("ENG_"):
			engine_sockets.append(n)


## A socket node's name without the exporter's prefix: "SOCKET_WPN_Beam_01" (Blender / Unreal convention) and
## "WPN_Beam_01" both give "WPN_BEAM_01".
static func socket_name(node_name: String) -> String:
	var n := node_name.to_upper()
	if n.begins_with("SOCKET_"):
		n = n.substr(7)
	return n


func _collect(root: Node) -> void:
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		_meshes.append(n)
	if root is GeometryInstance3D:
		_meshes.append(root)


static func _aabb_of(root: Node3D, xf: Transform3D) -> AABB:
	var box := AABB()
	var first := true
	var stack := [[root, xf * root.transform]]
	while not stack.is_empty():
		var item = stack.pop_back()
		var node: Node = item[0]
		var t: Transform3D = item[1]
		if node is MeshInstance3D and node.mesh != null:
			var b: AABB = t * node.mesh.get_aabb()
			box = b if first else box.merge(b)
			first = false
		for c in node.get_children():
			if c is Node3D:
				stack.append([c, t * c.transform])
	return box


## M4 flight stage 3 (Simon, 14 Nov; show footage): hulls read too white and flat beside the show's. Hero hulls are
## drawn at HULL_TONE of their albedo, so the key light models them and the shadow side goes dark, with their window
## and running-light emission at WINDOW_GAIN so the lit windows show against the darker hull; and each carries the
## navigation lights the show's ships do (red to port, green to starboard, a white strobe aft), sized to read on screen.
const HULL_TONE := 0.42
const WINDOW_GAIN := 2.4

## E8 (22 Nov 2026): the procedural starbase drew in the stock hull shader at full albedo, a pale, flat slab beside the hero hulls
## round it. Its hull materials (shared between stations through ShipFactory's cache, so copied here) take the hero hulls' tone,
## darker so the key light models them, with the window emission raised by the same gain.
func _show_look_station(hull: Node) -> void:
	var done := {}
	for mi in hull.find_children("*", "MeshInstance3D", true, false):
		var m3 := mi as MeshInstance3D
		var mat := m3.material_override as ShaderMaterial
		if mat == null or mat.shader != ShipFactory.HULL_SHADER:
			continue
		if not done.has(mat):
			var c := mat.duplicate() as ShaderMaterial
			var base = c.get_shader_parameter("base_color")
			var acc = c.get_shader_parameter("accent_color")
			c.set_shader_parameter("base_color", (base if base is Color else Color(0.62, 0.64, 0.68)) * HULL_TONE)
			c.set_shader_parameter("accent_color", (acc if acc is Color else Color(0.48, 0.5, 0.56)) * HULL_TONE)
			var we = c.get_shader_parameter("window_energy")
			c.set_shader_parameter("window_energy", (float(we) if we != null else 4.0) * WINDOW_GAIN)
			done[mat] = c
		m3.material_override = done[mat]


func _show_look(hull: Node) -> void:
	var done := {}
	for mi in hull.find_children("*", "MeshInstance3D", true, false):
		var m3 := mi as MeshInstance3D
		if m3.mesh == null:
			continue
		for i in m3.mesh.get_surface_count():
			var mat := m3.get_surface_override_material(i) as ShaderMaterial
			if mat == null or done.has(mat):
				continue
			done[mat] = true
			if mat.shader == HeroLook.HULL_SHADER:
				var tint = mat.get_shader_parameter("tint")
				var tv: Vector3 = tint if tint is Vector3 else Vector3.ONE
				mat.set_shader_parameter("tint", tv * HULL_TONE)
				var es = mat.get_shader_parameter("emissive_strength")
				mat.set_shader_parameter("emissive_strength", (float(es) if es != null else 1.5) * WINDOW_GAIN)
			elif mat.shader == HeroLook.PLATED_SHADER:
				var g = mat.get_shader_parameter("color_gain")
				mat.set_shader_parameter("color_gain", (float(g) if g != null else 1.0) * HULL_TONE)
	var he := half_extents
	# Hull-look lane (25 Nov 2026, Simon: "little white specs all over them"): the lights sat at the corners of the bounding
	# box, which on a saucer, a nacelle pair or a bird-of-prey is open space, so a red, a green and a blinding white ball
	# hung beside the hull (title frames before/pc-dev). Each now sits on the hull's own surface nearest its corner, and is
	# a light's size (a few pixels), not an orb.
	var r := clampf(length * 0.0045, 0.03, 0.16)
	var mesh := SphereMesh.new()
	mesh.radius = 1.0
	mesh.height = 2.0
	mesh.radial_segments = 8
	mesh.rings = 4
	var pts := _hull_points()
	var spots := [[_snap_to_hull(pts, Vector3(-he.x * 0.15, he.y * 0.1, -he.z * 0.96)), Color(1.0, 0.12, 0.08), 0.5, 0.0],
		[_snap_to_hull(pts, Vector3(-he.x * 0.15, he.y * 0.1, he.z * 0.96)), Color(0.1, 1.0, 0.25), 0.5, 0.0],
		[_snap_to_hull(pts, Vector3(-he.x * 0.92, he.y * 0.55, 0.0)), Color(1.0, 1.0, 1.0), BattleTimeline.unit_hash(fleet_id, 91), 0.7]]
	for sp in spots:
		var light := MeshInstance3D.new()
		light.name = "NavLight"
		light.mesh = mesh
		var bm := ShaderMaterial.new()
		bm.shader = BLINK_SHADER
		light.material_override = bm
		light.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		light.scale = Vector3.ONE * r
		light.position = sp[0]
		light.set_instance_shader_parameter("light_color", sp[1])
		light.set_instance_shader_parameter("blink_phase", sp[2])
		light.set_instance_shader_parameter("blink_rate", sp[3])
		model.add_child(light)
		_meshes.append(light) # cloak, damage and visibility treat it as part of the hull


## Vertices of the drawn hull in `model` space (nav lights, flagship marks and shields excluded), thinned to about 6000 so
## the nearest-point search is cheap whatever the hull's triangle count.
func _hull_points() -> PackedVector3Array:
	var out := PackedVector3Array()
	var stack := [[model, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var item = stack.pop_back()
		var node: Node = item[0]
		var t: Transform3D = item[1]
		if node is MeshInstance3D and node.mesh != null and node.visible and not str(node.name).begins_with("NavLight") 				and not str(node.name).begins_with("Flagship") and not "hield" in str(node.name):
			var f: PackedVector3Array = (node.mesh as Mesh).get_faces()
			var step := maxi(1, f.size() / 6000)
			for i in range(0, f.size(), step):
				out.append(t * f[i])
		for c in node.get_children():
			if c is Node3D:
				stack.append([c, t * (c as Node3D).transform])
	return out


## The hull point nearest `target` (or `target` itself when the hull has no vertices).
static func _snap_to_hull(pts: PackedVector3Array, target: Vector3) -> Vector3:
	var best := target
	var bd := INF
	for v in pts:
		var d := v.distance_squared_to(target)
		if d < bd:
			bd = d
			best = v
	return best


## F4 (20 Nov 2026): a commissioned flagship reads apart in battle: a thin gold command ring around the hull and a
## steady gold beacon above it (presentation only; the flagship's bonuses are already in its numbers).
const FLAGSHIP_GOLD := Color(1.0, 0.78, 0.25)
var is_flagship := false

func _add_flagship_marking() -> void:
	var he := half_extents
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.albedo_color = Color(FLAGSHIP_GOLD, 0.55)
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var ring := MeshInstance3D.new()
	ring.name = "FlagshipRing"
	var tm := TorusMesh.new()
	var r := maxf(he.x, he.z) * 1.12
	tm.inner_radius = r
	tm.outer_radius = r + maxf(length * 0.012, 0.05)
	tm.rings = 64
	tm.ring_segments = 6
	ring.mesh = tm
	ring.material_override = mat
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.position = _center.position + Vector3(0, -he.y * 0.2, 0)
	model.add_child(ring)
	_meshes.append(ring)
	var beacon := MeshInstance3D.new()
	beacon.name = "FlagshipBeacon"
	var sm := SphereMesh.new()
	sm.radius = 1.0
	sm.height = 2.0
	sm.radial_segments = 8
	sm.rings = 4
	beacon.mesh = sm
	var bm := StandardMaterial3D.new()
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.albedo_color = FLAGSHIP_GOLD
	beacon.material_override = bm
	beacon.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var bs := clampf(length * 0.016, 0.16, 0.6)
	beacon.scale = Vector3.ONE * bs
	# F4 round 3: the beacon sits on the hull's own top at its middle, not at the bounding box's top: a tall fin or
	# sail (Bird-of-Prey wings up, the lightship's sails, D'deridex neck) put the old one far above the hull.
	beacon.position = Vector3(0, top_near_centre(model, maxf(he.x, he.z) * 0.3, he.y) + bs * 1.4, 0)
	model.add_child(beacon)
	_meshes.append(beacon)


## Height (model space) of the hull's top where the vertical line through the model's origin meets it: the highest
## triangle (every mesh under `root`; nav lights, flagship marks and shields excluded) whose footprint covers the origin,
## sampled at the origin and at four points `radius` out, so a slot or hole right at the middle does not miss the hull.
## `fallback` when no triangle lies over any of those points.
static func top_near_centre(root: Node3D, radius: float, fallback: float) -> float:
	var probes := [Vector2.ZERO, Vector2(radius, 0), Vector2(-radius, 0), Vector2(0, radius), Vector2(0, -radius)]
	var best := -INF
	var stack := [[root, Transform3D.IDENTITY]]
	while not stack.is_empty():
		var item = stack.pop_back()
		var node: Node = item[0]
		var t: Transform3D = item[1]
		if node is MeshInstance3D and node.mesh != null and not str(node.name).begins_with("NavLight") 				and not str(node.name).begins_with("Flagship") and not "hield" in str(node.name):
			var f: PackedVector3Array = (node.mesh as Mesh).get_faces()
			for i in range(0, f.size() - 2, 3):
				var a := t * f[i]
				var b := t * f[i + 1]
				var c := t * f[i + 2]
				for p: Vector2 in probes:
					var y := _tri_height(a, b, c, p)
					if y > best:
						best = y
		for ch in node.get_children():
			if ch is Node3D:
				stack.append([ch, t * (ch as Node3D).transform])
	return best if best > -INF else fallback


## Height of triangle abc above the point p (x, z), or -INF when p lies outside its footprint.
static func _tri_height(a: Vector3, b: Vector3, c: Vector3, p: Vector2) -> float:
	var d := (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
	if absf(d) < 1e-9:
		return -INF
	var u := ((b.z - c.z) * (p.x - c.x) + (c.x - b.x) * (p.y - c.z)) / d
	var v := ((c.z - a.z) * (p.x - c.x) + (a.x - c.x) * (p.y - c.z)) / d
	var w := 1.0 - u - v
	if u < -1e-6 or v < -1e-6 or w < -1e-6:
		return -INF
	return u * a.y + v * b.y + w * c.y


func _measure() -> void:
	var box := _aabb_of(model, Transform3D.IDENTITY)
	half_extents = Vector3(maxf(box.size.x, 0.5), maxf(box.size.y, 0.2), maxf(box.size.z, 0.3)) * 0.5
	# Keep the model centred on the pose.
	_center.position = -box.get_center()


func _build_shield() -> void:
	shield = MeshInstance3D.new()
	shield.name = "Shield"
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	sphere.radial_segments = 48
	sphere.rings = 24
	shield.mesh = sphere
	shield.scale = half_extents * Vector3(1.3, 1.9, 1.45) + Vector3.ONE * 0.25
	_shield_mat = ShaderMaterial.new()
	_shield_mat.shader = SHIELD_SHADER
	shield.material_override = _shield_mat
	shield.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shield.visible = false
	add_child(shield)
	_clear_hits()


func _clear_hits() -> void:
	var off := []
	var cols := []
	for i in 6:
		off.append(Vector4(1, 0, 0, -1))
		cols.append(Vector4(0, 0, 0, 0))
	_shield_mat.set_shader_parameter("hits", off)
	_shield_mat.set_shader_parameter("hit_colors", cols)


# ------------------------------------------------------------------------------------------------------------------
# Queries
# ------------------------------------------------------------------------------------------------------------------

## World position of the emitter for (family, mount, emitter): a WPN_* socket when the model has one, else a
## bounds-based hardpoint (BattleTimeline.fallback_hardpoint).
func hardpoint(family: int, mount_index: int, emitter_index: int) -> Vector3:
	if not sockets.is_empty():
		# The pick depends only on the key (sockets never change after setup): cached, since beams and torpedoes ask for
		# their hardpoint every frame.
		var key := (family * 1000 + maxi(0, mount_index)) * 1000 + maxi(0, emitter_index)
		var pick: int = _socket_pick.get(key, -2)
		if pick == -2:
			var names: Array[String] = []
			for s in sockets:
				names.append(BattleShip.socket_name(str(s.name)))
			pick = BattleShip.pick_socket(names, family, mount_index, emitter_index)
			_socket_pick[key] = pick
		if pick >= 0:
			return sockets[pick].global_position
	var hp := BattleTimeline.fallback_hardpoint(family, mount_index, emitter_index)
	var local := Vector3(hp.x * half_extents.x, hp.z * half_extents.y * 2.0, hp.y * half_extents.z)
	return global_transform * local


## Index of the WPN_* socket for a mount (BotfCombatTimeline.h pickWeaponSocket), -1 when none fits.
static func pick_socket(names: Array[String], family: int, mount_index: int, emitter_index: int) -> int:
	var preferred := []
	var other := []
	var want := "WPN_PULSE" if family == 1 else "WPN_BEAM"
	for i in names.size():
		var n := names[i].to_upper()
		if not n.begins_with("WPN_"):
			continue
		var torp := n.find("TORP") >= 0
		if family == 2:
			if torp:
				preferred.append(i)
			continue
		if torp:
			continue
		(preferred if n.begins_with(want) else other).append(i)
	var pool: Array = preferred if not preferred.is_empty() else other
	if pool.is_empty():
		return -1
	pool.sort_custom(func(a, b): return names[a].to_upper() < names[b].to_upper())
	return pool[(maxi(0, mount_index) + maxi(0, emitter_index)) % pool.size()]


## Point on the shield shell facing `from` (world), for beam ends and impact effects.
func shield_point(from: Vector3) -> Vector3:
	var local_dir := (global_transform.affine_inverse() * from).normalized()
	return global_transform * (local_dir * shield.scale * 0.98)


## Point on the hull facing `from` (world), jittered by `seed`.
func hull_point(from: Vector3, seed := 0) -> Vector3:
	var local_dir := (global_transform.affine_inverse() * from).normalized()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	local_dir += Vector3(rng.randf_range(-0.3, 0.3), rng.randf_range(-0.2, 0.2), rng.randf_range(-0.3, 0.3))
	local_dir = local_dir.normalized()
	return global_transform * (local_dir * half_extents * 0.75)


func radius() -> float:
	return maxf(half_extents.x, half_extents.z) * 1.3


# ------------------------------------------------------------------------------------------------------------------
# Per-frame state
# ------------------------------------------------------------------------------------------------------------------

## visibility 1 = solid, 0 = gone; shimmer 0..1 = cloak ripple strength.
func set_visibility(visibility: float, shimmer: float) -> void:
	visible = visibility > 0.001 or shimmer > 0.01
	var fade := clampf(1.0 - visibility, 0.0, 1.0)
	for m in _meshes:
		m.transparency = fade
		if shimmer > 0.01:
			m.material_overlay = _cloak_mat
			m.set_instance_shader_parameter("shimmer", shimmer)
		elif m.material_overlay == _cloak_mat:
			m.material_overlay = null


## Registers a shield impact from world point `from`, running [start, start + duration] in timeline seconds.
## facing (tactical rules 4): "fore", "aft", "port", "starboard", "dorsal" or "ventral" lights that whole shield segment;
## strength is what the facing has left (0..1).
## power 0..1.5 scales the flash with the damage the shield took (see shield_power). The bubble flash always lives
## SHIELD_FLASH_SECONDS, whatever the job's own length (Simon 8 Dec 2026: "no shield bubbles that flash when ships get hit").
func add_shield_hit(from: Vector3, start: float, duration: float, color: Color, facing := "", strength := 1.0, power := 1.0) -> void:
	var dir := (global_transform.basis.inverse() * (from - global_position)).normalized()
	_hits.append({"dir": dir, "start": start, "duration": maxf(duration, SHIELD_FLASH_SECONDS), "color": color,
		"axis": FACING_AXES.get(facing, Vector3.ZERO), "strength": strength, "power": power})
	last_hit_power = power
	last_facing_hit = facing


const SHIELD_FLASH_SECONDS := 0.65
var last_hit_power := 0.0


## Flash strength for a hit that took `damage` shield points: a graze still reads (0.55), a heavy hit blazes (1.5).
static func shield_power(damage: float) -> float:
	return 0.55 + 0.95 * clampf(damage / 60.0, 0.0, 1.0)


## Number of shield flashes currently running (age 0..1) at timeline time t; the test reads this.
func active_shield_flashes(t: float) -> int:
	var n := 0
	for h in _hits:
		var age: float = (t - h.start) / maxf(h.duration, 1e-3)
		if age >= 0.0 and age <= 1.0:
			n += 1
	return n


const FACING_AXES := {"fore": Vector3(1, 0, 0), "aft": Vector3(-1, 0, 0), "port": Vector3(0, 0, -1),
	"starboard": Vector3(0, 0, 1), "dorsal": Vector3(0, 1, 0), "ventral": Vector3(0, -1, 0)}
var last_facing_hit := ""


func update_shield(t: float) -> void:
	var dirs := []
	var cols := []
	var axes := []
	var active := 0
	var keep := []
	for h in _hits:
		var age: float = (t - h.start) / maxf(h.duration, 1e-3)
		if age > 1.0:
			continue
		keep.append(h)
		if age < 0.0:
			continue
		dirs.append(Vector4(h.dir.x, h.dir.y, h.dir.z, age))
		cols.append(Vector4(h.color.r, h.color.g, h.color.b, float(h.get("power", 1.0))))
		var ax: Vector3 = h.get("axis", Vector3.ZERO)
		axes.append(Vector4(ax.x, ax.y, ax.z, float(h.get("strength", 1.0))))
	_hits = keep
	# The shader draws 6; when more are alive the newest six show.
	while dirs.size() > 6:
		dirs.pop_front()
		cols.pop_front()
		axes.pop_front()
	active = dirs.size()
	shield.visible = active > 0
	if active == 0:
		return
	while dirs.size() < 6:
		dirs.append(Vector4(1, 0, 0, -1))
		cols.append(Vector4.ZERO)
		axes.append(Vector4.ZERO)
	_shield_mat.set_shader_parameter("hits", dirs)
	_shield_mat.set_shader_parameter("hit_colors", cols)
	_shield_mat.set_shader_parameter("hit_facing", axes)


## Damage feedback (R3.5, coordinator 8 Nov): fires and venting plasma grow on a ship as its hull falls. damage is
## 0 (intact) .. 1 (wrecked); below 15% nothing shows, then up to three fires and a vent appear.
var _damage_fx: Array = []
var _damage_shown := -1.0

func set_damage(damage: float) -> void:
	damage = clampf(damage, 0.0, 1.0)
	if absf(damage - _damage_shown) < 0.02:
		return
	_damage_shown = damage
	if _damage_fx.is_empty():
		if damage < 0.15:
			return
		_build_damage_fx()
	var fires := int(ceil(clampf((damage - 0.15) / 0.28, 0.0, 3.0)))
	for k in _damage_fx.size():
		var on := k < fires if k < 3 else damage > 0.45
		for e in _damage_fx[k]:
			e.emitting = on
			e.visible = on


static var _flame_tex: Texture2D
static var _puff_tex: Texture2D

## A 4x4 flipbook of a licking flame, generated here (no third-party art): a teardrop mask over rising value noise.
static func flame_flipbook() -> Texture2D:
	if _flame_tex != null:
		return _flame_tex
	while not flame_flipbook_step():
		pass
	return _flame_tex


static var _flame_img: Image = null
static var _flame_noise: FastNoiseLite = null
static var _flame_next := 0

## One tile of the 4x4 flame flipbook per call (the web title warm-up calls it once a frame, round 9: the whole sheet in
## GDScript was 0.3-1.2 s in one browser frame). True once the texture exists. The same pixels as one pass.
static func flame_flipbook_step() -> bool:
	if _flame_tex != null:
		return true
	var fs := 64
	if _flame_img == null:
		_flame_img = Image.create(fs * 4, fs * 4, false, Image.FORMAT_RGBA8)
		_flame_noise = FastNoiseLite.new()
		_flame_noise.seed = 4127
		_flame_noise.frequency = 0.09
		_flame_noise.fractal_octaves = 3
		_flame_next = 0
	var img := _flame_img
	var noise := _flame_noise
	var f := _flame_next
	var ox := (f % 4) * fs
	var oy := (f / 4) * fs
	var rise := float(f) * 6.0
	for y in fs:
		for x in fs:
			var u := (float(x) + 0.5) / fs * 2.0 - 1.0
			var v := 1.0 - (float(y) + 0.5) / fs # 0 bottom .. 1 top
			var n := noise.get_noise_2d(float(x) * 1.2, float(y) * 1.2 + rise) * 0.5 + 0.5
			var width := 0.62 * (1.0 - v) + 0.08
			var shape := clampf(1.0 - absf(u + (n - 0.5) * 0.5 * v) / width, 0.0, 1.0)
			var a := clampf(shape * (n * 1.4 - v * 0.9 + 0.35), 0.0, 1.0)
			var heat := clampf(a * 1.3 - v * 0.4, 0.0, 1.0)
			var col := Color(1.0, 0.25 + 0.7 * heat, 0.05 + 0.5 * heat * heat, a)
			img.set_pixel(ox + x, oy + y, col)
	_flame_next = f + 1
	if _flame_next < 16:
		return false
	_flame_tex = ImageTexture.create_from_image(img)
	_flame_img = null
	_flame_noise = null
	return true


## Soft round puff for smoke and venting gas.
static func puff_texture() -> Texture2D:
	if _puff_tex != null:
		return _puff_tex
	var n := 64
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var d := Vector2(x - n * 0.5 + 0.5, y - n * 0.5 + 0.5).length() / (n * 0.5)
			var a := clampf(1.0 - d, 0.0, 1.0)
			img.set_pixel(x, y, Color(1, 1, 1, a * a))
	_puff_tex = ImageTexture.create_from_image(img)
	return _puff_tex


static func _particle_mat(tex: Texture2D, additive: bool, flipbook: bool) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.vertex_color_use_as_albedo = true
	mat.albedo_texture = tex
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	if flipbook:
		mat.particles_anim_h_frames = 4
		mat.particles_anim_v_frames = 4
		mat.particles_anim_loop = true
	return mat


func _emitter(mat: StandardMaterial3D, at: Vector3, amount: int, life: float, dir: Vector3, spread: float, vel: Vector2, size: Vector2, ramp: Gradient, flipbook: bool, world := false) -> CPUParticles3D:
	var quad := QuadMesh.new()
	quad.material = mat
	var e := CPUParticles3D.new()
	e.mesh = quad
	# F2 follow-up (18 Nov): fire, sparks and vents ride with the hull (local); world-space emitters on a moving ship drew a
	# long trailing column of flame tiles and a white vent trail. Only smoke (world := true) drifts off behind, briefly.
	e.local_coords = not world
	e.amount = amount
	e.lifetime = life
	e.position = at
	e.direction = dir
	e.spread = spread
	e.initial_velocity_min = vel.x
	e.initial_velocity_max = vel.y
	e.gravity = Vector3.ZERO
	e.scale_amount_min = size.x
	e.scale_amount_max = size.y
	e.color_ramp = ramp
	if flipbook:
		e.anim_speed_min = 1.0
		e.anim_speed_max = 1.4
		e.anim_offset_max = 1.0
	e.emitting = false
	e.visible = false
	add_child(e)
	return e


## F2 follow-up (18 Nov): the emitters are world-space, so a moving burning ship drew a long trailing plume; SoA burns
## sit on the hull. Fire and smoke lifetimes are short (0.4-1.1 s) so the burn stays local to the hull.
func _build_damage_fx() -> void:
	var L := maxf(length, 2.0)
	var fire_mat := BattleShip._particle_mat(BattleShip.flame_flipbook(), true, true)
	var smoke_mat := BattleShip._particle_mat(BattleShip.puff_texture(), false, false)
	var gas_mat := BattleShip._particle_mat(BattleShip.puff_texture(), true, false)
	var fire_ramp := Gradient.new()
	fire_ramp.set_color(0, Color(1.0, 0.95, 0.8, 1.0))
	fire_ramp.set_color(1, Color(1.0, 0.5, 0.2, 0.0))
	var smoke_ramp := Gradient.new()
	smoke_ramp.set_color(0, Color(0.32, 0.3, 0.3, 0.75))
	smoke_ramp.set_color(1, Color(0.18, 0.18, 0.2, 0.0))
	var gas_ramp := Gradient.new()
	gas_ramp.set_color(0, Color(0.85, 0.95, 1.0, 0.9))
	gas_ramp.set_color(1, Color(0.45, 0.65, 1.0, 0.0))
	for k in 3:
		var r := RandomNumberGenerator.new()
		r.seed = hash([name, k])
		var at := Vector3(r.randf_range(-0.4, 0.35) * half_extents.x, half_extents.y * 1.05, r.randf_range(-0.5, 0.5) * half_extents.z)
		var fire := _emitter(fire_mat, at, 14, 0.4, Vector3.UP, 20.0, Vector2(L * 0.04, L * 0.09), Vector2(L * 0.16, L * 0.26), fire_ramp, true)
		var smoke := _emitter(smoke_mat, at, 14, 0.9, Vector3.UP, 30.0, Vector2(L * 0.05, L * 0.1), Vector2(L * 0.14, L * 0.3), smoke_ramp, false, true)
		smoke.scale_amount_curve = _grow_curve()
		_damage_fx.append([fire, smoke])
	var vat := Vector3(-0.1 * half_extents.x, half_extents.y * 0.6, half_extents.z * 1.02)
	var vent := _emitter(gas_mat, vat, 40, 1.1, Vector3(0.0, 0.25, 1.0).normalized(), 9.0, Vector2(L * 0.35, L * 0.5), Vector2(L * 0.05, L * 0.1), gas_ramp, false)
	vent.scale_amount_curve = _grow_curve()
	_damage_fx.append([vent])


## Tactical rules 4 persistent damage: each crippled subsystem keeps showing on the hull, round after round, until the
## crew repairs it. state = the round's "wego" entry ({subsystems: {weapons, engines, shields, sensors, warpCore},
## coreBreached}). Weapons and sensors spark at the bow and dorsal array, dead engines trail sparks and smoke from the
## stern, a failing warp core vents blue plasma from the ventral hull, and a breached core burns.
var _system_fx := {}
var wego_state := {}
var max_facings: Array = []
var facings_after: Array = []  ## This round's facings once it resolves (the shield flash shows what is left).

func set_wego_state(state: Dictionary) -> void:
	if state.is_empty() or state == wego_state:
		return
	wego_state = state
	var sys: Dictionary = state.get("subsystems", {})
	var breached: bool = state.get("coreBreached", false)
	_system_effect("weapons", float(sys.get("weapons", 100)) <= 25.0)
	_system_effect("engines", float(sys.get("engines", 100)) <= 25.0)
	_system_effect("sensors", float(sys.get("sensors", 100)) <= 25.0)
	_system_effect("warpCore", float(sys.get("warpCore", 100)) < 50.0 and not breached)
	_system_effect("breach", breached)


## Remaining strength 0..1 of a shield facing, from the latest rules 4 state (1 when unknown).
func facing_strength(facing: String) -> float:
	var idx := ["fore", "aft", "port", "starboard", "dorsal", "ventral"].find(facing)
	var now: Array = facings_after if not facings_after.is_empty() else wego_state.get("facings", [])
	if idx < 0 or idx >= now.size() or idx >= max_facings.size():
		return 1.0
	return clampf(float(now[idx]) / maxf(1.0, float(max_facings[idx])), 0.0, 1.0)


## Local-to-world point of a subsystem (rules 4): weapons at the bow, engines astern, sensors dorsal, warp core ventral.
func subsystem_point(sub: String) -> Vector3:
	var hx := half_extents
	var local := Vector3.ZERO
	match sub:
		"weapons": local = Vector3(hx.x * 0.75, hx.y * 0.5, 0.0)
		"engines": local = Vector3(-hx.x * 0.9, 0.0, 0.0)
		"sensors": local = Vector3(hx.x * 0.2, hx.y, 0.0)
		"warpCore": local = Vector3(-hx.x * 0.2, -hx.y, 0.0)
		"shields": local = Vector3(0.0, hx.y * 0.6, hx.z * 0.8)
	return global_transform * local


func system_effect_on(key: String) -> bool:
	var list: Array = _system_fx.get(key, [])
	return not list.is_empty() and list[0].emitting


func _system_effect(key: String, on: bool) -> void:
	if not _system_fx.has(key):
		if not on:
			return
		_system_fx[key] = _build_system_fx(key)
	for e in _system_fx[key]:
		e.emitting = on
		e.visible = on


func _build_system_fx(key: String) -> Array:
	var L := maxf(length, 2.0)
	var hx := half_extents
	var spark_mat := BattleShip._particle_mat(BattleShip.puff_texture(), true, false)
	var smoke_mat := BattleShip._particle_mat(BattleShip.puff_texture(), false, false)
	var fire_mat := BattleShip._particle_mat(BattleShip.flame_flipbook(), true, true)
	var spark_ramp := Gradient.new()
	spark_ramp.set_color(0, Color(1.0, 0.9, 0.6, 1.0))
	spark_ramp.set_color(1, Color(1.0, 0.45, 0.1, 0.0))
	var smoke_ramp := Gradient.new()
	smoke_ramp.set_color(0, Color(0.3, 0.29, 0.29, 0.7))
	smoke_ramp.set_color(1, Color(0.16, 0.16, 0.18, 0.0))
	var plasma_ramp := Gradient.new()
	plasma_ramp.set_color(0, Color(0.7, 0.85, 1.0, 0.95))
	plasma_ramp.set_color(1, Color(0.3, 0.5, 1.0, 0.0))
	var fire_ramp := Gradient.new()
	fire_ramp.set_color(0, Color(1.0, 0.95, 0.8, 1.0))
	fire_ramp.set_color(1, Color(1.0, 0.45, 0.15, 0.0))
	var out := []
	match key:
		"weapons":
			var at := Vector3(hx.x * 0.75, hx.y * 0.5, 0.0)
			out.append(_emitter(spark_mat, at, 30, 0.45, Vector3.UP, 70.0, Vector2(L * 0.1, L * 0.25), Vector2(L * 0.008, L * 0.02), spark_ramp, false))
		"sensors":
			var at := Vector3(hx.x * 0.2, hx.y * 1.0, 0.0)
			out.append(_emitter(spark_mat, at, 18, 0.4, Vector3.UP, 60.0, Vector2(L * 0.08, L * 0.2), Vector2(L * 0.006, L * 0.016), spark_ramp, false))
		"engines":
			var at := Vector3(-hx.x * 0.95, 0.0, 0.0)
			out.append(_emitter(spark_mat, at, 36, 0.5, Vector3(-1, 0.2, 0).normalized(), 50.0, Vector2(L * 0.1, L * 0.3), Vector2(L * 0.008, L * 0.02), spark_ramp, false))
			var smoke := _emitter(smoke_mat, at, 14, 1.0, Vector3(-1, 0.1, 0).normalized(), 20.0, Vector2(L * 0.05, L * 0.12), Vector2(L * 0.1, L * 0.25), smoke_ramp, false, true)
			smoke.scale_amount_curve = _grow_curve()
			out.append(smoke)
		"warpCore":
			var at := Vector3(-hx.x * 0.2, -hx.y * 1.0, 0.0)
			var gas := _emitter(spark_mat, at, 40, 1.2, Vector3.DOWN, 12.0, Vector2(L * 0.3, L * 0.45), Vector2(L * 0.05, L * 0.1), plasma_ramp, false)
			gas.scale_amount_curve = _grow_curve()
			out.append(gas)
		"breach":
			var at := Vector3(-hx.x * 0.2, -hx.y * 0.4, 0.0)
			out.append(_emitter(fire_mat, at, 24, 0.45, Vector3.UP, 45.0, Vector2(L * 0.05, L * 0.12), Vector2(L * 0.2, L * 0.34), fire_ramp, true))
			var smoke := _emitter(smoke_mat, at, 16, 1.1, Vector3.UP, 35.0, Vector2(L * 0.05, L * 0.12), Vector2(L * 0.2, L * 0.4), smoke_ramp, false, true)
			smoke.scale_amount_curve = _grow_curve()
			out.append(smoke)
	return out


static func _grow_curve() -> Curve:
	var c := Curve.new()
	c.max_value = 2.0
	c.add_point(Vector2(0, 0.4))
	c.add_point(Vector2(1, 1.6))
	return c


func clear_effects() -> void:
	_hits.clear()
	shield.visible = false


## Burn mark where the hull was struck; `heat` glows and cools over the following seconds.
## Scorch marks persist across rounds (up to 10 per hull). The web build's Compatibility renderer has no decals: there
## the mark is an alpha-blended quad laid on the hull at the impact point, facing the shooter.
func add_scorch(world_point: Vector3, from: Vector3, size: float) -> Node3D:
	if _decals.size() >= 10:
		var old: Node3D = _decals.pop_front()
		old.queue_free()
	if RenderingServer.get_current_rendering_method() == "gl_compatibility":
		var q := MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(size, size * 1.5)
		var m := StandardMaterial3D.new()
		m.albedo_texture = BattleShip.scorch_texture()
		m.emission_enabled = true
		m.emission_texture = BattleShip.ember_texture()
		m.emission_energy_multiplier = 2.0
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		quad.material = m
		q.mesh = quad
		q.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		model.add_child(q)
		var n0 := (from - world_point).normalized()
		q.global_position = world_point + n0 * 0.02 * size
		q.look_at(world_point + n0, Vector3.UP if absf(n0.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT)
		_decals.append(q)
		return q
	var d := Decal.new()
	d.texture_albedo = BattleShip.scorch_texture()
	d.texture_emission = BattleShip.ember_texture()
	d.emission_energy = 3.0
	d.albedo_mix = 0.95
	d.size = Vector3(size, size, size)
	d.upper_fade = 0.2
	d.lower_fade = 0.2
	d.cull_mask = 1
	model.add_child(d)
	d.global_position = world_point
	var n := (from - world_point).normalized()
	# Decals project along their local -Y: point +Y out of the hull, toward the shooter.
	var up := n
	var side := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
	d.global_basis = Basis(side, up, side.cross(up)).orthonormalized().scaled(Vector3.ONE)
	d.size = Vector3(size, size * 1.5, size)
	_decals.append(d)
	return d


static func scorch_texture() -> Texture2D:
	if _scorch_tex == null:
		_scorch_tex = ImageTexture.create_from_image(_blotch(96, false))
	return _scorch_tex


static func ember_texture() -> Texture2D:
	if _ember_tex == null:
		_ember_tex = ImageTexture.create_from_image(_blotch(96, true))
	return _ember_tex


static func _blotch(size: int, ember: bool) -> Image:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var noise := FastNoiseLite.new()
	noise.seed = 7 if ember else 3
	noise.frequency = 0.09
	noise.fractal_octaves = 4
	for y in size:
		for x in size:
			var p := Vector2(x, y) / (size - 1) * 2.0 - Vector2.ONE
			var r := p.length()
			var n := noise.get_noise_2d(x, y) * 0.5 + 0.5
			var a := clampf((1.0 - r) * 1.6 + (n - 0.5) * 1.2, 0.0, 1.0)
			if ember:
				var e := clampf((0.45 - r) * 3.0 + (n - 0.5) * 1.5, 0.0, 1.0)
				img.set_pixel(x, y, Color(1.0, 0.45 * e + 0.1, 0.05, e * e))
			else:
				var c := 0.03 + 0.06 * n
				img.set_pixel(x, y, Color(c, c * 0.9, c * 0.8, a * a))
	return img

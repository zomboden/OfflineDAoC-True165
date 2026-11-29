class_name ServerWorld
extends NpcManager
## The server's world in the game (Offline DAoC Rebuilt, owner 2026-10-11): every NPC, monster and bot the Claude
## version's server shows you - NPCCreate / ObjectUpdate / RemoveObject / EquipmentUpdate - drawn with the game's own
## views (Npc: Catacombs figures for the player races, the classic monster models, name plates, click targeting),
## as the old DAoC client drew them. Nothing here thinks: the server runs their brains, fights and movement; between
## its updates a mover keeps walking toward where the server said it is going (the client's own dead reckoning).
## Also the server's chat lines, your health / power / endurance, swings, casts, emotes and deaths.

const ArcheryVisual := preload("res://game/combat/archery_visual.gd")
const StealthLook := preload("res://game/stealth_look.gd")   # the dark green ghost of a hidden figure
const RUN_UNITS := 150.0                     # a mover faster than this (units / s) runs, slower walks
const SNAP_M := 6.0                          # an update this far from where it is drawn: jump there
# eChatType -> the chat window's kinds
const CHAT_KINDS := {0: "system", 1: "say", 2: "send", 3: "group", 4: "guild", 5: "broadcast", 6: "emote", 7: "help",
		8: "chatgroup", 9: "advice", 10: "officer", 11: "alliance", 12: "group", 13: "group", 15: "broadcast",
		16: "spells", 17: "combat", 18: "damage_taken", 19: "combat", 20: "merchant", 21: "system", 22: "combat_others",
		23: "combat_others", 24: "combat", 25: "spells", 26: "loot", 27: "resists", 28: "system", 29: "damage_taken",
		30: "combat", 31: "spells", 32: "combat_others", 33: "combat_others", 34: "combat_others", 35: "broadcast",
		36: "merchant", 100: "system"}
# the player races' models whose monsters.json entry has no figure race (named "Norse Male" ...)
const RACE_WORDS := {"briton": "bri", "avalonian": "ava", "highlander": "hig", "saracen": "sar", "inconnu": "inc",
		"norse": "nor", "troll": "tro", "dwarf": "dwa", "kobold": "kob", "valkyn": "val", "celt": "cel",
		"firbolg": "fir", "elf": "elf", "lurikeen": "lur", "sylvan": "syl"}

var viewer: Node
var by_oid := {}                             # object id -> NpcState
var _mover := {}
var objects := {}                            # object id -> Node3D: things the server shows on the ground (ObjectCreate)
const OBJECT_PICK := 1 << 11                 # click layer for ground objects
const PICK_M := 6.0
const BAG_MODEL := 488                       # "bag of coins": what lies there when an item has no world model
const BAKED_M := 2.0                         # a server object this close to a baked zone prop is that prop                          # WorldMgr.PICKUP_DISTANCE-ish: in reach to pick up                             # NpcState -> {speed (units/s), dest (Vector3 or null), target}


func setup_server(v: Node, zone_loader: ZoneLoader, p: Node3D) -> void:
	viewer = v
	zone = zone_loader
	player = p
	var m = JSON.parse_string(FileAccess.get_file_as_string("res://content/monsters/monsters.json"))
	models = m if m is Dictionary else {}
	data = {"equipment": {}, "spawns": []}
	var t = JSON.parse_string(FileAccess.get_file_as_string(zone.dir.path_join("npcs.json"))) \
			if FileAccess.file_exists(zone.dir.path_join("npcs.json")) else null
	if t is Dictionary:
		_con = (t as Dictionary).get("con", [])           # the old server's con table (ConLevels), the same everywhere
		data["examine"] = (t as Dictionary).get("examine", {})
	set_physics_process(true)
	var plates := NamePlates.new()
	plates.manager = self
	add_child(plates)
	Server.world.connect(_on_world)
	# a new region's world (a teleport to the Shrouded Isles): your speed as the server last sent it - it isn't sent
	# again while it stays the same (owner 2026-10-14: a skald companion's speed song stopped working after a zone
	# change until the group was re-formed)
	_apply_max_speed(Server.max_speed_pct)
	_me_stealth = int(Server.model_types.get(Server.me_oid, 2)) == 3   # (hidden before this world listened: a GM)


func _exit_tree() -> void:
	super._exit_tree()
	if Server.world.is_connected(_on_world):
		Server.world.disconnect(_on_world)


## A neighbour zone streamed in / out (RegionWorld): nothing of the game's own joins or goes - the server shows every
## NPC, monster and bot, and removes them itself. (Owner 2026-10-14: NpcManager's add_zone loaded the neighbour's
## offline npcs.json spawns here - client-only fakes on top of the real ones, the Raumerik bounty hunter that only
## said "you target", a second Wretch of Winter, Sheeroe Hills / Malmohus littered - and simulated them every tick.)
func add_zone(_z: ZoneLoader) -> void:
	pass


func remove_zone(_zone_id: int) -> void:
	pass


func _current_zone() -> int:
	return int(region.current.info.id) if region and region.current else int(zone.info.id)


## Region units -> the scene (the zone you are in at the origin).
func scene_pos(gx: float, gy: float, gz: float) -> Vector3:
	return Server.to_local(_current_zone(), gx, gy, gz)


## A zone's offsets (ObjectUpdate) -> the scene.
func _zone_pos(zone_id: int, xoff: int, yoff: int, z: int) -> Vector3:
	var zi := Server.zone_info(zone_id)
	if zi.is_empty():
		return Vector3.INF
	return scene_pos(float(zi.x) * 8192.0 + xoff, float(zi.y) * 8192.0 + yoff, float(z))


## Player housing's state (made at its first packet): the houses around you, the one you are in (game/housing).
var housing: Node                             # (game/housing/housing.gd)
const HousingScript := preload("res://game/housing/housing.gd")
const HouseViewScript := preload("res://game/housing/house_view.gd")
var house_view: Node3D                        # the houses drawn (game/housing/house_view.gd)
const HousingWindowsScript := preload("res://game/housing/housing_windows.gd")
var housing_windows: Node                     # the 1.64 housing windows (game/housing/housing_windows.gd)
const HOUSING_KINDS := ["house", "garden", "house_occupied", "house_enter", "house_exit", "furniture", "house_points",
		"house_rotate_ok", "house_perms", "house_users"]


func _ensure_housing() -> void:
	if housing != null:
		return
	housing = HousingScript.new()
	housing.name = "Housing"
	add_child(housing)
	house_view = HouseViewScript.new()
	house_view.name = "HouseView"
	add_child(house_view)
	house_view.setup(self, housing)
	if viewer and viewer.ui:
		housing_windows = HousingWindowsScript.new()
		housing_windows.name = "HousingWindows"
		add_child(housing_windows)
		housing_windows.setup(viewer.ui, housing, house_view)


func _on_world(kind: String, d: Dictionary) -> void:
	if kind in HOUSING_KINDS:
		_ensure_housing()
		housing.on_packet(kind, d)
		return
	match kind:
		"npc": _add_npc(d)
		"object": _add_object(d)
		"move": _move(d)
		"remove": _remove(int(d.oid), true, int(d.get("type", 1)))
		"equipment": _equip(d)
		"emblem_dialog":                                  # the guild emblem picker (EmblemDialogue)
			if viewer and viewer.ui and viewer.ui.has_method("open_emblem_picker"):
				viewer.ui.open_emblem_picker(_my_emblem())
		"message": _message(d)
		"status": _status(d)
		"combat": _combat(d)
		"cast": _cast(d)
		"spell_effect": _spell_effect(d)
		"interrupt": _interrupt(int(d.caster))
		"emote": _emote(d)
		"death": _death(int(d.oid))
		"revive":
			if int(d.oid) == Server.me_oid:
				_revived_at = Time.get_ticks_msec()
			if int(d.oid) == Server.me_oid and viewer and viewer.player:
				viewer.player.revive()
				if viewer.ui:
					viewer.ui.show_release(false)
		"los": _los(int(d.source), int(d.target))
		"merchant": _merchant(d)
		"pet_window": _pet_window(d)
		"visual_effect": _visual_effect(d)
		"model_change": _model_change(d)
		"riding": _riding(d)
		"companion":                                        # True 1.65 Mode's companion windows (plan 17g / 17h)
			var body := PackedByteArray(d.body)
			if body.size() > 4 and body[3] == 30:            # the group's companion stance (both modes)
				var st := int(body[4])                       # 0 aggressive / 1 defensive / 2 passive (unknown -> aggressive)
				Server.companion_stance = st if st in [Server.STANCE_DEFENSIVE, Server.STANCE_PASSIVE] else Server.STANCE_AGGRESSIVE
				Server.stance_changed.emit()
				return
			if viewer and viewer.ui and viewer.ui.companion_net:
				viewer.ui.companion_net.handle(PackedByteArray(d.body))
				var pv: NpcState = by_oid.get(viewer.ui.companion_net.preview_oid)   # (op 6 after the NPC itself)
				if pv:
					pv.stealthed = true
				if body.size() > 20 and body[3] == 4 and body[4] == 1:
					companion_hair()                         # (a roster row: its companion's hair colour)
				if body.size() > 4 and body[3] == 23 and String(viewer.ui.companion_net.horn.get("message", "")).begins_with("The horn sounds"):
					horn_call()                              # (you sounded it: the server's success line)
		"raid":                                             # the companion raid window (/raid 40, /raid 80)
			if viewer and viewer.ui:
				viewer.ui.raid_packet(d)
		"max_speed":                                       # your speed in percent of the base run speed (encumbrance,
			if viewer and viewer.player:                     # buffs, snares - the server's, as the old client used it)
				_apply_max_speed(int(d.percent))
				viewer.player.no_turn = int(d.get("no_turn", 0)) != 0
		"detail":
			if Server.take_detail(d):                        # an item's hover text (kept for the hover box)
				return
			if viewer and viewer.ui:
				if String(d.caption).to_upper().begins_with("QUEST GUIDE"):   # the guide pages: their own window
					viewer.ui.show_server_guide(d.lines)
				else:
					viewer.ui.show_lines(String(d.caption), d.lines)
					if Server.info_item_slot >= 0:               # the item you right-clicked: SALVAGE / REPAIR under it
						viewer.ui.info_title_con(PlayerData.item_at(Server.info_item_slot))   # (its name in its con colour)
						viewer.ui.show_item_buttons(Server.info_item_slot)
						Server.info_item_slot = -1
		"trainer":
			if viewer and viewer.ui and viewer.ui.trainer and not viewer.ui.trainer.visible:
				viewer.ui.trainer.open()
		"dialog": _dialog(d)
		"sound_effect": _sound_effect(d)
		"door_state": _door_state(d)
		"change_target": _change_target(int(d.oid))
		"model_type": _model_type(d)
		"siege_window", "siege_close": _siege_window(kind, d)
		"siege_anim": _siege_anim(d)
		"warmap_keeps", "warmap_fights":
			if viewer and viewer.ui and viewer.ui.warmap:
				viewer.ui.warmap.server_update(kind, d)


## The server's SoundEffect: a client sound by its cc_sounds id, as the old client played it (owner 2026-10-14: no
## sound when a quest was taken or done - the server sends QuestBegun 7 / QuestCompleted 11, bells, keep horns; this
## client dropped the packet). Placed (zone + x / y / z, heard within radius) or, all 0, just played.
static var _sound_rows := {}
static var _sound_streams := {}


func _sound_effect(d: Dictionary) -> void:
	if _sound_rows.is_empty():
		var t = JSON.parse_string(FileAccess.get_file_as_string("res://content/sounds/sounds.json"))
		_sound_rows = t.get("sounds", {}) if t is Dictionary else {"_": {}}
	var row: Dictionary = _sound_rows.get(str(int(d.id)), {})
	if row.is_empty():
		push_warning("server sound %d: not in sounds.json (pipeline/build_sounds.py --events)" % int(d.id))
		return
	var file := String(row.file)
	if not _sound_streams.has(file):
		_sound_streams[file] = AudioStreamWAV.load_from_file(ProjectSettings.globalize_path("res://content/sounds".path_join(file)))
	var gain := randf_range(float(row.vol[0]), float(row.vol[1]))
	var placed := int(d.zone) > 0 and int(d.radius) > 0
	var p: Node
	if placed and player:
		var at := _zone_pos(int(d.zone), int(d.x), int(d.y), int(d.z))
		if player.global_position.distance_to(at) > float(d.radius) * 0.025:
			return                                               # out of its radius
		var p3 := AudioStreamPlayer3D.new()
		p3.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
		p3.position = at
		p = p3
	else:
		p = AudioStreamPlayer.new()
	p.stream = _sound_streams[file]
	p.bus = "Effects"
	p.pitch_scale = randf_range(float(row.rate[0]), float(row.rate[1]))
	p.volume_db = linear_to_db(maxf(gain, 0.001))
	add_child(p)
	p.finished.connect(p.queue_free)
	p.play()


## True 1.65 Mode: the Horn of Rallying's call when someone starts a realm event with it (owner 2026-10-30, a client
## sound - the server says so with op 23 "The horn sounds across the land! ..." to the sounder). cc_sounds 219
## RelicTaken_Hibernia, the swelling low horn the keep alarm uses, on that line only - as the original client plays it
## (original client 2026-10-30: the same sound and trigger in both clients). Once per call.
const HORN_SOUND := 219
var _horn_called_at := -100000


func horn_call() -> void:
	if Time.get_ticks_msec() - _horn_called_at < 5000:
		return
	_horn_called_at = Time.get_ticks_msec()
	_sound_effect({"id": HORN_SOUND, "zone": 0, "radius": 0, "x": 0, "y": 0, "z": 0})


# ---------------------------------------------------------------- the living

# ---------------------------------------------------------------- the F12 report (owner 2026-10-17)
## Owner 2026-10-17: some gamebots (druids, hunters, bonedancers) and pets are not drawn at all - no body, no name. F12
## (Keybinds "bot_report") appends a report to user://bot_report.log: every living the client holds near you and why
## it is or isn't drawn, the object ids the server still talks about that the client no longer holds (and why each
## was dropped), and the recent drops. Nothing in the game changes.
var _ever := {}                              # oid -> [name, model, msec created]
var _unknown := {}                           # oid -> {"update": n, "combat": n, "last": msec, "pos": Vector3}
var _dropped := {}                           # oid -> [name, why, msec, had a view, parked]


## A living the server talks about that this client never had created: asked for (CreateObjectRequest), at most every
## 3 s an id - the server's broadcast updates can mark a living as sent without its create, and only an update ever
## came (owner 2026-10-17: invisible gamebots and pets, "hidden forever").
var _asked := {}                             # oid -> msec last asked


func _request_object(oid: int) -> void:
	if oid <= 0 or oid == Server.me_oid or door_oids.has(oid) or objects.has(oid):
		return
	var now := Time.get_ticks_msec()
	if now - int(_asked.get(oid, -100000)) < 3000:
		return
	_asked[oid] = now
	if Server.client and Server.client.has_method("RequestObject"):    # (the C# side built: tools/build_csharp.ps1)
		Server.client.call("RequestObject", oid)


func _note_unknown(oid: int, what: String, pos: Vector3) -> void:
	var u: Dictionary = _unknown.get(oid, {"update": 0, "combat": 0, "last": 0, "pos": Vector3.INF})
	u[what] = int(u.get(what, 0)) + 1
	u["last"] = Time.get_ticks_msec()
	if pos != Vector3.INF:
		u["pos"] = pos
	_unknown[oid] = u


func write_bot_report(from: Vector3) -> String:
	var now := Time.get_ticks_msec()
	var out := PackedStringArray()
	out.append("==== %s  you at %s (zone %d) ====" % [Time.get_datetime_string_from_system(), str(from.snapped(Vector3.ONE)),
			_current_zone()])
	var problems := PackedStringArray()
	var fine := PackedStringArray()
	for oid in by_oid:
		var st: NpcState = by_oid[oid]
		var d := Vector2(st.pos.x - from.x, st.pos.z - from.z).length()
		if d > 100.0:
			continue
		var v = st.view
		var valid := v != null and is_instance_valid(v)
		var act = active.get(st.index)
		var why := PackedStringArray()
		if st.info.has("missing") or (not st.info.has("gltf") and not st.info.has("race") and not st.info.has("object_model")
				and not st.info.has("effects")):
			why.append("NO MODEL for model %s in the client's tables (%s)" % [st.spawn.get("model", "?"), st.info.get("name", "")])
		if v == null:
			if act != null and is_instance_valid(act):
				why.append("view slot %d is held by another view (%s)" % [st.index, (act as Npc).spawn.get("name", "?")])
			elif d > VIEW_RANGE:
				why.append("beyond the view range")
			elif st.prep_since > 0:
				why.append("view waiting for its files %d ms" % (now - st.prep_since))
			else:
				why.append("no view built")
		elif not valid:
			why.append("its view was freed but is still referenced")
		else:
			var n := v as Npc
			if not n.visible:
				why.append("view HIDDEN (alive=%s corpse_left=%.0f stealthed=%s process=%d)" % [st.alive, st.corpse_left,
						st.stealthed, n.process_mode])
			if not n.is_inside_tree():
				why.append("view not in the scene")
			if act != v:
				why.append("view not in the active list (slot %d: %s)" % [st.index, "empty" if act == null else "another"])
			if n.model == null and not n.info.has("effects"):
				why.append("view has no model")
			elif n.model and not (n.model as Node3D).visible:
				why.append("view's model hidden")
			if n.global_position.distance_to(st.pos) > 3.0:
				why.append("view %.0f m from where the server has it" % n.global_position.distance_to(st.pos))
		if not st.alive:
			why.append("dead (health %.0f%%)" % (st.health * 100.0))
		var line := "%6d %-22s lvl%-2d model %-5s %5.0f m  seen %4.1f s ago  %s" % [oid, String(st.spawn.get("name", "")),
				st.level, str(st.spawn.get("model", "")), d, (now - st.seen_at) / 1000.0,
				("race %s" % st.info.race) if st.info.has("race") else String(st.info.get("gltf", "")).get_file()]
		if why.is_empty():
			fine.append(line)
		else:
			problems.append(line + "\n         -> " + "; ".join(why))
	out.append("-- livings within 100 m with a problem: %d" % problems.size())
	out.append_array(problems)
	out.append("-- the server talks about these, the client doesn't hold them (no body, no name):")
	var n_unknown := 0
	for oid in _unknown:
		var u: Dictionary = _unknown[oid]
		if now - int(u.last) > 120000:
			continue
		n_unknown += 1
		var who: Array = _ever.get(oid, ["(never created on this client)", 0, 0])
		var dr: Array = _dropped.get(oid, [])
		var at: Vector3 = u.pos
		var dropped_text := "never (the server never created it for this client)"
		if not dr.is_empty():
			dropped_text = "%s, %.0f s ago%s" % [dr[1], (now - int(dr[2])) / 1000.0,
					", had a view" if dr[3] else ", never had a view"]
		out.append("%6d %-22s model %-5d updates %d combat %d, last %4.1f s ago%s  dropped: %s" % [oid, String(who[0]),
				int(who[1]), int(u.get("update", 0)), int(u.get("combat", 0)), (now - int(u.last)) / 1000.0,
				("  %.0f m away" % Vector2(at.x - from.x, at.z - from.z).length()) if at != Vector3.INF else "",
				dropped_text])
	out.append("-- drawn fine within 100 m: %d" % fine.size())
	out.append_array(fine)
	out.append("-- dropped in the last 5 minutes:")
	for oid in _dropped:
		var dr: Array = _dropped[oid]
		if now - int(dr[2]) < 300000:
			out.append("%6d %-22s %s, %.0f s ago" % [oid, String(dr[0]), dr[1], (now - int(dr[2])) / 1000.0])
	var path := "user://bot_report.log"
	var f := FileAccess.open(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
	if f:
		f.seek_end()
		f.store_string("\n".join(out) + "\n\n")
		f.close()
	return "Character report written: %d problems near you, %d the server talks about but this client doesn't hold (bot_report.log)." % [
			problems.size(), n_unknown]


func _model_info(model: int, moving_object := false) -> Dictionary:
	# a moving object (MovingObjectCreate: a siege weapon) is an objects.csv row, never a monster: the 1.65 siege engines
	# players craft are 482 trebuchet / 561 ballista / 562 ram / 563 mangonel, which monsters.csv has as player figures
	# (482 Saracen Male, 561-563 Elves) - owner 2026-11-06 via the server chat
	if moving_object and not WeaponModels.info(model).is_empty():
		return {"object_model": model, "name": String(WeaponModels.info(model).get("name", ""))}
	var info: Dictionary = models.get(str(model), {})
	if info.is_empty():
		# a player-race look the table has no row for (259 classic looks: Sylvan 702 / 850 / 852 / 855 / 856, Valkyn,
		# Frostalf, Shar, Half Ogre ...) is that race's figure, not the objects.csv item with the same number (GitHub
		# issue #9: a Sylvan companion on look 12 drawn as the Alb Thorn Bow, 852; female look 12 a coffin mace, 856)
		var pre := ClassicFigure.race_of_look(model)
		if pre != "":
			return _race_info(pre)
	if info.is_empty() and not WeaponModels.info(model).is_empty():
		# the server's siege weapons (GameSiegeRam / Catapult / Trebuchet / Ballista / Cauldron - NPCs whose model is an
		# objects.csv row, the client's Heavy Siege Ram 2602, Ranged Catapult 2598, Mounted Trebuchet 2606 ...): drawn
		# with the object's own model (owner 2026-10-14: keep sieges in the new client)
		return {"object_model": model, "name": String(WeaponModels.info(model).get("name", ""))}
	if info.has("race") and info.race == null:                 # player-race models without a figure race in the table
		var nm := String(info.get("name", "")).strip_edges().to_lower()
		for w in RACE_WORDS:
			if nm.begins_with(w):
				info = info.duplicate()
				info["race"] = "%s_%s" % [RACE_WORDS[w], "f" if nm.contains("female") else "m"]
				break
	return info


var _race_infos := {}


## A race's monsters.json fields (strides, sound set, scale) from another look of the same race, for a look model
## without a row of its own.
func _race_info(prefix: String) -> Dictionary:
	if not _race_infos.has(prefix):
		var base := {}
		for id in models:
			var e = models[id]
			if e is Dictionary and String((e as Dictionary).get("race", "")) == prefix:
				base = (e as Dictionary).duplicate()
				break
		base["race"] = prefix
		_race_infos[prefix] = base
	return _race_infos[prefix]


## True 1.65 Mode: the hire window's preview companion (op 6's object id). The server stands one in the world for the
## original client, which can't draw a figure in a window; the new client draws it in the hire window, so the world
## one is kept hidden and untargetable (owner 2026-10-30: "why is there a separate model in the inn floor moving around").
func _is_hire_preview(oid: int) -> bool:
	if oid == 0 or not (viewer and viewer.ui and viewer.ui.companion_net) or viewer.ui.companion_net.preview_oid != oid:
		return false
	# one of your hired companions is never the preview, even with a reused object id (tester 0.3: an invisible
	# Valkyn Savage companion - a stale preview id is the one way the client hides a living figure)
	for r in viewer.ui.companion_net.roster.values():
		if r is Dictionary and int(r.get("oid", 0)) == oid:
			return false
	return true


## True 1.65 Mode: your hired companions' hair colours (owner 2026-10-30: the HAIR row of the hire window). The NPC
## packet has no hair colour, so the server sends it on the roster row (op 4 kind 1 [20], with the summoned companion's
## object id [14..15]); the client re-skins that NPC's classic hair (hair.csv[its look's set][colour]).
func _companion_hair_of(oid: int) -> int:
	if oid == 0 or not (viewer and viewer.ui and viewer.ui.companion_net):
		return -1
	for r in viewer.ui.companion_net.roster.values():
		if int(r.get("oid", 0)) == oid:
			return int(r.get("hair", 0))
	return -1


func companion_hair() -> void:
	if not (viewer and viewer.ui and viewer.ui.companion_net):
		return
	for r in viewer.ui.companion_net.roster.values():
		var st: NpcState = by_oid.get(int(r.get("oid", 0)))
		if st == null or int(st.spawn.get("hair_index", -1)) == int(r.get("hair", 0)):
			continue
		st.spawn["hair_index"] = int(r.get("hair", 0))
		if st.view and is_instance_valid(st.view) and st.view.has_method("set_hair_index"):
			st.view.set_hair_index(int(r.get("hair", 0)))


## True 1.65 Mode: the NPC model word - the hair colour (model >> 13) & 7, which the server adds for a hire preview /
## companion (Classic165Mode.WireModel, only on a model below 2048). Split here so every later step sees the plain
## model. The model is the low 13 bits, not 11: the world's own models past 2047 (the stable masters' saddled horse
## 2172, the stabled horse 2127) have bits 11-12 set, and the 11-bit cut made 2172 the Mud Creature 124 - "golem
## models instead of horses" at Gronyr's farm and near Raumarik (owner 2026-10-31). Returns the hair colour (0 none).
func _split_model(d: Dictionary) -> int:
	if Server.world_mode != "1.65" or not d.has("model"):
		return 0
	var raw := int(d.model) & 0xFFFF
	d["model"] = raw & 0x1FFF
	return (raw >> 13) & 7


func _add_npc(d: Dictionary) -> void:
	var hair_bits := _split_model(d)
	var oid := int(d.oid)
	_mark_seen(oid)
	_ever[oid] = [String(d.name), int(d.model), Time.get_ticks_msec()]          # (the F12 report: who an oid was)
	_unknown.erase(oid)
	# the server sends a living again when you target it (PlayerTargetHandler -> UpdateObjectForPlayer) and when it
	# changes: the same model is updated in place - the view, your target and its name stay
	var old: NpcState = by_oid.get(oid)
	if old and String(old.spawn.get("model", "")) == str(int(d.model)):
		_update_npc(old, d)
		if hair_bits > 0 and int(old.spawn.get("hair_index", -1)) != hair_bits:   # (a new hair colour, same look)
			old.spawn["hair_index"] = hair_bits
			if old.view and is_instance_valid(old.view) and old.view.has_method("set_hair_index"):
				old.view.set_hair_index(hair_bits)
		return
	if old:
		_remove(oid, false)
	var f := int(d.flags)
	var f2 := int(d.flags2)
	# no 0x02 (PacketLib1124: "mob has equipment ... the 0xBD packet" follows): this living has none - not the gear of
	# whatever had this object id before (owner 2026-10-19: a necroservant, which has no inventory, showed the two-handed
	# sword of an abomination released before it)
	if f & 0x02 == 0:
		data.equipment.erase("srv%d" % oid)
	var flags := _packet_flags(f, f2)
	var p := scene_pos(float(d.x), float(d.y), float(d.z))
	var spawn := {"id": "srv%d" % oid, "oid": oid, "name": String(d.name), "guild": String(d.guild),
			"realm": f >> 6, "flags": flags, "level": int(d.level) & 0x7F, "size": int(d.size), "model": str(int(d.model)),
			"heading": int(d.heading), "pos": [p.x, p.y, p.z], "equipment": "srv%d" % oid, "aggro_level": 0,
			"aggro_range": 0, "roam": 0, "pet": (f2 & 0x80) != 0, "temp": true}
	spawn["quest"] = _quest_indicator(d)
	# NPCCreate flags3 0x40 (owner 2026-11-11): the server marks a gamebot / hired companion, so its name is a player's
	# from the first frame (NamePlates' marker guess stays as a fallback for an older server)
	if int(d.get("flags3", 0)) & 0x40:
		spawn["player_like"] = true
	var st := NpcState.new(states.size(), spawn, _model_info(int(d.model) & 0x7FFF, bool(d.get("moving_object", false))))
	st.level = int(d.level) & 0x7F
	st.yaw = Server.yaw_of(int(d.heading))
	st.stealthed = _is_hire_preview(oid)                        # (the server only sends what you can see)
	if hair_bits > 0:
		st.spawn["hair_index"] = hair_bits                      # (the server's hair colour in the model word)
	var hair := _companion_hair_of(oid)
	if hair >= 0:
		st.spawn["hair_index"] = hair                           # (your companion, summoned: its chosen hair colour)
	st.stealth_look = (f2 & 0x04) != 0                          # hidden, but you can see it: the green ghost
	st.wait = 1e9                                               # (no roaming of its own)
	states.append(st)
	by_oid[oid] = st
	st.seen_at = Time.get_ticks_msec()
	_mover[st] = {"speed": float(int(d.speed)), "dest": null, "target": 0, "flying": (flags & 0x20) != 0, "sy": p.y,
			"fresh": true}                                      # (its first health: a body sent dead lies down at once)
	_ground(st)
	_unpark(oid, st)


## Livings that just left your view: the server removes them at its visibility edge (~45 m) and sends them again
## when they come back - a bot pacing around that edge had its figure built from scratch each time (15-25 ms a
## build, the stutter near bots even out of combat - owner 2026-10-13). Their built views wait here hidden a while
## and are taken back when the same living returns with the same model, size and flags (new gear: EquipmentUpdate
## dresses it again as before).
const PARK_S := 60.0
const PARK_MAX := 64
var _parked := {}                             # object id -> [view, model, size, flags, name, guild, msec parked]


func _park(oid: int, st: NpcState) -> void:
	var v := st.view as Npc
	var was: Array = _parked.get(oid, [])
	if not was.is_empty() and is_instance_valid(was[0]) and was[0] != v:
		(was[0] as Node).queue_free()
	v.visible = false
	v.process_mode = Node.PROCESS_MODE_DISABLED              # (its click box leaves the physics world with it)
	_parked[oid] = [v, String(st.spawn.get("model", "")), int(st.spawn.get("size", 50)), int(st.spawn.get("flags", 0)),
			String(st.spawn.get("name", "")), String(st.spawn.get("guild", "")), Time.get_ticks_msec(), st]
	while _parked.size() > PARK_MAX:                         # the longest parked goes
		var oldest := -1
		for k in _parked:
			if oldest < 0 or int(_parked[k][6]) < int(_parked[oldest][6]):
				oldest = k
		_drop_parked(oldest)


func _unpark(oid: int, st: NpcState) -> void:
	var p: Array = _parked.get(oid, [])
	if p.is_empty():
		return
	_parked.erase(oid)
	var v := p[0] as Npc
	if not is_instance_valid(v):
		return
	if String(p[1]) != String(st.spawn.get("model", "")) or int(p[2]) != int(st.spawn.get("size", 50)) 			or int(p[3]) != int(st.spawn.get("flags", 0)) or v.info != st.info:
		v.queue_free()
		return
	v.rebind(st)
	if String(p[4]) != String(st.spawn.get("name", "")) or String(p[5]) != String(st.spawn.get("guild", "")):
		for l in v.get_meta("plate", []):                       # its name plate shows the new name
			(l as Node).queue_free()
		v.set_meta("plate", [])
		v.set_meta("plate_shown", false)
	st.view = v
	active[st.index] = v


## An update for a living we let go while the server still has it in view (the server creates a living once, then
## only updates it: dropped here - no word of it for STALE_MS - it never came back; owner 2026-10-16: a gamebot fighting
## next to you with no body and no name): its parked view and state come back as they were.
func _revive_parked(oid: int) -> NpcState:
	var p: Array = _parked.get(oid, [])
	if p.size() < 8 or not (p[7] is NpcState) or not is_instance_valid(p[0]):
		return null
	var st := p[7] as NpcState
	st.index = states.size()
	states.append(st)
	by_oid[oid] = st
	st.seen_at = Time.get_ticks_msec()
	_mover[st] = {"speed": 0.0, "dest": null, "target": 0, "flying": false, "sy": st.pos.y}
	st.view = null
	_unpark(oid, st)                                           # (its view back, or a new one built if it can't be)
	if st.view and is_instance_valid(st.view):
		(st.view as Node3D).visible = true
		(st.view as Node).process_mode = Node.PROCESS_MODE_INHERIT
	return st


func _drop_parked(oid: int) -> void:
	var p: Array = _parked.get(oid, [])
	_parked.erase(oid)
	if not p.is_empty() and _dropped.has(oid):
		_dropped[oid][1] = String(_dropped[oid][1]) + "; its parked view let go"
	if not p.is_empty() and is_instance_valid(p[0]):
		(p[0] as Node).queue_free()


## The NPC's quest indicator for you (NPCCreate flags, as eQuestIndicator: 1 available, 2 finish, 4 lesson, 8 lore,
## 16 pending) - QuestMarkers draws its ground circle and map mark.
static func _quest_indicator(d: Dictionary) -> int:
	var f2 := int(d.get("flags2", 0))
	var f3 := int(d.get("flags3", 0))
	if f2 & 0x08: return 1
	if f2 & 0x10: return 2
	if f3 & 0x01: return 4
	if f3 & 0x02: return 8
	if f3 & 0x20: return 16
	return 0


## VisualEffect (0x4C): subtype 7 = an NPC's quest indicator changed (SendNPCsQuestEffect).
func _visual_effect(d: Dictionary) -> void:
	if int(d.effect) != 7:
		return
	var st: NpcState = by_oid.get(int(d.oid))
	if st:
		st.spawn["quest"] = int(d.value)
		quest_marks_changed.emit()


signal quest_marks_changed


## The NPCCreate packet's flags as the database's eFlags (what Npc / NamePlates read).
func _packet_flags(f: int, f2: int) -> int:
	var flags := 0
	if f & 0x01: flags |= 0x01                                  # ghost
	if f2 & 0x04: flags |= 0x02                                 # stealthed
	if f2 & 0x02: flags |= 0x04                                 # don't show the name
	if f2 & 0x01: flags |= 0x08                                 # can't target
	if f & 0x10: flags |= 0x10                                  # peace
	if f & 0x20: flags |= 0x20                                  # flying
	if f & 0x04: flags |= 0x40                                  # torch
	return flags


func _update_npc(st: NpcState, d: Dictionary) -> void:
	var f := int(d.flags)
	var renamed := String(st.spawn.name) != String(d.name) or String(st.spawn.get("guild", "")) != String(d.guild)
	st.spawn["name"] = String(d.name)
	st.spawn["guild"] = String(d.guild)
	st.spawn["realm"] = f >> 6
	st.spawn["level"] = int(d.level) & 0x7F
	st.level = int(d.level) & 0x7F
	st.spawn["quest"] = _quest_indicator(d)
	if int(d.get("flags3", 0)) & 0x40:                          # (a gamebot / companion: see _add_npc)
		st.spawn["player_like"] = true
	# its flags change while you watch it (GameNPC.Flags sends it again): a monster that hides until its helpers die
	# or sleeps by day gets "no name / can't be targeted / peaceful" and loses them again. They were read only when it
	# first appeared, so a hidden one kept its name and could be targeted (tester 0.5: "NPC invisible - Snarls": the
	# name over nothing), and one that came back stayed nameless and untargetable. The stealth bit is stealth_look's.
	var was := int(st.spawn.get("flags", 0))
	var now := (_packet_flags(f, int(d.get("flags2", 0))) & ~0x02) | (was & 0x02)
	if now != was:
		st.spawn["flags"] = now
		if st.view and is_instance_valid(st.view):
			if now & Npc.FLAG_CANTTARGET and st.view == target:
				clear_target()
			if (now ^ was) & (Npc.FLAG_GHOST | Npc.FLAG_CANTTARGET):   # its look and its click shape are built once:
				drop_view_keep_target(st)                             # drawn again, as for a new model (still your
																	# target once rebuilt - not when it became
																	# untargetable: cleared just above)
	# a gamebot stealthing / coming out: the server sends it again with its STEALTH flag (GameNPC.Flags) to everyone
	# who can still see it - those who can't detect it get it removed instead
	st.stealth_look = (int(d.get("flags2", 0)) & 0x04) != 0
	var p := scene_pos(float(d.x), float(d.y), float(d.z))
	if st.pos.distance_to(p) > SNAP_M:
		st.pos = p
		if _mover.has(st):
			_mover[st]["sy"] = p.y
		_ground(st)
	if renamed and st.view and is_instance_valid(st.view):        # its name plate shows the new name
		for l in st.view.get_meta("plate", []):
			(l as Node).queue_free()
		st.view.set_meta("plate", [])
		st.view.set_meta("plate_shown", false)


## The spell log's FACE lines (owner 2026-10-31: in True 1.65 "bots are facing away from their targets and meleeing"):
## an update that has a living standing in a fight (speed 0, a target) with the server's heading more than 90 degrees
## from its target - the heading, the bearing to the target and their difference; at most one line per living per 10 s.
var _face_noted := {}


func _note_facing(st: NpcState, oid: int, target: int, heading: int, speed: float) -> void:
	if target == 0 or speed != 0.0 or not st.alive:
		return
	var tp := Vector3.INF
	var tst: NpcState = by_oid.get(target)
	if tst:
		tp = tst.pos
	elif target == Server.me_oid and viewer and viewer.player:
		tp = viewer.player.global_position
	if tp == Vector3.INF:
		return
	var to := tp - st.pos
	to.y = 0.0
	if to.length() < 0.3:
		return
	var face := Server.yaw_of(heading)
	var bearing := atan2(to.x, to.z)
	var off := absf(rad_to_deg(angle_difference(face, bearing)))
	var now := Time.get_ticks_msec()
	if off <= 90.0 or now - int(_face_noted.get(oid, -100000)) < 10000:
		return
	_face_noted[oid] = now
	_slog("FACE  %s -> %s  heading %d  off by %d deg  %.1f m apart" % [_who(oid), _who(target), heading, int(off), to.length()])


func _move(d: Dictionary) -> void:
	if door_oids.has(int(d.oid)):                                  # a door's health (keep doors under attack)
		var info: Dictionary = doors.get(door_oids[int(d.oid)], {})
		info["health"] = int(d.health)
		if target_door == int(d.oid):
			PlayerData.target["health"] = float(d.health) / 100.0
			PlayerData.target_changed.emit()
		return
	var st: NpcState = by_oid.get(int(d.oid))
	if st == null:
		st = _revive_parked(int(d.oid))
	if st == null:
		_note_unknown(int(d.oid), "update", _zone_pos(int(d.zone), int(d.x), int(d.y), int(d.z)))
		_request_object(int(d.oid))
		return
	var p := _zone_pos(int(d.zone), int(d.x), int(d.y), int(d.z))
	if p == Vector3.INF:
		return                                                  # (not seen: a place we can't draw keeps nothing alive)
	st.seen_at = Time.get_ticks_msec()
	var mv: Dictionary = _mover.get(st, {})
	mv["srv_pos"] = p                                           # where the server has it (a rider: checked by _seat_riders)
	mv["srv_at"] = st.seen_at
	mv["flying"] = (int(d.flags) & 0x20) != 0 and st.alive    # (a dead flier lies on the ground)
	mv["water"] = (int(d.flags) & 0x10) != 0                    # the server's "underwater" (npc.IsUnderwater)
	mv["sy"] = p.y                                              # the server's Z: every height is found from it (_ground)
	mv["speed"] = float(int(d.speed))                           # (before _ground: a mover goes on the ground)
	mv["dest"] = null                                           # (before _ground too: a ridden steed's leg height)
	if int(d.tx) != 0 or int(d.ty) != 0:
		var dp := _zone_pos(int(d.tzone), int(d.tx), int(d.ty), int(d.tz))
		if dp != Vector3.INF:
			mv["dest"] = dp
	_mover[st] = mv
	var ridden := _ridden(st)
	# a ridden steed at 37 m/s is a few metres off the server's place at every update: snapping it there (SNAP_M) made
	# the mount and its rider jump; it eases back instead, unless it is really lost (two seconds' travel)
	var snap := maxf(SNAP_M, float(int(d.speed)) * 0.025 * 2.0) if ridden else SNAP_M
	var drawn_before := st.pos                                    # (the death log: where it was drawn before this update)
	# a seated rider stays in the saddle (_seat_riders puts it there every frame; its own update - the horse's server
	# place - only feeds the ride check); moved here it showed a frame off the horse at each update
	var seated := _riders.has(int(d.oid)) and st.ride_clip != ""
	if seated:
		pass
	elif st.pos.distance_to(p) > (snap if not _close_friend(int(d.oid)) else FRIEND_SNAP_M):
		st.pos = p                                              # really lost: there at once
		mv["err"] = Vector3.ZERO
		mv["ease"] = Vector3.ZERO
	elif ridden:
		# a ridden steed is never stepped back toward the server's place (server chat 2026-11-01: the route horse moved
		# at 45-75% of its packet speed on dense route points and stalled ~1.5 s now and then - the 25% lerp jumped it
		# back 10-15 times a second, up to 5-8 m after a stall: rubber-banding): the gap is kept and _move_ridden
		# paces it off - slower or up to 50% faster along its way, never backwards
		var err := p - st.pos
		err.y = 0.0
		mv["err"] = err
	else:
		# close: eased into the server's place over a moment (_physics_body), not jumped half the way at each update
		# nor put there when it stops (reset day C13, 2026-11-05: in lag the updates come in bursts and companions
		# snapped onto you)
		var e := p - st.pos
		e.y = 0.0
		mv["ease"] = e
	if not seated and not (ridden and String(st.info.get("figure", "")).to_lower() in FLIER_FIGURES):
		_ground(st)
	mv["heading"] = Server.yaw_of(int(d.heading))             # (the server's own facing: _move_ridden's turns)
	if not ridden or float(d.speed) == 0.0:
		st.yaw = Server.yaw_of(int(d.heading))
	# (a ridden steed on the move is turned by _move_ridden alone: pulling it toward the update's heading, which may be
	# a stale leg's, fought its steering)
	mv["target"] = int(d.target)
	_note_facing(st, int(d.oid), int(d.target), int(d.heading), float(d.speed))
	# the server's attack state (ObjectUpdate's target: > 0 while it attacks - PacketLib168, "enables the NPC's attack
	# state"): once a living's updates have carried a target, one without ends its fight at once, as the old client
	# put the weapons away (owner 2026-10-17: dread commanders, boneguards kept them out several seconds after - the
	# 6 s after its last blow ran on). One whose updates never carry a target keeps that 6 s (a bot bard's drum)
	if int(d.target) != 0:
		mv["saw_target"] = true
	elif bool(mv.get("saw_target", false)):
		mv["saw_target"] = false
		st.combat_until = 0
	var hp := int(d.health)
	_death_note(st, d, p, hp, drawn_before)
	_set_health(st, hp)
	if int(d.oid) == pet_oid and not PlayerData.pet.is_empty():   # your pet's health on the pet window
		PlayerData.pet["health"] = st.health
		PlayerData.pet_changed.emit()


## Death position log (2026-10-30, owner: a dead companion's / gamebot's body shows farther away than where it
## died): for a character figure (a gamebot, a companion), the last update before its death (position, speed,
## destination), where its body is drawn when it dies, and every update for 15 s after - user://death_log.txt (the
## packet's own zone units next to the drawn place, so the server's log can be matched).
func _death_note(st: NpcState, d: Dictionary, p: Vector3, hp: int, drawn_before: Vector3) -> void:
	if not st.info.has("race"):
		return
	var mv: Dictionary = _mover.get(st, {})
	var line := "zone %d (%d, %d, %d) speed %d dest (%d, %d) health %d | drawn at %s before it (%.1f m off), now %s (%.1f m off)" % [
			int(d.zone), int(d.x), int(d.y), int(d.z), int(d.speed), int(d.tx), int(d.ty), hp,
			str(drawn_before.snapped(Vector3.ONE * 0.1)), drawn_before.distance_to(p),
			str(st.pos.snapped(Vector3.ONE * 0.1)), st.pos.distance_to(p)]
	mv["last_upd"] = line
	if not st.alive and Time.get_ticks_msec() < int(mv.get("death_log_until", 0)):
		_death_log("%s (oid %d) dead, update: %s" % [String(st.spawn.name), int(st.spawn.get("oid", 0)), line])


func _death_log(text: String) -> void:
	var t := Time.get_datetime_string_from_system()
	print("[death] ", t, " ", text)
	var f := FileAccess.open("user://death_log.txt", FileAccess.READ_WRITE if FileAccess.file_exists("user://death_log.txt") else FileAccess.WRITE)
	if f:
		f.seek_end()
		f.store_line("%s %s" % [t, text])


func _set_health(st: NpcState, pct: int) -> void:
	var was := st.alive
	var fresh := bool(_mover.get(st, {}).get("fresh", false))  # (reset day C7: the first update of one just sent)
	if fresh:
		_mover[st].erase("fresh")
	st.health = pct / 100.0
	st.alive = pct > 0
	if was and not st.alive:
		if st.info.has("race"):                                 # (the death position log: _death_note)
			var mv0: Dictionary = _mover.get(st, {})
			mv0["death_log_until"] = Time.get_ticks_msec() + 15000
			_mover[st] = mv0
			_death_log("%s (oid %d) DIES, body at %s - the last update (this one if it carried the death): %s" % [
					String(st.spawn.name), int(st.spawn.get("oid", 0)), str(st.pos.snapped(Vector3.ONE * 0.1)),
					String(mv0.get("last_upd", "none"))])
		st.mode = NpcState.Mode.DEAD
		st.corpse_left = 1e9                                    # the body stays until the server removes it
		var mvd: Dictionary = _mover.get(st, {})
		mvd["dead_at"] = Time.get_ticks_msec()                  # (... or DEAD_BODY_MS: _drop_stale)
		_mover[st] = mvd
		_interrupt(int(st.spawn.get("oid", 0)), false)          # its cast's hand glows go with it (no fizzle)
		var mv: Dictionary = _mover.get(st, {})
		if bool(mv.get("flying", false)):                       # a flier's body comes down to the ground (owner
			mv["flying"] = false                                 # 2026-10-16: dead fliers hung in the air)
			_ground(st)
		if st.view:
			(st.view as Npc).play_death(not fresh, fresh)       # (sent already dead: no death replayed, no cry)
	elif not was and st.alive:
		st.mode = NpcState.Mode.IDLE


func _ground(st: NpcState) -> void:
	var mv: Dictionary = _mover.get(st, {})
	if bool(mv.get("flying", false)):
		return
	# Every height is found from the server's own Z for it (its last update), never from where it is drawn now
	# (owner 2026-10-14: bots stood on each other and up in a pine tree): the floor pick looks 1.6 m (64 units) above the
	# height it starts from, so starting from the drawn height let a walker that met a tree, a fixture or a rock ratchet up
	# it 1.6 m at a time, tick after tick - the server's next update only pulled it halfway back.
	var ref := float(mv.get("sy", st.pos.y))
	# a ridden steed on the move (server chat 2026-11-01: a route horse gets one update per leg, so the server's Z was
	# the leg's start for the whole leg - a leg climbing a bridge ramp over 64 units started the pick under the deck,
	# and the horse dipped to the river bed at Prydwen Bridge): its height follows the leg, from the update's Z to its
	# destination's by how far along it has come. Still the server's heights, never the drawn one (no ratchet).
	var dest = mv.get("dest")
	if dest is Vector3 and float(mv.get("speed", 0.0)) > 0.0 and mv.has("srv_pos") and _ridden(st):
		var from: Vector3 = mv.srv_pos
		var leg := Vector2(dest.x - from.x, dest.z - from.z).length()
		if leg > 0.5:
			var done := Vector2(st.pos.x - from.x, st.pos.z - from.z).length()
			ref = lerpf(ref, float(dest.y), clampf(done / leg, 0.0, 1.0))
	var at := Vector3(st.pos.x, ref, st.pos.z)
	# in deep water (owner 2026-10-14: companion bots stood on top of the water): the server holds a swimmer at the
	# surface (AutonomousNavigationSurface) and flags it underwater; it swims there - your own swim height
	# (Player.SWIM_FLOAT) - unless a floor above the water is under it (a bridge, a pier). A creature the server keeps
	# deep down (a water beetle) stays at its own depth.
	var w := _water_at(at)
	if w > -INF and w - _grid_at(at) > Player.SWIM_DEPTH and (bool(mv.get("water", false)) or ref < w + 0.5):
		var f := floor_at(at)
		if f <= w:
			st.swimming = true
			# a character (a race figure: players, gamebots, companions) swims at the surface wherever the server has it
			# - 1.65 has no diving (owner 2026-10-17: companions following you over a lake walked its bed, drawn far
			# below you and the gamebots); a creature the server keeps deep down (a water beetle) stays at its depth
			var character := st.info.has("race")
			st.pos.y = w - Player.SWIM_FLOAT if character or ref > w - 1.5 else ref
			return
	st.swimming = false
	# the drawn surface under the server's Z: the ground, or a building floor / porch / bridge just below it (the
	# ground alone pulled indoor NPCs down through house floors - owner 2026-10-11: merchants sunk into the floor)
	var g := floor_at(at)
	# a walker the server has far above everything under it is on the ground (owner 2026-10-15: stable masters' route
	# horses galloping at treetop height): the server moves along a path in straight lines between its points, and
	# the horse routes' points sit ~65 m apart, on the ground - over a dip the line runs up to 50 m in the air. Only a
	# mover: one standing still keeps the server's Z (an upper floor the drawn world has no floor for).
	if g > -INF and ref - g >= 4.0 and float(mv.get("speed", 0.0)) > 0.0:
		st.pos.y = g
		return
	st.pos.y = g if g > -INF and absf(g - ref) < 4.0 else ref  # the server's Z, on the drawn ground where they agree


## kind: the server's RemoveObject type - 0 a dead NPC (its body stays a while: Npc.make_corpse), 1 a living NPC,
## 2 a player.
func _remove(oid: int, park := true, kind := 1, why := "") -> void:
	if door_oids.has(oid):
		doors.erase(door_oids[oid])
		door_oids.erase(oid)
		if target_door == oid:
			target_door = 0
			PlayerData.set_target({})
		return
	if objects.has(oid):
		var o: Node3D = objects[oid]
		objects.erase(oid)
		if target_object == oid:                              # (a gravestone prayed at, loot picked up)
			target_object = 0
			PlayerData.set_target({})
		if is_instance_valid(o):
			o.queue_free()
		return
	var st: NpcState = by_oid.get(oid)
	if st == null:
		return
	if kind == 0 and st.alive:
		_set_health(st, 0)                                     # removed dead without a health update first (a pet's,
															# a spell's, another's kill): dead all the same - attack
															# mode on it ends (owner 2026-10-14)
	by_oid.erase(oid)
	_mover.erase(st)
	_dropped[oid] = [String(st.spawn.get("name", "")), why if why != "" else ("server removed it (type %d)" % kind),
			Time.get_ticks_msec(), st.view != null and is_instance_valid(st.view), park and st.alive and st.view != null]
	if st == _retarget:                                         # your target, gone while its view was drawn again
		clear_target()
	if st.view:
		if st.view == target:
			clear_target()
		if kind == 0 and st.view is Npc and is_instance_valid(st.view):
			(st.view as Npc).make_corpse()                    # (frees itself once it has sunk)
		elif park and st.alive and is_instance_valid(st.view):
			_park(oid, st)
		else:
			st.view.queue_free()
		st.view = null
	states.erase(st)
	var views := {}
	for i in states.size():                                     # indices are the views' keys
		var s: NpcState = states[i]
		s.index = i
		if s.view:
			views[i] = s.view
	active = views


func _equip(d: Dictionary) -> void:
	var oid := int(d.oid)
	var rows := []
	for it in d.get("items", []):
		rows.append({"slot": int(it.slot), "model": int(it.model), "color": int(it.get("color", 0)),
				"effect": int(it.get("effect", 0)), "emblem": int(it.get("emblem", 0)),     # (a cloak / shield's guild emblem)
				"extension": int(it.get("extension", 0))})                 # (an armour piece's mesh: Fig3Figure.item_armor)
	var st: NpcState = by_oid.get(oid)
	var gear := {"hood": (int(d.get("hood", 0)) & 1) != 0, "cloak_hidden": (int(d.get("hidden", 0)) & 1) != 0,
			"helm_hidden": (int(d.get("hidden", 0)) & 2) != 0}
	# the same gear again (the server sends it with every create - a living coming back into view): nothing to redo
	var same: bool = data.equipment.get("srv%d" % oid) == rows and (st == null or st.spawn.get("gear") == gear)
	data.equipment["srv%d" % oid] = rows
	if st:                                                         # its cloak hood and hidden cloak / helm (/hood ...)
		st.spawn["gear"] = gear
	var ws := int(d.get("weapon_slots", 0xFF))
	if same:
		# the same gear, maybe another weapon set active (a bow drawn): only the weapons hang again
		if st and int(st.spawn.get("weapon_slots", -1)) != ws:
			if st.view and st.view.has_method("set_weapon_slots"):
				st.view.set_weapon_slots(ws)
			else:
				st.spawn["weapon_slots"] = ws
		return
	if st:
		st.spawn["weapon_slots"] = ws
	if st and st.view and is_instance_valid(st.view) and st.view is Npc and (st.view as Npc).redress():
		return                                                  # (dressed again in place: no blink - reset day C14)
	if st and st.view:                                          # built again with the new gear (your target again
		drop_view_keep_target(st)                               # once rebuilt: NpcManager._retarget)


## ModelChange (0xDB): a living takes another model - a necromancer's shade (822), a berserker's Vendo form, illusions,
## a companion's or bot's too (owner 2026-10-11: companion necromancers stayed human). Its view is made again with
## the new model; yours morphs (Player.morph).
func _model_change(d: Dictionary) -> void:
	var hair_bits := _split_model(d)
	var oid := int(d.oid)
	var info := _model_info(int(d.model) & 0x7FFF)
	# (in the spell log: a necromancer's shade 822 and back - owner 2026-10-31: gamebot necromancers with pets out
	# walked around unshaded in True 1.65)
	_slog("MODEL %s  -> %d  was %s  view=%s" % [_who(oid), int(d.model), String((by_oid.get(oid).spawn if by_oid.has(oid) else {}).get("model", "?")),
			"yes" if _view_of(oid) else "no"])
	if oid == Server.me_oid:
		if viewer and viewer.player:
			viewer.player.morph(info)
		return
	var st: NpcState = by_oid.get(oid)
	if st == null:
		return
	# the model and the size come apart (a size-only change - a shrink / growth spell - sends the same model): a new
	# size alone is drawn too (it returned here before, so the new size never showed)
	var resized := int(d.get("size", 0)) > 0 and int(d.size) != int(st.spawn.get("size", 50))
	if String(st.spawn.get("model", "")) == str(int(d.model)) and not resized:
		return
	st.spawn["model"] = str(int(d.model))
	if hair_bits > 0:
		st.spawn["hair_index"] = hair_bits
	if int(d.get("size", 0)) > 0:
		st.spawn["size"] = int(d.size)
	st.info = info
	# drawn again with the new model / size (the size is in the figure's scale, its hover, click box and name plate,
	# all set when it is built). Your target stays your target (owner 2026-11-11: a minor changeling, Snarls, a
	# necromancer's shade lost it - name plate, health bar): the new view becomes the target again when it is built,
	# without a new target sent - the server never let go of it
	drop_view_keep_target(st)


func _death(oid: int) -> void:
	if oid == Server.me_oid:
		if viewer and viewer.player:
			if not viewer.player.dead and viewer.player.sounds:
				viewer.player.sounds.event("die")
			viewer.player.die()
			if viewer.ui:
				viewer.ui.show_release(true)                    # the death window (RELEASE sends /release)
		return
	var st: NpcState = by_oid.get(oid)
	if st:
		_set_health(st, 0)


## The mover: between the server's updates each moving living walks on toward its destination (or along its heading)
## at the speed the server gave - no thinking of its own.
## Livings the server no longer shows (owner 2026-10-14: companions dismissed long ago still stood where they were left,
## client-side dummies after a death, a release or a teleport): the server re-sends every NPC in your range every
## world_npc_update_interval (5 s) and simply stops once one is out of range (6,000 units) or gone - it sends no
## RemoveObject then (ClientService.UpdateNpcs). The old client dropped what wasn't updated any more; so does this:
## no word of it for STALE_MS and it goes.
const STALE_MS := 15000
const DEAD_BODY_MS := 45000                    # a dead monster's body at most this long (reset day C9: 30-60 s)
var _stale_check := 0.0


func _mark_seen(oid: int) -> void:
	var st: NpcState = by_oid.get(oid)
	if st:
		st.seen_at = Time.get_ticks_msec()


func _drop_stale(delta: float) -> void:
	_stale_check -= delta
	if _stale_check > 0.0:
		return
	_stale_check = 2.0
	var now := Time.get_ticks_msec()
	var gone := []
	var bodies := []
	for oid in by_oid:
		var st: NpcState = by_oid[oid]
		if st.alive and now - st.seen_at > STALE_MS and int(oid) != pet_oid:
			gone.append(int(oid))
		elif not st.alive and int(oid) != pet_oid:
			# a body the server's removal never reached us for (reset day C9, 2026-11-05: an untargetable dead wolf
			# lay in Avalon Marsh for good): a monster's body goes DEAD_BODY_MS after its death; a character's (a
			# gamebot or companion waiting for a rez - the server keeps sending those) once the server stops
			var died := int(_mover.get(st, {}).get("dead_at", now))
			if (not st.info.has("race") and now - died > DEAD_BODY_MS) or now - st.seen_at > STALE_MS:
				bodies.append(int(oid))
	for oid in gone:
		_remove(oid, true, 1, "no word from the server for %d s (stale drop)" % (STALE_MS / 1000))
	for oid in bodies:
		_remove(oid, false, 0, "a dead body kept past its time (body drop)")    # (sinks into the ground and goes)
	if housing and player:                                  # the houses the server stopped sending (it never removes
		var me: Vector3 = Server.to_region(_current_zone(), player.global_position)   # one leaving range)
		housing.cull(me.x, me.y)


## The server's place reached over a moment (reset day C13): EASE_RATE of the gap a second (about 90% in 0.4 s).
## Further off than SNAP_M (FRIEND_SNAP_M for your companions, pet and group) it is put there at once.
const EASE_RATE := 6.0
const FRIEND_SNAP_M := 25.0


func _close_friend(oid: int) -> bool:
	if oid == 0:
		return false
	if oid == pet_oid:
		return true
	for m in Server.group_members:
		if int(m.get("oid", 0)) == oid:
			return true
	return _companion_hair_of(oid) >= 0


## The rest of an update's gap walked off (true while it is still more than a step away).
func _ease(s: NpcState, mv: Dictionary, delta: float) -> bool:
	var e: Vector3 = mv.get("ease", Vector3.ZERO)
	if e == Vector3.ZERO:
		return false
	if e.length() < 0.01:
		s.pos += e
		mv["ease"] = Vector3.ZERO
		_ground(s)
		return false
	var part := e * (1.0 - exp(-EASE_RATE * delta))
	s.pos += part
	mv["ease"] = e - part
	_ground(s)
	return e.length() > 0.3


func _physics_body(delta: float) -> void:
	_drop_stale(delta)
	_sweep_gathers()
	var now_ms := Time.get_ticks_msec()
	for st in _mover:
		var s: NpcState = st
		var mv: Dictionary = _mover[st]
		var speed := float(mv.speed)
		s.server_speed_mps = speed * 0.025
		if not s.alive:
			continue
		if s.ride_clip != "":
			continue                                            # riding: the steed carries it (_seat_riders)
		var easing := _ease(s, mv, delta)
		if speed <= 0.0:
			if easing:                                          # (still walking the last of the way to its place)
				s.mode = NpcState.Mode.WALK
				s.running = false
				continue
			s.mode = NpcState.Mode.FIGHT if int(mv.target) != 0 or now_ms < s.combat_until else NpcState.Mode.IDLE
			s.running = false
			s.fighting = int(mv.target) != 0 or now_ms < s.combat_until
			if int(mv.target) != 0:
				_face_target(s, int(mv.target), delta)
			continue
		var step := speed * 0.025 * delta
		var dest = mv.dest
		if _ridden(s):
			_move_ridden(s, mv, step, delta)
			continue
		if dest is Vector3:
			var to: Vector3 = dest - s.pos
			to.y = 0.0
			if to.length() <= step:
				s.pos = Vector3(dest.x, s.pos.y, dest.z)
				mv["speed"] = 0.0
			else:
				s.pos += to.normalized() * step
				s.yaw = atan2(to.x, to.z)
		else:
			s.pos += Vector3(sin(s.yaw), 0.0, cos(s.yaw)) * step
		_ground(s)
		s.mode = NpcState.Mode.WALK
		s.running = speed >= RUN_UNITS
		s.fighting = int(mv.target) != 0 or now_ms < s.combat_until   # chasing its target: weapons stay drawn
	_seat_riders()


## A living standing in a fight turns to its target, as the original client turned fighters itself (server protocol
## 2026-10-31: the server turns an NPC once when its attack starts; a gamebot that then steps to a flank / behind spot
## kept its walk-in heading - owner: "bots are facing away from their targets and meleeing"). Within 30 m, turned
## smoothly; the server's own heading still comes with every update.
func _face_target(s: NpcState, target: int, delta: float) -> void:
	var tp := Vector3.INF
	var tst: NpcState = by_oid.get(target)
	if tst:
		tp = tst.pos
	elif target == Server.me_oid and viewer and viewer.player:
		tp = viewer.player.global_position
	if tp == Vector3.INF:
		return
	var to := tp - s.pos
	to.y = 0.0
	var d := to.length()
	if d < 0.2 or d > 30.0:
		return
	s.yaw = lerp_angle(s.yaw, atan2(to.x, to.z), minf(1.0, delta * 8.0))


## A ridden steed between the server's updates (owner 2026-10-17: stable horses jittered beside their riders, flights
## turned wildly): it never stops at its next path point - it runs on along its way until the server says it stopped -
## and never turns back toward a point it has already passed (that flipped it round); it turns smoothly. A flying
## mount (its figure a gryphon, amphitere or dragonfly) flies at the server's height, eased; a horse runs on the ground.
const FLIER_FIGURES := ["gryphon", "amphitere", "dragonfly", "dfly"]


func _move_ridden(s: NpcState, mv: Dictionary, step: float, delta: float) -> void:
	var dest = mv.dest
	var aim := s.yaw
	if dest is Vector3:
		var to: Vector3 = dest - s.pos
		to.y = 0.0
		var ahead := Vector3(sin(s.yaw), 0.0, cos(s.yaw))
		if to.length() > step and to.normalized().dot(ahead) > 0.0:
			aim = atan2(to.x, to.z)                            # still ahead: steer for it
		elif to.length() > step and mv.has("heading"):
			# behind: an overshoot (the server still faces the old leg - left alone), or a real turn of more than 90
			# degrees, the server already facing the next point (owner 2026-11-03: N Tir na Nog -> Druim Ligen turns
			# 119 degrees and the horse slid ~55k units sideways facing east; 27 routes turn over 90 degrees)
			var srv := Vector3(sin(float(mv.heading)), 0.0, cos(float(mv.heading)))
			if to.normalized().dot(srv) > 0.5:
				aim = atan2(to.x, to.z)
	# still turning (more than 25 degrees to go - a sharp bend of the route): the gap to the side is left to the turn,
	# not slid off sideways (owner 2026-11-06: Mularn -> Svasud Faste, the horse overshot a 90-degree bend and slid
	# sideways back onto the route); once it faces its way the gap is ahead of it and paced off
	var turning := absf(angle_difference(s.yaw, aim)) > deg_to_rad(25.0)
	s.yaw = lerp_angle(s.yaw, aim, minf(1.0, delta * 6.0))
	# the gap to the server's place (_move keeps it): the part along its way is paced off (step + up to 1 s of it per
	# second, never below 0 or above 1.5 steps), the part to the side eased in
	var ahead := Vector3(sin(s.yaw), 0.0, cos(s.yaw))
	var err: Vector3 = mv.get("err", Vector3.ZERO)
	err.y = 0.0
	var along := err.dot(ahead)
	var side := err - ahead * along
	var adv := clampf(step + along * minf(1.0, delta), 0.0, step * 1.5)
	var fix_side := Vector3.ZERO if turning else side * minf(1.0, delta * 3.0)
	s.pos += ahead * adv + fix_side
	mv["err"] = ahead * (along - (adv - step)) + (side - fix_side)
	if String(s.info.get("figure", "")).to_lower() in FLIER_FIGURES:
		s.pos.y = lerpf(s.pos.y, float(mv.get("sy", s.pos.y)), minf(1.0, delta * 4.0))
	else:
		_ground(s)
		# over a rise the server's straight line between route points runs under the hill (owner 2026-10-17: Huginfell
		# to Raumarik, the horse sank into the slopes): a ridden walker stays on the land, where _ground only pulled
		# one down from a line in the air
		var grid := _grid_at(s.pos)
		if grid > -INF and s.pos.y < grid - 0.3:
			var f := floor_at(Vector3(s.pos.x, grid, s.pos.z))
			s.pos.y = f if f > -INF and f >= grid - 0.3 else grid
	_gallop(s)
	s.mode = NpcState.Mode.WALK
	s.running = true


## The old server's con table (npcs.json "con"); without it the level difference.
func con_level(player_level: int, npc_level: int) -> int:
	if _con.is_empty() or player_level < 0 or player_level >= _con.size():
		return clampi(npc_level - player_level, -3, 3)
	var row: Array = _con[player_level]
	return int(row[npc_level]) if npc_level >= 0 and npc_level < row.size() else 3


# ---------------------------------------------------------------- you and the server

## Buying / selling / appraising (PlayerBuyRequestHandler & co. act on your TARGET, silently when it isn't the merchant -
## owner 2026-10-30: BUY did nothing at the inn's arrow merchant): the merchant whose window is open is targeted again
## first if you have targeted something else since (your companion, a traveler). The request follows it on the same
## connection, so the server sees the new target first.
func target_for_trade(oid: int) -> void:
	if oid == 0 or Server.client == null:
		return
	if target and is_instance_valid(target) and int(target.spawn.get("oid", 0)) == oid:
		return
	if target_object == oid and (target == null or not is_instance_valid(target)):
		return                                                 # (a ground object's window - a lot marker: targeted)
	var st: NpcState = by_oid.get(oid)
	if st and st.view and is_instance_valid(st.view) and st.view is Npc:
		select(st.view as Npc)
	else:
		Server.client.call("Target", oid, 0x8000 | 0x6000)


## Targeting on the server, as the old client did: "You target [X]." here, the examine line from the server (the
## examine bit), the in-view bits so it doesn't answer "Target is not in view."
func select(n: Npc) -> void:
	if n == null or not (n.state.alive or n.rez_target()):   # (a dead bot / companion stays targetable: to resurrect)
		return
	target = n
	_retarget = null
	target_object = 0
	var nm := String(n.spawn.name)
	var lower := nm.length() > 0 and nm[0] == nm[0].to_lower()
	if not _server_chose_target:                           # the server already said "You target ..."
		PlayerData.message.emit(("You target the [%s]." % nm) if lower else ("You target [%s]." % nm), "system")
	PlayerData.set_target({"name": nm, "level": n.state.level, "con_color": n.con_color(PlayerData.level),
			"health": n.state.health, "guild": String(n.spawn.get("guild", ""))})
	if Server.client:
		Server.client.call("Target", int(n.spawn.get("oid", 0)), 0x8000 | 0x6000)


func clear_target() -> void:
	target_door = 0
	target_object = 0
	super.clear_target()
	if Server.client and Server.playing:
		Server.client.call("Target", 0, 0)


var last_interact_oid := 0                  # the NPC you last right-clicked (a merchant whose window then opens)


func interact(n: Npc) -> void:
	if n == null or Server.client == null:
		return
	last_interact_oid = int(n.spawn.get("oid", 0))
	var r := Server.to_region(_current_zone(), player.global_position)
	Server.client.call("Interact", int(n.spawn.get("oid", 0)), int(r.x), int(r.y))


## An NPC talked to again by its object id (the Realm Exchange broker, to give it back your moves - ExchangeWindow).
func interact_oid(oid: int) -> void:
	if oid <= 0 or Server.client == null or player == null:
		return
	last_interact_oid = oid
	var r := Server.to_region(_current_zone(), player.global_position)
	Server.client.call("Interact", oid, int(r.x), int(r.y))


func update_views(max_build: int) -> void:
	super.update_views(max_build)
	var now := Time.get_ticks_msec()
	for oid in _parked.keys():                                   # parked too long: let go
		if now - int(_parked[oid][6]) > PARK_S * 1000.0:
			_drop_parked(oid)
	var ts := target_state()                                     # (also while its view is drawn again)
	if ts:
		PlayerData.target["health"] = ts.health


func _message(d: Dictionary) -> void:
	var t := int(d.type)
	if t == 0x64:                                       # CT_SocialInterface: the social window's data, not chat
		_social(String(d.text))
		return
	var kind := String(CHAT_KINDS.get(t, "system"))
	var text := String(d.text)
	if text.strip_edges().is_empty():
		# (owner 2026-10-29: empty gaps in the combat box) the server sends a spell's "others see" line even when the
		# spell has none - every song (Motivational Chant, Song of Renewal ...) on every pulse on every group member,
		# through MessageToCaster, which has no empty check. The original client printed nothing for them.
		return
	if bool(d.get("popup", false)) and viewer and viewer.ui and viewer.ui.npc_dialog:
		# an NPC talking to you (SayTo -> the popup window): its words in the NPC window, [keywords] clickable
		var who := String(PlayerData.target.get("name", ""))
		viewer.ui.npc_dialog.say("srv%d" % _target_oid(), who, text)
		PlayerData.message.emit(text, "npc")
		return
	if t >= 0xC8 and t <= 0xCB:                                 # screen centre (zone names, warnings)
		if viewer and viewer.ui and viewer.ui.has_method("center_message"):
			viewer.ui.center_message(text, t == 0xC9 or t == 0xCB)      # (the Smaller pair: area descriptions)
		if t < 0xCA:
			return
		kind = "system"
	PlayerData.message.emit(text, kind)


## The server's social-window lines (CT_SocialInterface - the old client filled its social window with them; they were
## printed raw: 'N,0,0,1 day,"The forces of Hibernia have captured Caer Benowyc!"'): /friend window's friends
## ("TF" clears, "F,place,name,level,class,"zone or last played"") and /news ("N,type,place,when,"text"") as lists in
## the information window; the guild roster's ("TE" / "E", the alliance "TA" / "A") go to the guild window.
var _social_title := ""
var _social_lines: Array = []
var _social_due := false


func _social(text: String) -> void:
	var f := _csv(text)
	if f.is_empty():
		return
	match String(f[0]):
		"TE", "E", "TA", "A":                            # the guild window's roster (/gc who window ...)
			if viewer and viewer.ui and viewer.ui.get("guild_window"):
				viewer.ui.guild_window.receive(f)
			return
		"TF":
			_social_title = "FRIENDS"
			_social_lines = []
		"F":
			if f.size() >= 6:
				_social_title = "FRIENDS"
				var cls := Server.class_name_of(int(f[4]))
				_social_lines.append("%s  (level %s %s)  %s" % [f[2], f[3], cls, f[5]])
		"N":
			if f.size() >= 5:
				if _social_title != "NEWS":
					_social_title = "NEWS"
					_social_lines = []
				_social_lines.append("%s - %s ago" % [f[4], f[3]])
		_:
			return
	if not _social_due:                                  # the lines come in a burst: shown once it has passed
		_social_due = true
		get_tree().create_timer(0.4).timeout.connect(func():
			_social_due = false
			if viewer and viewer.ui:
				viewer.ui.show_lines(_social_title, _social_lines if not _social_lines.is_empty() else ["(none)"])
			if _social_title == "NEWS":
				_social_title = "")


## Comma-separated fields, "quoted" ones whole.
static func _csv(text: String) -> Array:
	var out := []
	var cur := ""
	var quoted := false
	for ch in text:
		if ch == "\"":
			quoted = not quoted
		elif ch == "," and not quoted:
			out.append(cur)
			cur = ""
		else:
			cur += ch
	out.append(cur)
	return out


func _status(d: Dictionary) -> void:
	# (no pain cry here: hurts come with the server's CombatAnimation - blows, spells, DoT ticks - _combat_sounds. A
	# health update also comes from gear and buffs changing your Constitution - owner 2026-10-15: a cry on equipping)
	PlayerData.max_hp = maxi(1, int(d.max_health))
	PlayerData.hp = int(d.health)
	PlayerData.health = float(d.health_pct) / 100.0
	PlayerData.max_power = int(d.max_mana)
	PlayerData.power_pts = int(d.mana)
	PlayerData.power = float(d.mana_pct) / 100.0
	PlayerData.end_pts = int(d.endurance)
	PlayerData.endurance = float(d.endurance_pct) / 100.0
	Server.max_conc = int(d.get("max_conc", 0))
	Server.conc_left = int(d.get("conc", 0))
	# the server's word on sitting (0x02): /sit, /rest, /quit's countdown sit you there; a sit it refused stands you
	var sit := (int(d.get("sitting", 0)) & 0x02) != 0
	if viewer and viewer.player and viewer.player.sitting != sit and not viewer.player.dead 			and Time.get_ticks_msec() - int(viewer.sit_changed_at) > 1500:
		viewer.player.sit(sit)
	PlayerData.changed.emit()


func _view_of(oid: int) -> Node:
	if oid == Server.me_oid and viewer:
		return viewer.player
	var st: NpcState = by_oid.get(oid)
	return st.view if st else null


func _view_call(oid: int, method: String) -> void:
	var v := _view_of(oid)
	if v and v.has_method(method):
		v.call(method)


const SPELL_RESULT := 0x14                     # CombatAnimation's result for spell damage (SpellHandler.DamageTarget)


const BOW_PREPARE := 0x3E80                     # CombatAnimation's style for a bow drawn (PacketLib186.BowPrepare)
const BOW_SHOOT := 0x3E83                       # ... and loosed (BowShoot; the stance byte = the arrow's flight time)
const ONE_DUAL := 0x3E81                        # ... a dual wielder's left weapon blow (OneDualWeaponHit)
const BOTH_DUAL := 0x3E82                       # ... both weapons (BothDualWeaponHit)


func _combat(d: Dictionary) -> void:
	for k in ["attacker", "defender"]:
		if int(d.get(k, 0)) > 0 and int(d[k]) != Server.me_oid and not by_oid.has(int(d[k])):
			_note_unknown(int(d[k]), "combat", Vector3.INF)
			_request_object(int(d[k]))
	if int(d.defender) == Server.me_oid and int(d.attacker) > 0 and int(d.attacker) != Server.me_oid:
		last_attacker = int(d.attacker)                    # (the Last Attacker key)
	var a := _view_of(int(d.attacker))
	# a bow drawn / loosed (AttackAction's ranged attack): the archer's bow clips, not a melee swing (owner 2026-10-15:
	# the bone archers swung a sword at range); the arrow's hit (a bow as the weapon) swings nothing either
	var bow_anim := int(d.style) == BOW_PREPARE or int(d.style) == BOW_SHOOT
	var ranged := int(d.weapon) > 0 and int(WeaponModels.info(int(d.weapon)).get("stance", 0)) in [5, 6, 8]
	if bow_anim:
		var shoot := int(d.style) == BOW_SHOOT
		if a is Npc:
			if shoot:
				(a as Npc).bow_release()
			else:
				(a as Npc).bow_draw()
		elif a is Player and int(d.attacker) == Server.me_oid:
			if shoot:
				(a as Player).bow_release(true)
			else:
				(a as Player).bow_draw()
		if not shoot:
			return                                     # (no target, nothing hit yet)
		if WeaponModels.stance(int(d.weapon)) in ["bow", "xbow"]:
			ArcheryVisual.launch(a as Node3D, _view_of(int(d.defender)) as Node3D, int(d.stance))
	# a dual wielder's blow (WeaponAction: OneDualWeaponHit - the left weapon -, BothDualWeaponHit): canims Att Left /
	# Att Dual (owner 2026-10-15: "all clips need to be proper ... so nothing is incorrect or using the wrong clip")
	var hand: String = {ONE_DUAL: "left", BOTH_DUAL: "dual"}.get(int(d.style), "")
	var styled := not bow_anim and hand == "" and int(d.style) > 0 and int(d.result) == 11      # a styled hit: its style animation (and chain swing)
	var style_anim := _style_anim(int(d.style)) if styled else 0
	# spell damage - a damage over time's tick, a bolt landing - only hurts the target: the caster doesn't swing
	# (owner 2026-10-14: "when a damage over time spell does damage ... the caster swings his hand like a melee
	# attack even at range")
	var spell := (int(d.result) & 0x7F) == SPELL_RESULT
	# its weapons out while it fights (owner 2026-10-15: a gamebot bard used its styles with the drum still in its hand
	# - its position packets carry no target, so it never counted as fighting)
	var ast: NpcState = by_oid.get(int(d.attacker))
	if ast and not spell:
		ast.combat_until = Time.get_ticks_msec() + 6000
		ast.fighting = true
		if a is Npc and not bow_anim and not ranged:
			(a as Npc).show_weapon_for(int(d.weapon))
	if spell or bow_anim or ranged:
		pass
	elif a is Npc:
		if styled:
			(a as Npc).play_style(style_anim)
		else:
			(a as Npc).play_attack(hand)
	elif a is Player and int(d.attacker) == Server.me_oid:
		if not styled or (a as Player).play_style(style_anim) == "":
			(a as Player).swing((a as Player).weapon_stance(), hand)
	if styled and not spell and a is Node3D:
		# the style's coloured afterimages along the swing (styles.csv: StyleTrail - the offline game's own trail)
		var body: Node = (a as Npc).model if a is Npc else (a.get("_model") if a is Player else null)
		var trail: Variant = StyleTrail.of_row(int(d.style))
		# timed to the swing playing: styles.csv's Buildup / Duration are the client's own swing's (400 of 1000 ms);
		# ours plays its clip at its own length and speed, and the trail lagged behind it - "really delayed" (owner
		# 2026-10-17). The same share of the swing, stretched to the clip that is actually playing
		var ap: AnimationPlayer = (a as Npc).anim if a is Npc else (a.get("_anim") as AnimationPlayer)
		if trail is Dictionary and ap and ap.current_animation != "":
			var secs := ap.current_animation_length / maxf(absf(ap.get_playing_speed()), 0.01)
			var full := maxf(float(trail.ms), 1.0)
			if secs > 0.05:
				trail["buildup"] = float(trail.buildup) * secs * 1000.0 / full
				trail["ms"] = secs * 1000.0
		StyleTrail.play((a as Node3D).get_parent(), StyleTrail.held(body), trail)
	var v := _view_of(int(d.defender))
	var result := int(d.result)
	var kind: String = {1: "parry", 2: "block", 3: "evade"}.get(result, "")
	if not spell and not bow_anim and result in [10, 11] and WeaponModels.stance(int(d.weapon)) in ["bow", "xbow"]:
		ArcheryVisual.embed(a as Node3D, v as Node3D)
	_combat_sounds(a, v, d, styled)
	if v is Npc:
		if kind != "":
			(v as Npc).play_defend(kind)
		elif result >= 10:
			(v as Npc).flinch()
	elif v is Player:
		if kind != "":
			(v as Player).defend(kind)
		elif result >= 10:
			(v as Player).flinch()
	var st: NpcState = by_oid.get(int(d.defender))
	if st and int(d.health) <= 100:
		_set_health(st, int(d.health))
	if st and target_state() == st:                             # (also while its view is drawn again)
		PlayerData.target["health"] = st.health
		PlayerData.target_changed.emit()


## The blow's sounds, the client's sheets as offline combat plays them (owner 2026-10-13: "no damage taken for
## players or monsters, no weapon attack sounds, no death sounds, no monster sounds"): the attacker's swing - its
## weapon's sound set (cc_weapons 'use', 'style_use' for a style) or a monster's attack cry (cc_creatures) - then
## on the defender the weapon striking it (hit_light / hit_medium by the share of health it took, style_hit) and
## its pain cry, a parried / blocked clang, an evade. Deaths cry out where the death is seen (_set_health, _death).
const WEAPONLESS := 19                          # cc_weapons.csv: a creature's bare attacks (Combat.WEAPONLESS)


func _combat_sounds(a: Node, v: Node, d: Dictionary, styled: bool) -> void:
	var ws := int(WeaponModels.info(int(d.weapon)).get("sound_set", 0)) if int(d.weapon) > 0 else 0
	var a_snd := _sounds_of(a) if (int(d.result) & 0x7F) != SPELL_RESULT else null   # (a spell: its own sounds)
	if a_snd:
		if ws > 0:
			a_snd.weapon(ws, "style_use" if styled else "use")
		else:
			a_snd.event("attack")
	var v_snd := _sounds_of(v)
	if v_snd == null:
		return
	var result := int(d.result)
	if (result & 0x7F) == SPELL_RESULT:                    # spell damage (a bolt, a DoT's tick): the target's pain only
		var sst: NpcState = by_oid.get(int(d.defender))
		var was: float = sst.health if sst else (PlayerData.health if v is Player else 1.0)
		if int(d.health) > 0:
			_pain(v, "pain_medium" if was - float(int(d.health)) / 100.0 >= 0.1 else "pain_light")
		return
	match result:
		1, 2:                                            # parried / blocked: by the defender's weapon / shield
			var dws := int(WeaponModels.info(int(d.shield)).get("sound_set", 0)) if int(d.shield) > 0 else 0
			v_snd.weapon(dws if dws > 0 else WEAPONLESS, "parried" if result == 1 else "blocked")
		3:
			v_snd.event("evade")
		10, 11:
			var st: NpcState = by_oid.get(int(d.defender))
			var before: float = st.health if st else (PlayerData.health if v is Player else 1.0)
			var after := float(int(d.health)) / 100.0
			var heavy := before - after >= 0.1
			v_snd.weapon(ws if ws > 0 else WEAPONLESS, "style_hit" if result == 11 else ("hit_medium" if heavy else "hit_light"))
			if int(d.health) > 0:
				_pain(v, "pain_heavy" if result == 11 else ("pain_medium" if heavy else "pain_light"))


## A pain cry, at most one a PAIN_MS per character (a blow and the health update after it are one hurt).
const PAIN_MS := 700


func _pain(v: Node, key: String) -> void:
	var snd := _sounds_of(v)
	if snd == null or not is_instance_valid(v):
		return
	var now := Time.get_ticks_msec()
	if now - int(v.get_meta("pain_at", -100000)) < PAIN_MS:
		return
	v.set_meta("pain_at", now)
	snd.event(key)


# ---------------------------------------------------------------- spells (the client's effects: SpellFx)
# SpellCastAnimation / SpellEffectAnimation carry the spell's client effect (spells.csv): the caster's casting style
# and hand glows while it casts, then the cast effect, the bolt flying, the hit (or resist) on the target.

var _gathers := {}                           # caster object id -> [client effect, the hand-glow handles]
var _burst := {}                             # "caster:effect" -> when its last effect packet came (msec)
const BURST_MS := 400
const RESTORE_QUIET_MS := 3000               # after PlayerInit: your restored buffs' effects are not shown (_spell_effect)


func _sounds_of(v: Node) -> CharacterSounds:
	if v is Npc:
		return (v as Npc).sounds
	if v is Player:
		return v.get("sounds")
	return null


## The spell log (owner 2026-10-19: a /spawn bonedancer's pet buffs - "didn't see shield", two casts with no
## animation): every cast and landing the server sends, with what the client did - user://spell_log.txt, the last
## SPELL_LOG_MAX lines, written every few seconds.
const SPELL_LOG_MAX := 600
var _spell_log: Array = []
var _spell_log_due := false


func _slog(line: String) -> void:
	_spell_log.append("%s %s" % [Time.get_time_string_from_system(), line])
	if _spell_log.size() > SPELL_LOG_MAX:
		_spell_log = _spell_log.slice(_spell_log.size() - SPELL_LOG_MAX)
	if not _spell_log_due and is_inside_tree():
		_spell_log_due = true
		get_tree().create_timer(3.0).timeout.connect(func():
			_spell_log_due = false
			var f := FileAccess.open("user://spell_log.txt", FileAccess.WRITE)
			if f:
				f.store_string("
".join(_spell_log) + "
")
				f.close())


func _who(oid: int) -> String:
	if oid == Server.me_oid:
		return "you"
	var st: NpcState = by_oid.get(oid)
	return ("%s#%d" % [String(st.spawn.get("name", "?")), oid]) if st else "?#%d" % oid


func _cast(d: Dictionary) -> void:
	var oid := int(d.caster)
	var v := _view_of(oid)
	var ce := int(d.spell)
	_slog("CAST  %s  %d %s  %.1fs  view=%s" % [_who(oid), ce, String(SpellFx.effect(ce).get("name", "")), int(d.get("time", 0)) / 10.0,
			"yes" if v else "NOT YET"])
	SpellFx.prefetch(ce)                                          # its effects load now, on a worker, not as it lands
	_late_cast.erase(oid)
	if v == null:
		if by_oid.has(oid) and int(d.get("time", 0)) > 0:
			_cast_late(oid, ce, int(d.time) / 10.0)
		return
	_interrupt(oid, false)
	if int(d.get("time", 0)) == 0:
		# an instant (the server sends a harmful instant's cast at 0 s - SpellHandler): the old client showed no casting
		# motion and no gathering glow, only the spell on its target (owner 2026-10-15: the Sluaghbinder's instant
		# DoTs had a little cast animation and an effect under the character) - _spell_effect lands it plainly
		_instant[oid] = [ce, Time.get_ticks_msec()]
		return
	_cast_begin(oid, v, ce, int(d.get("time", 0)) / 10.0)          # cast time in tenths of a second


func _cast_begin(oid: int, v: Node, ce: int, seconds: float) -> void:
	var effect := SpellFx.effect(ce)
	var anims: Array = effect.get("anims", [])
	if v is Player:
		(v as Player).cast_start(anims, seconds, String(effect.get("name", "")))
	elif v is Npc:
		(v as Npc).cast_start(anims, seconds)
	_gathers[oid] = [ce, SpellFx.begin(ce, v as Node3D, _sounds_of(v)),
			Time.get_ticks_msec() + int(seconds * 1000.0) + GATHER_GRACE_MS]


## Casts the server ends without a word (owner 2026-10-15: a companion's hands glowed on forever once the monster it
## was casting at died, or once it broke off the cast to follow you - no spell effect, no interrupt): the hand glow
## and the casting pose go GATHER_GRACE_MS past the cast's time, or the moment the caster moves.
const GATHER_GRACE_MS := 1500


func _sweep_gathers() -> void:
	var now := Time.get_ticks_msec()
	var done := []
	for oid in _gathers:
		var g: Array = _gathers[oid]
		var st: NpcState = by_oid.get(oid)
		var moving := st != null and float((_mover.get(st, {}) as Dictionary).get("speed", 0.0)) > 0.0
		if moving or now > int(g[2]):
			done.append(oid)
	for oid in done:
		var g: Array = _gathers[oid]
		_gathers.erase(oid)
		SpellFx.drop(g[1])
		var v := _view_of(oid)
		if v is Npc:
			(v as Npc).cast_end(false)


## A cast by a living whose view isn't built yet (owner 2026-10-15: a "/spawn necromancer" companion casts its Call
## Minor Zombie Servant the moment it appears, while its figure and gear still load on a worker - NpcManager._prepared,
## up to PREP_GIVE_UP_MS - and the cast showed no animation at all): it starts once the view is there, for the time
## left. A newer cast, the spell landing or an interrupt in between drops it.
var _late_cast := {}                        # caster oid -> msec its cast packet came


func _cast_late(oid: int, ce: int, seconds: float) -> void:
	var at := Time.get_ticks_msec()
	_late_cast[oid] = at
	var v := await _view_soon(oid, NpcManager.PREP_GIVE_UP_MS + 1500)
	if v == null or int(_late_cast.get(oid, -1)) != at:
		return
	_late_cast.erase(oid)
	var left := seconds - (Time.get_ticks_msec() - at) / 1000.0
	if left > 0.3:
		_cast_begin(oid, v, ce, left)


var _instant := {}                          # caster oid -> [client effect, msec]: a 0 s cast packet (an instant spell)
var _revived_at := -100000                  # when you last came back to life (Revive)
const REVIVE_QUIET_MS := 5000


## Resurrection illness: on a release or a resurrection the server makes you cast it on yourself (GamePlayer
## OnRevive: CastSpell 2435 / 8181, ClientEffect 3421 "Sickening Spores", no cast packet before it). The old client
## showed no casting motion for it (owner 2026-10-15: "resurrecting at a bindstone casts a cast animation of
## resurrection illness on yourself") - only its effect on you.
func _revive_sickness(d: Dictionary, now: int) -> bool:
	return int(d.caster) == Server.me_oid and int(d.target) == Server.me_oid and now - _revived_at < REVIVE_QUIET_MS


# The Mundane Poisons effects in the True 1.65 database. 873 and 2643 are also shared by cast spells,
# so those two use the normal path while a matching cast start is pending.
static func weapon_poison_impact(effect_id: int, timed_cast: bool, instant_cast: bool) -> bool:
	return (effect_id >= 4080 and effect_id <= 4099) or effect_id in [5710, 8096, 8097, 8100, 8101, 26000] or (
		effect_id in [873, 2643] and not timed_cast and not instant_cast)


func _spell_effect(d: Dictionary) -> void:
	var caster := _view_of(int(d.caster)) as Node3D
	var target := _view_of(int(d.target)) as Node3D
	var ce := int(d.spell)
	var start: Array = _gathers.get(int(d.caster), [])
	var instant_start: Array = _instant.get(int(d.caster), [])
	if weapon_poison_impact(ce, not start.is_empty() and int(start[0]) == ce,
			instant_start.size() == 2 and int(instant_start[0]) == ce and Time.get_ticks_msec() - int(instant_start[1]) < 3000):
		if target:
			var snd := _sounds_of(target) if int(d.get("no_sound", 0)) == 0 else null
			SpellFx.land(ce, target, float(target.get("height")) if target is Npc else 1.8, snd, int(d.success) == 0)
		return
	_slog("LAND  %s -> %s  %d %s  cast=%s  target view=%s  %s" % [_who(int(d.caster)), _who(int(d.target)), ce,
			String(SpellFx.effect(ce).get("name", "")), "yes" if _gathers.has(int(d.caster)) else "no",
			"yes" if target else "NOT YET", "resisted" if int(d.success) == 0 else "ok"])
	_late_cast.erase(int(d.caster))                              # (landed before its caster was drawn: no cast now)
	var handles: Array = []
	var g: Array = _gathers.get(int(d.caster), [])
	var was_cast := not g.is_empty()
	if was_cast:
		handles = g[1]
		_gathers.erase(int(d.caster))
	var now := Time.get_ticks_msec()
	if not was_cast and int(d.caster) == Server.me_oid and int(d.target) == Server.me_oid \
			and now - Server.init_at < RESTORE_QUIET_MS:
		# logging in: PlayerInit restarts every saved buff of yours at once (EffectHelper.RestoreAllEffects - each a
		# new StartSpell and its effect animation); the old client shows none of them (owner 2026-10-14: a shaman's
		# concentration buffs all went off at once, "almost sounds like an actual explosion")
		SpellFx.drop(handles)
		return
	var toid := int(d.target)
	if was_cast and target == null and by_oid.has(toid):
		# a summon (owner 2026-10-14: pet summons' casting animation / sound timing - bonedancer, sluaghbinder ...): the
		# server sends the spell's effect on the pet the moment it enters the world, and in the old client the pet was
		# drawn that same moment - the caster's release (end clip, cast effect, cast sound), the pet and its summon
		# effect all together. Here the pet's files load on a worker first (NpcManager._prepared), so the caster holds
		# its casting pose until the pet is drawn, then everything goes off at once.
		target = await _view_soon(toid)
		if caster and not is_instance_valid(caster):
			caster = null
	var resisted := int(d.success) == 0
	var key := "%d:%d" % [int(d.caster), ce]
	var repeat := now - int(_burst.get(key, -100000)) < BURST_MS
	var inst: Array = _instant.get(int(d.caster), [])
	var instant := not was_cast and inst.size() == 2 and int(inst[0]) == ce and now - int(inst[1]) < 3000
	if instant:
		_instant.erase(int(d.caster))
	if was_cast:
		if caster is Player:
			(caster as Player).cast_end(true)
		elif caster is Npc:
			(caster as Npc).cast_end(true)
	elif caster and not repeat and not instant and not _revive_sickness(d, now):
		# no cast before it (a song's pulse, an instant spell): the caster plays the spell's own cast motion and, for
		# an instrument song, its music (owner 2026-10-11: a minstrel's regeneration song had no animation or sound -
		# the Lute set's only sound is the instrument's, played when a cast starts)
		var anims: Array = SpellFx.effect(ce).get("anims", [])
		var clip := ""
		for c in [1, 0, 2]:
			if c < anims.size() and String(anims[c]) != "":
				clip = String(anims[c])
				break
		# only a song's instrument (drums / lute / flute): a paladin's chant pulses with no motion (owner 2026-10-20:
		# "paladins are doing animations for their chants") - as an instant spell shows none (owner 2026-10-15)
		var instrument := clip.begins_with("cast_drums") or clip.begins_with("cast_lute") or clip.begins_with("cast_flute")
		if instrument and caster.has_method("_one_shot") and not (caster is Player and (caster as Player).casting_spell):
			caster.call("_one_shot", clip)
		SpellFx.sound(_sounds_of(caster), int(SpellFx.effect(ce).get("sound_set", 0)), "gather")
	# one burst, one sound: the server sends a spell's effect once per target (a group buff on eight: eight packets
	# at once) - the old client's sound engine didn't stack the same sound eight times (owner 2026-10-11: druid buffs
	# "almost like explosions"); every target still shows its effect
	_burst[key] = now
	var quiet := int(d.get("no_sound", 0)) != 0                 # the server's "no sound" (a song's pulses)
	var cast_snd: CharacterSounds = null if repeat or quiet else _sounds_of(caster)
	# (the target held weakly: a view freed before it lands - a companion revived beside you, its old body let go - is
	# no target, not a freed capture)
	var target_ref: WeakRef = weakref(target) if target else null
	var land := func():
		var t: Node3D = target_ref.get_ref() as Node3D if target_ref else null
		if t == null and by_oid.has(toid):
			t = await _view_soon(toid)                     # just created (a summoned pet): its view is still loading
		if t and is_instance_valid(t):
			# the spell's landing sound from the target - or, from a target with no sound set of its own (a new pet's
			# model), from the caster: the sound is the spell's, not the model's
			var own: CharacterSounds = _sounds_of(t)
			var hit_snd: CharacterSounds = null if repeat or quiet else (own if own else cast_snd)
			SpellFx.land(ce, t, float(t.get("height")) if t is Npc else 1.8, hit_snd, resisted)
	if instant and int(SpellFx.effect(ce).get("projectile", 0)) == 0:
		SpellFx.sound(cast_snd, int(SpellFx.effect(ce).get("sound_set", 0)), "cast")   # (its sound, then the target's)
		land.call()
	elif caster and is_instance_valid(caster):
		SpellFx.fire(ce, handles, caster, cast_snd, target, land)
	else:
		SpellFx.drop(handles)
		land.call()


## A living the server just created, once its view is built (its files load on a worker first - NpcManager._prepared):
## the summon effect lands on a necromancer's servant the moment it appears (owner 2026-10-14: "the zombie just
## appears"). Null after 3 s, or when it is gone.
func _view_soon(oid: int, wait_ms := 3000) -> Node3D:
	var until := Time.get_ticks_msec() + wait_ms
	while Time.get_ticks_msec() < until and by_oid.has(oid):
		await get_tree().process_frame
		var v := _view_of(oid)
		if v:
			return v as Node3D
	return null


func _interrupt(oid: int, fizzle := true) -> void:
	_late_cast.erase(oid)
	if fizzle:                                        # (the server's InterruptAnimation: a drawn bow is lowered too)
		var bv := _view_of(oid)
		if bv is Npc:
			(bv as Npc).bow_cancel()
		elif bv is Player and oid == Server.me_oid and bool(bv.get("_bow_hold")):
			(bv as Player).bow_release(false)
	var g: Array = _gathers.get(oid, [])
	if g.is_empty():
		return
	_gathers.erase(oid)
	var v := _view_of(oid)
	if fizzle:
		SpellFx.fizzle(int(g[0]), g[1], _sounds_of(v))
		if v is Player:
			(v as Player).cast_end(false)
		elif v is Npc:
			(v as Npc).cast_end(false)
	else:
		SpellFx.drop(g[1])


func _emote(d: Dictionary) -> void:
	var v := _view_of(int(d.oid))
	if v and v.has_method("play_emote"):
		v.call("play_emote", int(d.emote))
	# the emote's own effect and sound, as the client's emotes.csv "Spell" column gives them: a level gained
	# (GamePlayer.OnLevelUp, eEmote.LvlUp 0x2A) the trifecta (owner 2026-10-15: none at 1 -> 2 on the server), /bind
	# (GamePlayer.Bind sends the realm's bind emote to everyone in view, you too) the bindstone rings and sound
	# (owner 2026-10-16) - the server only sends the emote id, the client draws the rest
	var fx := int(EMOTE_FX.get(int(d.emote), 0))
	if fx and v is Node3D:
		var snd = v.get("sounds")
		SpellFx.emote(fx, v, snd as CharacterSounds)


## emotes.csv (gamedata.mpk): emote id -> its client effect (Spell column), every row that has one
const EMOTE_FX := {18: 8001, 20: 8000, 21: 8300, 42: 8007, 43: 8005, 44: 8006, 45: 4054, 72: 8008, 73: 8010,
		74: 8006, 75: 8009}


## The server asks whether one living can see another (its LoS checks for spells, archery, aggro): a ray between their
## heads against the zone's walls, floors and buildings, as the client answered from its own world.
## The server's line-of-sight question (its spells and attacks wait for the client's answer). One chest-to-chest ray
## said "not in view" through a tree-house platform, a branch or a floor edge between two chests (owner 2026-10-15,
## Grove of Domnann: "you can't see your target from here" on an instant DoT, "not in view" on a monster hitting you
## in melee). Within melee reach it is always seen; further, seen when any of three heights (knees, chest, head) is
## clear, each ray starting a little outside both bodies.
const LOS_NEAR_M := 6.0
const LOS_HEIGHTS := [0.6, 1.5, 2.2]


func _los(source: int, target_oid: int) -> void:
	var a := _view_pos(source)
	var b := _view_pos(target_oid)
	Server.client.call("LosReply", source, target_oid, a == Vector3.INF or b == Vector3.INF or sees(a, b))


func sees(a: Vector3, b: Vector3) -> bool:
	if Vector2(a.x - b.x, a.z - b.z).length() <= LOS_NEAR_M:
		return true
	var dir := Vector3(b.x - a.x, 0, b.z - a.z).normalized() * 0.4
	var space := get_world_3d().direct_space_state
	for h in LOS_HEIGHTS:
		var q := PhysicsRayQueryParameters3D.create(a + dir + Vector3(0, h, 0), b - dir + Vector3(0, h, 0),
				ZoneLoader.LAYER_WALL | ZoneLoader.LAYER_FLOOR)
		q.hit_back_faces = false
		if space.intersect_ray(q).is_empty():
			return true
	return false


## Your target in view, for the position packets' action flags (the server's melee needs it: AttackComponent's
## "IsObjectInFront && TargetInView", set from every position update - ProcessActionFlags).
func target_in_view(from: Vector3) -> bool:
	if (target == null or not is_instance_valid(target)) and _retarget and target_door == 0:
		return sees(from, _retarget.pos)                      # (your target while its view is drawn again)
	if (target == null or not is_instance_valid(target)) and target_door != 0:
		# a targeted door (keep doors and gates are attacked, by hand and by siege engines): in view when the way to
		# its doorway is clear, up to a step short of it on this side - the leaf in the doorway is no wall to its own
		# attacker (server chat 2026-11-06: melee on a door beyond 64 units and every siege shot at a door failed
		# "not in view" - the flag was never set for a door)
		var at := _door_point(int(door_oids.get(target_door, -1)), from)
		return at != Vector3.INF and sees(from, at)
	if target == null or not is_instance_valid(target):
		return false
	return sees(from, target.global_position)


## The middle of a door's doorway (all its leaves), a step toward `from`; INF when no loaded zone has the door.
func _door_point(door_id: int, from: Vector3) -> Vector3:
	if door_id < 0:
		return Vector3.INF
	var loaders: Array = (viewer.region.zones.values() if viewer and viewer.get("region") and viewer.region else [])
	if loaders.is_empty() and zone:
		loaders = [zone]
	for zl in loaders:
		if zl and (zl as ZoneLoader).door_by_id.has(door_id):
			var mid := Vector3.ZERO
			var n := 0
			for d in zl.door_by_id[door_id]:
				var w: Vector3 = (d as ZoneDoor).doorway()
				if w != Vector3.INF:
					mid += w
					n += 1
			if n == 0:
				return Vector3.INF
			mid /= n
			var toward := Vector3(from.x - mid.x, 0, from.z - mid.z)
			return mid + (toward.normalized() * minf(1.0, toward.length()) if toward.length() > 0.01 else Vector3.ZERO)
	return Vector3.INF


func _view_pos(oid: int) -> Vector3:
	if oid == Server.me_oid and viewer and viewer.player:
		return viewer.player.global_position
	var st: NpcState = by_oid.get(oid)
	return st.pos if st else Vector3.INF


# ---------------------------------------------------------------- objects on the ground (ObjectCreate)

## A world object the server shows: monster drops, items people dropped, the server's own placed objects. Doors are
## the zone's own (drawn with the land); everything else gets its item model where the server says.
func _add_object(d: Dictionary) -> void:
	var oid := int(d.oid)
	_remove(oid)
	if int(d.door) >= 0:
		# a door (GameDoor / GameKeepDoor / GameRelicDoor): the zone draws it - this is the server's object for it, the
		# one to target (keep doors are attacked) and whose health the server's updates carry
		doors[int(d.door)] = {"oid": oid, "name": String(d.name), "health": 100, "realm": (int(d.flags) >> 4) & 3}
		door_oids[oid] = int(d.door)
		return
	var model := int(d.model) & 0x7FFF
	var p := scene_pos(float(d.x), float(d.y), float(d.z))
	if not (model in RELIC_MODELS) and _baked_prop_near(p):
		return                                                     # the zone already has it (baked, with its fixes)
		# (never a relic: it lies on its pad - a baked world object right under it)
	var m := WeaponModels.make_world(model)
	if m == null and model in HOUSE_USE_MODELS and _in_housing_region():
		# housing's own ground objects only (lot markers, vaults, bindstones, tools) - not any id in the house-item
		# range: loot whose model number is a house item there (dragon ant carapace = 1575 = a rose trellis) drew as
		# garden furniture (owner 2026-11-02) - loot keeps the bag
		m = HouseViewScript.item_model(model)
	if m == null:
		m = WeaponModels.make_world(BAG_MODEL)                     # loot without a world model: the brown bag
	if m == null:
		return
	var holder := Node3D.new()
	add_child(holder)
	holder.add_child(m)
	if is_horn(String(d.name)):                                    # (its model lies hidden inside the horn scenery in
		m.visible = false                                          # the original client)
	var g := ground_at(p)
	if g > -INF and absf(g - p.y) < 4.0:
		p.y = maxf(p.y, g)
	holder.position = p
	holder.rotation.y = Server.yaw_of(int(d.heading))
	var body := StaticBody3D.new()
	body.collision_layer = OBJECT_PICK
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	var relic := model in RELIC_MODELS                             # (a relic stands about a metre high: a bigger target)
	var horn := is_horn(String(d.name))                            # (the horn lies across its platform, scaled up)
	sphere.radius = 1.4 if horn else (0.8 if relic else 0.45)
	shape.shape = sphere
	shape.position.y = 0.8 if horn else (0.6 if relic else 0.2)
	body.add_child(shape)
	holder.add_child(body)
	body.set_meta("server_object", oid)
	holder.set_meta("name", String(d.name))
	holder.set_meta("model", model)
	objects[oid] = holder


## You crossed a zone border (seamless zones: the new zone moves to the origin, everything by -d). NpcManager moves the
## livings; the server's ground objects and the movers' server places / destinations were left where they were, so
## after a crossing every object already in view - loot bags, dropped gear, server props - hung off by the whole zone
## offset, in the air or in the ground (owner 2026-10-31: floating bags, a shield and banners in Salisbury Plains and
## Campacorentin, "everytime ive seen these floating objects ive been on a horse ride").
func rebase(d: Vector3) -> void:
	super.rebase(d)
	if house_view:
		house_view.rebase(d)
	for oid in objects:
		var o = objects[oid]
		if o is Node3D and is_instance_valid(o):
			(o as Node3D).position -= d
	for st in _mover:
		var mv: Dictionary = _mover[st]
		for k in ["srv_pos", "dest"]:
			if mv.get(k) is Vector3:
				mv[k] = (mv[k] as Vector3) - d
		if mv.has("sy"):
			mv["sy"] = float(mv.sy) - d.y
	for oid in _parked:                                         # (out of view, kept to come back: off by d too)
		var pk: Array = _parked[oid]
		if pk.size() >= 8 and pk[7] is NpcState:
			var ps := pk[7] as NpcState
			ps.pos -= d
			ps.home -= d
			ps.walk_to -= d
		if pk.size() > 0 and pk[0] is Node3D and is_instance_valid(pk[0]):
			(pk[0] as Node3D).position -= d


var target_object := 0                       # the targeted ground object's id (loot, a gravestone, a relic)


## A left click on a ground object targets it, as the client did - picking it up is the Get Item key (get_object),
## a separate action in game.dll's key list ("Get", beside "Nearest Loot"). Owner 2026-10-17: a click on your own
## gravestone asked the server to pick it up ("too far away to pick up" / "You can't get that!") instead of targeting
## it for /pray (GamePlayer.Pray: the target must be your gravestone). True when the click hit one.
func click_object(cam: Camera3D, screen_pos: Vector2) -> bool:
	var from := cam.project_ray_origin(screen_pos)
	var q := PhysicsRayQueryParameters3D.create(from, from + cam.project_ray_normal(screen_pos) * 60.0, OBJECT_PICK)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty() and hit.collider.has_meta("house_door") and house_view:
		house_view.door_clicked(int(hit.collider.get_meta("house_door")))   # a house door: in / out
		return true
	for meta in ["house_furniture", "house_garden"]:                 # a placed decoration / garden item (double: up)
		if not hit.is_empty() and hit.collider.has_meta(meta) and house_view:
			house_view.item_clicked(meta, hit.collider.get_meta(meta))
			return true
	if hit.is_empty() or not hit.collider.has_meta("server_object"):
		return false
	_target_ground(int(hit.collider.get_meta("server_object")))
	return true


## Shift + right-click in player housing (1.64 game.dll 0x429a7d / 0x429b11 / 0x4088ee): on a placed decoration, ask
## to turn it (the Rotate Object window opens on the server's yes); on a house from outside its External Options, on
## a wall / floor inside its Internal Options. True when it was housing's.
func house_shift_click(cam: Camera3D, screen_pos: Vector2) -> bool:
	if house_view == null:
		return false
	var from := cam.project_ray_origin(screen_pos)
	var to := from + cam.project_ray_normal(screen_pos) * 80.0
	var q := PhysicsRayQueryParameters3D.create(from, to, OBJECT_PICK | ZoneLoader.LAYER_WALL | ZoneLoader.LAYER_FLOOR)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return false
	var c: Object = hit.collider
	if c.has_meta("house_furniture"):
		var f: Dictionary = c.get_meta("house_furniture")
		Server.client.call("HouseRotateRequest", int(f.house), int(f.index))
		return true
	if c.has_meta("house_number") and housing_windows:
		housing_windows.ask_options(int(c.get_meta("house_number")), bool(c.get_meta("house_inside", false)))
		return true
	return false


## An item from the backpack let go on the world, housing's part (1.64 game.dll 0x42950a): onto a ground object (a
## lot marker - a deed builds the house there: the server's give, slot 1000 + its id), onto a house from outside (a
## deed / banner / porch deed: HousePlaceItem, the server picks the method by the item), or onto a wall / floor inside
## your house (HouseView.place_inside). True when it was housing's.
func house_drop(slot: int, cam: Camera3D, screen_pos: Vector2) -> bool:
	if Server.client == null:
		return false
	var from := cam.project_ray_origin(screen_pos)
	var to := from + cam.project_ray_normal(screen_pos) * 80.0
	var q := PhysicsRayQueryParameters3D.create(from, to, OBJECT_PICK | ZoneLoader.LAYER_WALL | ZoneLoader.LAYER_FLOOR)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return false
	var c: Object = hit.collider
	if c.has_meta("house_hookpoint"):                             # a hookpoint item onto its marker (method 5)
		var hp: Dictionary = c.get_meta("house_hookpoint")
		Server.client.call("HousePlace", slot, int(hp.house), int(hp.id), 5, 0, 0, 0)
		return true
	if c.has_meta("server_object"):
		var oid := int(c.get_meta("server_object"))
		var holder: Node3D = objects.get(oid)
		if holder and int(holder.get_meta("model", 0)) in [1306, 1307, 1308]:
			Server.client.call("MoveItem", slot, 1000 + oid, int(PlayerData.entry(slot).get("count", 1)))
			return true
		return false
	if c.has_meta("house_number"):
		if bool(c.get_meta("house_inside", false)) and house_view:
			return house_view.place_inside(slot, hit.position, hit.normal)
		Server.client.call("HousePlace", slot, int(c.get_meta("house_number")), 0, 4, 0, 0, 0)
		return true
	return false


## Coins from the Money Selector let go on a house from outside (1.64 help: "drop them on to the outside of the house"):
## HousePlaceItem with the money slot (245 platinum .. 248 copper) and the amount; the server asks "Pay rent with ...?"
## and puts it in the lockbox on yes.
func house_money_drop(slot: int, amount: int, cam: Camera3D, screen_pos: Vector2) -> void:
	if Server.client == null:
		return
	var from := cam.project_ray_origin(screen_pos)
	var q := PhysicsRayQueryParameters3D.create(from, from + cam.project_ray_normal(screen_pos) * 80.0,
			ZoneLoader.LAYER_WALL | ZoneLoader.LAYER_FLOOR)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty() or not hit.collider.has_meta("house_number"):
		PlayerData.message.emit("Drop the coins onto the outside of your house to pay its rent.", "system")
		return
	Server.client.call("HousePlace", slot, int(hit.collider.get_meta("house_number")), clampi(amount, 1, 255), 4, 0, 0, 0)


## A right click on a ground object (2026-10-30, owner report: "right-clicking a relic never triggers a pickup
## request"): targeted and used at once - a relic taken up (GameRelic.Interact -> TryPickup: the interact request, as
## the Get Item key sends for one), loot picked up; a gravestone only targeted (for /pray). True when the click hit one.
func use_object(cam: Camera3D, screen_pos: Vector2) -> bool:
	var from := cam.project_ray_origin(screen_pos)
	var q := PhysicsRayQueryParameters3D.create(from, from + cam.project_ray_normal(screen_pos) * 60.0, OBJECT_PICK)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty() and hit.collider.has_meta("house_door") and house_view:
		house_view.door_clicked(int(hit.collider.get_meta("house_door")))   # a house door: in / out
		return true
	if not hit.is_empty() and hit.collider.has_meta("house_hookpoint"):   # a hookpoint marker: its store (1.64: a
		var hp: Dictionary = hit.collider.get_meta("house_hookpoint")     # right click, no Shift needed)
		last_interact_oid = 0                                    # (its store is no NPC's: nothing to target again)
		Server.client.call("HouseMenu", int(hp.house), int(hp.menu), 0)
		return true
	if hit.is_empty() or not hit.collider.has_meta("server_object"):
		return false
	var oid := int(hit.collider.get_meta("server_object"))
	_target_ground(oid)
	var holder: Node3D = objects.get(oid)
	if holder and String(holder.get_meta("name", "")).contains("'s Grave"):
		return true
	if holder and int(holder.get_meta("model", 0)) in HOUSE_USE_MODELS and _in_housing_region():
		if int(holder.get_meta("model", 0)) in [1489, 1491, 1493]:
			Server.house_vault_at = Time.get_ticks_msec()        # (its window 4 is the house vault, not companion gear)
		# the window it opens is this object's (GitHub #31: a lot marker's deed list kept the NPC right-clicked
		# before, and BUY targeted that NPC again - the server's GameLotMarker.OnPlayerBuy needs the marker targeted)
		last_interact_oid = oid
		var r := Server.to_region(_current_zone(), player.global_position)
		Server.client.call("Interact", oid, int(r.x), int(r.y))
		return true
	get_object()
	return true


func _target_ground(oid: int) -> void:
	var holder: Node3D = objects.get(oid)
	target = null
	_retarget = null
	target_door = 0
	target_object = oid
	var nm := String(holder.get_meta("name", "")) if holder else ""
	PlayerData.set_target({"name": nm, "level": 0, "con_color": Color.WHITE, "health": 1.0})
	Server.client.call("Target", oid, 0x8000 | 0x6000)          # (the server's examine bit names it in chat)


const LOOT_RANGE := 1500 * 0.025                 # game.dll 0x4375c4: Nearest Loot's radius, 1500 units


## The Nearest Loot key (keyboard.dat F7 / - / H): the nearest ground object within 1500 units targeted, as game.dll
## 0x4375c4 -> 0x43646f mode 3: any ground object but a gravestone (0x43e2ff: its name holding "'s Grave"), else
## "No lootable object in range." (owner 2026-10-17).
func target_nearest_loot() -> void:
	var best := 0
	var best_d := LOOT_RANGE
	for oid in objects:
		var h: Node3D = objects[oid]
		if not is_instance_valid(h) or String(h.get_meta("name", "")).contains("'s Grave"):
			continue
		var d := h.global_position.distance_to(player.global_position)
		if d <= best_d:
			best = int(oid)
			best_d = d
	if best == 0:
		PlayerData.message.emit("No lootable object in range.", "system")
	else:
		_target_ground(best)


## The 1.64 client's targeting keys that had no code (owner 2026-11-02: "fix all of them if they are in the original
## client" - each is in the 1.64 game.dll key list; its chat lines are game.dll's own strings).
const KEY_TARGET_M := 60.0                       # (the Target Enemy key's reach, NpcManager.nearest_enemy)
var last_attacker := 0                           # the object id that last hit you (combat packets)


## Target Object: the nearest ground object, a gravestone too, else "No object target in range."
func target_nearest_object() -> void:
	var best := 0
	var best_d := LOOT_RANGE
	for oid in objects:
		var h: Node3D = objects[oid]
		if not is_instance_valid(h):
			continue
		var d := h.global_position.distance_to(player.global_position)
		if d <= best_d:
			best = int(oid)
			best_d = d
	if best == 0:
		PlayerData.message.emit("No object target in range.", "system")
	else:
		_target_ground(best)


## Target Friend: the nearest character of your realm (gamebots, companions, guards - a race figure, not a peaceful
## merchant), else "No player target in range."
func target_nearest_friend() -> void:
	var best: Npc = null
	var best_d := KEY_TARGET_M
	for i in active:
		var n: Npc = active[i]
		if not is_instance_valid(n) or n == target or not n.state.alive or n.state.stealthed or not n.is_friendly():
			continue
		if int(n.spawn.flags) & (Npc.FLAG_CANTTARGET | Npc.FLAG_PEACE) or not n.state.info.has("race"):
			continue
		var d := n.global_position.distance_to(player.global_position)
		if d < best_d:
			best_d = d
			best = n
	if best == null:
		PlayerData.message.emit("No player target in range.", "system")
	else:
		select(best)


## Target Group #2-8: the group window's members after you (you are #1).
func target_group_member(index: int) -> void:
	var others := Server.group_members.filter(func(m): return int(m.get("oid", 0)) != Server.me_oid)
	if index - 2 >= 0 and index - 2 < others.size():
		target_oid(int(others[index - 2].get("oid", 0)))


## Last Attacker: whoever last hit you, targeted - "Your last attacker is not visible." / "... is not in range."
func target_last_attacker() -> void:
	var st: NpcState = by_oid.get(last_attacker)
	if last_attacker == 0 or st == null or st.view == null or not is_instance_valid(st.view) or not st.view.visible:
		PlayerData.message.emit("Your last attacker is not visible.", "system")
	elif st.view.global_position.distance_to(player.global_position) > KEY_TARGET_M:
		PlayerData.message.emit("Your last attacker is not in range.", "system")
	else:
		select(st.view as Npc)


## Consider: your target examined again (the Target packet's examine bit: the server's "You examine ..." lines).
func consider_target() -> void:
	if Server.client == null:
		return
	if target and is_instance_valid(target):
		Server.client.call("Target", int(target.spawn.get("oid", 0)), 0x8000 | 0x6000)
	elif target_object != 0:
		Server.client.call("Target", target_object, 0x8000 | 0x6000)


## Loot lying on the ground - what a right click prefers and the Pick Up Loot key takes: any ground object but a
## gravestone, a relic, a usable object (horn, house vault / market items) or a house marker.
func _is_loot(h: Node3D) -> bool:
	if h == null or not is_instance_valid(h):
		return false
	var model := int(h.get_meta("model", 0))
	var nm := String(h.get_meta("name", ""))
	return not (nm.contains("'s Grave") or model in RELIC_MODELS or model in USE_MODELS or model in HOUSE_USE_MODELS
			or is_horn(nm))


## A right click over loot (reset day C8, 2026-11-05, a small 1.65 QoL exception: "Right-click always picks NPCs
## before loot, and NPC click boxes are big"): true when the pointer is on a loot bag / an item on the ground - it is
## then picked up before any NPC under the same spot.
func loot_under(cam: Camera3D, screen_pos: Vector2) -> bool:
	var from := cam.project_ray_origin(screen_pos)
	var q := PhysicsRayQueryParameters3D.create(from, from + cam.project_ray_normal(screen_pos) * 60.0, OBJECT_PICK)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	return not hit.is_empty() and hit.collider.has_meta("server_object") 			and _is_loot(objects.get(int(hit.collider.get_meta("server_object"))))


const PICKUP_RANGE := 256 * 0.025               # the server's Get Item reach (PlayerPickUpRequestHandler: 256 units)


## The Pick Up Loot key (reset day C8, 2026-11-05 - a 1.65 QoL exception, not in 1.64, which had only Nearest Loot +
## Get Item): the nearest loot within the server's pick-up reach targeted and picked up - one item a press, so it can
## be pressed again for the next. No autoloot.
func pick_up_nearest_loot() -> void:
	var best := 0
	var best_d := PICKUP_RANGE
	for oid in objects:
		var h: Node3D = objects[oid]
		if not _is_loot(h):
			continue
		var d := h.global_position.distance_to(player.global_position)
		if d <= best_d:
			best = int(oid)
			best_d = d
	if best == 0:
		PlayerData.message.emit("No loot in reach.", "system")
		return
	_target_ground(best)
	get_object()


## The Get Item key: the targeted ground object picked up - the server picks up what you have targeted
## (PlayerPickUpRequestHandler) and answers itself (too far, can't get that). A relic is taken with a use
## (GameRelic.Interact -> TryPickup: carried to your realm's pad), not picked up (owner 2026-10-14: relic raids).
func get_object() -> void:
	if Server.client == null:
		return
	var r := Server.to_region(_current_zone(), player.global_position)
	var holder: Node3D = objects.get(target_object)
	if holder and (int(holder.get_meta("model", 0)) in RELIC_MODELS or int(holder.get_meta("model", 0)) in USE_MODELS
			or is_horn(String(holder.get_meta("name", "")))):
		Server.client.call("Interact", target_object, int(r.x), int(r.y))
	else:
		Server.client.call("PickUp", int(r.x), int(r.y), target_object)


## Your guild's emblem as you wear it (your cloak's or shield's - the server sends the guild's emblem on them), else 0:
## the picker starts from it.
func _my_emblem() -> int:
	for slot in [26, 11]:
		var it: Dictionary = PlayerData.item_at(slot)
		if int(it.get("emblem", 0)) > 0:
			return int(it.emblem)
	return 0


func _target_oid() -> int:
	return int(target.spawn.get("oid", 0)) if target and is_instance_valid(target) else 0


# ---------------------------------------------------------------- the server's windows

var _merchant_pages := {}                    # page -> [runtime item ids] for the merchant window
var _merchant_at := 0


func _merchant(d: Dictionary) -> void:
	if viewer == null or viewer.ui == null or viewer.ui.merchant == null:
		return
	var now := Time.get_ticks_msec()
	if now - _merchant_at > 1500:                              # a new window (its pages come together)
		_merchant_pages = {}
	_merchant_at = now
	var pg := int(d.page)
	var ids := []
	for it in d.get("items", []):
		var id := "srvm:%d:%d" % [pg, int(it.index)]
		# the pack one purchase gives (PacketLib168.SendMerchantWindow): value1 for arrows, bolts, poisons and general
		# goods (value2 = the pack's weight), value2 for thrown weapons (value1 = their DPS)
		var ot := int(it.object_type)
		var pack := int(it.value1) if ot in [0, 43, 44, 46] else (int(it.value2) if ot == 16 else 0)
		ItemDb.add_runtime(id, {"id": id, "name": String(it.name), "level": int(it.level),
				"dps_af": 0 if ot in [0, 43, 44, 46] else int(it.value1), "pack": pack,
				"spd_abs": int(it.spd_abs), "hand": int(it.hand), "type_damage": int(it.type_damage),
				"object_type": ot, "weight": 0 if ot == 16 else int(it.value2), "price": int(it.price), "model": int(it.model),
				"icon": Server.item_icon(int(it.model)), "maxcondition": 100, "condition": 100, "maxdurability": 100,
				"durability": 100, "quality": 100, "server": true})
		ids.append(id)
	_merchant_pages[pg] = ids
	var who := String(PlayerData.target.get("name", "Merchant"))
	var mst: NpcState = by_oid.get(last_interact_oid)
	if mst:
		who = String(mst.spawn.get("name", who))                 # (the merchant you right-clicked, whatever you target)
	var wt := int(d.window)
	if wt >= 3 and wt <= 11:                                    # player housing's windows (eMerchantWindowType 3-11):
		_ensure_housing()                                       # the options windows, the garden placement, the stores
		if housing_windows and housing_windows.merchant(wt, _merchant_pages):
			return
		var title := HousingWindowsScript.store_title(wt)
		if title != "":
			who = title
	# player housing's stores (window 3-11) are bought from by window type (HouseMgr.BuyHousingItem), not from your
	# target: nothing is targeted again for them (a hookpoint's or house menu's store kept the NPC right-clicked before)
	viewer.ui.merchant.server_oid = 0 if wt >= 3 and wt <= 11 else last_interact_oid
	viewer.ui.merchant.server_guild = String(mst.spawn.get("guild", "")) if mst else ""   # names a seal merchant's seal
	viewer.ui.merchant.open_server(who, _merchant_pages, int(d.window))


var _open_notes := {}                         # the OK boxes showing (their text): the same one isn't stacked


func _dialog(d: Dictionary) -> void:
	if viewer == null or viewer.ui == null:
		return
	var text := String(d.text)
	# the free-level notice (GamePlayer.OnLevelUp sends it as an OK box at every level while you could take one): the
	# owner never had it pop up in the original client - a line in the system window instead (owner 2026-10-13: it
	# popped up non stop)
	if int(d.type) == 0 and int(d.code) == 0 and text.to_lower().contains("free level"):
		PlayerData.message.emit(text, "system")
		return
	var reply := func(answer: int):
		Server.client.call("DialogResponse", int(d.data1), int(d.data2), int(d.data3), int(d.code), answer)
	if int(d.type) == 0:
		if _open_notes.has(text):
			return
		_open_notes[text] = true
		var done := func():
			_open_notes.erase(text)
			reply.call(1)
		UiArt.confirm(viewer.ui.root, "", text, "OK", "CLOSE", done, done)
	else:
		UiArt.confirm(viewer.ui.root, "", String(d.text), "ACCEPT", "DECLINE", func(): reply.call(1), func(): reply.call(0))


# ---------------------------------------------------------------- your pet (PetWindow)

var pet_oid := 0
var max_speed_pct := 100


## Your speed (the server's MaxSpeed percent) on your figure.
func _apply_max_speed(pct: int) -> void:
	max_speed_pct = pct
	if viewer and viewer.player:
		# (owner 2026-10-29: a 0 - stunned, mesmerized, rooted, too heavy to move - was taken as full speed, so you ran
		# and the server pulled you back; the server sends the real speed again when it ends)
		viewer.player.encumbrance = clampf(float(pct) / 100.0, 0.0, 3.0)


func _pet_window(d: Dictionary) -> void:
	Server.pet_icons = d.get("icons", []) if int(d.action) != 0 else []
	if int(d.action) == 0:
		pet_oid = 0
		PlayerData.set_pet({})
		return
	pet_oid = int(d.oid)
	var st: NpcState = by_oid.get(pet_oid)
	var mode: String = {1: "aggressive", 2: "defensive", 3: "passive"}.get(int(d.aggro), "defensive")
	PlayerData.set_pet({"name": String(st.spawn.name) if st else "Pet", "health": st.health if st else 1.0, "mode": mode})


# ---------------------------------------------------------------- keeps: doors, siege weapons, relics (owner 2026-10-14)

const RELIC_MODELS := [630, 631, 632, 633, 634, 635]     # objects.csv: the six realm relics
# ground objects that are used, not picked up (the interact request, as a relic): the Horn of Rallying on each inn's
# horn platform (objects.csv 3545 "Relic Warhorn", True 1.65 Mode - server protocol, 2026-10-30: right-click opens its window)
const USE_MODELS := [3545]
# player housing's ground objects a right click uses (the interact request): the lot markers (buy the lot / its deed
# list), the house vaults (open), bindstones, tool tables; the Get Item key still picks a hookpoint item up (the owner
# taking it back, GamePlayer.PickupObject)
const HOUSE_USE_MODELS := [1306, 1307, 1308, 1488, 1489, 1490, 1491, 1492, 1493, 1494, 1495, 1496]


## Housing's objects exist only in the housing regions (2 Albion, 102 Midgard, 202 Hibernia): elsewhere a ground
## object with one of those model numbers is loot (the quest item Forge Plans is model 1495, the forge) - the bag,
## picked up on a right click.
func _in_housing_region() -> bool:
	return int(Server.zone_info(_current_zone()).get("region", -1)) in [2, 102, 202]


## True 1.65 Mode: the Horn of Rallying's click target. The horn you see is the zone's scenery (ZoneLoader._add_inn_165,
## R_NHorn.nif at 328 %); the server's object on it is only what you click (original client 2026-10-30: model 211
## now, was 3545) - known by its name, so a ground item with the same model is still picked up.
static func is_horn(object_name: String) -> bool:
	return object_name.to_lower().begins_with("horn of rallying")

var doors := {}                              # the client's door id -> {oid, name, health %, realm}: the server's doors
var door_oids := {}                          # object id -> door id
var target_door := 0                         # the targeted door's object id (its health on the target window)


## A door clicked (ZoneDoor, the zone's own): the server is asked (DoorRequest: it opens it for whoever may pass, an
## enemy keep door stays shut) and, when it has an object for the door, the door is targeted - keep doors are
## attacked like any target (GameKeepDoor: health, broken = open for good). As the client did.
func request_door(door: ZoneDoor) -> void:
	if door == null or door.door_id < 0 or Server.client == null:
		return
	var info: Dictionary = doors.get(door.door_id, {})
	if not info.is_empty():
		if target:
			target = null
		_retarget = null
		target_object = 0
		target_door = int(info.oid)
		PlayerData.set_target({"name": String(info.name) if String(info.name) != "" else "door", "level": 0,
				"con_color": Color.WHITE, "health": float(info.health) / 100.0})
		Server.client.call("Target", int(info.oid), 0x8000 | 0x6000)
	Server.client.call("DoorRequest", door.door_id, 0 if door.is_open else 1)


## PlayerModelTypeChange: 3 you went into stealth, 2 you came out (StealthECSGameEffect; 1 / 0 are the GM wireframe) -
## the old client draws your own hidden figure as the dark green ghost (owner 2026-10-28). Another living's.
var _me_stealth := false


func _model_type(d: Dictionary) -> void:
	var t := int(d.type)
	if t != 2 and t != 3:
		return
	if int(d.oid) == Server.me_oid:
		_me_stealth = t == 3
		_sync_my_stealth()
	else:
		var st: NpcState = by_oid.get(int(d.oid))
		if st:
			st.stealth_look = t == 3


## Your figure as the ghost while you are hidden (again on a new figure: a shapechange, a mount).
func _sync_my_stealth() -> void:
	if viewer == null or viewer.player == null or not is_instance_valid(viewer.player):
		return
	var m = viewer.player.get("_model")
	if m is Node3D and is_instance_valid(m) and (m as Node).has_node(StealthLook.NAME) != _me_stealth:
		StealthLook.set_on(m, _me_stealth)


func _process(delta: float) -> void:
	super(delta)
	if _me_stealth:
		_sync_my_stealth()


## DoorState: open / shut a door of a loaded zone (both leaves of a double door).
func _door_state(d: Dictionary) -> void:
	var id := int(d.door_id)
	var loaders: Array = (viewer.region.zones.values() if viewer and viewer.get("region") and viewer.region else [])
	if loaders.is_empty() and zone:
		loaders = [zone]
	for zl in loaders:
		if zl and (zl as ZoneLoader).door_by_id.has(id):
			for door in zl.door_by_id[id]:
				(door as ZoneDoor).set_server_state(bool(d.open))


## The siege weapon you control (SiegeWeaponInterface): its window - load, arm, aim, fire, move, stop, repair,
## salvage, release - with its ammunition; closed when you let it go.
func _siege_window(kind: String, d: Dictionary) -> void:
	if viewer == null or viewer.ui == null:
		return
	if kind == "siege_close":
		viewer.ui.siege_window_close()
	else:
		viewer.ui.siege_window_open(d)


## SiegeWeaponAnimation: a siege weapon aiming / arming / loading / firing (every siege weapon in view, yours or
## not). Firing plays its spell effect (SiegeWeapon.Effect, a spells.csv effect: the catapult's boulder 0x89C, the
## ballista's bolt 0x89A ...) on what it hit.
func _siege_anim(d: Dictionary) -> void:
	var sst: NpcState = by_oid.get(int(d.oid))
	if sst and sst.view:
		(sst.view as Npc).play_siege(int(d.action))        # the weapon itself: winding up, loading, firing
	if int(d.action) != 4 or int(d.effect) <= 0:
		return
	var at := Vector3.INF
	var tst: NpcState = by_oid.get(int(d.target))
	if tst:
		at = tst.pos
	elif int(d.target) == Server.me_oid and viewer and viewer.player:
		at = viewer.player.global_position
	else:
		at = scene_pos(float(d.x), float(d.y), float(d.z))      # the ground target (region units)
	if at == Vector3.INF:
		return
	var mark := Node3D.new()
	add_child(mark)
	mark.global_position = at
	SpellFx.play(int(d.effect), mark, 1.8)
	get_tree().create_timer(8.0).timeout.connect(mark.queue_free)


# ---------------------------------------------------------------- riders (Riding)

var _riders := {}                            # rider object id -> steed object id


func _riding(d: Dictionary) -> void:
	if int(d.rider) == Server.me_oid:                          # you, on a stable master's horse (or off it)
		if viewer:
			viewer.call("_server_mount", int(d.steed) if int(d.mount) != 0 else 0)
		if int(d.mount) == 0:
			_gallop_off()                                       # (down: its hooves quiet again)
		return
	var rider: NpcState = by_oid.get(int(d.rider))
	if int(d.mount) == 0:
		_riders.erase(int(d.rider))
		_ride_apart.erase(int(d.rider))
		if rider:
			rider.ride_clip = ""
		return
	_riders[int(d.rider)] = int(d.steed)
	_ride_since[int(d.rider)] = Time.get_ticks_msec()
	if rider:
		rider.ride_clip = "ride_horse"


## Each rider sits in its steed's saddle (the model's saddle node, else 1.3 m up its back), facing its way. A ride the
## server has left behind ends here (owner 2026-10-15: stable masters' horses lingering, along zone borders most, long
## after the riding bot had moved on): the rider's own server position more than RIDE_LOST_M from its steed - a
## dismount we never got (out of range), a horse whose updates stopped at a zone edge - and the rider goes on alone;
## the riderless horse then lasts only as long as the server keeps sending it (STALE_MS).
const RIDE_LOST_M := 12.0
var _ride_since := {}                         # rider object id -> msec of its Riding packet


func _seat_riders() -> void:
	var now := Time.get_ticks_msec()
	for r in _riders.keys():
		var rider: NpcState = by_oid.get(r)
		var steed: NpcState = by_oid.get(_riders[r])
		# (a Riding packet a moment ahead of the rider's or the horse's own create - a hired companion boarding your
		# stable route, server protocol, 2026-10-30: horse, rider, then Riding, re-sent after re-creates): held 5 s
		if (rider == null or steed == null) and now - int(_ride_since.get(r, 0)) < 5000:
			continue
		if rider == null or steed == null:
			if rider:
				rider.ride_clip = ""
			_riders.erase(r)
			_ride_since.erase(r)
			continue
		if rider.ride_clip == "":
			rider.ride_clip = "ride_horse"
		if _ride_lost(r, rider, steed, now):
			rider.ride_clip = ""
			rider.pos = (_mover.get(rider, {}) as Dictionary).get("srv_pos", rider.pos)
			_riders.erase(r)
			_ride_since.erase(r)
			_ride_apart.erase(r)
			_ground(rider)
			continue
		rider.pos = seat_of(steed)
		rider.yaw = steed.yaw
		rider.mode = NpcState.Mode.IDLE


## Whether a rider's ride is really over though no dismount came: the rider's own server place and its STEED'S server
## place (not where the steed is drawn - a ridden steed eases up to two seconds' travel behind its updates, so a rider
## whose updates carry the horse's exact place was "lost" at every bend and dropped behind it: gamebots on stable
## routes, owner 2026-10-31 "teleporting behind the horse as it moves") more than RIDE_LOST_M apart, allowing for the
## time between their two updates, for RIDE_APART_MS; or the steed's updates stopped while the rider's go on.
const RIDE_APART_MS := 3000
var _ride_apart := {}                         # rider object id -> msec it was first seen apart from its steed


func _ride_lost(r: int, rider: NpcState, steed: NpcState, now: int) -> bool:
	var rm: Dictionary = _mover.get(rider, {})
	var sm: Dictionary = _mover.get(steed, {})
	if not (rm.get("srv_pos") is Vector3) or now - int(rm.get("srv_at", 0)) > 3000:
		_ride_apart.erase(r)
		return false                                            # (no fresh word on the rider: it stays seated)
	var apart: bool
	if not (sm.get("srv_pos") is Vector3) or now - int(sm.get("srv_at", 0)) > 6000:
		# the steed has gone quiet (its updates stopped at a zone edge) while the rider's still come
		var sp: Vector3 = steed.pos
		apart = Vector2((rm.srv_pos as Vector3).x - sp.x, (rm.srv_pos as Vector3).z - sp.z).length() > RIDE_LOST_M
	else:
		var gap := absf(float(int(rm.srv_at) - int(sm.srv_at))) / 1000.0
		var room := RIDE_LOST_M + float(sm.get("speed", 0.0)) * 0.025 * minf(gap, 2.0)
		var d := Vector2((rm.srv_pos as Vector3).x - (sm.srv_pos as Vector3).x,
				(rm.srv_pos as Vector3).z - (sm.srv_pos as Vector3).z).length()
		apart = d > room
	if not apart:
		_ride_apart.erase(r)
		return false
	if not _ride_apart.has(r):
		_ride_apart[r] = now
	return now - int(_ride_apart[r]) >= RIDE_APART_MS


## A steed's saddle: its model's saddle node, else 1.3 m up its back.
## The seat comes from the steed's own place this tick (its state, which its view is drawn at) and the saddle's offset
## in the steed's space - not the saddle node's world position: that is the view's place from the frame before, read
## while the view is moved on its animation thread; at a stable steed's 37 m/s the rider sat a body length beside or
## behind the horse and jittered (owner 2026-10-17).
var _saddle_off := {}                         # steed object id -> the saddle's last offset in that steed's space


func seat_of(steed: NpcState) -> Vector3:
	# measured on this very steed every frame, relative to its own view (the stable sizes each mount to its rider's
	# race - an offset kept per model came from a companion's differently sized mount and sat the rider off the
	# saddle, owner 2026-10-17), then put on the steed's place this tick
	var key := steed.index
	for oid in by_oid:
		if by_oid[oid] == steed:
			key = int(oid)
			break
	if steed.view and is_instance_valid(steed.view) and steed.view.is_inside_tree():
		var sn := steed.view.find_child("saddle*", true, false) as Node3D
		if sn:
			var off: Vector3 = (steed.view as Node3D).global_transform.affine_inverse() * sn.global_position
			if off.y > 0.3:                               # (a saddle not yet posed sits at the root: keep the last)
				_saddle_off[key] = off
	var o: Vector3 = _saddle_off.get(key, Vector3(0, 1.3, 0))
	return steed.pos + Basis(Vector3.UP, steed.yaw) * o


## A steed someone rides (yours, or a rider the server named): it runs a stable route at a fixed 1500 units/s.
## Your own steed's hooves (the client's sheet: horse set 41, "also player mount", move_dirt g_Gallop_OnDirt): its
## view's footsteps on while you ride it, off once you are down or on another (NPC views are built without footsteps).
var _gallop_view: Npc = null


func _gallop(s: NpcState) -> void:
	var mine: bool = viewer != null and int(viewer.get("_server_steed")) != 0 and by_oid.get(int(viewer.get("_server_steed"))) == s
	var v: Npc = s.view as Npc if mine and s.view and is_instance_valid(s.view) else null
	if v == _gallop_view:
		return
	if v == null and not mine:
		return
	_gallop_off()
	if v and v.sounds:
		v.sounds.set_steps(true)
		_gallop_view = v


func _gallop_off() -> void:
	if _gallop_view and is_instance_valid(_gallop_view) and _gallop_view.sounds:
		_gallop_view.sounds.set_steps(false)
	_gallop_view = null


func _ridden(st: NpcState) -> bool:
	if viewer and int(viewer.get("_server_steed")) != 0 and by_oid.get(int(viewer.get("_server_steed"))) == st:
		return true
	for r in _riders:
		if by_oid.get(_riders[r]) == st:
			return true
	return false


## The server's ChangeTarget (/target <name>, /assist): select that object as a click would - the client then sends
## its Target packet, which is what sets the server's target. Missing until 2026-10-17: "/target Haralhelm" answered
## "[GM] You target Haralhelm." but the target window stayed empty and /invite found no target.
var _server_chose_target := false


func _change_target(oid: int) -> void:
	if oid <= 0:
		if target or target_door:
			clear_target()
		return
	_server_chose_target = true
	target_oid(oid)
	_server_chose_target = false


## A raid window slot clicked: target that member (its view if drawn, else straight on the server).
func target_oid(oid: int) -> void:
	if oid <= 0:
		return
	if oid == Server.me_oid and viewer:
		viewer.target_self()
		return
	var st: NpcState = by_oid.get(oid)
	if st and st.view and is_instance_valid(st.view):
		select(st.view as Npc)
	elif Server.client:
		Server.client.call("Target", oid, 0x8000 | 0x6000)


## The zones' baked props (pipeline/build_zone.py world_objects: the old server's WorldObject rows - tents,
## campfires, banners - placed with the land and hand-fixed) stand where the server's same objects are; a server
## object within BAKED_M of one is it, so it isn't drawn twice.
func _baked_prop_near(p: Vector3) -> bool:
	var zls: Array = region.zones.values() if region else [zone]
	for zl in zls:
		var z := zl as ZoneLoader
		if z == null:
			continue
		var off: Vector3 = z.position
		for f in z.info.get("fixtures", []):
			if String(f.get("source", "")) != "world_object":
				continue
			var fp: Array = f.pos
			if Vector2(float(fp[0]) + off.x - p.x, float(fp[2]) + off.z - p.z).length() <= BAKED_M:
				return true
	return false


## The packet's style number (a styles.csv row: the style's Icon / TwoHandAnimation) -> its canims animation.
static var _style_anims := {}


static func _style_anim(style: int) -> int:
	if _style_anims.is_empty():
		var t = JSON.parse_string(FileAccess.get_file_as_string("res://content/rules/style_anims.json")) 				if FileAccess.file_exists("res://content/rules/style_anims.json") else null
		_style_anims = t if t is Dictionary else {"_": 0}
	return int(_style_anims.get(str(style), 0))

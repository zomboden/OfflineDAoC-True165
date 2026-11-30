extends SceneTree
## Run with --headless --path godot -s res://tests/dead_companion_target_probe.gd.


func _initialize() -> void:
	await process_frame
	var world = load("res://game/net/server_world.gd").new()
	root.add_child(world)
	world.player = Node3D.new()
	world.add_child(world.player)

	var companion := _npc(world, 1, "Companion", {"race": "briton"})
	companion.state.alive = false
	companion.state.health = 0
	world.target_oid(1)  # Select the corpse through the same path as the group or raid bar.
	world.update_views(0)
	var kept_companion: bool = world.target == companion

	world._remove(1, false)
	var cleared_removed_companion: bool = world.target == null

	var monster := _npc(world, 2, "wolf", {})
	world.select(monster)
	monster.state.alive = false
	monster.state.health = 0
	world.update_views(0)
	var cleared_dead_monster: bool = world.target == null

	print("[dead target] companion retained=%s removed companion cleared=%s dead monster cleared=%s"
			% [kept_companion, cleared_removed_companion, cleared_dead_monster])
	world.queue_free()
	await process_frame
	quit(0 if kept_companion and cleared_removed_companion and cleared_dead_monster else 1)


func _npc(world: Node, oid: int, npc_name: String, info: Dictionary) -> Node:
	var spawn := {"name": npc_name, "oid": oid, "pos": [0, 0, 0], "heading": 0, "level": 10,
			"realm": 0, "flags": 0}
	var state = load("res://game/npcs/npc_state.gd").new(oid, spawn, info)
	var npc = load("res://game/npcs/npc.gd").new()
	npc.state = state
	npc.spawn = spawn
	npc.info = info
	npc.manager = world
	state.view = npc
	world.add_child(npc)
	world.by_oid[oid] = state
	world.states.append(state)
	world.active[oid] = npc
	return npc

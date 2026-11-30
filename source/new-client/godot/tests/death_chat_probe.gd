extends SceneTree


func _initialize() -> void:
	await process_frame
	var server_world = load("res://game/net/server_world.gd")
	var chat_window = load("res://game/ui/chat_window.gd")
	var passed: bool = server_world.CHAT_KINDS[0x17] == "combat_others"
	for packet_type in [0x16, 0x20, 0x21, 0x22]:
		passed = passed and server_world.CHAT_KINDS[packet_type] == "death_others"

	for role in ["combat", "main"]:
		var cfg := ConfigFile.new()
		passed = passed and "death_others" not in chat_window.saved_types(cfg, role, role)
		cfg.set_value("chat_" + role, "types", ["combat_others"])
		passed = passed and chat_window.saved_types(cfg, role, role) == ["combat_others"]
		cfg.set_value("chat_" + role, "types", ["death_others"])
		passed = passed and chat_window.saved_types(cfg, role, role) == ["death_others"]
	print("[death chat] ", "PASS" if passed else "FAIL")
	quit(0 if passed else 1)

extends SceneTree


func _initialize() -> void:
	await process_frame
	var server_world = load("res://game/net/server_world.gd")
	var chat_window = load("res://game/ui/chat_window.gd")
	var passed: bool = server_world.CHAT_KINDS[0x17] == "combat_others"
	for packet_type in [0x16, 0x20, 0x21, 0x22]:
		passed = passed and server_world.CHAT_KINDS[packet_type] == "death_others"

	var cfg := ConfigFile.new()
	passed = passed and "death_others" in chat_window.saved_types(cfg, "combat", "combat")
	passed = passed and "death_others" not in chat_window.saved_types(cfg, "main", "main")
	cfg.set_value("chat_combat", "types", ["combat_others"])
	passed = passed and "death_others" in chat_window.saved_types(cfg, "combat", "combat")
	cfg.set_value("chat_combat", "separate_death_filter", true)
	passed = passed and "death_others" not in chat_window.saved_types(cfg, "combat", "combat")
	cfg.erase_section_key("chat_combat", "separate_death_filter")
	cfg.set_value("chat_combat", "types", ["system"])
	passed = passed and "death_others" not in chat_window.saved_types(cfg, "combat", "combat")
	print("[death chat] ", "PASS" if passed else "FAIL")
	quit(0 if passed else 1)

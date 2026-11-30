class_name ChatWindow
extends ClassicWindow
## One chat box. The game has two, as separate windows (owner 2026-10-09: "two separate boxes like the new
## version" - default.ini ChatWindow0 "Main" and ChatWindow1 "Combat"):
##   Main   - chat (say, tells, group, guild ...) with the typing line at its bottom
##   Combat - combat, spells, loot and system messages (the client's "PageUpSys / PageDownSys" box; patch 1.65 added
##            a toggleable "Resists Changed" channel to it)
## Each box moves by its corner handle, resizes by its top or right edge, and shows the message types chosen for it
## in Options > CHAT (saved in settings [chat_<id>]). The client keeps 65 per-channel switches per chat window
## (default.ini ChatChannels0 / 1, SystemMessages0 / 1); its names for them are in its text tables (not decoded
## yet), so the type names below are ours, grouped like the client's chat tabs.
## Placement (owner 2026-10-09): the combat box on top, the chat box below it at the bottom left. Frame: chatext.bmp
## holds two stacked 512x64 boxes; Combat uses the upper one, Main the lower, each as a nine-patch.

const TYPES := [
	["say", "SAY"], ["send", "TELLS (/SEND)"], ["group", "GROUP"], ["guild", "GUILD"], ["officer", "OFFICER"],
	["alliance", "ALLIANCE"], ["broadcast", "BROADCAST"], ["emote", "EMOTES"], ["advice", "ADVICE"],
	["chatgroup", "CHAT GROUP"], ["help", "HELP / COMMANDS"], ["system", "SYSTEM MESSAGES"], ["combat", "YOUR COMBAT"],
	["combat_others", "OTHERS' COMBAT"], ["death_others", "OTHERS' DEATH"], ["damage_taken", "DAMAGE TAKEN"], ["spells", "SPELLS"],
	["resists", "RESISTS CHANGED"], ["loot", "LOOT / MONEY"], ["merchant", "MERCHANTS / TRADE"], ["error", "ERRORS"],
	["npc", "NPC SPEECH"]]
const DEFAULTS := {
	"main": ["say", "send", "group", "guild", "officer", "alliance", "broadcast", "emote", "advice", "chatgroup", "help",
			"npc"],
	"combat": ["system", "combat", "combat_others", "death_others", "damage_taken", "spells", "resists", "loot", "merchant", "error"]}
const COLORS := {"system": Color(0.95, 0.9, 0.6), "say": Color(1, 1, 1), "help": Color(0.6, 0.85, 1.0),
		"error": Color(1.0, 0.5, 0.4), "loot": Color(0.6, 1.0, 0.6), "send": Color(0.95, 0.6, 1.0),
		"group": Color(0.55, 0.85, 1.0), "guild": Color(0.5, 1.0, 0.5), "emote": Color(1.0, 0.85, 0.6),
		"combat": Color(1.0, 0.75, 0.55), "spells": Color(0.75, 0.75, 1.0)}

var role := "main"                            # "main" (with the typing line) or "combat"
var types: Array = []
var _log: RichTextLabel
var _input: LineEdit
# your last lines, as the 1.64 client keeps them (a player request: "in the official client you can shift+up and
# shift+down to go through the past 5-10 previous messages"; 1.64 game.dll save 0x419b54, recall 0x424ef9 - read by
# the original-client research): 10 lines, newest first, as typed (commands with their /); /appeal and /report lines
# are not kept; in memory only. Shift+Up shows _history[_hist_i] and steps older (stops at the oldest), Shift+Down
# steps newer - past the newest, the line you were typing (1.64 gives an empty line; owner 2026-11-01: "they can do it
# as a convenience for now"); Shift+Up with the chat line closed opens it with the newest line. The cursor goes to the
# start of a recalled line.
const HISTORY_MAX := 10
var _history: Array[String] = []
var _hist_i := 0
var _draft := ""


## The box frame: the upper chatext box for Main, the lower for Combat, stretched as a nine-patch.
func set_frame(frame_bitmap: String, frame_rect := Rect2()) -> void:
	frame_name = frame_bitmap
	if frame:
		frame.queue_free()
	var holder := Control.new()
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.scale = Vector2(0.25, 0.25)
	var np := NinePatchRect.new()
	np.texture = UiArt.tex(frame_bitmap)
	np.region_rect = Rect2(0, (0 if role == "combat" else 64) * UiArt.K, 512 * UiArt.K, 64 * UiArt.K)
	var sides := [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]
	var m := [3, 12, 12, 3]
	for i in 4:
		np.set_patch_margin(sides[i], int(m[i] * UiArt.K))
	np.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(np)
	add_child(holder)
	move_child(holder, 0)
	frame = holder
	if size == Vector2.ZERO:
		size = Vector2(312, 120)
	_fit_frame()


func _fit_frame() -> void:
	if frame and frame.get_child_count() > 0:
		frame.size = size * 4.0
		(frame.get_child(0) as Control).size = size * 4.0
	_layout()


func build() -> void:
	# never closed by its corner (GitHub issue #8: the combat box vanished on a click in its top-right corner, where
	# the cursor showed the resize arrows): the 1.64 chat corners are the move handle (top left) and the resize handle
	# (top right, chatcorners.bmp) on both boxes; a box is hidden / shown from Options > WINDOWS
	closable = false
	min_size = Vector2(160, 50)
	max_size = Vector2(900, 480)
	var cfg := ConfigFile.new()
	cfg.load(UiArt.settings_path)
	types = saved_types(cfg, window_id, role)
	_log = RichTextLabel.new()
	_log.scroll_following = true
	_log.bbcode_enabled = true
	_log.add_theme_font_override("normal_font", UiArt.font(false))
	_log.add_theme_font_override("bold_font", UiArt.font(true))
	_apply_text_size()
	_log.add_theme_color_override("default_color", UiArt.CREAM)
	_log.mouse_filter = Control.MOUSE_FILTER_PASS
	UiArt.themed(_log)
	add_child(_log)
	if role == "main":
		_input = LineEdit.new()
		_input.add_theme_font_override("font", UiArt.font(true))
		_input.add_theme_font_size_override("font_size", 9)
		_input.add_theme_color_override("font_color", UiArt.CREAM)
		var box := StyleBoxFlat.new()
		box.bg_color = Color(0, 0, 0, 0.6)
		box.set_content_margin_all(1)
		_input.add_theme_stylebox_override("normal", box)
		_input.add_theme_stylebox_override("focus", box)
		_input.visible = false
		_input.text_submitted.connect(_send)
		_input.gui_input.connect(func(e: InputEvent):
			if e is InputEventKey and e.pressed and e.keycode == KEY_ESCAPE:
				stop_typing()
				_input.accept_event()
			elif e is InputEventKey and e.pressed and e.shift_pressed and e.keycode in [KEY_UP, KEY_DOWN]:
				_browse_history(e.keycode == KEY_UP)
				_input.accept_event())
		UiArt.themed(_input)
		add_child(_input)
	resized_by_user.connect(_layout)
	_layout()


func _layout() -> void:
	if _log == null:
		return
	_log.position = Vector2(8, 12)
	_log.size = Vector2(size.x - 22, size.y - (34 if _input else 16))
	if _input:
		_input.position = Vector2(6, size.y - 19)
		_input.size = Vector2(size.x - 20, 15)


static func saved_types(cfg: ConfigFile, id: String, box_role: String) -> Array:
	var section := "chat_" + id
	var selected: Array = cfg.get_value(section, "types", (DEFAULTS[box_role] as Array).duplicate()).duplicate()
	# In older saves, Others' Combat controlled these packets too.
	if not cfg.has_section_key(section, "separate_death_filter") and "combat_others" in selected and not "death_others" in selected:
		selected.append("death_others")
	return selected


func set_types(t: Array) -> void:
	types = t
	var cfg := ConfigFile.new()
	cfg.load(UiArt.settings_path)
	cfg.set_value("chat_" + window_id, "types", types)
	cfg.set_value("chat_" + window_id, "separate_death_filter", true)
	cfg.save(UiArt.settings_path)


## The 1.64 client's chat font: Small Chat Font / Normal Chat Font (its Configure Game menu; a player report 2026-11-03:
## "setting text size isn't showing" - there was no such setting). Saved in settings [interface] chat_small.
const TEXT_NORMAL := 10
const TEXT_SMALL := 8


static func small_text() -> bool:
	var cfg := ConfigFile.new()
	cfg.load(UiArt.settings_path)
	return bool(cfg.get_value("interface", "chat_small", false))


func _apply_text_size() -> void:
	var px := TEXT_SMALL if small_text() else TEXT_NORMAL
	_log.add_theme_font_size_override("normal_font_size", px)
	_log.add_theme_font_size_override("bold_font_size", px)


## Every chat box at the size the option says (Options > CHAT).
static func set_small_text(on: bool, tree: SceneTree) -> void:
	var cfg := ConfigFile.new()
	cfg.load(UiArt.settings_path)
	cfg.set_value("interface", "chat_small", on)
	cfg.save(UiArt.settings_path)
	for w in tree.get_nodes_in_group("classic_windows"):
		if w is ChatWindow and (w as ChatWindow)._log:
			(w as ChatWindow)._apply_text_size()


func typing() -> bool:
	return _input != null and _input.visible and _input.has_focus()


func start_typing(prefill := "") -> void:
	if _input == null:
		return
	_input.visible = true
	_input.text = prefill
	_input.grab_focus()
	_input.caret_column = prefill.length()


func stop_typing() -> void:
	if _input == null:
		return
	_input.release_focus()
	_input.visible = false
	_input.text = ""


## A message of one type; shown only if this box has that type switched on (GameUI sends every message to both).
func add_line(text: String, kind := "system") -> void:
	if not kind in types:
		return
	var c: Color = COLORS.get(kind, UiArt.CREAM)
	_log.append_text("[color=#%s]%s[/color]\n" % [c.to_html(false), text.replace("[", "[lb]")])


func scroll(pages: int) -> void:
	var sb := _log.get_v_scroll_bar()
	sb.value += pages * _log.size.y * 0.9


## /macro <name> <command>: the client's own macro command (owner 2026-10-11: "/macro bard /spawn bard") - a macro
## in the first empty quickbar slot. True when the line was a /macro.
func _macro(text: String) -> bool:
	var parts := text.split(" ", false, 2)
	if parts.is_empty() or String(parts[0]).to_lower() != "/macro":
		return false
	if parts.size() < 3:
		PlayerData.message.emit("Usage: /macro <name> <command>", "help")
		return true
	# the macro on the mouse pointer, as the client gave it: click a quickbar slot to put it there (owner 2026-10-11)
	var name := String(parts[1]).substr(0, PlayerData.MACRO_NAME_MAX)
	var preview := Panel.new()
	preview.size = Vector2(32, 32)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.6)
	sb.border_color = UiArt.GOLD_HI
	sb.set_border_width_all(1)
	preview.add_theme_stylebox_override("panel", sb)
	var l := UiArt.label(name.to_upper(), 7, UiArt.GOLD_HI)
	l.size = preview.size
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	preview.add_child(l)
	force_drag({"kind": "macro", "id": String(parts[2]), "icon": -1, "name": name, "border": -1}, preview)
	PlayerData.message.emit("Macro %s created. Place it on a quickbar." % name, "system")
	return true


## The old client's own commands (game.dll's command table: &face &stick &follow &qbar &realmwar &rw &quit ...), handled
## here in the server's game - the server has none of them and answered "no such command" or took another command
## that starts the same way. /quit and /logout: the server's /quit (sit, its countdown, saved, the character screen).
func _client_command(text: String) -> bool:
	if not text.begins_with("/"):
		return false
	var parts := text.substr(1).split(" ", false)
	var cmd := String(parts[0]).to_lower() if parts.size() > 0 else ""
	var rest := text.substr(cmd.length() + 1).strip_edges()
	match cmd:
		"follow", "stick", "face":
			PlayerData.track_requested.emit(cmd)
		"realmwar", "rw":
			PlayerData.window_toggle.emit("warmap")
		"hidenames", "shownames":                       # the 1.64 client's own (game.dll &hidenames / &shownames)
			NamePlates.hidden = cmd == "hidenames"
		"colorname", "colornames", "oldnamecolors":     # the 1.64 client's own (game.dll &colorname / &oldnamecolors):
			NamePlates.set_colored(cmd != "oldnamecolors")  # the 1.54 name colours on / off (owner 2026-11-10)
			var gui := get_parent().get_parent() as GameUI  # an open Options page follows (owner 2026-11-10 review)
			if gui and gui.options:
				gui.options.sync_name_colours()
		"craft" when Server.active and rest == "":       # the tradeskill window (the original's own /craft;
			PlayerData.window_toggle.emit("craft")         # owner 2026-10-30)
		"qbar":
			_qbar(rest, func(t: String): PlayerData.message.emit(t, "help"))
		"quit", "q", "logout":
			Server.quit_world(false)
		"train" when rest == "":                            # the trainer window, anywhere (TrainWindowHandler; owner
			Server.client.call("TrainWindow")              # 2026-10-14: /train didn't open it away from a trainer)
		"stealth", "hide" when Server.spec_index("Stealth") >= 0:   # hide / come out: the Stealth spec used, as its
			Server.use("srv:spec:Stealth")                  # Abilities row (the server has no /stealth - owner 2026-10-28,
			                                                  # GitHub issue #16: "unrecognized command")
		_:
			return false
	return true


## %t / %T in a chat line: your target's name, or "<nothing>" with no target - as the 1.64 client (game.dll 0x42ca79,
## run on every line: it finds "%t", else "%T", turns every other '%' into '*' and formats the name in there; owner
## 2026-11-02 from a player report: "/s Healing %t" went out as typed).
static func target_fill(text: String) -> String:
	var at := text.find("%t")
	if at < 0:
		at = text.find("%T")
	if at < 0:
		return text
	var name := String(PlayerData.target.get("name", "")) if not PlayerData.target.is_empty() else ""
	if name == "":
		name = "<nothing>"
	return text.substr(0, at).replace("%", "*") + name + text.substr(at + 2).replace("%", "*")


## A line typed by a macro (the quickbar): as if typed here.
func run_line(text: String) -> void:
	_send(text)


## /qbar: the quickbar's shown bank. True 1.65 Mode keeps the 1.64 client's command exactly (owner 2026-11-01: no /qbind -
## "its not accurate"): "/qbar N" shows bank N (1-10) of the quickbar, anything else answers its line (game.dll &qbar
## 0x40d663). Normal mode keeps the later "/qbar bank [quickbar]".
func _qbar(rest: String, reply: Callable) -> void:
	var ui := get_parent().get_parent() as GameUI
	var args := rest.split(" ", false)
	if Server.world_mode == "1.65":
		var n := int(args[0]) if args.size() == 1 and String(args[0]).is_valid_int() else 0
		if n < 1 or n > 10 or ui == null:
			reply.call("Use: /qbar # (where # is a number between 1 and 10)")
		else:
			ui.quickbars[0].set_bank(n - 1)
		return
	if args.size() == 0 or ui == null:
		reply.call("Usage: /qbar [bank#] [quickbar#(defaults to 1)]")
	else:
		var qb := clampi(int(args[1]) if args.size() > 1 else 1, 1, 3)
		ui.quickbars[qb - 1].set_bank(clampi(int(args[0]), 1, 10) - 1)


## Shift+Up (older) / Shift+Down (newer) through the lines you sent, the 1.64 client's way (its index already
## points past the line shown, so the first Shift+Down after Shift+Ups shows that line again).
func _browse_history(older: bool) -> void:
	if older:
		if _hist_i == 0:
			_draft = _input.text                              # (what you were typing: back past the newest)
		if _hist_i < _history.size():
			_set_line(_history[_hist_i])
			_hist_i = mini(_hist_i + 1, HISTORY_MAX - 1)
	else:
		_hist_i -= 1
		if _hist_i < 0:
			_hist_i = 0
			_set_line(_draft)
			_input.caret_column = _draft.length()
		elif _hist_i < _history.size():
			_set_line(_history[_hist_i])


func _set_line(t: String) -> void:
	_input.text = t
	_input.caret_column = 0


## Shift+Up with the chat line closed: it opens with your newest line (1.64 game.dll 0x424ef9).
func open_with_last() -> bool:
	if _input == null or _input.visible or _history.is_empty():
		return false
	start_typing(_history[0])
	_input.caret_column = 0
	_hist_i = 1
	_draft = ""
	return true


func _send(text: String) -> void:
	stop_typing()
	text = text.strip_edges()
	_hist_i = 0
	_draft = ""
	if text == "":
		return
	var low := text.to_lower()
	if not (text.length() >= 6 and (low.begins_with("/appea") or low.begins_with("/repor"))):
		_history.push_front(text)
		if _history.size() > HISTORY_MAX:
			_history.pop_back()
	text = target_fill(text)
	if _macro(text):                                       # a client command: never sent to the server
		return
	if text.to_lower() == "/loc" or text.to_lower().begins_with("/loc "):
		# the client's own /loc (game.dll "%s: loc=%d,%d,%d dir=%d"), never the server's - which has none and took it
		# for /loco (owner 2026-10-14: "/loc ... shows loc in chat clearly like the old client did")
		var v := get_tree().current_scene
		if v and v.has_method("loc_line"):
			PlayerData.message.emit(String(v.call("loc_line")), "system")
		return
	if Server.active:                                      # the server's game: every line and command goes to it, as the old
		if not _client_command(text):                      # client sent them (its replies come back as server messages) -
			Server.command(text)                           # except the client's own commands
		return
	var ui := get_parent().get_parent() as GameUI
	var say := func(t: String, kind: String):
		if ui:
			ui.message(t, kind)
		else:
			add_line(t, kind)
	if not text.begins_with("/"):
		say.call("You say, \"%s\"" % text, "say")
		PlayerData.said.emit(text)
		return
	var parts := text.substr(1).split(" ", false)
	var cmd := String(parts[0]).to_lower() if parts.size() > 0 else ""
	var rest := text.substr(cmd.length() + 1).strip_edges()
	match cmd:
		"help":
			say.call("Commands: /say, /emote, /quit, /loc, /time, /release, /task, /qbar [bank] [quickbar]", "help")
		"say", "s":
			say.call("You say, \"%s\"" % rest, "say")
			PlayerData.said.emit(rest)
		"task":                                            # the 1.65 tasks: ask the targeted NPC / your task (TaskSystem)
			PlayerData.task_command.emit(rest)
		"search":                                          # a quest step's search area (QuestEngine)
			PlayerData.search_requested.emit()
		"emote", "em", "e":
			say.call("%s %s" % [PlayerData.display_name(), rest], "emote")
		"quit", "q", "exit":
			get_tree().quit()
		"time":
			var t := Time.get_time_dict_from_system()
			say.call("It is %02d:%02d." % [t.hour, t.minute], "system")
		"release", "rel":                                  # after death: back to the bind point (Combat)
			PlayerData.release_requested.emit()
		"stealth", "hide":                                  # the Stealth spec's hide / come out
			PlayerData.use_skill.emit({"kind": "ability", "id": "stealth"})
		"realmwar":                                        # the realm war map (New Frontiers' command)
			PlayerData.window_toggle.emit("warmap")
		"disband":
			PlayerData.disband_requested.emit()
		"follow", "stick", "face":                         # your target (patch notes 2001)
			PlayerData.track_requested.emit(cmd)
		"formation":                                       # Bonedancer minions (the old Formation command)
			var kind := rest.strip_edges().to_lower()
			if String(PlayerData.character.get("class_name", "")) != "Bonedancer":
				say.call("Only Bonedancers can use this command!", "system")
			elif kind == "":
				say.call("Formation commands:", "system")
				say.call("'/formation triangle' Place the pets in a triangle formation.", "system")
				say.call("'/formation line' Place the pets in a line formation.", "system")
				say.call("'/formation protect' Place the pets in a protect formation that surrounds the commander.", "system")
			elif kind in ["triangle", "line", "protect"]:
				PlayerData.pet_order.emit("formation:" + kind)
			else:
				say.call("Unrecognized formation type.", "system")
		"invite":
			PlayerData.invite_requested.emit(rest)
		"pull":                                            # your aggressive companions go for your target (owner)
			var scene := get_tree().current_scene
			var npcs = scene.get("npcs") if scene else null
			var t: Npc = npcs.target if npcs is NpcManager and npcs.target and is_instance_valid(npcs.target) else null
			if t == null or not t.state.alive or int(t.spawn.realm) != 0:
				say.call("You must target a monster to pull.", "system")
			elif WorldLink.bots == null:
				say.call("You have no companions with you.", "system")
			else:
				var n := int(WorldLink.bots.call("Pull", t.state))
				if n == 0:
					say.call("None of your companions with you is set to aggressive.", "system")
				else:
					say.call("Your companions go after the %s." % t.spawn.name, "system")
		"pray":                                            # at your gravestone: the release experience back
			PlayerData.pray_requested.emit()
		"bind":                                            # at a bind stone (GamePlayer.Bind)
			PlayerData.bind_requested.emit()
		"dismount":                                        # off a stable horse
			PlayerData.dismount_requested.emit()
		"sit":
			PlayerData.sit_requested.emit(true)
		"stand":
			PlayerData.sit_requested.emit(false)
		"qbar":                                            # patch 1.54: "/qbar 2 switches to your second quickbar"
			_qbar(rest, func(t: String): say.call(t, "help"))
		_:
			if Combat.emotes().has(cmd):
				PlayerData.emote_requested.emit(cmd)
			else:
				say.call("Unknown command: /%s" % cmd, "error")

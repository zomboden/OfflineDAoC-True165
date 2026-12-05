extends ClassicWindow
## Manual alchemy uses an existing backpack tincture in one native combine.

const Net := preload("res://game/net/craft_assist_net.gd")
const KIND := {1: "Weapon proc", 2: "Reactive proc", 3: "Charges"}

var slot := -1
var _choices: Array = []
var _pending := false
var _item: Label
var _list: ItemList
var _result: Label
var _apply: Button


func build() -> void:
	var title := UiArt.label("CRAFT", 11, UiArt.GOLD_HI)
	title.position = Vector2(12, 4)
	title.size.x = size.x - 24
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(title)
	_item = UiArt.label("", 11, UiArt.GOLD_HI)
	_item.position = Vector2(12, 24)
	_item.size.x = size.x - 24
	_item.clip_text = true
	add_child(_item)

	_list = ItemList.new()
	_list.position = Vector2(12, 46)
	_list.size = Vector2(size.x - 24, 106)
	_list.add_theme_font_override("font", UiArt.font(false))
	_list.add_theme_font_size_override("font_size", 10)
	_list.add_theme_color_override("font_color", UiArt.CREAM)
	_list.add_theme_stylebox_override("panel", UiArt.granite_style())
	_list.item_selected.connect(func(_i: int): _update_apply())
	add_child(_list)

	_result = UiArt.label("", 10, UiArt.CREAM)
	_result.position = Vector2(12, 160)
	_result.size = Vector2(size.x - 24, 26)
	_result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_result)

	_apply = UiArt.button("APPLY TINCTURE", Vector2(125, 18), 9)
	_apply.position = Vector2(58, 194)
	_apply.pressed.connect(_apply_tincture)
	add_child(_apply)
	var close := UiArt.button("CLOSE", Vector2(82, 18), 9)
	close.position = Vector2(size.x - 142, 194)
	close.pressed.connect(hide_window)
	add_child(close)
	PlayerData.hook(self, Server.craft_assist_changed, _on_response)


func open_for(gear_slot: int) -> void:
	show_window()
	if _pending:
		return
	slot = gear_slot
	_item.text = String(ItemDb.item("srv:%d" % slot).get("name", "Crafted item")).to_upper()
	_clear_choices()
	_result.text = "Checking your backpack..."
	if not Net.self_craft(slot):
		_result.text = "The server is unavailable."


func _clear_choices() -> void:
	_choices.clear()
	_list.clear()
	_update_apply()


func _update_apply() -> void:
	_apply.disabled = _pending or _list.get_selected_items().is_empty()


func _apply_tincture() -> void:
	var selected := _list.get_selected_items()
	if _pending or selected.is_empty():
		return
	_pending = true
	_update_apply()
	_result.text = "Applying tincture..."
	if not Net.self_craft(slot, int(_choices[selected[0]].token)):
		_pending = false
		_update_apply()
		_result.text = "The server is unavailable."


func _on_response(kind: String) -> void:
	if kind == "self_craft_info" and int(Net.self_craft_info.get("slot", -1)) == slot and not _pending:
		var info := Net.self_craft_info
		var previous := _result.text
		_clear_choices()
		for entry in info.tinctures:
			var text := "%s · %s" % [String(entry.name), String(KIND.get(int(entry.kind), ""))]
			if not String(entry.desc).is_empty():
				text += " · " + String(entry.desc)
			if int(entry.level_req) > 0:
				text += " · Level %d" % int(entry.level_req)
			_list.add_item(text)
			_list.set_item_tooltip(_list.item_count - 1, text)
			_choices.append(entry)
		if previous != "Checking your backpack...":
			return
		if not bool(info.can_alch):
			_result.text = String(Net.ENCHANT_WHY.get(int(info.reason), "This item can't take a tincture."))
		elif _choices.is_empty():
			_result.text = "No compatible tinctures in your backpack."
		else:
			_result.text = "Select a tincture to apply."
	elif kind == "self_craft_status" and _pending:
		var state := int(Net.self_craft_status.state)
		if state != 4 and state != 5:
			return
		_pending = false
		_clear_choices()
		_result.text = "Tincture applied." if state == 4 else Net.enchant_reason_text(int(Net.self_craft_status.reason))
		if state == 5 and visible:
			Net.self_craft(slot)

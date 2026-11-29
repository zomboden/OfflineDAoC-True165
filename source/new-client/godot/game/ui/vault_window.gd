class_name VaultWindow
extends ClassicWindow
## The vault (the client's "Bank" window on vault.bmp, 224x400: twenty item rows, each with its slot box down the
## left edge). Opened by right-clicking a vault keeper (old server GameVaultKeeper: the player's vault slots
## FirstVault 110 .. LastVault 149 = 40 slots, so two pages of twenty). Drag items between the vault rows and the
## backpack / sacks; an item dropped on the window goes into the first free vault slot.
## CUSTOM (owner 2026-10-09, "1.65 EXCEPTIONS MADE.txt"): the vault - all 40 slots - is shared by every character of
## the account in the same realm, and keeps coins too (PlayerData._save_vault / _load_vault, vault_deposit / withdraw).

const ROW_H := 18.0
const ROWS := 20
const LIST := Rect2(4, 20, 214, 360)

var page := 0
var first_slot := PlayerData.FIRST_VAULT        # the vault shown: its first slot and size (the server's account vault:
var slot_count := PlayerData.VAULT_SLOTS        # 150, 100 - Server.vault_open)
var _rows: Array = []
var _title: Label
var _page_label: Label


func build() -> void:
	closable = true
	_vault_height = size.y
	_title = UiArt.label("VAULT", 11, UiArt.GOLD_HI)
	_title.position = Vector2(12, 2)
	_title.size = Vector2(200, 14)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_title)
	for i in ROWS:
		var r := VaultRow.new()
		r.window = self
		r.index = i
		r.position = LIST.position + Vector2(0, i * ROW_H)
		r.size = Vector2(LIST.size.x, ROW_H)
		add_child(r)
		_rows.append(r)
	var prev := UiArt.button("<", Vector2(18, 13), 8)
	prev.position = Vector2(60, 384)
	prev.pressed.connect(func(): show_page(page - 1))
	add_child(prev)
	_page_label = UiArt.label("", 8, UiArt.CREAM)
	_page_label.position = Vector2(80, 384)
	_page_label.size = Vector2(64, 13)
	_page_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_page_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_page_label)
	var nxt := UiArt.button(">", Vector2(18, 13), 8)
	nxt.position = Vector2(146, 384)
	nxt.pressed.connect(func(): show_page(page + 1))
	add_child(nxt)
	_build_coins()
	# the account vault keeper's two pages (its [first] / [second]): the bar buttons where the coin strip is
	_acct = Control.new()
	_acct.position = Vector2(4, 402)
	_acct.size = Vector2(216, 22)
	_acct.visible = false
	add_child(_acct)
	for k in 2:
		var b := UiArt.button("First page" if k == 0 else "Second page", Vector2(104, 18), 9)
		b.position = Vector2(2 + k * 110, 2)
		b.pressed.connect(func(): Server.account_vault_show(k))
		_acct.add_child(b)
	Server.vault_coins_changed.connect(_set_account_coins)
	PlayerData.inventory_changed.connect(refresh)
	PlayerData.changed.connect(refresh)


## The vault's coins (CUSTOM, owner 2026-10-09: the 1.65 vault held objects only): a strip under the window with what
## the vault holds and DEPOSIT / WITHDRAW, each asking how much (platinum / gold / silver / copper).
const COIN_NAMES := ["Mithril", "Platinum", "Gold", "Silver", "Copper"]
const COIN_VALUES := [10000000000, 10000000, 10000, 100, 1]

var _coin_strip: Panel
var _coin_status: Label
var _coin_display: HBoxContainer
var _denominations: Array[Label] = []
var _deposit: Button
var _withdraw: Button
var _vault_height := 400.0
var _account_coins := false
var _account_balance := 0
var _coin_request := ""
var _coin_pending := false
var _coin_dialog: Control


func _build_coins() -> void:
	_coin_strip = Panel.new()
	_coin_strip.add_theme_stylebox_override("panel", UiArt.granite_style())
	_coin_strip.position = Vector2(4, 426)
	_coin_strip.size = Vector2(216, 74)
	_coin_strip.hide()
	add_child(_coin_strip)
	_coin_strip.add_child(_coin_label("Vault balance", Rect2(7, 5, 202, 12), 10, UiArt.GOLD_HI))
	var rule := ColorRect.new()
	rule.color = UiArt.GOLD.darkened(0.5)
	rule.position = Vector2(10, 18)
	rule.size = Vector2(196, 1)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_coin_strip.add_child(rule)
	_coin_status = _coin_label("Loading balance…", Rect2(7, 22, 202, 25), 9, UiArt.CREAM)
	_coin_strip.add_child(_coin_status)
	_coin_display = HBoxContainer.new()
	_coin_display.add_theme_constant_override("separation", 0)
	_coin_display.position = Vector2(8, 22)
	_coin_display.size = Vector2(200, 27)
	_coin_display.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_coin_strip.add_child(_coin_display)
	for denomination in COIN_NAMES:
		var column := VBoxContainer.new()
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.add_theme_constant_override("separation", 1)
		_coin_display.add_child(column)
		var caption := _coin_label(denomination, Rect2(), 8, UiArt.GOLD)
		column.add_child(caption)
		var count := _coin_label("0", Rect2(), 10, UiArt.CREAM)
		count.clip_text = true
		count.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		count.mouse_filter = Control.MOUSE_FILTER_PASS
		column.add_child(count)
		_denominations.append(count)
	_deposit = UiArt.button("Deposit", Vector2(96, 17), 9)
	_deposit.position = Vector2(9, 51)
	_deposit.pressed.connect(func(): _ask_amount(true))
	_coin_strip.add_child(_deposit)
	_withdraw = UiArt.button("Withdraw", Vector2(96, 17), 9)
	_withdraw.position = Vector2(111, 51)
	_withdraw.pressed.connect(func(): _ask_amount(false))
	_coin_strip.add_child(_withdraw)


func _coin_label(caption: String, bounds: Rect2, font_size: int, color: Color) -> Label:
	var label := UiArt.label(caption, font_size, color)
	label.position = bounds.position
	label.size = bounds.size
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label


func _ask_amount(deposit: bool) -> void:
	if _account_coins:
		_ask_account_amount(deposit)
		return
	var have := PlayerData.total_copper() if deposit else PlayerData.vault_copper
	if have <= 0:
		PlayerData.message.emit("You have no coins to deposit." if deposit else "Your vault holds no coins.", "error")
		return
	var d := ConfirmationDialog.new()
	d.title = "DEPOSIT COINS" if deposit else "WITHDRAW COINS"
	d.ok_button_text = "DEPOSIT" if deposit else "WITHDRAW"
	d.cancel_button_text = "CANCEL"
	var box := VBoxContainer.new()
	var info := Label.new()
	info.text = ("You carry %s." if deposit else "Your vault holds %s.") % PlayerData.money_string(have)
	box.add_child(info)
	var row := HBoxContainer.new()
	var fields := {}
	var split := PlayerData.split_money(have)
	for k in ["platinum", "gold", "silver", "copper"]:
		var sp := SpinBox.new()
		sp.min_value = 0
		sp.max_value = 999 if k != "platinum" else 999999
		sp.value = int(split.get(k, 0))                  # all of it by default; lower what you don't want to move
		sp.suffix = k.substr(0, 1)
		row.add_child(sp)
		fields[k] = sp
	box.add_child(row)
	d.add_child(box)
	d.confirmed.connect(func():
		var c := int(fields.copper.value) + int(fields.silver.value) * 100 + int(fields.gold.value) * 10000 				+ int(fields.platinum.value) * 10000000
		var ok := PlayerData.vault_deposit(c) if deposit else PlayerData.vault_withdraw(c)
		if not ok and c > 0:
			PlayerData.message.emit("You don't have that much." if deposit else "Your vault doesn't hold that much.", "error")
		d.queue_free())
	d.canceled.connect(d.queue_free)
	get_tree().root.add_child(d)
	d.popup_centered()


func _ask_account_amount(deposit: bool) -> void:
	if _coin_request == "" or _coin_pending or is_instance_valid(_coin_dialog):
		return
	var have := PlayerData.total_copper() if deposit else _account_balance
	if have <= 0:
		return
	var host := get_parent_control()
	var overlay := ColorRect.new()
	_coin_dialog = overlay
	overlay.color = Color(0, 0, 0, 0.35)
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	host.add_child(overlay)
	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", UiArt.granite_style())
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	panel.offset_left = -164
	panel.offset_right = 164
	panel.offset_top = -77
	panel.offset_bottom = 77
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.add_child(panel)
	var action := "Deposit" if deposit else "Withdraw"
	panel.add_child(_coin_label(action + " coins", Rect2(12, 9, 304, 16), 11, UiArt.GOLD_HI))
	var available := ("On hand  ·  " if deposit else "In vault  ·  ") + PlayerData.money_string(have)
	panel.add_child(_coin_label(available, Rect2(12, 27, 304, 15), 10, UiArt.CREAM))
	var fields: Array[LineEdit] = []
	for i in COIN_NAMES.size():
		var x := 15.0 + i * 60.0
		panel.add_child(_coin_label(COIN_NAMES[i], Rect2(x, 49, 56, 13), 9, UiArt.GOLD))
		var field := LineEdit.new()
		field.name = COIN_NAMES[i]
		field.placeholder_text = "0"
		field.max_length = 9 if i == 0 else (3 if i < 3 else 2)
		field.alignment = HORIZONTAL_ALIGNMENT_CENTER
		field.add_theme_font_override("font", UiArt.font())
		field.add_theme_font_size_override("font_size", 10)
		field.add_theme_color_override("font_color", UiArt.CREAM)
		field.add_theme_color_override("font_placeholder_color", UiArt.CREAM.darkened(0.28))
		var well := StyleBoxFlat.new()
		well.bg_color = Color(0.055, 0.048, 0.041)
		well.border_color = UiArt.GOLD.darkened(0.46)
		well.set_border_width_all(1)
		field.add_theme_stylebox_override("normal", well)
		var focused := well.duplicate() as StyleBoxFlat
		focused.bg_color = Color.TRANSPARENT
		focused.border_color = UiArt.GOLD_HI
		field.add_theme_stylebox_override("focus", focused)
		panel.add_child(field)
		field.position = Vector2(x, 64)
		field.size = Vector2(56, 20)
		fields.append(field)
	var feedback := _coin_label("", Rect2(12, 91, 304, 13), 9, Color(1.0, 0.65, 0.49))
	panel.add_child(feedback)
	var all := UiArt.button("Use all", Vector2(92, 19), 10)
	var apply := UiArt.button(action, Vector2(92, 19), 10)
	var cancel := UiArt.button("Cancel", Vector2(92, 19), 10)
	for button in [all, apply, cancel]:
		panel.add_child(button)
	all.position = Vector2(18, 114)
	apply.position = Vector2(118, 114)
	cancel.position = Vector2(218, 114)
	var current_amount := func() -> int:
		var amount := 0
		for i in fields.size():
			var value := fields[i].text.strip_edges()
			if value.is_empty():
				continue
			if not value.is_valid_int():
				return -1
			if value.begins_with("-") or value.begins_with("+"):
				return -1
			var units := int(COIN_VALUES[i])
			@warning_ignore("integer_division")
			if int(value) > (9223372036854775807 - amount) / units:
				return -1
			amount += int(value) * units
		return amount
	var update_amount := func():
		var amount: int = current_amount.call()
		var balance := PlayerData.total_copper() if deposit else _account_balance
		feedback.text = "USE WHOLE COIN AMOUNTS" if amount < 0 else ("AMOUNT EXCEEDS BALANCE" if amount > balance else "")
		apply.disabled = amount <= 0 or amount > balance or _coin_pending or _coin_request == ""
	var submit := func():
		update_amount.call()
		if not apply.disabled:
			overlay.queue_free()
			_send_account_coins(deposit, current_amount.call())
	all.pressed.connect(func():
		var balance := PlayerData.total_copper() if deposit else _account_balance
		var split := PlayerData.split_money(balance)
		for i in COIN_NAMES.size():
			var part := int(split[COIN_NAMES[i].to_lower()])
			fields[i].text = str(part) if part else ""
		update_amount.call())
	apply.pressed.connect(submit)
	cancel.pressed.connect(overlay.queue_free)
	overlay.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseButton and event.pressed and not panel.get_rect().has_point(event.position):
			overlay.queue_free()
		elif event.is_action_pressed("ui_cancel"):
			overlay.queue_free()
		overlay.accept_event())
	for field in fields:
		field.text_changed.connect(func(_value: String): update_amount.call())
		field.text_submitted.connect(func(_value: String): submit.call())
		field.gui_input.connect(func(event: InputEvent):
			if event.is_action_pressed("ui_cancel"):
				overlay.queue_free()
				field.accept_event())
	update_amount.call()
	fields[2].grab_focus()


func _set_account_coins(request: String, balance: int) -> void:
	if not _account_coins or not visible:
		return
	_account_balance = balance
	_coin_request = request
	_coin_pending = false
	refresh()


func _send_account_coins(deposit: bool, amount: int) -> void:
	if _coin_request == "" or _coin_pending or not Server.account_vault_open:
		return
	var request := _coin_request
	_coin_pending = true
	refresh()
	Server.command("/accountvaultcoins %s %d %s" % ["deposit" if deposit else "withdraw", amount, request])
	await get_tree().create_timer(3.0).timeout
	if _coin_request == request:
		_coin_pending = false
		refresh()


## Server item vaults share this window; only the account keeper offers server-backed coins.
var _acct: Control


func hide_window() -> void:
	Server.account_vault_open = false
	_coin_request = ""
	_coin_pending = false
	if is_instance_valid(_coin_dialog):
		_coin_dialog.queue_free()
	super.hide_window()


func open_range(title: String, first: int, count: int) -> void:
	first_slot = first
	slot_count = count
	page = 0
	if is_instance_valid(_coin_dialog):
		_coin_dialog.queue_free()
	var from_keeper := title.begins_with("ACCOUNT VAULT")
	_account_coins = from_keeper and Server.world_mode == "1.65"
	_coin_request = ""
	_coin_pending = false
	_account_balance = 0
	_coin_strip.visible = _account_coins
	_acct.visible = from_keeper
	size.y = maxf(_vault_height, 502.0 if _account_coins else (424.0 if from_keeper else _vault_height))
	open_for(title)


func open_for(keeper: String) -> void:
	_title.text = keeper.to_upper() if keeper != "" else "VAULT"
	show_window()                                         # visible first: refresh() skips a hidden window
	show_page(page)


func show_page(p: int) -> void:
	var pages := maxi(1, ceili(float(slot_count) / ROWS))
	page = clampi(p, 0, pages - 1)
	_page_label.text = "PAGE %d / %d" % [page + 1, pages]
	refresh()


func refresh() -> void:
	if not visible:
		return
	if _coin_strip:
		var ready_to_transfer := _account_coins and _coin_request != ""
		_coin_display.visible = ready_to_transfer
		_coin_status.visible = not ready_to_transfer
		if ready_to_transfer:
			var balance := PlayerData.split_money(_account_balance)
			for i in _denominations.size():
				var count := _denominations[i]
				count.text = str(balance[COIN_NAMES[i].to_lower()])
				count.tooltip_text = "%s %s" % [count.text, COIN_NAMES[i].to_lower()]
		var locked := not ready_to_transfer or _coin_pending
		_deposit.disabled = locked or PlayerData.total_copper() <= 0
		_withdraw.disabled = locked or _account_balance <= 0
	for r in _rows:
		(r as VaultRow).refresh()


func slot_of(i: int) -> int:
	return first_slot + page * ROWS + i


func _holds(slot: int) -> bool:
	return slot >= first_slot and slot < first_slot + slot_count


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			show_page(page + 1)
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			show_page(page - 1)
			accept_event()
			return
	super._gui_input(event)


func _can_drop_data(_pos: Vector2, data: Variant) -> bool:
	return InventorySheet.is_item(data) and not _holds(int(data.slot))


func _drop_data(_pos: Vector2, data: Variant) -> void:
	var to := -1
	for s in range(first_slot, first_slot + slot_count):
		if not PlayerData.inventory.has(s):
			to = s
			break
	if to < 0:
		PlayerData.message.emit("Your vault is full.", "error")
		return
	PlayerData.move(int(data.slot), to)


class VaultRow extends Control:
	var window: VaultWindow
	var index := 0
	var _hover := false
	var _icon: TextureRect
	var _name: Label
	var _hi: ColorRect

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		_hi = ColorRect.new()
		_hi.color = Color(1.0, 0.8, 0.35, 0.18)
		_hi.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_hi.visible = false
		add_child(_hi)
		_icon = TextureRect.new()
		_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_icon.stretch_mode = TextureRect.STRETCH_SCALE
		_icon.position = Vector2(2, 0)
		_icon.size = Vector2(16, 16)
		_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_icon)
		_name = UiArt.label("", 8, UiArt.CREAM)
		_name.position = Vector2(24, 1)
		_name.size = Vector2(186, 14)
		_name.clip_text = true
		add_child(_name)

	func slot() -> int:
		return window.slot_of(index)

	func refresh() -> void:
		_hi.size = size
		var e := PlayerData.entry(slot())
		var it := ItemDb.item(String(e.id)) if not e.is_empty() else {}
		_icon.texture = ItemDb.icon(int(it.get("icon", 0))) if not it.is_empty() else null
		var n := String(it.get("name", "")).to_upper()
		if not e.is_empty() and int(e.get("count", 1)) > 1:
			n += " (%d)" % int(e.count)
		_name.text = n
		_hi.visible = PlayerData.selected_slot == slot() and not e.is_empty()
		_name.add_theme_color_override("font_color", ItemTooltip.name_color(it, _hover or PlayerData.selected_slot == slot()))
		tooltip_text = String(it.get("name", "")).to_upper()

	func _get_drag_data(_p: Vector2) -> Variant:
		return InventorySheet.drag_data(slot(), self)

	func _can_drop_data(_p: Vector2, data: Variant) -> bool:
		var ok := InventorySheet.is_item(data)
		_hi.size = size
		_hi.visible = ok and int(data.slot) != slot()
		return ok

	func _drop_data(_p: Vector2, data: Variant) -> void:
		if int(data.slot) == slot():                        # put back where it was (a double-click: to the backpack)
			if InventorySheet.double_clicked():
				var to := PlayerData.first_free()
				if to >= 0:
					PlayerData.move(slot(), to)
			return
		PlayerData.move(int(data.slot), slot())

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_ENTER or what == NOTIFICATION_MOUSE_EXIT:
			_hover = what == NOTIFICATION_MOUSE_ENTER       # (the name in its con colour while highlighted)
			refresh()
		elif what == NOTIFICATION_DRAG_END:
			refresh()

	func _make_custom_tooltip(_for_text: String) -> Object:      # weapons / armour: the mini delve box
		return ItemTooltip.make(PlayerData.item_at(slot()))

	func _gui_input(event: InputEvent) -> void:
		if InventorySheet.click_hold(self, event, slot()):
			accept_event()
			return
		if event is InputEventMouseButton and event.pressed and not PlayerData.entry(slot()).is_empty():
			if event.button_index == MOUSE_BUTTON_RIGHT:
				PlayerData.select_slot(slot())
				accept_event()
			elif event.button_index == MOUSE_BUTTON_LEFT and event.double_click:
				var to := PlayerData.first_free()                # double-click: back into the backpack
				if to >= 0:
					PlayerData.move(slot(), to)
				accept_event()

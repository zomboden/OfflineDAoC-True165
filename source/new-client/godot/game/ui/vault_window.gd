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
var _coins: Label
var _coin_display: Control
var _denominations: Array[Label] = []
var _deposit: Button
var _withdraw: Button
var _vault_height := 400.0
var _account_coins := false
var _account_balance := 0
var _coin_request := ""
var _coin_pending := false
var _coin_dialog: ConfirmationDialog


func _build_coins() -> void:
	var strip := Panel.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.07, 0.065, 0.06, 0.95)
	sb.border_color = UiArt.GOLD.darkened(0.35)
	sb.set_border_width_all(1)
	strip.add_theme_stylebox_override("panel", sb)
	strip.position = Vector2(4, 402)
	strip.size = Vector2(216, 38)
	add_child(strip)
	_coins = UiArt.label("", 8, UiArt.CREAM)
	_coins.position = Vector2(6, 3)
	_coins.size = Vector2(204, 12)
	_coins.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	strip.add_child(_coins)
	# The backpack artwork already contains all five coins and their denomination letters.
	_coin_display = UiArt.picture("old_pperdoll", Rect2(0, 418, 200, 27))
	_coin_display.position = Vector2(8, 2)
	_coin_display.hide()
	strip.add_child(_coin_display)
	for i in InventorySheet.COINS.size():
		var count := UiArt.label("0", 8, UiArt.CREAM)
		count.position = Vector2(InventorySheet.LETTER_X[i] + 9, 15)
		count.size = Vector2(28, 11)
		count.tooltip_text = InventorySheet.COINS[i].capitalize()
		count.mouse_filter = Control.MOUSE_FILTER_PASS
		_coin_display.add_child(count)
		_denominations.append(count)
	var dep := UiArt.button("Deposit", Vector2(96, 16), 9)
	dep.position = Vector2(6, 18)
	dep.pressed.connect(func(): _ask_amount(true))
	strip.add_child(dep)
	var wd := UiArt.button("Withdraw", Vector2(96, 16), 9)
	wd.position = Vector2(114, 18)
	wd.pressed.connect(func(): _ask_amount(false))
	strip.add_child(wd)
	_deposit = dep
	_withdraw = wd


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
	var d := ConfirmationDialog.new()
	_coin_dialog = d
	d.title = "Deposit coins" if deposit else "Withdraw coins"
	d.ok_button_text = "DEPOSIT" if deposit else "WITHDRAW"
	d.cancel_button_text = "CANCEL"
	var skin := Theme.new()
	skin.default_font = UiArt.font()
	skin.default_font_size = 16
	skin.set_stylebox("embedded_border", "Window", UiArt.granite_style())
	skin.set_stylebox("panel", "AcceptDialog", UiArt.granite_style())
	skin.set_color("title_color", "Window", UiArt.GOLD_HI)
	skin.set_color("font_color", "Label", UiArt.CREAM)
	skin.set_color("font_color", "Button", UiArt.CREAM)
	skin.set_color("font_color", "LineEdit", UiArt.CREAM)
	var input_style := StyleBoxFlat.new()
	input_style.bg_color = Color(0.08, 0.07, 0.06)
	input_style.border_color = UiArt.GOLD.darkened(0.4)
	input_style.set_border_width_all(1)
	skin.set_stylebox("normal", "LineEdit", input_style)
	var button_states := {"normal": 0, "hover": 1, "pressed": 2, "disabled": 3}
	for button_state in button_states:
		skin.set_stylebox(button_state, "Button", UiArt.bar_style(button_states[button_state]))
	d.theme = skin
	var box := VBoxContainer.new()
	var info := Label.new()
	info.text = ("You carry %s." if deposit else "Your vault holds %s.") % PlayerData.money_string(have)
	box.add_child(info)
	var row := HBoxContainer.new()
	var fields: Array[SpinBox] = []
	var names := ["mithril", "platinum", "gold", "silver", "copper"]
	var values := [10000000000, 10000000, 10000, 100, 1]
	var split := PlayerData.split_money(have)
	for i in names.size():
		var column := VBoxContainer.new()
		var name_label := UiArt.label(String(names[i]), 12, UiArt.GOLD_HI)
		name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		column.add_child(name_label)
		var sp := SpinBox.new()
		sp.max_value = 999 if i < 3 else 99
		sp.custom_minimum_size.x = 70
		column.add_child(sp)
		row.add_child(column)
		fields.append(sp)
	box.add_child(row)
	var all := UiArt.button("All", Vector2(84, 20), 12)
	all.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	all.pressed.connect(func():
		for i in names.size():
			fields[i].value = int(split[names[i]]))
	box.add_child(all)
	d.add_child(box)
	d.confirmed.connect(func():
		var amount := 0
		for i in fields.size():
			fields[i].apply()
			amount += int(fields[i].value) * int(values[i])
		if amount > 0 and amount <= have:
			_send_account_coins(deposit, amount)
		elif amount > have:
			PlayerData.message.emit("Enter an amount no larger than the available balance.", "error")
		d.queue_free())
	d.canceled.connect(d.queue_free)
	get_tree().root.add_child(d)
	d.popup_centered()
	fields[2].get_line_edit().grab_focus()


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
	var strip := _coins.get_parent() as Control
	strip.visible = _account_coins
	strip.position.y = 426 if _account_coins else 402
	strip.size.y = 53 if _account_coins else 38
	_deposit.position.y = 32 if _account_coins else 18
	_withdraw.position.y = _deposit.position.y
	_acct.visible = from_keeper
	size.y = maxf(_vault_height, 481.0 if _account_coins else (424.0 if from_keeper else _vault_height))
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
	if _coins:
		_coin_display.visible = _account_coins and _coin_request != ""
		_coins.visible = not _coin_display.visible
		if _coin_display.visible:
			var balance := PlayerData.split_money(_account_balance)
			for i in _denominations.size():
				_denominations[i].text = str(balance[InventorySheet.COINS[i]])
		if _account_coins and _coin_request == "":
			_coins.text = "VAULT COINS: LOADING"
		else:
			var balance := _account_balance if _account_coins else PlayerData.vault_copper
			_coins.text = "VAULT COINS: " + PlayerData.money_string(balance).to_upper()
		var locked := _account_coins and (_coin_request == "" or _coin_pending)
		_deposit.disabled = locked or (_account_coins and PlayerData.total_copper() <= 0)
		_withdraw.disabled = locked or (_account_coins and _account_balance <= 0)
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

extends SceneTree
## G38 Wave 2B 回歸測試：REQ-01《貨殖市佔》第 5 頁籤與全介面壟斷稱號換裝。
## 驗證項目：
##   1. accounting_modal 具 5 個主分頁且第 5 頁籤為「貨殖市佔」；
##   2. 20 列固定物件池重複切換分頁與 refresh() 零重建、get_instance_id() 不變、子節點數不增；
##   3. 開局無自有工坊時正確顯示 UI_Empty_Vignette_AbacusLedger，且三處介面皆顯示「白身商賈」、隱藏空印章；
##   4. 迷霧未揭露時不洩漏天下數據（天下市佔與主要領跑者皆為「海圖未明」）；
##   5. 模擬注入單城／商圈／天下 3 階稱號（正式 W2-A 契約），驗證 accounting_modal、top_hud_bar、
##      yamen_treasury_modal 同步顯示對應印章（City / Circle / World）與稱號，且零 / ／ | ｜；
##   6. 頂欄保留「舶圈商引總覽」（商引 / 一階）不受破壞。

const UiRegistry = preload("res://ui/services/ui_registry.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")

const WORLD_MAP_SCN_PATH: String = "res://ui/world_map/world_map_screen.tscn"
const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"

const FORBIDDEN_CHARS: PackedStringArray = ["/", "／", "|", "｜"]


class MockW2ASession extends GameSession:
	var mock_rep_title: Dictionary = {}
	var mock_ms_data: Dictionary = {}

	func player_representative_monopoly_title() -> Dictionary:
		return mock_rep_title.duplicate(true)

	func build_market_share_ui_data() -> Dictionary:
		return mock_ms_data.duplicate(true)


var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	printerr("[FAIL] %s" % msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s（實際=%d 預期=%d）" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s（實際='%s' 預期='%s'）" % [msg, actual, expected])


func _assert_no_forbidden_chars(node: Node, scope_name: String) -> void:
	if node == null:
		return
	if node is Control and not (node as Control).visible:
		return
	if node is Label:
		var l: Label = node as Label
		for ch in FORBIDDEN_CHARS:
			if l.text.contains(ch):
				_fail("%s Label 含禁用字元 '%s': %s" % [scope_name, ch, l.text])
			if l.tooltip_text.contains(ch):
				_fail("%s Label Tooltip 含禁用字元 '%s': %s" % [scope_name, ch, l.tooltip_text])
	elif node is Button:
		var b: Button = node as Button
		for ch in FORBIDDEN_CHARS:
			if b.text.contains(ch):
				_fail("%s Button 含禁用字元 '%s': %s" % [scope_name, ch, b.text])
			if b.tooltip_text.contains(ch):
				_fail("%s Button Tooltip 含禁用字元 '%s': %s" % [scope_name, ch, b.tooltip_text])
	elif node is Control:
		var c: Control = node as Control
		for ch in FORBIDDEN_CHARS:
			if c.tooltip_text.contains(ch):
				_fail("%s Control Tooltip 含禁用字元 '%s': %s" % [scope_name, ch, c.tooltip_text])
	for child in node.get_children():
		_assert_no_forbidden_chars(child, scope_name)


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		_run_all.call_deferred()
	return false


func _make_mock_goods_rows(base_session: GameSession, world_revealed: bool, tier: String, title_zh: String, seal_key: String, share_bps: int) -> Array:
	var rows: Array = []
	var goods: Array = base_session.active_goods_list()
	for i in range(goods.size()):
		var g_v: Variant = goods[i]
		var gid: String = String((g_v as Dictionary).get("good_id", "")) if g_v is Dictionary else String(g_v)
		var gzh: String = base_session.good_name_zh(gid)
		var is_first: bool = (i == 0)
		rows.append({
			"good_id": gid,
			"good_name_zh": gzh,
			"player_city_shares": [{"city_id": TEST_HOME_PORT, "city_name_zh": "香港", "share_bps": 7250}] if is_first else [],
			"player_circle_shares": [{"circle_id": "liangguang", "circle_name_zh": "兩廣圈", "share_bps": 5600}] if (is_first and tier in ["circle", "world"]) else [],
			"player_world_share_bps": share_bps if (world_revealed and is_first) else 0,
			"highest_tier": tier if is_first else "",
			"highest_title_zh": title_zh if is_first else "",
			"seal_asset_key": seal_key if is_first else "",
			"has_any_share": is_first,
			"world_revealed": world_revealed,
			"leader_name_zh": "永泰總號" if world_revealed else "",
			"leader_share_bps": 4380 if world_revealed else 0,
			"is_tied_top": false,
		})
	return rows


func _count_descendants(n: Node) -> int:
	var total: int = 0
	for ch in n.get_children():
		total += 1 + _count_descendants(ch)
	return total


func _run_all() -> void:
	UIMotion.instant_mode = true
	var session := GameSession.new()
	var init_r: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(init_r.get("ok", false)), "開局應成功: %s" % String(init_r.get("error", "")))
	session.set_sim_speed(0)
	UiRegistry.set_session(session)

	var scn: PackedScene = load(WORLD_MAP_SCN_PATH) as PackedScene
	_assert_true(scn != null, "應成功載入 world_map_screen.tscn")
	var screen: Node = scn.instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame

	var top_bar: TopHudBar = screen.call("get_top_bar") as TopHudBar
	var acct: AccountingModal = screen.call("get_accounting_modal") as AccountingModal
	var ym: YamenTreasuryModal = screen.call("get_yamen_modal") as YamenTreasuryModal
	var assets: AssetProvider = UiRegistry.get_assets()
	var themes: ThemeBuilder = UiRegistry.get_theme_builder()

	# ── 1. 頁籤數量與命名 ──
	_assert_eq_int(AccountingModal.TAB_LABELS.size(), 5, "AccountingModal 應具 5 個主分頁")
	_assert_eq_str(AccountingModal.TAB_LABELS[AccountingModal.TAB_MARKET_SHARE], "貨殖市佔", "第 5 頁籤應為貨殖市佔")
	_assert_eq_int(AccountingModal.TAB_MARKET_SHARE, 4, "TAB_MARKET_SHARE 索引應為 4")

	# ── 2. Day 0 開局空態、迷霧防洩漏、白身商賈與頂欄商引保留 ──
	var tb_ctrls: Dictionary = top_bar.get_controls()
	var rep_lbl: Label = tb_ctrls["reputation_label"] as Label
	_assert_true("商引" in rep_lbl.text and "一階" in rep_lbl.text, "頂欄仍須保留舶圈商引（商引／一階）")
	var tb_mono_lbl: Label = tb_ctrls["monopoly_title_label"] as Label
	var tb_mono_seal: TextureRect = tb_ctrls["monopoly_title_seal"] as TextureRect
	_assert_eq_str(tb_mono_lbl.text, "白身商賈", "Day 0 頂欄壟斷稱號應顯示白身商賈")
	_assert_true(not tb_mono_seal.visible, "Day 0 無稱號時頂欄印章應隱藏不顯示破圖框")
	_assert_no_forbidden_chars(top_bar, "TopHudBar_Day0")

	acct.open_modal(AccountingModal.TAB_MARKET_SHARE)
	await process_frame
	_assert_eq_int(int(acct.rendered_row_counts().get("tab_count", 0)), 5, "rendered_row_counts().tab_count 應為 5")
	_assert_true(acct.get_market_share_page().visible, "開啟第 5 頁籤後 PageMarketShare 應可見")
	var empty_box: Control = acct.get_market_share_empty_box()
	_assert_true(empty_box != null and empty_box.visible, "Day 0 無自有工坊時應顯示算盤帳冊空態插畫")
	var vig_icon: TextureRect = empty_box.find_child("MarketShareEmptyVignetteIcon", true, false) as TextureRect
	_assert_true(vig_icon != null and vig_icon.texture != null, "空態插畫 UI_Empty_Vignette_AbacusLedger 貼圖應成功載入")

	var ms_data_d0: Dictionary = acct.get_market_share_last_data()
	_assert_true(bool(ms_data_d0.get("world_revealed", false)), "G40-P1 開局天下海圖應全面公開")
	var pool: Array = acct.get_market_share_row_pool()
	_assert_eq_int(pool.size(), 20, "貨殖市佔物件池應固定 20 列")
	var first_rw: Dictionary = pool[0] as Dictionary
	_assert_true((first_rw["world_lbl"] as Label).text != "海圖未明", "G40-P1 本號天下市佔不得顯示海圖未明")
	_assert_true((first_rw["leader_lbl"] as Label).text != "海圖未明", "G40-P1 主要領跑者不得顯示海圖未明")
	_assert_true("白身商賈" in (acct.get_market_share_page().find_child("MarketShareRepTitle", true, false) as Label).text, "Day 0 帳房貨殖市佔摘要應顯示白身商賈")
	_assert_no_forbidden_chars(acct.get_market_share_page(), "AccountingMarketShare_Day0")

	# ── 3. 物件池複用：重複切換分頁與 refresh() 零新增節點 ──
	var base_desc: int = _count_descendants(acct.get_market_share_page())
	var base_ids: Array = []
	for rw_v in pool:
		base_ids.append(((rw_v as Dictionary)["panel"] as Control).get_instance_id())
	for _k in range(5):
		acct.set_active_tab(AccountingModal.TAB_OVERVIEW)
		acct.set_active_tab(AccountingModal.TAB_MARKET_SHARE)
		acct.refresh()
		await process_frame
	_assert_eq_int(_count_descendants(acct.get_market_share_page()), base_desc, "重複切換頁籤與 refresh() 後子節點總數不得增加")
	for i in range(pool.size()):
		_assert_eq_int(((pool[i] as Dictionary)["panel"] as Control).get_instance_id(), int(base_ids[i]), "物件池第 %d 列實例 ID 不得重建" % i)

	acct.close_modal()

	# ── 4. 衙門 Day 0 驗證 ──
	screen.call("open_yamen_modal", TEST_HOME_PORT, YamenTreasuryModal.TAB_ELECTION)
	await process_frame
	var ym_ctrls: Dictionary = ym.get_controls()
	var ym_mono_lbl: Label = ym_ctrls["monopoly_title_label"] as Label
	var ym_mono_seal: TextureRect = ym_ctrls["monopoly_title_seal"] as TextureRect
	_assert_true("白身商賈" in ym_mono_lbl.text, "Day 0 衙門應顯示白身商賈")
	_assert_true(not ym_mono_seal.visible, "Day 0 衙門無稱號時印章應隱藏")
	_assert_no_forbidden_chars(ym, "Yamen_Day0")
	screen.call("close_active_modal")

	# ── 5. 模擬注入單城／商圈／天下 3 階稱號，驗證三介面同步換裝 ──
	var mock_sess := MockW2ASession.new()
	var mock_ok: Dictionary = mock_sess.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"ship_type_id": "shachuan",
		"starting_cash": TEST_STARTING_CASH,
		"player_display_name": "香港萬昌行",
	})
	_assert_true(bool(mock_ok.get("ok", false)), "MockW2ASession 開局應成功")

	var mock_top := TopHudBar.new()
	mock_top.setup(assets, themes)
	root.add_child(mock_top)

	var mock_acct := AccountingModal.new()
	mock_acct.setup(mock_sess, assets, themes)
	root.add_child(mock_acct)

	var mock_ym := YamenTreasuryModal.new()
	mock_ym.setup(mock_sess, assets, themes)
	root.add_child(mock_ym)

	var cases: Array = [
		{"tier": "city", "title_zh": "香港米獨佔", "seal": "UI_Seal_Monopoly_City", "bps": 7250, "world_rev": false, "scope": "香港"},
		{"tier": "circle", "title_zh": "兩廣米霸主", "seal": "UI_Seal_Monopoly_Circle", "bps": 5600, "world_rev": false, "scope": "兩廣圈"},
		{"tier": "world", "title_zh": "天下米王", "seal": "UI_Seal_Monopoly_World", "bps": 4680, "world_rev": true, "scope": "天下"},
	]

	for c_v in cases:
		var c: Dictionary = c_v as Dictionary
		var tier_s: String = String(c["tier"])
		var title_s: String = String(c["title_zh"])
		var seal_s: String = String(c["seal"])
		var bps_i: int = int(c["bps"])
		var w_rev: bool = bool(c["world_rev"])
		var rep_d: Dictionary = {
			"has_title": true,
			"tier": tier_s,
			"title_zh": title_s,
			"good_id": "rice",
			"good_name_zh": "米",
			"scope_name_zh": String(c["scope"]),
			"share_bps": bps_i,
			"seal_asset_key": seal_s,
			"all_titles": [{"tier": tier_s, "title_zh": title_s, "good_id": "rice", "share_bps": bps_i, "seal_asset_key": seal_s}],
		}
		mock_sess.mock_rep_title = rep_d
		mock_sess.mock_ms_data = {
			"ok": true,
			"day": 12,
			"player_owner_key": "player:player_1",
			"representative_title": rep_d,
			"world_revealed": w_rev,
			"explored_port_count": 14 if w_rev else 6,
			"total_port_count": 18,
			"goods_rows": _make_mock_goods_rows(mock_sess, w_rev, tier_s, title_s, seal_s, bps_i),
			"has_any_player_production": true,
		}

		mock_top.refresh(mock_sess)
		mock_acct.open_modal(AccountingModal.TAB_MARKET_SHARE)
		mock_ym.open_modal(TEST_HOME_PORT, YamenTreasuryModal.TAB_ELECTION)
		await process_frame

		var mt_c: Dictionary = mock_top.get_controls()
		_assert_eq_str((mt_c["monopoly_title_label"] as Label).text, title_s, "頂欄應同步顯示 %s 稱號" % tier_s)
		_assert_true((mt_c["monopoly_title_seal"] as TextureRect).visible and (mt_c["monopoly_title_seal"] as TextureRect).texture != null, "頂欄 %s 印章應可見且已載入" % tier_s)

		_assert_true(not mock_acct.get_market_share_empty_box().visible, "有自有工坊後應隱藏空態插畫 (%s)" % tier_s)
		var acct_rep_lbl: Label = mock_acct.get_market_share_page().find_child("MarketShareRepTitle", true, false) as Label
		_assert_true(title_s in acct_rep_lbl.text, "帳房應同步顯示 %s 稱號" % tier_s)
		var acct_rep_seal: TextureRect = mock_acct.get_market_share_page().find_child("MarketShareRepSeal", true, false) as TextureRect
		_assert_true(acct_rep_seal.visible and acct_rep_seal.texture != null, "帳房 %s 主印章應可見且已載入" % tier_s)
		var row0: Dictionary = mock_acct.get_market_share_row_pool()[0] as Dictionary
		_assert_eq_str((row0["title_lbl"] as Label).text, title_s, "第 0 列應顯示 %s 尊號" % tier_s)
		_assert_true((row0["seal_ico"] as TextureRect).visible, "第 0 列 %s 迷你印章應可見" % tier_s)
		if w_rev:
			_assert_eq_str((row0["world_lbl"] as Label).text, "46.8%", "天下已揭露時應顯示百分比市佔")
			_assert_true("永泰總號" in (row0["leader_lbl"] as Label).text, "天下已揭露時應顯示主要領跑者")
		else:
			_assert_true((row0["world_lbl"] as Label).text != "海圖未明", "G40-P1 不得再顯示海圖未明 (%s)" % tier_s)
			_assert_true((row0["leader_lbl"] as Label).text != "海圖未明", "G40-P1 不得再顯示海圖未明 (%s)" % tier_s)

		var mym_c: Dictionary = mock_ym.get_controls()
		_assert_true(title_s in (mym_c["monopoly_title_label"] as Label).text, "衙門應同步顯示 %s 稱號" % tier_s)
		_assert_true((mym_c["monopoly_title_seal"] as TextureRect).visible and (mym_c["monopoly_title_seal"] as TextureRect).texture != null, "衙門 %s 印章應可見且已載入" % tier_s)

		_assert_no_forbidden_chars(mock_top, "TopHudBar_%s" % tier_s)
		_assert_no_forbidden_chars(mock_acct.get_market_share_page(), "AccountingMS_%s" % tier_s)
		_assert_no_forbidden_chars(mock_ym, "Yamen_%s" % tier_s)

	mock_top.free()
	mock_acct.free()
	mock_ym.free()
	mock_sess = null

	if screen.get_parent() == root:
		root.remove_child(screen)
	screen.free()
	UiRegistry.clear()
	await process_frame

	if _failures.size() > 0:
		printerr("[G38-W2B-Smoke] 失敗項目數: %d" % _failures.size())
		for msg in _failures:
			printerr("  - %s" % msg)
		quit(1)
		return
	print("[PASS] G38 W2B REQ-01《貨殖市佔》5 頁籤、物件池、迷霧防洩漏、空態算盤插畫與三介面 3 階印章同步換裝全數通過")
	quit(0)

extends SceneTree
## G39-W1B 回歸測試：資料橋接層統一升級（開局全圖商業基準快照＋消費定位＋實需過濾＋階層人口）。
## 驗證項目：
##   1. 開局 Day 1 全部 18 港皆有快照市價、實質港稅與三階層人口（pop_poor + pop_middle + pop_rich == pop_total，百分比總和 == 100），
##      商業欄位零「未探明／已探明」、零 / ／ | ｜；
##   2. 非在場港不洩漏即時變化（改動非在場港市價／庫存／稅率後，快照查詢仍回傳開局快照）；
##   3. 海寇／十三要衝仍維持「目擊／酒館傳聞」隔離，不洩漏未目擊座標；
##   4. build_good_consumer_profile 對民生品（米／布）與純工坊原料（生絲／金屬礦）動態輸出正確定位；
##   5. build_market_good_intel 針對生絲等純工坊原料，絕不會把「無絲綢工坊需求的天花板價港口」排為推薦首選；
##   6. build_port_gazetteer_data 支援 pop_total / pop_poor / pop_middle / pop_rich / tax_asc 排序；
##   7. build_fleet_auto_route_ui_data 每個可選城市均附帶 specialty_good_ids / specialty_names_zh / specialty_text_zh；
##   8. build_market_share_ui_data 的 world_revealed 門檻仍依實際親訪或設棧數判斷，不被開局基準快照破壞。

const GameSession = preload("res://ui/services/game_session.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const TraderIntel = preload("res://core/shipping/trader_intel.gd")
const BrokerIntel = preload("res://core/shipping/broker_intel.gd")

const TEST_SEED: int = 42
const TEST_HOME_PORT: String = "hongkong"
const TEST_STARTING_CASH: String = "50000"
const EXPECTED_PORT_COUNT: int = 18
const EXPECTED_GOOD_COUNT: int = 20

const FORBIDDEN_CHARS: PackedStringArray = ["/", "／", "|", "｜"]
const FORBIDDEN_TERMS: PackedStringArray = ["未探明", "已探明"]

var _started: bool = false
var _failures: PackedStringArray = []


func _fail(msg: String) -> void:
	_failures.append(msg)
	push_error("[G39-W1B-FAIL] " + msg)


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _assert_eq_int(actual: int, expected: int, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual=%d expected=%d)" % [msg, actual, expected])


func _assert_eq_str(actual: String, expected: String, msg: String) -> void:
	if actual != expected:
		_fail("%s (actual='%s' expected='%s')" % [msg, actual, expected])


func _assert_clean_text(text: String, ctx: String) -> void:
	for ch in FORBIDDEN_CHARS:
		if ch in text:
			_fail("%s 含禁用斜線／管道符 '%s'：%s" % [ctx, ch, text])
	for term in FORBIDDEN_TERMS:
		if term in text:
			_fail("%s 含已退役字樣 '%s'：%s" % [ctx, term, text])


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_run_all()
	return true


func _run_all() -> void:
	var session: GameSession = GameSession.new()
	var start_res: Dictionary = session.start_new_game(TEST_SEED, {
		"home_port_id": TEST_HOME_PORT,
		"starting_cash": TEST_STARTING_CASH,
	})
	_assert_true(bool(start_res.get("ok", false)), "start_new_game 應成功")
	var world = session.world()
	_assert_true(world != null, "world 應已建立")

	var all_ports: Array = session.all_city_ids_sorted()
	_assert_eq_int(all_ports.size(), EXPECTED_PORT_COUNT, "全圖港口數應為 18")

	# ── 1. 契約 1 + 4：開局全圖商業基準快照、階層人口與實質港稅 ──
	var gz: Dictionary = session.build_port_gazetteer_data(GameSession.GAZETTE_SORT_POP_TOTAL)
	var gz_rows: Array = gz.get("rows", []) as Array
	_assert_eq_int(gz_rows.size(), EXPECTED_PORT_COUNT, "海疆港誌列數應為 18")
	for gr_v in gz_rows:
		var gr: Dictionary = gr_v as Dictionary
		var cid: String = String(gr.get("city_id", ""))
		_assert_true(bool(gr.get("known", false)) and bool(gr.get("is_known", false)), "港誌 %s 開局應 known/is_known=true" % cid)
		var pt: int = int(gr.get("pop_total", -1))
		var pp: int = int(gr.get("pop_poor", -1))
		var pm: int = int(gr.get("pop_middle", -1))
		var pr: int = int(gr.get("pop_rich", -1))
		_assert_true(pt > 0, "港誌 %s 總人口應 > 0" % cid)
		_assert_eq_int(pp + pm + pr, pt, "港誌 %s 三階層人口加總應等於總人口" % cid)
		var pct_sum: int = int(gr.get("pop_poor_pct", -1)) + int(gr.get("pop_middle_pct", -1)) + int(gr.get("pop_rich_pct", -1))
		_assert_eq_int(pct_sum, 100, "港誌 %s 三階層百分比總和應為 100" % cid)
		_assert_true(int(gr.get("tax_rate_bps", -1)) >= 0, "港誌 %s tax_rate_bps 應 >= 0" % cid)
		_assert_true(not String(gr.get("tax_text", "")).is_empty(), "港誌 %s tax_text 不可為空" % cid)
		_assert_clean_text(String(gr.get("pop_breakdown_short_zh", "")), "Gazette.pop_breakdown." + cid)
		_assert_clean_text(String(gr.get("tax_text", "")), "Gazette.tax_text." + cid)
		_assert_clean_text(String(gr.get("age_text", "")), "Gazette.age_text." + cid)
		_assert_clean_text(String(gr.get("pop_text", "")), "Gazette.pop_text." + cid)
		if cid != TEST_HOME_PORT:
			_assert_eq_str(String(gr.get("age_text", "")), "開局快照", "開局非在場港 %s age_text 應為 開局快照" % cid)
		else:
			_assert_eq_str(String(gr.get("age_text", "")), "即時", "母港 %s age_text 應為 即時" % cid)

		# 港口浮窗 / 海圖 Hover / 城情 皆須帶完整階層人口與零未探明
		var pop_d: Dictionary = session.build_port_info_popup_data(cid)
		_assert_true(bool(pop_d.get("known", false)) and bool(pop_d.get("is_known", false)), "PortInfoPopup %s 應 known=true" % cid)
		_assert_eq_int(int(pop_d.get("pop_poor", -1)) + int(pop_d.get("pop_middle", -1)) + int(pop_d.get("pop_rich", -1)), int(pop_d.get("pop_total", -2)), "PortInfoPopup %s 階層人口守恆" % cid)
		_assert_clean_text(String(pop_d.get("population_text", "")), "Popup.pop." + cid)
		_assert_clean_text(String(pop_d.get("pop_breakdown_short_zh", "")), "Popup.pop_short." + cid)
		_assert_clean_text(String(pop_d.get("intel_status_text", "")), "Popup.intel_status." + cid)

		var hov_d: Dictionary = session.build_sea_map_port_hover_data(cid)
		_assert_true(bool(hov_d.get("known", false)) and bool(hov_d.get("is_known", false)), "Hover %s 應 known=true" % cid)
		_assert_eq_int(int(hov_d.get("pop_poor", -1)) + int(hov_d.get("pop_middle", -1)) + int(hov_d.get("pop_rich", -1)), int(hov_d.get("pop_total", -2)), "Hover %s 階層人口守恆" % cid)
		_assert_clean_text(String(hov_d.get("tax_text", "")), "Hover.tax." + cid)
		_assert_clean_text(String(hov_d.get("pop_breakdown_short_zh", "")), "Hover.pop_short." + cid)

		var ci_d: Dictionary = session.build_city_info_data(cid)
		_assert_true(bool(ci_d.get("known", false)) and bool(ci_d.get("is_known", false)), "CityInfo %s 應 known=true" % cid)
		_assert_eq_int(int(ci_d.get("pop_poor", -1)) + int(ci_d.get("pop_middle", -1)) + int(ci_d.get("pop_rich", -1)), int(ci_d.get("pop_total", -2)), "CityInfo %s 階層人口守恆" % cid)
		_assert_clean_text(String(ci_d.get("pop_breakdown_short_zh", "")), "CityInfo.pop_short." + cid)
		var liv_d: Dictionary = ci_d.get("livelihood", {}) as Dictionary
		_assert_clean_text(String(liv_d.get("banner_state_text", "")), "CityInfo.liv_banner." + cid)
		for lrow_v in (liv_d.get("class_rows", []) as Array):
			var lrow: Dictionary = lrow_v as Dictionary
			_assert_clean_text(String(lrow.get("status_tag", "")), "CityInfo.liv_tag." + cid)
			_assert_clean_text(String(lrow.get("line3_text", "")), "CityInfo.liv_line3." + cid)

	# 牙行 v2 價格與港情
	var bg_prices: Array = session.build_broker_guild_v2_prices_by_good("rice", TEST_HOME_PORT)
	_assert_eq_int(bg_prices.size(), EXPECTED_PORT_COUNT, "牙行 v2 單貨比價應有 18 港")
	for bp_v in bg_prices:
		var bp: Dictionary = bp_v as Dictionary
		var bcid: String = String(bp.get("city_id", ""))
		_assert_true(bool(bp.get("known", false)) and bool(bp.get("is_known", false)), "牙行 v2 %s 開局應 known=true" % bcid)
		_assert_clean_text(String(bp.get("price_text", "")), "BrokerV2.px." + bcid)
		_assert_clean_text(String(bp.get("freshness_text", "")), "BrokerV2.fresh." + bcid)
		_assert_clean_text(String(bp.get("demand_status_zh", "")), "BrokerV2.dem." + bcid)

	var nag_det: Dictionary = session.build_broker_guild_v2_port_detail("nagasaki", TEST_HOME_PORT)
	_assert_true(bool(nag_det.get("known", false)), "牙行港情詳情 nagasaki 開局應 known=true")
	_assert_eq_str(String(nag_det.get("freshness_text", "")), "開局快照", "牙行港情 nagasaki 開局時效應為 開局快照")
	_assert_clean_text(String(nag_det.get("tax_text", "")), "BrokerV2.port.tax")
	_assert_clean_text(String(nag_det.get("pop_breakdown_short_zh", "")), "BrokerV2.port.pop")

	var bg_ui: Dictionary = session.build_broker_guild_ui_data("rice")
	_assert_eq_int(int(bg_ui.get("known_port_count", 0)), EXPECTED_PORT_COUNT, "牙行 UI 總覽開局已知港數應為 18")

	var priv_v: Dictionary = session.build_filtered_private_intel_view("rice")
	var priv_sum: Dictionary = priv_v.get("summary", {}) as Dictionary
	_assert_eq_int(int(priv_sum.get("valid_port_count", 0)), EXPECTED_PORT_COUNT, "私簿篩選摘要開局應涵蓋 18 港基準快照")

	# 市佔天下揭露門檻仍依實際親訪數，不可因開局基準快照提前揭露
	var ms_d: Dictionary = session.build_market_share_ui_data()
	_assert_true(not bool(ms_d.get("world_revealed", true)), "開局僅母港已親訪，天下海圖應維持未揭露")

	# ── 2. 非在場港不洩漏即時變化（僅讀 broker_intel 快照） ──
	var target_ext: String = "nagasaki"
	var orig_tax_txt: String = session.city_trade_tax_text(target_ext)
	var orig_rice_snap_px: int = -1
	for bp_v2 in bg_prices:
		if String((bp_v2 as Dictionary).get("city_id", "")) == target_ext:
			orig_rice_snap_px = int((bp_v2 as Dictionary).get("price_raw", -1))
			break
	var nag_sim = world.get_city(target_ext)
	var nag_mkt = nag_sim.market()
	# 強制改動非在場港即時庫存與稅率，未經郵袋更新
	nag_sim.city_warehouse().withdraw("rice", maxi(0, nag_sim.city_warehouse().quantity_of("rice") - 1000))
	nag_mkt.trade_tax_rate = PackedInt64Array([19, 100])
	_assert_eq_str(session.city_trade_tax_text(target_ext), orig_tax_txt, "非在場港即時稅率改動不得洩漏至 UI 快照")
	var bg_prices_after: Array = session.build_broker_guild_v2_prices_by_good("rice", TEST_HOME_PORT)
	var after_rice_px: int = -1
	for bp_v3 in bg_prices_after:
		if String((bp_v3 as Dictionary).get("city_id", "")) == target_ext:
			after_rice_px = int((bp_v3 as Dictionary).get("price_raw", -1))
			break
	_assert_eq_int(after_rice_px, orig_rice_snap_px, "非在場港即時市價變動不得洩漏至牙行快照")

	# ── 3. 海寇／十三要衝仍受目擊／酒館傳聞隔離 ──
	var rumors: Array = session.build_broker_guild_chokepoint_rumors(TEST_HOME_PORT)
	_assert_eq_int(rumors.size(), 13, "十三要衝風聞錄應維持 13 筆")
	var leaked_pirate_pos: bool = false
	var pd = world.pirate_director() if world.has_method("pirate_director") else null
	if pd != null:
		for rm_v in rumors:
			var rm: Dictionary = rm_v as Dictionary
			if bool(rm.get("has_intel", false)):
				var txt: String = String(rm.get("status_text", ""))
				_assert_true(("鄰近風聞" in txt) or ("曾有交戰" in txt), "要衝情報僅限鄰近酒館風聞或親眼戰報: %s" % txt)
			if "座標" in String(rm.get("status_text", "")):
				leaked_pirate_pos = true
	_assert_true(not leaked_pirate_pos, "海寇要衝風聞絕不可洩漏座標")

	# ── 4. 契約 2：build_good_consumer_profile 動態推導 ──
	var p_rice: Dictionary = session.build_good_consumer_profile("rice")
	_assert_true(not bool(p_rice.get("is_workshop_input_only", true)), "米應非純工坊原料")
	_assert_true((p_rice.get("consumer_classes", []) as Array).has("poor"), "米應含貧民消費階層")
	_assert_clean_text(String(p_rice.get("consumer_summary_zh", "")), "ConsumerProfile.rice.summary")
	_assert_clean_text(String(p_rice.get("target_port_hint_zh", "")), "ConsumerProfile.rice.hint")

	var p_cloth: Dictionary = session.build_good_consumer_profile("cloth")
	_assert_true(not bool(p_cloth.get("is_workshop_input_only", true)), "布匹應非純工坊原料")
	_assert_true((p_cloth.get("consumer_classes", []) as Array).has("middle"), "布匹應含中產消費階層")
	_assert_true(not (p_cloth.get("consumer_classes", []) as Array).has("poor"), "布匹不應含貧民直耗")
	_assert_clean_text(String(p_cloth.get("consumer_summary_zh", "")), "ConsumerProfile.cloth.summary")

	var p_raw_silk: Dictionary = session.build_good_consumer_profile("raw_silk")
	_assert_true(bool(p_raw_silk.get("is_workshop_input_only", false)), "生絲應為純工坊原料")
	_assert_eq_int((p_raw_silk.get("consumer_classes", []) as Array).size(), 0, "生絲不應有居民直耗階層")
	_assert_true((p_raw_silk.get("consuming_workshop_names_zh", []) as Array).has("絲綢工坊"), "生絲消耗工坊應含絲綢工坊")
	_assert_clean_text(String(p_raw_silk.get("consumer_summary_zh", "")), "ConsumerProfile.raw_silk.summary")
	_assert_clean_text(String(p_raw_silk.get("target_port_hint_zh", "")), "ConsumerProfile.raw_silk.hint")

	var p_ore: Dictionary = session.build_good_consumer_profile("ore")
	_assert_true(bool(p_ore.get("is_workshop_input_only", false)), "金屬礦應為純工坊原料")
	_assert_eq_int((p_ore.get("consumer_classes", []) as Array).size(), 0, "金屬礦不應有居民直耗階層")

	var mkt_rows: Array = session.build_market_counter_rows(TEST_HOME_PORT, null, GameSession.CHANNEL_MARKET_WH, 1)
	_assert_eq_int(mkt_rows.size(), EXPECTED_GOOD_COUNT, "市場商品列應有 20 項")
	for mr_v in mkt_rows:
		var mr: Dictionary = mr_v as Dictionary
		_assert_true(mr.has("consumer_profile") and mr["consumer_profile"] is Dictionary, "market row 應內嵌 consumer_profile")
		_assert_true(not String(mr.get("consumer_summary_zh", "")).is_empty(), "market row 應有 consumer_summary_zh")
		_assert_true(not String(mr.get("target_port_hint_zh", "")).is_empty(), "market row 應有 target_port_hint_zh")
		_assert_clean_text(String(mr.get("consumer_summary_zh", "")), "MarketRow.summary." + String(mr.get("good_id", "")))
		_assert_clean_text(String(mr.get("target_port_hint_zh", "")), "MarketRow.hint." + String(mr.get("good_id", "")))

	# ── 5. 契約 3：生絲高價推薦實需過濾（絕不推無絲綢工坊之天花板價港） ──
	# 在「無絲綢工坊」的釜山快照中人為注入 0 庫存（天花板價），驗證推薦仍必選有絲綢工坊之港（登州或寧波）
	var bi: BrokerIntel = session.built_payload().get("broker_intel", null) as BrokerIntel
	_assert_true(bi != null, "broker_intel 應存在")
	if bi != null:
		var p_owner_snaps: Dictionary = bi.owner_ledger_snapshot(session.player_account_ref())
		var busan_base: TraderIntel.CityMarketIntel = p_owner_snaps.get("busan", null) as TraderIntel.CityMarketIntel
		if busan_base != null:
			var fake_stocks: Dictionary = busan_base.stocks_by_good.duplicate()
			fake_stocks["raw_silk"] = 0
			var fake_snap: TraderIntel.CityMarketIntel = TraderIntel.CityMarketIntel.from_derived(busan_base, fake_stocks, busan_base.buy_orders_by_good, false, true, true)
			fake_snap.observed_tick = 24
			p_owner_snaps["busan"] = fake_snap
			# 同步至 port_ledger 避免較舊快照混淆
			var p_led: Dictionary = bi.port_ledger_snapshot(TEST_HOME_PORT)
			p_led["busan"] = fake_snap

	var silk_intel: Dictionary = session.build_market_good_intel(TEST_HOME_PORT, "raw_silk")
	_assert_true(silk_intel.has("consumer_profile"), "build_market_good_intel 應內嵌 consumer_profile")
	_assert_true(bool(silk_intel.get("is_workshop_input_only", false)), "raw_silk intel 應標記純工坊原料")
	_assert_true(bool(silk_intel.get("has_real_demand_sell_port", false)), "生絲應存在有本地需求之賣出港（登州／寧波）")
	var top_sell: Array = silk_intel.get("broker_top_sell", []) as Array
	_assert_true(not top_sell.is_empty(), "生絲推薦賣出港不應為空")
	if not top_sell.is_empty():
		var best_sell_row: Dictionary = top_sell[0] as Dictionary
		_assert_true(bool(best_sell_row.get("has_real_demand", false)), "生絲推薦首選賣出港必須 has_real_demand=true")
		_assert_true(int(best_sell_row.get("est_daily_demand_raw", 0)) > 0, "生絲推薦首選 est_daily_demand_raw 必須 > 0")
		_assert_true(String(best_sell_row.get("city_id", "")) != "busan", "無絲綢工坊需求的天花板價釜山絕不可成為生絲推薦首選")
		_assert_true(String(best_sell_row.get("city_id", "")) in ["dengzhou", "ningbo"], "生絲首選應為有絲綢工坊之登州或寧波（actual=%s）" % String(best_sell_row.get("city_id", "")))
	var ext_all: Array = silk_intel.get("external_port_rows", []) as Array
	var saw_no_demand: bool = false
	for er_v in ext_all:
		var er: Dictionary = er_v as Dictionary
		if not bool(er.get("has_real_demand", false)):
			saw_no_demand = true
			_assert_eq_str(String(er.get("demand_status_zh", "")), "無本地需求", "零需求外港 demand_status_zh 應為 無本地需求")
		else:
			_assert_true(not saw_no_demand, "排序中所有 has_real_demand=true 港口必須排在 has_real_demand=false 之前")

	# ── 6. 契約 4：海疆港誌排序鍵驗證 ──
	var sort_checks: Array = [
		[GameSession.GAZETTE_SORT_POP_TOTAL, "pop_total", false],
		[GameSession.GAZETTE_SORT_POP_POOR, "pop_poor", false],
		[GameSession.GAZETTE_SORT_POP_MIDDLE, "pop_middle", false],
		[GameSession.GAZETTE_SORT_POP_RICH, "pop_rich", false],
		[GameSession.GAZETTE_SORT_TAX_ASC, "tax_rate_bps", true],
	]
	for sc_v in sort_checks:
		var sc: Array = sc_v as Array
		var sk: String = String(sc[0])
		var fld: String = String(sc[1])
		var asc: bool = bool(sc[2])
		var s_gz: Dictionary = session.build_port_gazetteer_data(sk)
		var s_rows: Array = s_gz.get("rows", []) as Array
		_assert_eq_int(s_rows.size(), EXPECTED_PORT_COUNT, "排序 %s 列數應為 18" % sk)
		for i in range(1, s_rows.size()):
			var prev_v: int = int((s_rows[i - 1] as Dictionary).get(fld, 0))
			var cur_v: int = int((s_rows[i] as Dictionary).get(fld, 0))
			if asc:
				_assert_true(prev_v <= cur_v, "排序 %s 應為遞增（%d > %d）" % [sk, prev_v, cur_v])
			else:
				_assert_true(prev_v >= cur_v, "排序 %s 應為遞減（%d < %d）" % [sk, prev_v, cur_v])

	# ── 7. 契約 4.4：自動貿易選城清單特產欄位 ──
	var ar_d: Dictionary = session.build_fleet_auto_route_ui_data()
	_assert_true(bool(ar_d.get("ok", false)), "build_fleet_auto_route_ui_data 應成功")
	var port_opts: Array = ar_d.get("port_options", []) as Array
	_assert_eq_int(port_opts.size(), EXPECTED_PORT_COUNT, "自動貿易可選城市應為 18 港")
	for po_v in port_opts:
		var po: Dictionary = po_v as Dictionary
		var pcid: String = String(po.get("city_id", ""))
		_assert_true(po.has("specialty_good_ids") and po["specialty_good_ids"] is Array, "port_option %s 應含 specialty_good_ids" % pcid)
		_assert_true(po.has("specialty_names_zh") and po["specialty_names_zh"] is Array, "port_option %s 應含 specialty_names_zh" % pcid)
		var sp_txt: String = String(po.get("specialty_text_zh", ""))
		_assert_true(not sp_txt.is_empty(), "port_option %s specialty_text_zh 不可為空" % pcid)
		_assert_clean_text(sp_txt, "AutoRoute.port_opt.spec." + pcid)

	if not _failures.is_empty():
		push_error("[G39-W1B] FAILED with %d error(s)" % _failures.size())
		quit(1)
		return
	print("[G39-W1B] PASS — all assertions green (ports=%d goods=%d)" % [all_ports.size(), mkt_rows.size()])
	quit(0)

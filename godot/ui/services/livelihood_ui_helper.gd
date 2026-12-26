class_name LivelihoodUIHelper
extends RefCounted
## G25 跨四面板民生透明度與三級戰爭迷霧唯讀組裝輔助模組（單檔 < 500 行，零業務浮點）。
## 職責：
## 1. 動態讀取經濟規則與消耗設定（嚴禁硬寫假常數，如 base_cap 必取自設定檔真實值）。
## 2. 產生當日居民民生滿足狀態（優先讀日結快照，第 0 日或舊檔缺紀錄時唯讀試算，絕不改動倉庫）。
## 3. 依 Tier 1（即時在場）／Tier 2（歷史探明）／Tier 3（未探明）組裝城內橫匾、城情民心卡、市場拆帳與住宅短評。

const BigFrac = preload("res://core/num/big_frac.gd")
const IntFrac = preload("res://core/num/int_frac.gd")
const Settlement = preload("res://core/economy/settlement.gd")

const CLASS_ORDER: Array[int] = [
	Settlement.ResidentClass.POOR,
	Settlement.ResidentClass.MIDDLE,
	Settlement.ResidentClass.ELITE,
	Settlement.ResidentClass.RICH,
]
const CLASS_NAMES_ZH: Dictionary = {
	Settlement.ResidentClass.POOR: "平民",
	Settlement.ResidentClass.MIDDLE: "中產",
	Settlement.ResidentClass.ELITE: "精英",
	Settlement.ResidentClass.RICH: "富人",
}
const CLASS_KEYS: Dictionary = {
	Settlement.ResidentClass.POOR: "poor",
	Settlement.ResidentClass.MIDDLE: "middle",
	Settlement.ResidentClass.ELITE: "elite",
	Settlement.ResidentClass.RICH: "rich",
}
const CLASS_KEY_LIST: PackedStringArray = ["poor", "middle", "elite", "rich"]
const CLASS_PRIORITY_KEYS: PackedStringArray = ["rich", "elite", "middle", "poor"]

const SHORTAGE_ALERT_DAYS_THRESHOLD: int = 3


static func _bf_to_int(val: Variant, fallback: int) -> int:
	if val == null:
		return fallback
	if typeof(val) == TYPE_INT:
		return int(val)
	if val is PackedInt64Array:
		var bf: Array = BigFrac.from_int_frac(val as PackedInt64Array)
		return BigFrac.floor_int(bf) if not bf.is_empty() else fallback
	if val is Array and BigFrac.is_valid(val as Array):
		return BigFrac.floor_int(val as Array)
	if typeof(val) == TYPE_STRING:
		var s: String = String(val).strip_edges()
		if s.is_valid_int():
			return int(s)
		var dot: int = s.find(".")
		if dot > 0 and s.substr(0, dot).is_valid_int():
			return int(s.substr(0, dot))
	return fallback


static func read_satisfaction_thresholds(sim: Object) -> Dictionary:
	var cfg: Dictionary = sim.call("config") as Dictionary if sim != null else {}
	var sat_cfg: Dictionary = cfg.get("satisfaction_config", {}) as Dictionary
	var flow_cfg: Dictionary = cfg.get("population_flow_config", {}) as Dictionary
	return {
		"sat_max": _bf_to_int(sat_cfg.get("sat_max", null), 100),
		"base_cap": _bf_to_int(sat_cfg.get("base_cap", null), 80),
		"migration_threshold": _bf_to_int(sat_cfg.get("migration_threshold", sat_cfg.get("migration_threshold", null)), 60),
		"leave_threshold": _bf_to_int(flow_cfg.get("leave_threshold", sat_cfg.get("leave_threshold", null)), 30),
		"rich_demote_threshold": _bf_to_int(flow_cfg.get("rich_demote_threshold", null), 40),
	}


static func _parse_raw_rate(raw_v: Variant) -> Array:
	if raw_v == null:
		return BigFrac.zero()
	if raw_v is Array and BigFrac.is_valid(raw_v as Array):
		return raw_v as Array
	if raw_v is PackedInt64Array:
		var bf: Array = BigFrac.from_int_frac(raw_v as PackedInt64Array)
		return bf if not bf.is_empty() else BigFrac.zero()
	if typeof(raw_v) == TYPE_INT:
		return BigFrac.from_int(int(raw_v))
	if typeof(raw_v) == TYPE_STRING:
		var bf_s: Array = BigFrac.from_variant(String(raw_v))
		return bf_s if not bf_s.is_empty() else BigFrac.zero()
	return BigFrac.zero()


static func _class_table(tbl: Dictionary, cls_i: int) -> Dictionary:
	if tbl.has(cls_i) and tbl[cls_i] is Dictionary:
		return tbl[cls_i] as Dictionary
	var ck: String = String(CLASS_KEYS.get(cls_i, ""))
	if not ck.is_empty() and tbl.has(ck) and tbl[ck] is Dictionary:
		return tbl[ck] as Dictionary
	return {}


static func _dry_run_consumption_satisfied(sim: Object, bundle: Dictionary, qty_scale: int) -> Dictionary:
	var out: Dictionary = {}
	var pops: Dictionary = sim.call("populations") as Dictionary
	var wh: Object = sim.call("city_warehouse") as Object
	if wh == null:
		return out
	var cons_d: Dictionary = (bundle.get("consumption", {}) as Dictionary).get("per_capita_daily", {}) as Dictionary
	var avail_by_good: Dictionary = {}
	var qs_bf: Array = BigFrac.from_int(maxi(1, qty_scale))
	for cls_i in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var ck: String = String(Settlement.CLASS_VALUES[cls_i])
		var pop_n: int = int(pops.get(cls_i, 0))
		if pop_n <= 0:
			continue
		var cls_cons: Dictionary = _class_table(cons_d, cls_i)
		var row: Dictionary = {}
		var gkeys: Array = cls_cons.keys()
		gkeys.sort()
		for gv in gkeys:
			var gid: String = String(gv)
			var rate_bf: Array = _parse_raw_rate(cls_cons[gv])
			var dem_bf: Array = BigFrac.mul(BigFrac.mul(rate_bf, BigFrac.from_int(pop_n)), qs_bf)
			var dem_raw: int = BigFrac.round_half_to_even_int(dem_bf)
			if dem_raw <= 0:
				row[gid] = true
				continue
			if not avail_by_good.has(gid):
				avail_by_good[gid] = int(wh.call("quantity_of", gid))
			var av: int = int(avail_by_good[gid])
			var supplied: int = mini(av, dem_raw)
			avail_by_good[gid] = av - supplied
			row[gid] = (supplied >= dem_raw)
		out[ck] = row
	return out


static func resolve_consumption_satisfied_map(sim: Object, bundle: Dictionary, qty_scale: int) -> Dictionary:
	if sim.has_method("has_last_resident_consumption_snapshot") and bool(sim.call("has_last_resident_consumption_snapshot")):
		return sim.call("last_resident_consumption_satisfied") as Dictionary
	return _dry_run_consumption_satisfied(sim, bundle, qty_scale)


static func good_name_fallback(session: Object, good_id: String) -> String:
	if session != null and session.has_method("good_name_zh"):
		return String(session.call("good_name_zh", good_id))
	return good_id


static func build_class_livelihood_rows(
		session: Object,
		sim: Object,
		bundle: Dictionary,
		fog_tier: int,
		intel_snap: Object,
		age_days: int,
		qty_scale: int) -> Dictionary:
	var th: Dictionary = read_satisfaction_thresholds(sim)
	var sat_max: int = int(th["sat_max"])
	var base_cap: int = int(th["base_cap"])
	var mig_th: int = int(th["migration_threshold"])
	var leave_th: int = int(th["leave_threshold"])
	var rich_dem: int = int(th["rich_demote_threshold"])

	var cons_root: Dictionary = bundle.get("consumption", {}) as Dictionary
	var nec_map: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary
	var bon_map: Dictionary = cons_root.get("consumer_good_bonuses", {}) as Dictionary

	var pops: Dictionary = sim.call("populations") as Dictionary
	var sats_live: Dictionary = sim.call("satisfactions") as Dictionary
	var sat_snap: Dictionary = resolve_consumption_satisfied_map(sim, bundle, qty_scale) if fog_tier == 1 else {}
	var intel_sats: Dictionary = {}
	if fog_tier == 2 and intel_snap != null:
		var csi_v: Variant = intel_snap.get("class_satisfactions_int")
		if csi_v is Dictionary:
			intel_sats = csi_v as Dictionary

	var total_pop: int = 0
	for cls_i in CLASS_ORDER:
		total_pop += int(pops.get(cls_i, 0))
	var total_beds: int = int(sim.call("total_beds"))
	var vacant_beds: int = maxi(0, total_beds - total_pop)
	var is_full: bool = (total_beds > 0 and total_pop >= total_beds)

	if fog_tier == 2 and intel_snap != null:
		var it_pop: Variant = intel_snap.get("total_population")
		var it_beds: Variant = intel_snap.get("total_beds")
		if it_pop != null:
			total_pop = int(it_pop)
		if it_beds != null:
			total_beds = int(it_beds)
			vacant_beds = maxi(0, total_beds - total_pop)
			is_full = (total_beds > 0 and total_pop >= total_beds)

	var any_live_shortage: bool = false
	var poor_score_live: int = 0
	var rows: Array = []

	for cls_i in CLASS_ORDER:
		var ck: String = String(CLASS_KEYS[cls_i])
		var nm: String = String(CLASS_NAMES_ZH[cls_i])
		var cnt: int = int(pops.get(cls_i, 0)) if fog_tier == 1 else -1
		var pct_int: int = 0
		if fog_tier == 1 and total_pop > 0:
			pct_int = ((cnt * 10000) / total_pop + 50) / 100

		var nec_d: Dictionary = _class_table(nec_map, cls_i)
		var bon_d: Dictionary = _class_table(bon_map, cls_i)
		var nec_keys: Array = nec_d.keys()
		nec_keys.sort()
		var bon_keys: Array = bon_d.keys()
		bon_keys.sort()

		var sat_score: int = -1
		var nec_ok_cnt: int = 0
		var nec_tot: int = nec_keys.size()
		var bon_ok_cnt: int = 0
		var bon_tot: int = bon_keys.size()
		var missing_nec_names: PackedStringArray = PackedStringArray()
		var target_cap: int = base_cap
		var tip_nec_lines: PackedStringArray = PackedStringArray()
		var tip_bon_lines: PackedStringArray = PackedStringArray()

		if fog_tier == 1:
			var sv_v: Variant = sats_live.get(cls_i, null)
			sat_score = _bf_to_int(sv_v, mig_th)
			if cls_i == Settlement.ResidentClass.POOR:
				poor_score_live = sat_score
			var cls_sat_row: Dictionary = sat_snap.get(ck, {}) as Dictionary
			for gkv in nec_keys:
				var gid: String = String(gkv)
				var ok_g: bool = bool(cls_sat_row.get(gid, false))
				var gzh: String = good_name_fallback(session, gid)
				if ok_g:
					nec_ok_cnt += 1
					tip_nec_lines.append("%s［足］" % gzh)
				else:
					missing_nec_names.append(gzh)
					tip_nec_lines.append("%s［缺］" % gzh)
			if cnt > 0 and not missing_nec_names.is_empty():
				any_live_shortage = true
			for bkv in bon_keys:
				var bgid: String = String(bkv)
				var b_bonus: int = _bf_to_int(bon_d[bkv], 0)
				var ok_b: bool = bool(cls_sat_row.get(bgid, false))
				var bgzh: String = good_name_fallback(session, bgid)
				if ok_b:
					bon_ok_cnt += 1
					target_cap += b_bonus
					tip_bon_lines.append("%s［足 +%d上限］" % [bgzh, b_bonus])
				else:
					tip_bon_lines.append("%s［未供］" % bgzh)
			target_cap = mini(sat_max, target_cap)
		elif fog_tier == 2:
			if intel_sats.has(ck):
				sat_score = int(intel_sats[ck])
			if cls_i == Settlement.ResidentClass.POOR and sat_score >= 0:
				poor_score_live = sat_score

		var status_tag: String = "未探明"
		var status_tone: String = "muted"
		var line3_text: String = "未探明（親訪或設棧後解鎖）"
		var line3_alert: bool = false

		if fog_tier == 1:
			if cnt <= 0:
				status_tag = "暫無居民"
				status_tone = "muted"
				line3_text = "必需（%d） · 消費（%d） · 暫無入住" % [nec_tot, bon_tot]
			elif not missing_nec_names.is_empty():
				any_live_shortage = true
				line3_alert = true
				if cls_i == Settlement.ResidentClass.RICH and sat_score < rich_dem:
					status_tag = "降級警戒"
				elif sat_score < leave_th:
					status_tag = "外逃警戒"
				else:
					status_tag = "匱乏下滑"
				status_tone = "danger"
				line3_text = "必需缺：%s · 消費（%d／%d）" % ["、".join(missing_nec_names), bon_ok_cnt, bon_tot]
			elif sat_score >= mig_th:
				status_tag = "遷入晉升"
				status_tone = "good"
				line3_text = "必需（%d／%d）全齊 · 消費（%d／%d） · 上限 %d" % [nec_ok_cnt, nec_tot, bon_ok_cnt, bon_tot, target_cap]
			else:
				status_tag = "安穩"
				status_tone = "normal"
				line3_text = "必需（%d／%d）全齊 · 消費（%d／%d） · 上限 %d" % [nec_ok_cnt, nec_tot, bon_ok_cnt, bon_tot, target_cap]
		elif fog_tier == 2:
			status_tag = "%d 日前" % maxi(0, age_days)
			status_tone = "muted"
			line3_text = "即時供需須駐船或設棧探知"

		var tooltip_lines: PackedStringArray = PackedStringArray()
		if fog_tier == 1:
			tooltip_lines.append("%s 必需品：%s" % [nm, "、".join(tip_nec_lines) if not tip_nec_lines.is_empty() else "無"])
			tooltip_lines.append("%s 消費品：%s" % [nm, "、".join(tip_bon_lines) if not tip_bon_lines.is_empty() else "無（齊全可直達滿分）"])
		elif fog_tier == 2:
			tooltip_lines.append("情報時效：%d 日前探明（歷史民心分數僅供參考）" % maxi(0, age_days))
			tooltip_lines.append("即時供需與當日缺貨須派駐船隊或開立本號商棧方可探知")
		else:
			tooltip_lines.append("尚未探明本港居民民心，親訪停泊或設棧後解鎖即時明細")
		tooltip_lines.append("門檻規則：遷入線 %d 分、基礎上限 %d 分（滿分 %d 分）" % [mig_th, base_cap, sat_max])
		tooltip_lines.append("警戒規則：外逃線 %d 分、富人降級線 %d 分" % [leave_th, rich_dem])

		rows.append({
			"class_id": cls_i,
			"class_key": ck,
			"name_zh": nm,
			"count": cnt,
			"pct_int": pct_int,
			"sat_score": sat_score,
			"sat_max": sat_max,
			"target_cap": target_cap,
			"nec_ok": nec_ok_cnt,
			"nec_total": nec_tot,
			"bon_ok": bon_ok_cnt,
			"bon_total": bon_tot,
			"missing_necessities": missing_nec_names,
			"status_tag": status_tag,
			"status_tone": status_tone,
			"line3_text": line3_text,
			"line3_alert": line3_alert,
			"tooltip_text": "\n".join(tooltip_lines),
		})

	var banner_state_text: String = "未探明"
	var banner_state_tone: String = "muted"
	var housing_mig_note: String = "民心不足 %d · 暫停遷入" % mig_th
	if fog_tier == 1:
		if any_live_shortage:
			banner_state_text = "匱乏跌落"
			banner_state_tone = "danger"
		elif is_full:
			banner_state_text = "床位已滿"
			banner_state_tone = "amber"
		elif poor_score_live >= mig_th:
			banner_state_text = "安居遷入（%d）" % poor_score_live
			banner_state_tone = "good"
		else:
			banner_state_text = "安穩（%d）" % poor_score_live
			banner_state_tone = "normal"

		if is_full:
			housing_mig_note = "滿床阻斷遷入 · 宜建新宅"
		elif poor_score_live >= mig_th:
			housing_mig_note = "流民遷入中"
		else:
			housing_mig_note = "民心不足 %d · 暫停遷入" % mig_th
	elif fog_tier == 2:
		banner_state_text = "%d 日前" % maxi(0, age_days)
		banner_state_tone = "muted"

	return {
		"fog_tier": fog_tier,
		"age_days": maxi(0, age_days),
		"total_pop": total_pop,
		"total_beds": total_beds,
		"vacant_beds": vacant_beds,
		"is_full": is_full,
		"any_live_shortage": any_live_shortage,
		"poor_sat_int": poor_score_live,
		"thresholds": th,
		"class_rows": rows,
		"banner_state_text": banner_state_text,
		"banner_state_tone": banner_state_tone,
		"housing_migration_note": housing_mig_note,
	}


static func good_industry_role_text(bundle: Dictionary, session: Object, good_id: String) -> String:
	var recipes_v: Variant = bundle.get("recipes", [])
	var cons_root: Dictionary = bundle.get("consumption", {}) as Dictionary
	var cons_d: Dictionary = cons_root.get("per_capita_daily", {}) as Dictionary
	var nec_d: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary
	var bon_d: Dictionary = cons_root.get("consumer_good_bonuses", {}) as Dictionary

	var inputs: PackedStringArray = PackedStringArray()
	var used_by: PackedStringArray = PackedStringArray()
	if recipes_v is Array:
		for r_v in (recipes_v as Array):
			if not (r_v is Dictionary):
				continue
			var r: Dictionary = r_v as Dictionary
			var out_gid: String = String(r.get("output_good_id", ""))
			var in_map: Dictionary = r.get("inputs_per_worker_per_day", {}) as Dictionary
			if out_gid == good_id:
				var in_keys: Array = in_map.keys()
				in_keys.sort()
				for ik in in_keys:
					inputs.append(good_name_fallback(session, String(ik)))
			if in_map.has(good_id) and not out_gid.is_empty():
				used_by.append(good_name_fallback(session, out_gid))

	var nec_poor: bool = _class_table(nec_d, Settlement.ResidentClass.POOR).has(good_id)
	var nec_mid: bool = _class_table(nec_d, Settlement.ResidentClass.MIDDLE).has(good_id)
	var nec_elite: bool = _class_table(nec_d, Settlement.ResidentClass.ELITE).has(good_id)
	var nec_rich: bool = _class_table(nec_d, Settlement.ResidentClass.RICH).has(good_id)
	var bon_poor: bool = _class_table(bon_d, Settlement.ResidentClass.POOR).has(good_id)
	var bon_mid: bool = _class_table(bon_d, Settlement.ResidentClass.MIDDLE).has(good_id)
	var bon_elite: bool = _class_table(bon_d, Settlement.ResidentClass.ELITE).has(good_id)
	var in_any_cons: bool = false
	for ci_chk in CLASS_ORDER:
		if _class_table(cons_d, ci_chk).has(good_id):
			in_any_cons = true
			break

	var role_head: String = "工坊原料"
	if good_id == "weapons":
		role_head = "軍械成品"
	elif good_id == "cannons":
		role_head = "重砲軍械"
	elif good_id == "timber" or good_id == "bricks":
		role_head = "營建造船建材・日常修繕微耗（不扣民心）"
	elif nec_poor and nec_mid and nec_elite and nec_rich:
		role_head = "全階層必需品"
	elif nec_mid and bon_poor:
		role_head = "中產以上必需品・平民消費品"
	elif nec_elite and bon_mid:
		role_head = "精英以上必需品・中產消費品"
	elif nec_rich and bon_elite:
		role_head = "富人必需品・精英消費品"
	elif nec_poor:
		role_head = "平民必需品"
	elif nec_mid:
		role_head = "中產必需品"
	elif nec_elite:
		role_head = "精英必需品"
	elif nec_rich:
		role_head = "富人必需品"
	elif in_any_cons:
		role_head = "民生修繕微耗（不扣民心）"
	elif inputs.is_empty():
		role_head = "基礎原料"
	else:
		role_head = "工坊中間品"

	var parts: PackedStringArray = PackedStringArray()
	if not inputs.is_empty():
		parts.append("耗：" + "、".join(inputs))
	if not used_by.is_empty():
		parts.append("供：" + "、".join(used_by))
	if parts.is_empty():
		return role_head
	return "%s（%s）" % [role_head, "；".join(parts)]


static func compute_local_good_consumption_breakdown(
		sim: Object,
		bundle: Dictionary,
		good_id: String,
		qty_scale: int,
		local_stock_raw: int,
		local_no_cons: bool,
		local_dos_days: int) -> Dictionary:
	var qs_i: int = maxi(1, qty_scale)
	var qs_bf: Array = BigFrac.from_int(qs_i)
	var pops: Dictionary = sim.call("populations") as Dictionary
	var cons_root: Dictionary = bundle.get("consumption", {}) as Dictionary
	var cons_d: Dictionary = cons_root.get("per_capita_daily", {}) as Dictionary
	var nec_d: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary

	var res_bf: Array = BigFrac.zero()
	var affected_nec_zh: PackedStringArray = PackedStringArray()
	for cls_i in CLASS_ORDER:
		var pcnt: int = int(pops.get(cls_i, 0))
		if pcnt <= 0:
			continue
		var rate_bf: Array = _parse_raw_rate(_class_table(cons_d, cls_i).get(good_id, null))
		if BigFrac.sign_of(rate_bf) > 0:
			res_bf = BigFrac.add(res_bf, BigFrac.mul(rate_bf, BigFrac.from_int(pcnt)))
		if _class_table(nec_d, cls_i).has(good_id):
			affected_nec_zh.append(String(CLASS_NAMES_ZH[cls_i]))
	var res_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(res_bf, qs_bf))

	var ws_bf: Array = BigFrac.zero()
	var workshops: Array = sim.call("workshops") as Array
	for ws_v in workshops:
		var ws: Object = ws_v as Object
		if ws == null or bool(ws.get("is_mothballed")):
			continue
		var active_w: int = int(ws.get("active_workers"))
		if active_w <= 0:
			continue
		var max_w: int = maxi(1, int(ws.get("max_workers")))
		var in_dem_v: Variant = ws.get("full_input_demands")
		if in_dem_v is Array:
			for pair_v in (in_dem_v as Array):
				if pair_v is Array and (pair_v as Array).size() >= 2 and String((pair_v as Array)[0]) == good_id:
					var per_ws_raw: int = int((pair_v as Array)[1])
					var ws_in_bf: Array = BigFrac.mul(BigFrac.make_ints(per_ws_raw, qs_i), BigFrac.make_ints(active_w, max_w))
					ws_bf = BigFrac.add(ws_bf, ws_in_bf)
		elif in_dem_v is Dictionary and (in_dem_v as Dictionary).has(good_id):
			var per_ws_raw_d: int = int((in_dem_v as Dictionary)[good_id])
			var ws_in_bf_d: Array = BigFrac.mul(BigFrac.make_ints(per_ws_raw_d, qs_i), BigFrac.make_ints(active_w, max_w))
			ws_bf = BigFrac.add(ws_bf, ws_in_bf_d)
	var ws_raw: int = BigFrac.round_half_to_even_int(BigFrac.mul(ws_bf, qs_bf))

	var is_nec_live: bool = not affected_nec_zh.is_empty()
	var urgent_livelihood_text: String = ""
	if is_nec_live:
		var who_txt: String = "、".join(affected_nec_zh)
		if local_stock_raw <= 0:
			urgent_livelihood_text = "本港民生斷供：%s民心下跌中，急需售入補給" % who_txt
		elif not local_no_cons and local_dos_days < SHORTAGE_ALERT_DAYS_THRESHOLD:
			urgent_livelihood_text = "本港民生緊缺：%s急需必需品（港存僅撐 %d 日），售入可穩民心" % [who_txt, maxi(0, local_dos_days)]

	return {
		"resident_daily_raw": res_raw,
		"workshop_daily_raw": ws_raw,
		"is_necessity_for_live_pop": is_nec_live,
		"affected_classes_zh": affected_nec_zh,
		"urgent_livelihood_text": urgent_livelihood_text,
	}

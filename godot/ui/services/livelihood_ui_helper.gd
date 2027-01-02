class_name LivelihoodUIHelper
extends RefCounted
## G25 跨四面板民生透明度與三級戰爭迷霧唯讀組裝輔助模組（單檔 < 500 行，零業務浮點）。
## 職責：
## 1. 動態讀取經濟規則與消耗設定（嚴禁硬寫假常數，如 base_cap 必取自設定檔真實值）。
## 2. 產生當日居民民生滿足狀態（優先讀日結快照，第 0 日或舊檔缺紀錄時唯讀試算，絕不改動倉庫）。
## 3. 依 Tier 1（即時在場）／Tier 2（歷史情報）／Tier 3（市舶舊錄）組裝城內橫匾、城情民心卡、市場拆帳與住宅短評。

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
	Settlement.ResidentClass.POOR: "貧民",
	Settlement.ResidentClass.MIDDLE: "中產",
	Settlement.ResidentClass.ELITE: "精英",
	Settlement.ResidentClass.RICH: "富戶",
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
		"base_cap": _bf_to_int(sat_cfg.get("base_cap", null), 86),
		"migration_threshold": _bf_to_int(sat_cfg.get("migration_threshold", null), 60),
		"leave_threshold": _bf_to_int(flow_cfg.get("leave_threshold", sat_cfg.get("leave_threshold", null)), 30),
		"rich_demote_threshold": _bf_to_int(flow_cfg.get("rich_demote_threshold", null), 40),
		"elite_t2_quorum_promote": _bf_to_int(sat_cfg.get("elite_t2_quorum_promote", null), 3),
		"elite_t2_quorum_hold": _bf_to_int(sat_cfg.get("elite_t2_quorum_hold", null), 2),
		"elite_t2_hold_cap": _bf_to_int(sat_cfg.get("elite_t2_hold_cap", null), 75),
		"rich_t2_quorum_promote": _bf_to_int(sat_cfg.get("rich_t2_quorum_promote", null), 3),
		"rich_t2_quorum_hold": _bf_to_int(sat_cfg.get("rich_t2_quorum_hold", null), 2),
		"rich_t3_quorum_promote": _bf_to_int(sat_cfg.get("rich_t3_quorum_promote", null), 2),
		"rich_t3_quorum_hold": _bf_to_int(sat_cfg.get("rich_t3_quorum_hold", null), 1),
		"rich_hold_cap": _bf_to_int(sat_cfg.get("rich_hold_cap", null), 65),
		"rich_promotion_requires_labor_surplus": bool(flow_cfg.get("rich_promotion_requires_labor_surplus", true)),
		"max_rich_ratio": _parse_raw_rate(flow_cfg.get("max_rich_ratio", "0.10")),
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
		qty_scale: int,
		intel_class_pops: Array = []) -> Dictionary:
	var th: Dictionary = read_satisfaction_thresholds(sim)
	var sat_max: int = int(th["sat_max"])
	var base_cap: int = int(th["base_cap"])
	var mig_th: int = int(th["migration_threshold"])
	var leave_th: int = int(th["leave_threshold"])
	var rich_dem: int = int(th["rich_demote_threshold"])
	var e_t2_prom: int = int(th.get("elite_t2_quorum_promote", 3))
	var e_t2_hold: int = int(th.get("elite_t2_quorum_hold", 2))
	var e_t2_hold_cap: int = int(th.get("elite_t2_hold_cap", 75))
	var r_t2_prom: int = int(th.get("rich_t2_quorum_promote", 3))
	var r_t2_hold: int = int(th.get("rich_t2_quorum_hold", 2))
	var r_t3_prom: int = int(th.get("rich_t3_quorum_promote", 2))
	var r_t3_hold: int = int(th.get("rich_t3_quorum_hold", 1))
	var r_hold_cap: int = int(th.get("rich_hold_cap", 65))
	var req_labor_surplus: bool = bool(th.get("rich_promotion_requires_labor_surplus", true))
	var max_rich_ratio_bf: Array = th.get("max_rich_ratio", BigFrac.from_variant("0.10")) as Array

	var cons_root: Dictionary = bundle.get("consumption", {}) as Dictionary
	var nec_map: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary
	var bon_map: Dictionary = cons_root.get("consumer_good_bonuses", {}) as Dictionary

	var pops: Dictionary = sim.call("populations") as Dictionary
	var sats_live: Dictionary = sim.call("satisfactions") as Dictionary
	var sat_snap: Dictionary = resolve_consumption_satisfied_map(sim, bundle, qty_scale) if fog_tier == 1 else {}
	var intel_sats: Dictionary = {}
	var intel_obs_tick: int = -1
	if fog_tier == 2 and intel_snap != null:
		var csi_v: Variant = intel_snap.get("class_satisfactions_int")
		if csi_v is Dictionary:
			intel_sats = csi_v as Dictionary
		var ot_v: Variant = intel_snap.get("observed_tick")
		if ot_v != null:
			intel_obs_tick = int(ot_v)
	var is_baseline_snap: bool = (fog_tier == 2 and intel_obs_tick == 0)

	var total_pop: int = 0
	for cls_i in CLASS_ORDER:
		total_pop += int(pops.get(cls_i, 0))
	var total_beds: int = int(sim.call("total_beds"))
	var vacant_beds: int = maxi(0, total_beds - total_pop)
	var is_full: bool = (total_beds > 0 and total_pop >= total_beds)

	# 統一市民勞動力池余裕（供精英升富戶護欄透明提示）
	var live_employable: int = (
		int(pops.get(Settlement.ResidentClass.POOR, 0))
		+ int(pops.get(Settlement.ResidentClass.MIDDLE, 0))
		+ int(pops.get(Settlement.ResidentClass.ELITE, 0))
	)
	var live_employed: int = 0
	if fog_tier == 1 and sim != null and sim.has_method("workshops"):
		for ws_v in (sim.call("workshops") as Array):
			var ws_o: Object = ws_v as Object
			if ws_o != null:
				live_employed += int(ws_o.get("active_workers"))
	var live_labor_surplus: int = live_employable - live_employed
	var live_rich_cap: int = BigFrac.floor_int(BigFrac.mul(BigFrac.from_int(total_pop), max_rich_ratio_bf))
	var live_rich_cnt: int = int(pops.get(Settlement.ResidentClass.RICH, 0))
	var live_rich_room: int = maxi(0, live_rich_cap - live_rich_cnt)

	var t1_nec_d: Dictionary = _class_table(nec_map, Settlement.ResidentClass.MIDDLE)
	var t2_bon_d: Dictionary = _class_table(bon_map, Settlement.ResidentClass.MIDDLE)
	var t3_bon_d: Dictionary = _class_table(bon_map, Settlement.ResidentClass.ELITE)
	var t1_keys: Array = t1_nec_d.keys()
	t1_keys.sort()
	var t2_keys: Array = t2_bon_d.keys()
	t2_keys.sort()
	var t3_keys: Array = t3_bon_d.keys()
	t3_keys.sort()

	if fog_tier == 2 and intel_snap != null:
		var it_pop: Variant = intel_snap.get("total_population")
		var it_beds: Variant = intel_snap.get("total_beds")
		if it_pop != null:
			total_pop = int(it_pop)
		if it_beds != null:
			total_beds = int(it_beds)
			vacant_beds = maxi(0, total_beds - total_pop)
			is_full = (total_beds > 0 and total_pop >= total_beds)

	var has_intel_cls_pops: bool = (intel_class_pops.size() >= CLASS_ORDER.size())
	var snap_cls_sum: int = 0
	if fog_tier == 2 and has_intel_cls_pops:
		for ci_s in range(CLASS_ORDER.size()):
			snap_cls_sum += maxi(0, int(intel_class_pops[ci_s]))
		if intel_snap == null and snap_cls_sum > 0:
			total_pop = snap_cls_sum

	var any_live_shortage: bool = false
	var poor_score_live: int = 0
	var rows: Array = []

	for idx_c in range(CLASS_ORDER.size()):
		var cls_i: int = CLASS_ORDER[idx_c]
		var ck: String = String(CLASS_KEYS[cls_i])
		var nm: String = String(CLASS_NAMES_ZH[cls_i])
		var cnt: int = int(pops.get(cls_i, 0)) if fog_tier == 1 else (maxi(0, int(intel_class_pops[idx_c])) if has_intel_cls_pops else -1)
		var pct_int: int = 0
		if cnt >= 0 and total_pop > 0:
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
		var met_nec_names: PackedStringArray = PackedStringArray()
		var met_bon_names: PackedStringArray = PackedStringArray()
		var missing_bon_names: PackedStringArray = PackedStringArray()
		var target_cap: int = base_cap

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
					met_nec_names.append(gzh)
				else:
					missing_nec_names.append(gzh)
			if cnt > 0 and not missing_nec_names.is_empty() and cls_i != Settlement.ResidentClass.ELITE and cls_i != Settlement.ResidentClass.RICH:
				any_live_shortage = true
			for bkv in bon_keys:
				var bgid: String = String(bkv)
				var b_bonus: int = _bf_to_int(bon_d[bkv], 0)
				var ok_b: bool = bool(cls_sat_row.get(bgid, false))
				var bgzh: String = good_name_fallback(session, bgid)
				if ok_b:
					bon_ok_cnt += 1
					target_cap += b_bonus
					met_bon_names.append(bgzh)
				else:
					missing_bon_names.append(bgzh)
			target_cap = mini(sat_max, target_cap)
		elif fog_tier == 2:
			if intel_sats.has(ck):
				sat_score = int(intel_sats[ck])
			if cls_i == Settlement.ResidentClass.POOR and sat_score >= 0:
				poor_score_live = sat_score

		var snap_age_label: String = "暫無資料"
		if fog_tier == 2:
			if is_baseline_snap:
				snap_age_label = "市舶舊錄" if age_days <= 0 else ("舊錄（%d 日前）" % maxi(0, age_days))
			else:
				snap_age_label = "當日" if age_days <= 0 else ("%d 日前" % maxi(0, age_days))

		var status_tag: String = snap_age_label
		var status_tone: String = "muted"
		var line3_text: String = "暫無快照"
		var line3_alert: bool = false
		var rich_guard_active: bool = false
		var use_quorum_cls: bool = (
			fog_tier == 1
			and (cls_i == Settlement.ResidentClass.ELITE or cls_i == Settlement.ResidentClass.RICH)
			and not t2_keys.is_empty()
		)
		var q_met_goods: PackedStringArray = PackedStringArray()
		var q_miss_goods: PackedStringArray = PackedStringArray()
		var hold_line_score: int = rich_dem if cls_i == Settlement.ResidentClass.RICH else leave_th
		var hold_line_pct: int = clampi((hold_line_score * 100) / maxi(1, sat_max), 0, 100)
		var promote_line_pct: int = clampi((mig_th * 100) / maxi(1, sat_max), 0, 100)

		if fog_tier == 1:
			if cnt <= 0:
				status_tag = "暫無居民"
				status_tone = "muted"
				line3_text = "暫無居民"
			elif use_quorum_cls:
				var cls_sat_q: Dictionary = sat_snap.get(ck, {}) as Dictionary
				var t1_miss_q: PackedStringArray = PackedStringArray()
				var t1_met_q: PackedStringArray = PackedStringArray()
				for t1k in t1_keys:
					var t1_id: String = String(t1k)
					var t1_zh: String = good_name_fallback(session, t1_id)
					if bool(cls_sat_q.get(t1_id, false)):
						t1_met_q.append(t1_zh)
					else:
						t1_miss_q.append(t1_zh)
				var t2_met_q: int = 0
				var t2_met_names: PackedStringArray = PackedStringArray()
				var t2_miss_names: PackedStringArray = PackedStringArray()
				for t2k in t2_keys:
					var t2_id: String = String(t2k)
					var t2_zh: String = good_name_fallback(session, t2_id)
					if bool(cls_sat_q.get(t2_id, false)):
						t2_met_q += 1
						t2_met_names.append(t2_zh)
					else:
						t2_miss_names.append(t2_zh)
				var t3_met_q: int = 0
				var t3_bonus_q: int = 0
				var t3_met_names: PackedStringArray = PackedStringArray()
				var t3_miss_names: PackedStringArray = PackedStringArray()
				for t3k in t3_keys:
					var t3_id: String = String(t3k)
					var t3_zh: String = good_name_fallback(session, t3_id)
					if bool(cls_sat_q.get(t3_id, false)):
						t3_met_q += 1
						t3_bonus_q += _bf_to_int(t3_bon_d[t3k], 0)
						t3_met_names.append(t3_zh)
					else:
						t3_miss_names.append(t3_zh)
				q_met_goods.append_array(t1_met_q)
				q_met_goods.append_array(t2_met_names)
				q_met_goods.append_array(t3_met_names)
				q_miss_goods.append_array(t1_miss_q)
				q_miss_goods.append_array(t2_miss_names)
				q_miss_goods.append_array(t3_miss_names)
				if cls_i == Settlement.ResidentClass.ELITE:
					if (not t1_miss_q.is_empty()) or t2_met_q < e_t2_hold:
						any_live_shortage = true
						line3_alert = true
						status_tone = "danger"
						if sat_score < leave_th:
							status_tag = "外逃警戒"
						elif not t1_miss_q.is_empty():
							status_tag = _format_short_missing(t1_miss_q)
						else:
							status_tag = _format_short_missing(t2_miss_names)
						line3_text = status_tag
					elif t2_met_q >= e_t2_prom:
						target_cap = mini(sat_max, base_cap + t3_bonus_q)
						rich_guard_active = (
							req_labor_surplus
							and sat_score >= sat_max
							and live_rich_room > 0
							and live_labor_surplus <= 0
						)
						if rich_guard_active:
							status_tag = "滿員緩升"
							status_tone = "amber"
						elif sat_score >= mig_th:
							status_tag = "可望晉升"
							status_tone = "good"
						else:
							status_tag = "溫飽安居"
							status_tone = "normal"
						line3_text = status_tag
					else:
						target_cap = e_t2_hold_cap
						status_tag = "尚稱安穩"
						status_tone = "normal"
						line3_text = status_tag
				else:  # RICH
					if t1_miss_q.is_empty() and t2_met_q >= r_t2_prom and t3_met_q >= r_t3_prom:
						target_cap = sat_max
						status_tag = "溫飽安居"
						status_tone = "good" if sat_score >= mig_th else "normal"
						line3_text = status_tag
					elif t1_miss_q.is_empty() and t2_met_q >= r_t2_hold and t3_met_q >= r_t3_hold:
						target_cap = r_hold_cap
						status_tag = "尚稱安穩"
						status_tone = "normal"
						line3_text = status_tag
					else:
						any_live_shortage = true
						line3_alert = true
						status_tone = "danger"
						if sat_score < rich_dem:
							status_tag = "降級警戒"
						elif sat_score < leave_th:
							status_tag = "外逃警戒"
						elif not t1_miss_q.is_empty():
							status_tag = _format_short_missing(t1_miss_q)
						elif t2_met_q < r_t2_hold:
							status_tag = _format_short_missing(t2_miss_names)
						else:
							status_tag = _format_short_missing(t3_miss_names)
						line3_text = status_tag
			elif not missing_nec_names.is_empty():
				any_live_shortage = true
				line3_alert = true
				if cls_i == Settlement.ResidentClass.RICH and sat_score < rich_dem:
					status_tag = "降級警戒"
				elif sat_score < leave_th:
					status_tag = "外逃警戒"
				else:
					status_tag = _format_short_missing(missing_nec_names)
				status_tone = "danger"
				line3_text = status_tag
			elif sat_score >= mig_th:
				status_tag = "可望晉升"
				status_tone = "good"
				line3_text = status_tag
			else:
				status_tag = "溫飽安居"
				status_tone = "normal"
				line3_text = status_tag
		elif fog_tier == 2:
			status_tag = snap_age_label
			status_tone = "muted"
			line3_text = snap_age_label

		var tooltip_lines: PackedStringArray = PackedStringArray()
		if fog_tier == 1:
			if cnt <= 0:
				tooltip_lines.append("本港暫無%s居民入住" % nm)
			elif use_quorum_cls:
				var ok_part: String = "、".join(q_met_goods) if not q_met_goods.is_empty() else "無"
				var miss_part: String = "、".join(q_miss_goods) if not q_miss_goods.is_empty() else "無"
				if cls_i == Settlement.ResidentClass.ELITE:
					if q_miss_goods.is_empty():
						tooltip_lines.append("日需齊備：%s，已足晉升所需" % ok_part)
					else:
						tooltip_lines.append("日需齊備：%s；尚缺：%s，補足後可升至富戶" % [ok_part, miss_part])
					if rich_guard_active:
						tooltip_lines.append("工坊匠人已滿編，暫緩晉升富戶；增建民居納流民即可解鎖")
				else:
					if q_miss_goods.is_empty():
						tooltip_lines.append("日需齊備：%s，衣食豐足" % ok_part)
					else:
						tooltip_lines.append("日需齊備：%s；尚缺：%s" % [ok_part, miss_part])
			else:
				var ok_all: PackedStringArray = PackedStringArray()
				ok_all.append_array(met_nec_names)
				ok_all.append_array(met_bon_names)
				var miss_all: PackedStringArray = PackedStringArray()
				miss_all.append_array(missing_nec_names)
				miss_all.append_array(missing_bon_names)
				var next_cls_zh: String = "中產" if cls_i == Settlement.ResidentClass.POOR else "精英"
				var ok_s: String = "、".join(ok_all) if not ok_all.is_empty() else "無"
				if miss_all.is_empty():
					tooltip_lines.append("日需齊備：%s，可穩步升至%s" % [ok_s, next_cls_zh])
				else:
					tooltip_lines.append("日需齊備：%s；尚缺：%s，補足後可升至%s" % [ok_s, "、".join(miss_all), next_cls_zh])
		elif fog_tier == 2:
			tooltip_lines.append("情報時效：%s" % snap_age_label)
			tooltip_lines.append("親訪停泊或設棧後，方可取得當日供需明細")
		else:
			tooltip_lines.append("尚無本港民心紀錄，派船停泊或設棧後取得明細")

		rows.append({
			"class_id": cls_i,
			"class_key": ck,
			"name_zh": nm,
			"count": cnt,
			"pct_int": pct_int,
			"sat_score": sat_score,
			"sat_max": sat_max,
			"hold_line_pct": hold_line_pct,
			"promote_line_pct": promote_line_pct,
			"target_cap": target_cap,
			"nec_ok": nec_ok_cnt,
			"nec_total": nec_tot,
			"bon_ok": bon_ok_cnt,
			"bon_total": bon_tot,
			"missing_necessities": missing_nec_names,
			"rich_labor_guard_active": rich_guard_active,
			"status_tag": status_tag,
			"short_status_zh": status_tag,
			"status_tone": status_tone,
			"line3_text": line3_text,
			"line3_alert": line3_alert,
			"tooltip_text": "\n".join(tooltip_lines),
		})

	var banner_state_text: String = "暫無資料"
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
		if is_baseline_snap:
			banner_state_text = "市舶舊錄" if age_days <= 0 else ("舊錄（%d 日前）" % maxi(0, age_days))
		else:
			banner_state_text = "當日" if age_days <= 0 else ("%d 日前" % maxi(0, age_days))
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


static func _format_short_missing(names: PackedStringArray) -> String:
	if names.is_empty():
		return "尚稱安穩"
	if names.size() == 1:
		return "缺%s" % names[0]
	if names.size() == 2:
		return "缺%s與%s" % [names[0], names[1]]
	return "缺%s等" % names[0]


static func build_livelihood_rules_tooltip(th: Dictionary) -> String:
	var mig_th: int = int(th.get("migration_threshold", 60))
	var leave_th: int = int(th.get("leave_threshold", 30))
	var rich_dem: int = int(th.get("rich_demote_threshold", 40))
	var base_cap: int = int(th.get("base_cap", 86))
	var e_prom: int = int(th.get("elite_t2_quorum_promote", 3))
	var e_hold: int = int(th.get("elite_t2_quorum_hold", 2))
	var r_t2_prom: int = int(th.get("rich_t2_quorum_promote", 3))
	var r_t3_prom: int = int(th.get("rich_t3_quorum_promote", 2))
	return (
		"民生法則\n"
		+ "遷入與外逃：民心達 %d 且有空床時流民遷入；低於 %d 則居民外逃，富戶低於 %d 將回降為精英。\n" % [mig_th, leave_th, rich_dem]
		+ "逐級晉升：貧民衣食足則升中產，中產供足民生貨則升精英，精英需民生四項備齊 %d 項方穩步升富戶（僅備 %d 項僅能保級）。\n" % [e_prom, e_hold]
		+ "奢品增益：基礎日需僅能支撐民心至 %d 左右，欲推高富戶比例並令全城富足，須額外備齊民生 %d 項與奢品 %d 項。" % [base_cap, r_t2_prom, r_t3_prom]
	)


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
		role_head = "中產以上必需品・貧民消費品"
	elif nec_elite and bon_mid:
		role_head = "中產消費品　精英與富戶民生貨"
	elif nec_rich and bon_elite:
		role_head = "精英消費品　富戶奢品貨"
	elif nec_poor:
		role_head = "貧民必需品"
	elif nec_mid:
		role_head = "中產必需品"
	elif nec_elite:
		role_head = "精英必需品"
	elif nec_rich:
		role_head = "富戶必需品"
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


const SUPPLY_GUIDE_DAYS: int = 15
const BED_SATURATION_WARN_PCT: int = 90
const MAX_ORIGIN_NAMES: int = 3


static func _format_raw_1dec(raw_val: int, qty_scale: int) -> String:
	var qs: int = maxi(1, qty_scale)
	var scaled_10: int = (maxi(0, raw_val) * 10 + qs / 2) / qs
	var whole: int = scaled_10 / 10
	var frac: int = scaled_10 % 10
	return "%d.%d" % [whole, frac]


static func specialty_origin_ports_for_good(bundle: Dictionary, good_id: String, exclude_city_id: String = "") -> Array:
	var out: Array = []
	var wm: Dictionary = bundle.get("world_map", {}) as Dictionary
	var cities: Array = wm.get("cities", []) as Array
	for c_v in cities:
		if not (c_v is Dictionary):
			continue
		var c: Dictionary = c_v as Dictionary
		var cid: String = String(c.get("city_id", ""))
		if cid.is_empty() or cid == exclude_city_id:
			continue
		var specs: Array = c.get("specialty_goods", []) as Array
		if specs.has(good_id):
			out.append({"city_id": cid, "name_zh": String(c.get("name_zh_tw", cid))})
	return out


static func build_city_growth_action_guide(
		session: Object,
		sim: Object,
		bundle: Dictionary,
		liv: Dictionary,
		city_id: String,
		qty_scale: int,
		owner_intel_snaps: Dictionary,
		cur_tick: int,
		ticks_per_day: int) -> Dictionary:
	var fog_tier: int = int(liv.get("fog_tier", 3))
	if fog_tier != 1 or sim == null:
		return {
			"tone": "muted",
			"headline": "未駐留即時情報：派船停泊或設立本號商棧後，即可檢視缺貨日耗、建議運補量與養城指引。",
			"pending_housing": {"total_count": 0, "gathering_count": 0, "building_count": 0, "pending_beds": 0, "summary_text": ""},
			"good_advice_by_id": {},
		}
	var th: Dictionary = liv.get("thresholds", {}) as Dictionary
	var mig_th: int = int(th.get("migration_threshold", 60))
	var leave_th: int = int(th.get("leave_threshold", 30))
	var sat_max: int = int(th.get("sat_max", 100))
	var t_pop: int = int(liv.get("total_pop", 0))
	var t_beds: int = int(liv.get("total_beds", 0))
	var tpd: int = maxi(1, ticks_per_day)
	var qs_i: int = maxi(1, qty_scale)

	# 1. 盤點在建民居工地（待料／施工中與竣工新增床位）
	var pend_gather: int = 0
	var pend_build: int = 0
	var pend_beds: int = 0
	var cm_v: Variant = sim.call("construction_manager") if sim.has_method("construction_manager") else null
	if cm_v != null and cm_v.has_method("list_projects"):
		for p_v in (cm_v.call("list_projects") as Array):
			if not (p_v is Dictionary):
				continue
			var p: Dictionary = p_v as Dictionary
			if String(p.get("kind", "")) != "housing":
				continue
			var pst: String = String(p.get("status", ""))
			if pst == "completed":
				continue
			if pst == "gathering_materials":
				pend_gather += 1
			elif pst == "building":
				pend_build += 1
			var h_spec: Dictionary = p.get("housing_spec", {}) as Dictionary
			pend_beds += int(h_spec.get("beds", 0))
	var pend_tot: int = pend_gather + pend_build
	var pend_txt: String = ""
	if pend_tot > 0:
		var phase_parts: PackedStringArray = PackedStringArray()
		if pend_gather > 0:
			phase_parts.append("待料 %d" % pend_gather)
		if pend_build > 0:
			phase_parts.append("施工中 %d" % pend_build)
		pend_txt = "在建民居 %d 棟（%s，竣工後 +%d 床）" % [pend_tot, "、".join(phase_parts), pend_beds]

	# 2. 收集各階層未滿足之必需品與晉升消費品，動態計算全城日耗、15 日補給量、公開產地與已知最低價情報（嚴守迷霧）
	var cons_root: Dictionary = bundle.get("consumption", {}) as Dictionary
	var nec_map: Dictionary = cons_root.get("necessity_shortage_penalties", {}) as Dictionary
	var bon_map: Dictionary = cons_root.get("consumer_good_bonuses", {}) as Dictionary
	var sat_snap: Dictionary = resolve_consumption_satisfied_map(sim, bundle, qs_i)
	var pops: Dictionary = sim.call("populations") as Dictionary
	var advice_by_good: Dictionary = {}
	var missing_nec_ids: Array = []
	var any_below_mig: bool = false
	var any_below_leave: bool = false

	var class_rows: Array = liv.get("class_rows", []) as Array
	for cr_v in class_rows:
		var cr: Dictionary = cr_v as Dictionary
		var cls_i: int = int(cr.get("class_id", 0))
		var pcnt: int = int(pops.get(cls_i, 0))
		if pcnt <= 0:
			continue
		var sat_sc: int = int(cr.get("sat_score", mig_th))
		if sat_sc < mig_th:
			any_below_mig = true
		if sat_sc < leave_th:
			any_below_leave = true
		var ck: String = String(cr.get("class_key", ""))
		var cls_sat_row: Dictionary = sat_snap.get(ck, {}) as Dictionary
		var check_keys: Array = []
		var is_cls_alert: bool = bool(cr.get("line3_alert", false))
		for nk_v in _class_table(nec_map, cls_i).keys():
			var ng: String = String(nk_v)
			if not bool(cls_sat_row.get(ng, false)):
				if is_cls_alert and not missing_nec_ids.has(ng):
					missing_nec_ids.append(ng)
				if not check_keys.has(ng):
					check_keys.append(ng)
		for bk_v in _class_table(bon_map, cls_i).keys():
			var bg: String = String(bk_v)
			if not bool(cls_sat_row.get(bg, false)) and not check_keys.has(bg):
				check_keys.append(bg)

		var extra_lines: PackedStringArray = PackedStringArray()
		for gid_v in check_keys:
			var gid: String = String(gid_v)
			if not advice_by_good.has(gid):
				var brk: Dictionary = compute_local_good_consumption_breakdown(sim, bundle, gid, qs_i, 0, true, 0)
				var tot_daily_raw: int = int(brk["resident_daily_raw"]) + int(brk["workshop_daily_raw"])
				var restock_qty: int = (tot_daily_raw * SUPPLY_GUIDE_DAYS + qs_i - 1) / qs_i
				if tot_daily_raw > 0 and restock_qty <= 0:
					restock_qty = 1
				var origs: Array = specialty_origin_ports_for_good(bundle, gid, city_id)
				if origs.is_empty():
					origs = specialty_origin_ports_for_good(bundle, gid, "")
				var orig_names: PackedStringArray = PackedStringArray()
				for oi in range(mini(origs.size(), MAX_ORIGIN_NAMES)):
					orig_names.append(String((origs[oi] as Dictionary)["name_zh"]))
				var orig_str: String = "、".join(orig_names) if not orig_names.is_empty() else "暫無公開產地"

				# 牙行已知最低價情報（接受 observed_tick == 0 開局基準快照，嚴禁偷讀即時價）
				var best_intel_txt: String = ""
				var best_px_bf: Array = []
				var best_cid: String = ""
				var best_age: int = 0
				var best_obs_tick: int = -1
				for scid_v in owner_intel_snaps.keys():
					var scid: String = String(scid_v)
					if scid == city_id:
						continue
					var snap_obj: Object = owner_intel_snaps[scid_v] as Object
					if snap_obj == null:
						continue
					var obs_tick: int = int(snap_obj.get("observed_tick"))
					if obs_tick < 0:
						continue
					var px_bf: Array = []
					if snap_obj.has_method("current_price_big"):
						var p_v: Variant = snap_obj.call("current_price_big", gid)
						if p_v is Array:
							px_bf = p_v as Array
					if px_bf.is_empty():
						var prices_v: Variant = snap_obj.get("spot_prices")
						if prices_v is Dictionary and (prices_v as Dictionary).has(gid):
							px_bf = _parse_raw_rate((prices_v as Dictionary)[gid])
					if px_bf.is_empty() or BigFrac.sign_of(px_bf) <= 0:
						continue
					if best_px_bf.is_empty() or BigFrac.cmp(px_bf, best_px_bf) < 0:
						best_px_bf = px_bf
						best_cid = scid
						best_obs_tick = obs_tick
						best_age = maxi(0, (cur_tick - obs_tick) / tpd)
				if not best_px_bf.is_empty() and session != null:
					var best_nm: String = String(session.call("node_name_zh", best_cid)) if session.has_method("node_name_zh") else best_cid
					var px_fmt: String = String(session.call("format_frac_decimal", best_px_bf, 2)) if session.has_method("format_frac_decimal") else ""
					var age_lbl: String = ""
					if best_obs_tick == 0:
						age_lbl = "舊錄" if best_age <= 0 else ("舊錄（%d日前）" % best_age)
					else:
						age_lbl = "當日" if best_age <= 0 else ("%d日前" % best_age)
					best_intel_txt = "　已知低價：%s %s 兩（%s）" % [best_nm, px_fmt, age_lbl]

				var g_zh: String = good_name_fallback(session, gid)
				var line_txt: String = "%s：全城日耗 %s 件（%d 日補給約 %d 件）　特產產地：%s%s" % [
					g_zh,
					_format_raw_1dec(tot_daily_raw, qs_i),
					SUPPLY_GUIDE_DAYS,
					restock_qty,
					orig_str,
					best_intel_txt,
				]
				advice_by_good[gid] = {
					"good_id": gid,
					"name_zh": g_zh,
					"daily_raw": tot_daily_raw,
					"daily_text": _format_raw_1dec(tot_daily_raw, qs_i),
					"restock_15d_qty": restock_qty,
					"origin_names": orig_names,
					"origin_text": orig_str,
					"best_intel_text": best_intel_txt,
					"line_text": line_txt,
				}
			extra_lines.append(String((advice_by_good[gid] as Dictionary)["line_text"]))
		if not extra_lines.is_empty():
			var prev_tip: String = String(cr.get("tooltip_text", ""))
			cr["tooltip_text"] = ("%s\n\n補給指引：\n%s" % [prev_tip, "\n".join(extra_lines)]) if not prev_tip.is_empty() else ("\n".join(extra_lines))
			cr["procurement_lines"] = extra_lines

	# 3. 動態產生一句最關鍵之養城要務指引條
	var tone: String = "good"
	var headline: String = ""
	if any_below_mig or not missing_nec_ids.is_empty():
		tone = "danger"
		var g_names: PackedStringArray = PackedStringArray()
		var o_names: PackedStringArray = PackedStringArray()
		for mg_v in missing_nec_ids:
			var mg_id: String = String(mg_v)
			if advice_by_good.has(mg_id):
				var ad: Dictionary = advice_by_good[mg_id] as Dictionary
				g_names.append(String(ad["name_zh"]))
				for on_s in (ad["origin_names"] as PackedStringArray):
					if not o_names.has(on_s) and o_names.size() < MAX_ORIGIN_NAMES:
						o_names.append(on_s)
		var g_part: String = ("【%s】" % "、".join(g_names)) if not g_names.is_empty() else "民生必需品"
		var o_part: String = ("〔%s〕" % "、".join(o_names)) if not o_names.is_empty() else "外埠特產港"
		var leave_note: String = ("（已及外逃線 %d）" % leave_th) if any_below_leave else ""
		headline = "民生緊缺%s：自%s運補%s入市，民心達 %d 即止外流" % [leave_note, o_part, g_part, mig_th]
		if not pend_txt.is_empty():
			headline = "%s　%s" % [headline, pend_txt]
	elif t_beds > 0 and t_pop * 100 >= t_beds * BED_SATURATION_WARN_PCT:
		tone = "amber"
		headline = "床位趨近飽和：進城營建立民居即可擴增床位上限、吸納外埠移民"
		if not pend_txt.is_empty():
			headline = "%s　%s" % [headline, pend_txt]
	else:
		tone = "good"
		headline = "民生安穩遷入中：持續供應高階貨物並興建工坊提供職缺，即可帶動階層晉升"
		if not pend_txt.is_empty():
			headline = "%s　%s" % [headline, pend_txt]

	return {
		"tone": tone,
		"headline": headline,
		"pending_housing": {
			"total_count": pend_tot,
			"gathering_count": pend_gather,
			"building_count": pend_build,
			"pending_beds": pend_beds,
			"summary_text": pend_txt,
		},
		"good_advice_by_id": advice_by_good,
		"supply_guide_days": SUPPLY_GUIDE_DAYS,
	}

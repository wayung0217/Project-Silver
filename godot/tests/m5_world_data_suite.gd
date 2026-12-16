extends RefCounted
## M5 批次一測試套件：world_data_loader.gd ＋ world_data_validator.gd。
##
## 覆蓋：
##  1) real_world_data_positive：從根目錄 data/*.json 實際載入 6 份資料，通過靜態驗證零錯誤，
##     核對 rules 摘要、20 貨最低生產／加工成本、niaochuan 材料純貧民產出、8 史實船型、
##     12 政權、16 城配置與 22 商／66 船隊 0 誤差；
##  2) 嚴格 JSON 浮點攔截（含無浮點字面量取得 runtime float 測試 parse_exact_fraction 與 bool 拒絕）；
##  3) negative_validation_cases：套用 13 組精簡 JSON Patch 至真實 6 份 JSON，比對精確錯誤訊息、
##     CODE_* 唯一清單與 severity == "error" 100% 一致。

const Int128Math = preload("res://core/num/int128_math.gd")
const BigInt = preload("res://core/num/big_int.gd")
const StrictJson = preload("res://core/io/strict_json.gd")
const RepoPaths = preload("res://core/io/repo_paths.gd")
const Settlement = preload("res://core/economy/settlement.gd")
const WorldDataLoader = preload("res://core/world/world_data_loader.gd")
const WorldDataValidator = preload("res://core/world/world_data_validator.gd")

const USEC_PER_MSEC_DIVISOR: int = 1000
const BAD_FLOAT_JSON_LITERAL: String = "{\"bad\": 1.5}"
const FLOAT_ARRAY_JSON_LITERAL: String = "[1.5]"
const CLASS_POOR_STR: String = "poor"
const SHIP_ID_NIAOCHUAN: String = "niaochuan"


static func _bf_pair(bf: Array) -> Array:
	return [BigInt.to_text(bf[0]), BigInt.to_text(bf[1])]


static func _opt_bf_pair(bf_v: Variant) -> Variant:
	if bf_v == null:
		return null
	return _bf_pair(bf_v as Array)


static func _sorted_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


static func _select_nav(cur: Variant, step: Variant, fails: Array, ctx: String) -> Variant:
	if typeof(step) == TYPE_STRING:
		return (cur as Dictionary)[String(step)]
	if typeof(step) == TYPE_INT:
		return (cur as Array)[int(step)]
	if step is Dictionary:
		var sel: Dictionary = step
		var k: String = String(sel["by"])
		var eq_v: Variant = sel["eq"]
		for item_v in (cur as Array):
			if item_v is Dictionary and (item_v as Dictionary).get(k, null) == eq_v:
				return item_v
		fails.append("%s: 找不到選擇器 %s" % [ctx, str(sel)])
		return null
	fails.append("%s: 不支援的路徑步驟 %s" % [ctx, str(step)])
	return null


static func _apply_patches_to_raw(base_files: Dictionary, patches: Array, fails: Array, cid: String) -> Dictionary:
	var out: Dictionary = base_files.duplicate(true)
	for p_v in patches:
		var patch: Dictionary = p_v
		var fname: String = String(patch["file"])
		var op: String = String(patch["op"])
		var root: Dictionary = out[fname]
		if op == "set":
			var path: Array = patch["path"]
			var parent: Variant = root
			for i in range(path.size() - 1):
				parent = _select_nav(parent, path[i], fails, cid)
				if parent == null:
					return {}
			var last: Variant = path[path.size() - 1]
			var val_copy: Variant = patch["value"]
			if val_copy is Dictionary:
				val_copy = (val_copy as Dictionary).duplicate(true)
			elif val_copy is Array:
				val_copy = (val_copy as Array).duplicate(true)
			if parent is Dictionary:
				(parent as Dictionary)[last] = val_copy
			else:
				(parent as Array)[int(last)] = val_copy
		elif op == "del":
			var path2: Array = patch["path"]
			var parent2: Variant = root
			for i in range(path2.size() - 1):
				parent2 = _select_nav(parent2, path2[i], fails, cid)
				if parent2 == null:
					return {}
			(parent2 as Dictionary).erase(path2[path2.size() - 1])
		elif op == "filter_not_any":
			var path3: Array = patch["path"]
			var parent3: Variant = root
			for i in range(path3.size() - 1):
				parent3 = _select_nav(parent3, path3[i], fails, cid)
				if parent3 == null:
					return {}
			var lst_key: String = String(path3[path3.size() - 1])
			var fields: Array = patch["fields"]
			var vals_set: Dictionary = {}
			for v_item in (patch["values"] as Array):
				vals_set[String(v_item)] = true
			var kept: Array = []
			for elem_v in ((parent3 as Dictionary)[lst_key] as Array):
				var elem: Dictionary = elem_v
				var matched: bool = false
				for f_v in fields:
					if vals_set.has(String(elem.get(String(f_v), ""))):
						matched = true
						break
				if not matched:
					kept.append(elem)
			(parent3 as Dictionary)[lst_key] = kept
		elif op == "map_set_if":
			var path4: Array = patch["path"]
			var cur: Variant = root
			for step in path4:
				cur = _select_nav(cur, step, fails, cid)
				if cur == null:
					return {}
			var m_fields: Array = patch["match_any_fields"]
			var m_vals: Dictionary = {}
			for v_item in (patch["match_values"] as Array):
				m_vals[String(v_item)] = true
			var updates: Dictionary = patch["updates"]
			for elem_v in (cur as Array):
				var elem: Dictionary = elem_v
				var matched2: bool = false
				for f_v in m_fields:
					if m_vals.has(String(elem.get(String(f_v), ""))):
						matched2 = true
						break
				if matched2:
					for uk in updates:
						var uv: Variant = updates[uk]
						if uv is Dictionary:
							elem[uk] = (uv as Dictionary).duplicate(true)
						elif uv is Array:
							elem[uk] = (uv as Array).duplicate(true)
						else:
							elem[uk] = uv
		elif op == "filter_city_workshops":
			var excl: Dictionary = {}
			for rx in (patch["exclude_recipe_ids"] as Array):
				excl[String(rx)] = true
			for c_v in (root["cities"] as Array):
				var c_dict: Dictionary = c_v
				var kept_ws: Array = []
				for ws_v in (c_dict["workshops"] as Array):
					var ws_d: Dictionary = ws_v
					if not excl.has(String(ws_d.get("recipe_id", ""))):
						kept_ws.append(ws_d)
				c_dict["workshops"] = kept_ws
		else:
			fails.append("%s: 未知 patch op=%s" % [cid, op])
			return {}
	return out


static func _verify_strict_json_and_types(fails: Array) -> void:
	var r_bad_json: Dictionary = StrictJson.parse(BAD_FLOAT_JSON_LITERAL, false)
	if r_bad_json.get("ok", true):
		fails.append("StrictJson.parse(allow_float=false) 未拒絕含小數之 JSON")

	var r_allow_tmp: Dictionary = StrictJson.parse(FLOAT_ARRAY_JSON_LITERAL, true)
	if not r_allow_tmp.get("ok", false):
		fails.append("StrictJson.parse(allow_float=true) 解析失敗")
		return
	var runtime_float: Variant = (r_allow_tmp["value"] as Array)[0]
	if typeof(runtime_float) != TYPE_FLOAT:
		fails.append("測試無法取得 runtime TYPE_FLOAT")
		return
	var fr_flt: Dictionary = WorldDataLoader.parse_exact_fraction(runtime_float, "test_float")
	if fr_flt.get("ok", true):
		fails.append("parse_exact_fraction 未拒絕 runtime float")

	for b_val in [true, false]:
		var fr_bool: Dictionary = WorldDataLoader.parse_exact_fraction(b_val, "test_bool")
		if fr_bool.get("ok", true):
			fails.append("parse_exact_fraction 未拒絕 bool")
		var ir_bool: Dictionary = WorldDataLoader.parse_strict_int(b_val, "test_bool_int")
		if ir_bool.get("ok", true):
			fails.append("parse_strict_int 未拒絕 bool")


static func _build_positive_summary(fails: Array) -> Dictionary:
	var lv_res: Dictionary = WorldDataValidator.load_and_validate_world_data("")
	if not lv_res.get("ok", false):
		fails.append("real_world_data_positive: load_and_validate_world_data 失敗 %s" % str(lv_res))
		return {}
	var bundle: Dictionary = lv_res["bundle"]
	var detailed: Array = WorldDataValidator.validate_world_data_detailed(bundle)
	var plain_issues: Array = WorldDataValidator.validate_world_data(bundle)
	var mc_res: Dictionary = WorldDataValidator.compute_min_production_costs(bundle)
	var pc_res: Dictionary = WorldDataValidator.compute_base_price_processing_costs(bundle)
	if not mc_res.get("ok", false) or not pc_res.get("ok", false):
		fails.append("real_world_data_positive: 成本計算失敗")
		return {}
	var min_costs: Dictionary = mc_res["costs"]
	var proc_costs: Dictionary = pc_res["costs"]
	var r: Dictionary = bundle["rules"]
	var ce: Dictionary = r["city_expansion"]
	var recipes_by_out: Dictionary = WorldDataLoader.recipes_by_output_good(bundle)
	var ships_by_id: Dictionary = WorldDataLoader.ship_types_by_id(bundle)
	var wm: Dictionary = bundle["world_map"]

	var goods_sorted: Array = (bundle["goods"] as Array).duplicate()
	goods_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["good_id"]) < String(b["good_id"]))
	var goods_rows: Array = []
	for g_v in goods_sorted:
		var g: Dictionary = g_v
		var gid: String = String(g["good_id"])
		var r_floor: Array = WorldDataLoader.good_resolved_floor(g, r["default_floor_ratio_of_base"])
		var r_ceil: Array = WorldDataLoader.good_resolved_ceiling(g, r["default_ceiling_ratio_of_base"])
		goods_rows.append({
			"good_id": gid,
			"tier": int(g["tier"]),
			"category": String(g["category"]),
			"active_in_simulation": bool(g["active_in_simulation"]),
			"base_price": _bf_pair(g["base_price"]),
			"elasticity": _bf_pair(g["elasticity"]),
			"cargo_space": _bf_pair(g["cargo_space"]),
			"resolved_floor": _bf_pair(r_floor),
			"resolved_ceiling": _bf_pair(r_ceil),
			"min_production_cost": _opt_bf_pair(min_costs.get(gid, null)),
			"base_price_processing_cost": _opt_bf_pair(proc_costs.get(gid, null)),
		})

	var recipes_sorted: Array = (bundle["recipes"] as Array).duplicate()
	recipes_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["recipe_id"]) < String(b["recipe_id"]))
	var recipes_rows: Array = []
	for rec_v in recipes_sorted:
		var rec: Dictionary = rec_v
		var inp_out: Dictionary = {}
		var rec_inps: Dictionary = rec["inputs_per_worker_per_day"]
		for ik_v in _sorted_keys(rec_inps):
			inp_out[String(ik_v)] = _bf_pair(rec_inps[ik_v])
		recipes_rows.append({
			"recipe_id": String(rec["recipe_id"]),
			"output_good_id": String(rec["output_good_id"]),
			"worker_class": Settlement.CLASS_VALUES[int(rec["worker_class"])],
			"output_per_worker_per_day": _bf_pair(rec["output_per_worker_per_day"]),
			"inputs_per_worker_per_day": inp_out,
		})

	var cons: Dictionary = bundle["consumption"]
	var cons_summary: Dictionary = {}
	for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
		var cname: String = Settlement.CLASS_VALUES[cls]
		var per_cap: Dictionary = (cons["per_capita_daily"] as Dictionary)[cls]
		var tot_qty: Array = [BigInt.from_int(0), BigInt.from_int(1)]
		for qv in per_cap.values():
			var bf_q: Array = qv
			var n_bi: PackedInt64Array = BigInt.add(BigInt.mul(tot_qty[0], bf_q[1]), BigInt.mul(bf_q[0], tot_qty[1]))
			var d_bi: PackedInt64Array = BigInt.mul(tot_qty[1], bf_q[1])
			var g_bi: PackedInt64Array = BigInt.gcd(n_bi, d_bi)
			tot_qty = [BigInt.floor_div(n_bi, g_bi), BigInt.floor_div(d_bi, g_bi)]
		cons_summary[cname] = {
			"per_capita_count": per_cap.size(),
			"per_capita_total": _bf_pair(tot_qty),
			"shortage_penalties_count": ((cons["necessity_shortage_penalties"] as Dictionary)[cls] as Dictionary).size(),
			"consumer_bonuses_count": ((cons["consumer_good_bonuses"] as Dictionary)[cls] as Dictionary).size(),
		}

	var ships_sorted: Array = (bundle["ship_types"] as Array).duplicate()
	ships_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["ship_type_id"]) < String(b["ship_type_id"]))
	var ships_rows: Array = []
	for st_v in ships_sorted:
		var st: Dictionary = st_v
		var bm_out: Dictionary = {}
		var bm_src: Dictionary = st["build_materials"]
		for mk_v in _sorted_keys(bm_src):
			bm_out[String(mk_v)] = _bf_pair(bm_src[mk_v])
		ships_rows.append({
			"ship_type_id": String(st["ship_type_id"]),
			"ship_role": String(st["ship_role"]),
			"buildable": bool(st["buildable"]),
			"capturable": bool(st["capturable"]),
			"draft_class": String(st["draft_class"]),
			"build_days": int(st["build_days"]),
			"cannons": int(st["cannons"]),
			"min_crew": int(st["min_crew"]),
			"standard_crew": int(st["standard_crew"]),
			"max_crew": int(st["max_crew"]),
			"cargo_capacity": _bf_pair(st["cargo_capacity"]),
			"speed_cells_per_tick": _bf_pair(st["speed_cells_per_tick"]),
			"effective_reference_price": _bf_pair(WorldDataLoader.ship_effective_reference_price(st)),
			"origin_region": String(st["origin_region"]),
			"build_materials": bm_out,
		})

	var niao: Dictionary = ships_by_id[SHIP_ID_NIAOCHUAN]
	var niao_mat_classes: Dictionary = {}
	for mg_v in _sorted_keys(niao["build_materials"]):
		var mg: String = String(mg_v)
		var wc_s: String = Settlement.CLASS_VALUES[int((recipes_by_out[mg] as Dictionary)["worker_class"])]
		niao_mat_classes[mg] = wc_s
		if wc_s != CLASS_POOR_STR:
			fails.append("niaochuan 材料 %s 非貧民產出：%s" % [mg, wc_s])

	var govs_sorted: Array = (wm["governments"] as Array).duplicate()
	govs_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["gov_id"]) < String(b["gov_id"]))
	var gov_rows: Array = []
	for gov_v in govs_sorted:
		var gov: Dictionary = gov_v
		gov_rows.append({
			"gov_id": String(gov["gov_id"]),
			"default_trade_tax_rate": _bf_pair(gov["default_trade_tax_rate"]),
		})

	var cities_sorted: Array = (wm["cities"] as Array).duplicate()
	cities_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["city_id"]) < String(b["city_id"]))
	var cities_rows: Array = []
	for c_v in cities_sorted:
		var c: Dictionary = c_v
		var res_share: Array = c["city_trade_tax_share"] if c["city_trade_tax_share"] != null else r["city_trade_tax_share"]
		var tot_beds: int = 0
		for hb_v in (c["housing_buildings"] as Array):
			tot_beds += int((hb_v as Dictionary)["beds"])
		var pops_dict: Dictionary = c["initial_populations"]
		var init_pops_out: Dictionary = {}
		var tot_pop: int = 0
		for cls in Settlement.RESIDENT_SUPPLY_PRIORITY:
			var cnt: int = int(pops_dict.get(cls, 0))
			init_pops_out[Settlement.CLASS_VALUES[cls]] = cnt
			tot_pop += cnt
		var specs_sorted: Array = (c["specialty_goods"] as Array).duplicate()
		specs_sorted.sort()
		var regs_copy: Array = []
		for reg_s in (c["shipyard_regions"] as Array):
			regs_copy.append(String(reg_s))
		cities_rows.append({
			"city_id": String(c["city_id"]),
			"gov_id": String(c["gov_id"]),
			"trade_tax_rate": _bf_pair(c["trade_tax_rate"]),
			"resolved_city_trade_tax_share": _bf_pair(res_share),
			"harbor_depth": String(c["harbor_depth"]),
			"shipyard_tier": c["shipyard_tier"],
			"shipyard_regions": regs_copy,
			"governor_account": c["governor_account"],
			"total_beds": tot_beds,
			"housing_count": (c["housing_buildings"] as Array).size(),
			"workshop_count": (c["workshops"] as Array).size(),
			"total_initial_pop": tot_pop,
			"initial_populations": init_pops_out,
			"initial_stock_goods_count": (c["initial_stocks"] as Dictionary).size(),
			"specialty_goods": specs_sorted,
		})

	var traders_sorted: Array = (wm["traders"] as Array).duplicate()
	traders_sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["trader_id"]) < String(b["trader_id"]))
	var traders_rows: Array = []
	var total_fleets: int = 0
	var total_ships: int = 0
	for tr_v in traders_sorted:
		var tr: Dictionary = tr_v
		var fls_out: Array = []
		var sh_cnt: int = 0
		for fl_v in (tr["fleets"] as Array):
			var fl: Dictionary = fl_v
			var st_list: Array = []
			for sh_v in (fl["ships"] as Array):
				st_list.append(String((sh_v as Dictionary)["ship_type_id"]))
			sh_cnt += st_list.size()
			fls_out.append({
				"fleet_id": String(fl["fleet_id"]),
				"home_port_id": String(fl["home_port_id"]),
				"bound_to_home_port": bool(fl["bound_to_home_port"]),
				"ship_types": st_list,
			})
		total_fleets += fls_out.size()
		total_ships += sh_cnt
		traders_rows.append({
			"trader_id": String(tr["trader_id"]),
			"archetype": String(tr["archetype"]),
			"initial_cash": _bf_pair(tr["initial_cash"]),
			"fleet_count": fls_out.size(),
			"ship_count": sh_cnt,
			"fleets": fls_out,
		})

	var hw_r: Variant = r.get("hull_wear_repair", null)
	var hl_r: Variant = r.get("harbor_lighterage", null)
	var sb_r: Variant = r.get("shipbuilding", null)
	var lr_r: Variant = r.get("land_rent", null)
	return {
		"counts": {
			"goods": (bundle["goods"] as Array).size(),
			"active_goods": WorldDataLoader.active_goods(bundle).size(),
			"recipes": (bundle["recipes"] as Array).size(),
			"ship_types": (bundle["ship_types"] as Array).size(),
			"governments": (wm["governments"] as Array).size(),
			"nodes": (wm["nodes"] as Array).size(),
			"lanes": (wm["lanes"] as Array).size(),
			"cities": (wm["cities"] as Array).size(),
			"traders": (wm["traders"] as Array).size(),
			"total_fleets": total_fleets,
			"total_ships": total_ships,
		},
		"rules_summary": {
			"schema_version": String(r["schema_version"]),
			"money_scale": int(r["money_scale"]),
			"qty_scale": int(r["qty_scale"]),
			"ticks_per_day": int(r["ticks_per_day"]),
			"port_min_stay_ticks": int(r["port_min_stay_ticks"]),
			"min_voyage_ticks": int(r["min_voyage_ticks"]),
			"default_trade_tax_rate": _bf_pair(r["default_trade_tax_rate"]),
			"city_trade_tax_share": _bf_pair(r["city_trade_tax_share"]),
			"default_floor_ratio_of_base": _bf_pair(r["default_floor_ratio_of_base"]),
			"default_ceiling_ratio_of_base": _bf_pair(r["default_ceiling_ratio_of_base"]),
			"min_processing_base_margin_ratio": _bf_pair(r["min_processing_base_margin_ratio"]),
			"sailor_wage_per_day": _bf_pair(r["sailor_wage_per_day"]),
			"trader_initial_stagger_seed": int(r["trader_initial_stagger_seed"]),
			"trader_startup_capital_safety_multiplier": _bf_pair(r["trader_startup_capital_safety_multiplier"]),
			"city_expansion_enabled": bool(ce["enabled"]),
			"city_expansion_decision_interval_days": int(ce["decision_interval_days"]),
			"city_expansion_initial_city_cash": _bf_pair(ce["initial_city_cash"]),
			"city_expansion_city_wallet_safety_reserve": _bf_pair(ce["city_wallet_safety_reserve"]),
			"land_rent_enabled": lr_r != null and bool((lr_r as Dictionary)["enabled"]),
			"hull_wear_enabled": hw_r != null and bool((hw_r as Dictionary)["enabled"]),
			"harbor_lighterage_enabled": hl_r != null and bool((hl_r as Dictionary)["enabled"]),
			"shipbuilding_enabled": sb_r != null and bool((sb_r as Dictionary)["enabled"]),
		},
		"goods": goods_rows,
		"recipes": recipes_rows,
		"consumption_summary": cons_summary,
		"ship_types": ships_rows,
		"niaochuan_material_worker_classes": niao_mat_classes,
		"governments": gov_rows,
		"cities": cities_rows,
		"traders": traders_rows,
		"expected_issues": plain_issues,
		"expected_detailed": detailed,
	}


static func _run_negative_cases(raw_files: Dictionary, neg_list: Array, fails: Array) -> Array:
	var out: Array = []
	for case_v in neg_list:
		var case_d: Dictionary = case_v
		var cid: String = String(case_d["case_id"])
		var patches: Array = case_d["patches"]
		var mutated: Dictionary = _apply_patches_to_raw(raw_files, patches, fails, cid)
		if mutated.is_empty():
			return []
		var parse_res: Dictionary = WorldDataLoader.parse_world_data_from_raw(mutated)
		if not parse_res.get("ok", false):
			fails.append("negative case %s: parse_world_data_from_raw 失敗 %s" % [cid, str(parse_res)])
			return []
		var bundle: Dictionary = parse_res["bundle"]
		var detailed: Array = WorldDataValidator.validate_world_data_detailed(bundle)
		var assert_res: Dictionary = WorldDataValidator.assert_valid_world_data(bundle)
		if bool(assert_res.get("ok", true)):
			fails.append("negative case %s: assert_valid_world_data 未攔截" % cid)
			return []

		var issues_msgs: Array = []
		var code_set: Dictionary = {}
		var sev_ok: String = WorldDataValidator.SEVERITY_ERROR
		for item_v in detailed:
			var item: Dictionary = item_v
			issues_msgs.append(String(item["message"]))
			code_set[String(item["code"])] = true
			if String(item["severity"]) != WorldDataValidator.SEVERITY_ERROR:
				sev_ok = String(item["severity"])
		var codes_sorted: Array = code_set.keys()
		codes_sorted.sort()
		out.append({
			"case_id": cid,
			"patches": patches,
			"expected_issues": issues_msgs,
			"expected_codes": codes_sorted,
			"expected_severity": sev_ok,
			"expected_detailed": detailed,
		})
	return out


static func _load_raw_data_files(fails: Array) -> Dictionary:
	var raw_files: Dictionary = {}
	for fname in WorldDataLoader.DATA_FILE_NAMES:
		var full_path: String = RepoPaths.data_path(fname)
		if full_path.is_empty():
			fails.append("找不到資料檔 %s" % fname)
			return {}
		var parsed: Dictionary = StrictJson.parse(FileAccess.get_file_as_string(full_path), false)
		if not parsed.get("ok", false):
			fails.append("解析 %s 失敗：%s" % [fname, String(parsed.get("error", ""))])
			return {}
		raw_files[fname] = parsed["value"]
	return raw_files


static func run(g: Dictionary, fails: Array) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	_verify_strict_json_and_types(fails)
	var raw_files: Dictionary = _load_raw_data_files(fails)
	if raw_files.is_empty():
		return {}
	var pos: Dictionary = _build_positive_summary(fails)
	var neg: Array = _run_negative_cases(raw_files, g["negative_validation_cases"], fails)
	var elapsed_usec: int = maxi(0, Time.get_ticks_usec() - t0)
	var elapsed_ms_whole: int = Int128Math.mul_div_floor(elapsed_usec, 1, USEC_PER_MSEC_DIVISOR)
	print("[M5] world_data 正向與 %d 組負向檢驗完成（整數耗時 %d ms, %d usec）" % [neg.size(), elapsed_ms_whole, elapsed_usec])
	return {
		"schema_version": int(g["schema_version"]),
		"source_tag": String(g["source_tag"]),
		"real_world_data_positive": pos,
		"negative_validation_cases": neg,
	}

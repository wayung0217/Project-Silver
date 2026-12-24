extends RefCounted
## G8B 單一美術資產總表（62+ 項正式 PNG）載入、無損 Mipmaps 預縮放與器物底紋合成服務。
## 優先載入玩家放置的真 PNG（支援 res://assets/art/<subdir>/ 與 res://assets/art/ 兩層路徑與別名）；
## 缺圖時於執行期動態繪製符合「淡底重器」色票、左上 45 度立體斜角高光與清晰識別剪影的 ImageTexture。

const StrictJson = preload("res://core/io/strict_json.gd")

const PALETTE_PATH: String = "res://ui/config/ui_theme_palette.json"
const FRAME_SPECS_PATH: String = "res://ui/config/ui_frame_specs.json"
const ART_ROOT_DIR: String = "res://assets/art/"
const SHIP_ANCHORS_DIR: String = "res://ui/config/ships/"

const DEFAULT_SLICE_MARGIN: int = 16
const PROCEDURAL_GEN_SCALE_THRESHOLD: int = 128
const BUTTON_SLICE_TOP: int = 12
const BUTTON_SLICE_SIDE: int = 20

var _config: Dictionary = {}
var _frame_specs_config: Dictionary = {}
var _frame_specs_by_key: Dictionary = {}
var _palette: Dictionary = {}
var _entries_by_key: Dictionary = {}
var _key_by_good: Dictionary = {}
var _key_by_ship: Dictionary = {}
var _key_by_port_tier: Dictionary = {}
var _ship_anchors_cache: Dictionary = {}
var _ordered_keys: PackedStringArray = PackedStringArray()

var _textures: Dictionary = {}
var _scaled_ui_textures: Dictionary = {}
var _sources: Dictionary = {}
var _font_source: String = "system_fallback"
var _parchment_fiber_tex: Texture2D = null
var _raised_brass_tab_tex: Texture2D = null
var _recessed_parchment_slot_tex: Texture2D = null
var _parchment_popup_tex: Texture2D = null
var _checkbox_textures: Dictionary = {}
var _scrollbar_textures: Dictionary = {}


func _init(palette_path: String = PALETTE_PATH) -> void:
	_load_manifest(palette_path)
	_load_frame_specs(FRAME_SPECS_PATH)


func _parse_json_file(path: String) -> Dictionary:
	var f: FileAccess = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "無法開啟 %s" % path}
	var txt: String = f.get_as_text()
	f.close()
	return StrictJson.parse(txt, false)


func _load_manifest(palette_path: String) -> void:
	var parsed: Dictionary = _parse_json_file(palette_path)
	if not bool(parsed.get("ok", false)):
		push_error("無法載入 UI 色票設定：%s (%s)" % [palette_path, str(parsed.get("error", ""))])
		return
	_config = parsed["value"]
	var pal: Dictionary = _config.get("palette", {})
	for k in pal:
		_palette[String(k)] = Color(String(pal[k]))
	var keys_arr: Array = []
	for item_v in _config.get("assets", []):
		var item: Dictionary = item_v
		var key: String = String(item["key"])
		_entries_by_key[key] = item
		keys_arr.append(key)
		if item.has("good_id"):
			_key_by_good[String(item["good_id"])] = key
		if item.has("ship_type_id") and String(item.get("category", "")) == "ship":
			_key_by_ship[String(item["ship_type_id"])] = key
		if item.has("tier") and String(item.get("category", "")) == "port":
			_key_by_port_tier[int(item["tier"])] = key
	_ordered_keys = PackedStringArray(keys_arr)


func _load_frame_specs(specs_path: String) -> void:
	var parsed: Dictionary = _parse_json_file(specs_path)
	if not bool(parsed.get("ok", false)):
		push_warning("無法載入 UI 邊框規格：%s (%s)" % [specs_path, str(parsed.get("error", ""))])
		return
	_frame_specs_config = parsed["value"]
	_frame_specs_by_key.clear()
	var frames_v: Variant = _frame_specs_config.get("frames", {})
	if frames_v is Dictionary:
		var frames_d: Dictionary = frames_v
		for fid_v in frames_d:
			var fid: String = String(fid_v)
			var spec: Dictionary = frames_d[fid_v]
			_frame_specs_by_key[fid] = spec
			var rp: String = String(spec.get("resource_path", ""))
			if not rp.is_empty():
				var stem: String = rp.get_file().get_basename()
				if not stem.is_empty() and not _frame_specs_by_key.has(stem):
					_frame_specs_by_key[stem] = spec


func manifest_config() -> Dictionary:
	return _config


func frame_specs_config() -> Dictionary:
	return _frame_specs_config


func frame_spec(key_or_id: String) -> Dictionary:
	return _frame_specs_by_key.get(key_or_id, {})


func frame_safe_inset(key_or_id: String) -> Array[int]:
	var spec: Dictionary = frame_spec(key_or_id)
	var raw_v: Variant = spec.get("safe_inset", [0, 0, 0, 0])
	var out: Array[int] = [0, 0, 0, 0]
	if raw_v is Array:
		var arr: Array = raw_v
		for i in range(mini(4, arr.size())):
			out[i] = int(arr[i])
	return out


func set_font_source(src: String) -> void:
	_font_source = src


func font_source() -> String:
	return _font_source


func font_source_from_path(res_path: String) -> String:
	if "MingTradeKai" in res_path:
		return "ming_trade_kai"
	if "NotoSerif" in res_path:
		return "cached_noto_serif"
	if not res_path.is_empty():
		return "cached_custom_font"
	return "system_fallback"


func font_display_name(src_override: String = "") -> String:
	var src: String = _font_source if src_override.is_empty() else src_override
	match src:
		"ming_trade_kai":
			return "寒蟬正楷 × EB Garamond"
		"cached_noto_serif":
			return "思源宋體"
		_:
			return "系統明體回退"


func color_of(name: String, fallback: Color = Color(0.17, 0.15, 0.14)) -> Color:
	return _palette.get(name, fallback)


func hud_topbar_height() -> int:
	return int(_config.get("hud_topbar_height", 64))


func fleet_sidebar_width() -> int:
	return int(_config.get("fleet_sidebar_width", 360))


func safe_right_edge_x() -> int:
	return int(_config.get("safe_right_edge_x", 1560))


func port_popup_x() -> int:
	return int(_config.get("port_popup_x", 18))


func port_popup_y() -> int:
	return int(_config.get("port_popup_y", 80))


func port_popup_width() -> int:
	return int(_config.get("port_popup_width", 316))


func port_popup_max_urgent_rows() -> int:
	return int(_config.get("port_popup_max_urgent_rows", 6))


func market_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("market_modal_x", 36)),
		"y": int(_config.get("market_modal_y", 84)),
		"w": int(_config.get("market_modal_width", 1496)),
		"h": int(_config.get("market_modal_height", 964)),
	}


func accounting_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("accounting_modal_x", 40)),
		"y": int(_config.get("accounting_modal_y", 80)),
		"w": int(_config.get("accounting_modal_width", 1480)),
		"h": int(_config.get("accounting_modal_height", 960)),
	}


func shipyard_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("shipyard_modal_x", 40)),
		"y": int(_config.get("shipyard_modal_y", 80)),
		"w": int(_config.get("shipyard_modal_width", 1480)),
		"h": int(_config.get("shipyard_modal_height", 960)),
	}


func warehouse_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("warehouse_modal_x", 40)),
		"y": int(_config.get("warehouse_modal_y", 80)),
		"w": int(_config.get("warehouse_modal_width", 1480)),
		"h": int(_config.get("warehouse_modal_height", 960)),
	}


func auto_route_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("auto_route_modal_x", 40)),
		"y": int(_config.get("auto_route_modal_y", 80)),
		"w": int(_config.get("auto_route_modal_width", 1480)),
		"h": int(_config.get("auto_route_modal_height", 960)),
	}


func auto_route_repair_threshold_options_pct() -> Array:
	var raw_v: Variant = _config.get("auto_route_repair_threshold_options_pct", [30, 40, 50, 60, 70])
	var out: Array = []
	if raw_v is Array:
		for item in (raw_v as Array):
			out.append(int(item))
	return out if not out.is_empty() else [30, 40, 50, 60, 70]


func auto_route_repair_target_options_pct() -> Array:
	var raw_v: Variant = _config.get("auto_route_repair_target_options_pct", [80, 90, 100])
	var out: Array = []
	if raw_v is Array:
		for item in (raw_v as Array):
			out.append(int(item))
	return out if not out.is_empty() else [80, 90, 100]


func city_info_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("city_info_modal_x", 300)),
		"y": int(_config.get("city_info_modal_y", 168)),
		"w": int(_config.get("city_info_modal_width", 940)),
		"h": int(_config.get("city_info_modal_height", 704)),
	}


func player_housing_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("player_housing_modal_x", 40)),
		"y": int(_config.get("player_housing_modal_y", 80)),
		"w": int(_config.get("player_housing_modal_width", 1480)),
		"h": int(_config.get("player_housing_modal_height", 960)),
	}


func player_workshop_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("player_workshop_modal_x", 40)),
		"y": int(_config.get("player_workshop_modal_y", 80)),
		"w": int(_config.get("player_workshop_modal_width", 1480)),
		"h": int(_config.get("player_workshop_modal_height", 960)),
	}


func yamen_treasury_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("yamen_treasury_modal_x", 40)),
		"y": int(_config.get("yamen_treasury_modal_y", 80)),
		"w": int(_config.get("yamen_treasury_modal_width", 1480)),
		"h": int(_config.get("yamen_treasury_modal_height", 960)),
	}


## G9B 通用彈窗矩形設定：讀取 `<prefix>_x/_y/_width/_height`（整數；缺省採大型彈窗標準矩形）。
func modal_rect_cfg_by_prefix(prefix: String) -> Dictionary:
	return {
		"x": int(_config.get("%s_x" % prefix, 40)),
		"y": int(_config.get("%s_y" % prefix, 80)),
		"w": int(_config.get("%s_width" % prefix, 1480)),
		"h": int(_config.get("%s_height" % prefix, 960)),
	}


func broker_guild_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("broker_guild_modal_x", 40)),
		"y": int(_config.get("broker_guild_modal_y", 80)),
		"w": int(_config.get("broker_guild_modal_width", 1480)),
		"h": int(_config.get("broker_guild_modal_height", 960)),
	}


func placeholder_modal_rect_cfg() -> Dictionary:
	return {
		"x": int(_config.get("placeholder_modal_x", 340)),
		"y": int(_config.get("placeholder_modal_y", 220)),
		"w": int(_config.get("placeholder_modal_width", 860)),
		"h": int(_config.get("placeholder_modal_height", 560)),
	}


func new_game_setup_modal_size() -> Vector2i:
	return Vector2i(
		int(_config.get("new_game_setup_modal_width", 1240)),
		int(_config.get("new_game_setup_modal_height", 840))
	)


func save_load_modal_size() -> Vector2i:
	return Vector2i(
		int(_config.get("save_load_modal_width", 1160)),
		int(_config.get("save_load_modal_height", 820))
	)


func system_menu_modal_size() -> Vector2i:
	return Vector2i(
		int(_config.get("system_menu_modal_width", 460)),
		int(_config.get("system_menu_modal_height", 500))
	)


func price_history_max_days() -> int:
	return int(_config.get("price_history_max_days", 30))


func default_reputation_label() -> String:
	return String(_config.get("default_reputation_label", "頗具名望 · 三階"))


func try_load_optional_art(filename: String) -> Texture2D:
	if filename.is_empty():
		return null
	var candidates: PackedStringArray = PackedStringArray([
		ART_ROOT_DIR + filename,
		ART_ROOT_DIR + "Map/" + filename,
		ART_ROOT_DIR + "map/" + filename,
	])
	for res_path in candidates:
		if ResourceLoader.exists(res_path):
			var res: Resource = ResourceLoader.load(res_path)
			if res is Texture2D:
				return res as Texture2D
		var abs_path: String = ProjectSettings.globalize_path(res_path)
		if FileAccess.file_exists(abs_path):
			var img := Image.new()
			if img.load(abs_path) == OK and not img.is_empty():
				return ImageTexture.create_from_image(img)
	return null


func asset_count() -> int:
	return _ordered_keys.size()


func ordered_asset_keys() -> PackedStringArray:
	return _ordered_keys


func asset_entry(key: String) -> Dictionary:
	return _entries_by_key.get(key, {})


func resolve_source(key: String) -> String:
	if not _textures.has(key):
		get_texture(key)
	return String(_sources.get(key, "unknown"))


func get_texture(key: String) -> Texture2D:
	if _textures.has(key):
		return _textures[key] as Texture2D
	if not _entries_by_key.has(key):
		push_warning("未知美術資產鍵：%s" % key)
		var miss_tex: Texture2D = _make_fallback_chip(64, 64, "?")
		_textures[key] = miss_tex
		_sources[key] = "missing"
		return miss_tex

	var entry: Dictionary = _entries_by_key[key]
	var loaded: Array = _try_load_real_png(entry)
	if loaded[0] != null:
		_textures[key] = loaded[0]
		_sources[key] = "png:" + String(loaded[1])
		return loaded[0] as Texture2D

	var proc_tex: Texture2D = _build_procedural_texture(entry)
	_textures[key] = proc_tex
	_sources[key] = "procedural"
	return proc_tex


func get_good_texture(good_id: String) -> Texture2D:
	var key: String = String(_key_by_good.get(good_id, ""))
	if key.is_empty():
		return _make_fallback_chip(128, 128, good_id.substr(0, 2))
	return get_texture(key)


func get_ship_texture(ship_type_id: String) -> Texture2D:
	var key: String = String(_key_by_ship.get(ship_type_id, "Ship_Fuchuan_Map"))
	return get_texture(key)


func get_port_texture(tier: int) -> Texture2D:
	var clamped: int = clampi(tier, 1, 5)
	var key: String = String(_key_by_port_tier.get(clamped, "Port_Marker_Lv1_Village"))
	return get_texture(key)


## 查詢 8 向分層船圖（SW/W/NW 自動映射讀取 SE/E/NE 並回傳 flip_h=true）。
func get_ship_layer_info(ship_type_id: String, dir_code: String, layer: String = "combined") -> Dictionary:
	var sid: String = ship_type_id if not ship_type_id.is_empty() else "fuchuan"
	var dc: String = dir_code.to_upper()
	var flip_h: bool = false
	var asset_dir: String = dc
	match dc:
		"SW":
			asset_dir = "SE"
			flip_h = true
		"W":
			asset_dir = "E"
			flip_h = true
		"NW":
			asset_dir = "NE"
			flip_h = true
		"N", "NE", "E", "SE", "S":
			asset_dir = dc
		_:
			asset_dir = "SE"
	var lyr: String = layer if layer in ["combined", "hull", "sail_full", "sail_furled"] else "combined"
	var key: String = "%s_%s_%s" % [sid, asset_dir, lyr]
	var tex: Texture2D = get_texture(key)
	if tex == null:
		tex = get_ship_texture(sid)
		flip_h = false
	return {"texture": tex, "flip_h": flip_h, "asset_dir": asset_dir, "key": key}


## 載入並快取純整數 8 向船隻錨點 JSON（SW/W/NW 已預先算妥鏡像與左右舷互換，切勿重複翻轉）。
func get_ship_anchors(ship_type_id: String, dir_code: String) -> Dictionary:
	var sid: String = ship_type_id if not ship_type_id.is_empty() else "fuchuan"
	if not _ship_anchors_cache.has(sid):
		var path: String = SHIP_ANCHORS_DIR + sid + "_anchors.json"
		var parsed: Dictionary = _parse_json_file(path)
		if bool(parsed.get("ok", false)) and parsed.get("value", null) is Dictionary:
			_ship_anchors_cache[sid] = parsed["value"]
		else:
			_ship_anchors_cache[sid] = {}
	var full: Dictionary = _ship_anchors_cache[sid] as Dictionary
	var dirs: Dictionary = full.get("directions", {}) as Dictionary
	var dc: String = dir_code.to_upper()
	if dirs.has(dc):
		return (dirs[dc] as Dictionary)
	if dirs.has("SE"):
		return (dirs["SE"] as Dictionary)
	return {}


func build_configured_stylebox(
		key: String,
		custom_content: Variant = null,
		modulate_tint: Color = Color(1, 1, 1, 1),
		variant: String = "") -> StyleBoxTexture:
	var entry: Dictionary = asset_entry(key)
	var cfg_src: Dictionary = entry
	var tex: Texture2D = null
	var variants_dict: Variant = entry.get("variants", null)
	if not variant.is_empty() and variants_dict is Dictionary and (variants_dict as Dictionary).has(variant):
		cfg_src = (variants_dict as Dictionary)[variant] as Dictionary
		tex = get_prescaled_ui_texture(key, int(cfg_src.get("w", entry.get("width", 128))), int(cfg_src.get("h", entry.get("height", 64))), false)
	elif entry.has("prescale_width") and entry.has("prescale_height"):
		tex = get_prescaled_ui_texture(key, int(entry["prescale_width"]), int(entry["prescale_height"]), false)
	else:
		tex = get_texture(key)

	var sm_v: Variant = cfg_src.get("slice_margins", entry.get("slice_margins", null))
	var ml: int = DEFAULT_SLICE_MARGIN
	var mr: int = DEFAULT_SLICE_MARGIN
	var mt: int = DEFAULT_SLICE_MARGIN
	var mb: int = DEFAULT_SLICE_MARGIN
	if sm_v is Array and (sm_v as Array).size() >= 4:
		var sm: Array = sm_v
		ml = int(sm[0])
		mr = int(sm[1])
		mt = int(sm[2])
		mb = int(sm[3])
	else:
		var slice_m: int = int(entry.get("slice_margin", DEFAULT_SLICE_MARGIN))
		ml = slice_m
		mr = slice_m
		mt = slice_m
		mb = slice_m

	var cl: int = 12
	var cr: int = 12
	var ct: int = 6
	var cb: int = 6
	var cm_v: Variant = cfg_src.get("content_margins", entry.get("content_margins", null))
	if cm_v is Array and (cm_v as Array).size() >= 4:
		var cm: Array = cm_v
		cl = int(cm[0])
		cr = int(cm[1])
		ct = int(cm[2])
		cb = int(cm[3])
	if custom_content is Array:
		var cc: Array = custom_content
		if cc.size() == 2:
			cl = int(cc[0])
			cr = int(cc[0])
			ct = int(cc[1])
			cb = int(cc[1])
		elif cc.size() >= 4:
			cl = int(cc[0])
			cr = int(cc[1])
			ct = int(cc[2])
			cb = int(cc[3])

	if key == "UI_Panel_Drawer_Main":
		cl = maxi(cl, 35)
		cr = maxi(cr, 35)
		ct = maxi(ct, 35)
		cb = maxi(cb, 35)

	var sb := StyleBoxTexture.new()
	sb.texture = tex
	sb.draw_center = true
	sb.texture_margin_left = float(ml)
	sb.texture_margin_right = float(mr)
	sb.texture_margin_top = float(mt)
	sb.texture_margin_bottom = float(mb)
	sb.content_margin_left = float(cl)
	sb.content_margin_right = float(cr)
	sb.content_margin_top = float(ct)
	sb.content_margin_bottom = float(cb)
	sb.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.modulate_color = modulate_tint
	return sb


func build_patch_stylebox(
		key: String,
		margin_h: int = -1,
		margin_v: int = -1,
		content_h: int = -1,
		content_v: int = -1,
		modulate_tint: Color = Color(1, 1, 1, 1)) -> StyleBoxTexture:
	if margin_h < 0 and margin_v < 0:
		var custom_c: Variant = null if (content_h < 0 or content_v < 0) else [content_h, content_v]
		return build_configured_stylebox(key, custom_c, modulate_tint)

	var tex: Texture2D = get_texture(key)
	var entry: Dictionary = asset_entry(key)
	var slice_m: int = int(entry.get("slice_margin", DEFAULT_SLICE_MARGIN))
	var mh: int = slice_m if margin_h < 0 else margin_h
	var mv: int = slice_m if margin_v < 0 else margin_v
	var ch: int = 16 if content_h < 0 else content_h
	var cv: int = 10 if content_v < 0 else content_v
	var sb := StyleBoxTexture.new()
	sb.texture = tex
	sb.draw_center = true
	sb.texture_margin_left = float(mh)
	sb.texture_margin_right = float(mh)
	sb.texture_margin_top = float(mv)
	sb.texture_margin_bottom = float(mv)
	sb.content_margin_left = float(ch)
	sb.content_margin_right = float(ch)
	sb.content_margin_top = float(cv)
	sb.content_margin_bottom = float(cv)
	sb.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	sb.modulate_color = modulate_tint
	return sb


func preload_all_assets() -> Dictionary:
	var png_count: int = 0
	var proc_count: int = 0
	for k in _ordered_keys:
		var ks: String = String(k)
		get_texture(ks)
		if String(_sources.get(ks, "")).begins_with("png:"):
			png_count += 1
		else:
			proc_count += 1
	return {
		"total": _ordered_keys.size(),
		"png_count": png_count,
		"procedural_count": proc_count,
	}


func preload_all_44_assets() -> Dictionary:
	return preload_all_assets()


func list_disk_art_pngs() -> PackedStringArray:
	var found: Array[String] = []
	_collect_pngs_recursive(ART_ROOT_DIR.trim_suffix("/"), found)
	found.sort()
	return PackedStringArray(found)


func _collect_pngs_recursive(dir_path: String, out: Array[String]) -> void:
	var da: DirAccess = DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var item: String = da.get_next()
	while not item.is_empty():
		if not item.begins_with("."):
			var full: String = dir_path.path_join(item)
			if da.current_is_dir():
				_collect_pngs_recursive(full, out)
			elif item.to_lower().ends_with(".png"):
				out.append(full)
		item = da.get_next()
	da.list_dir_end()


func registered_art_png_paths() -> Dictionary:
	var out: Dictionary = {}
	for k in _ordered_keys:
		var ks: String = String(k)
		var src: String = String(_sources.get(ks, ""))
		if src.begins_with("png:"):
			out[src.substr(4)] = ks
			continue
		var entry: Dictionary = _entries_by_key.get(ks, {})
		var subdir: String = String(entry.get("subdir", ""))
		var fname: String = String(entry.get("filename", ""))
		if fname.is_empty():
			continue
		var expected: String = (ART_ROOT_DIR + subdir + "/" + fname) if not subdir.is_empty() else (ART_ROOT_DIR + fname)
		out[expected] = ks
	return out


func _apply_opaque_interior_backing(src_tex: Texture2D, entry: Dictionary) -> Texture2D:
	var hex_s: String = String(entry.get("opaque_backing_color", ""))
	if hex_s.is_empty():
		return src_tex
	var raw_img: Image = src_tex.get_image()
	if raw_img == null or raw_img.is_empty():
		return src_tex
	var img: Image = raw_img.duplicate() as Image
	if img.is_compressed():
		img.decompress()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var bg := Color(hex_s)
	var w: int = img.get_width()
	var h: int = img.get_height()
	for y in range(2, h - 2):
		for x in range(2, w - 2):
			var c: Color = img.get_pixel(x, y)
			if c.a >= 0.5 and c.a < 0.999:
				var blended := Color(
					bg.r * (1.0 - c.a) + c.r * c.a,
					bg.g * (1.0 - c.a) + c.g * c.a,
					bg.b * (1.0 - c.a) + c.b * c.a,
					1.0
				)
				img.set_pixel(x, y, blended)
	var out_tex: ImageTexture = ImageTexture.create_from_image(img)
	out_tex.resource_name = String(entry.get("key", ""))
	return out_tex


func _finalize_loaded_texture(src_tex: Texture2D, entry: Dictionary) -> Texture2D:
	var key: String = String(entry.get("key", ""))
	var tex: Texture2D = _apply_opaque_interior_backing(src_tex, entry)
	var raw_img: Image = tex.get_image()
	if raw_img == null or raw_img.is_empty():
		if tex != null and tex.resource_name.is_empty():
			tex.resource_name = key
		return tex
	var img: Image = raw_img.duplicate() as Image
	if img.is_compressed():
		img.decompress()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var is_sliced_ui: bool = entry.has("slice_margins") or entry.has("slice_margin")
	if is_sliced_ui:
		img.clear_mipmaps()
	else:
		img.generate_mipmaps()
	var out_tex: ImageTexture = ImageTexture.create_from_image(img)
	out_tex.resource_name = key
	return out_tex


func get_prescaled_ui_texture(key: String, target_w: int, target_h: int, use_mipmaps: bool = true) -> Texture2D:
	var w: int = maxi(1, target_w)
	var h: int = maxi(1, target_h)
	var cache_key: String = "%s_%dx%d_%s" % [key, w, h, "m" if use_mipmaps else "nm"]
	if _scaled_ui_textures.has(cache_key):
		return _scaled_ui_textures[cache_key] as Texture2D
	var base_tex: Texture2D = get_texture(key)
	if base_tex == null:
		return null
	if use_mipmaps and base_tex.get_width() == w and base_tex.get_height() == h:
		_scaled_ui_textures[cache_key] = base_tex
		return base_tex
	var raw_img: Image = base_tex.get_image()
	if raw_img == null or raw_img.is_empty():
		return base_tex
	var img: Image = raw_img.duplicate() as Image
	if img.is_compressed():
		img.decompress()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	img.clear_mipmaps()
	if img.get_width() != w or img.get_height() != h:
		img.resize(w, h, Image.INTERPOLATE_LANCZOS)
	if use_mipmaps:
		img.generate_mipmaps()
	var scaled_tex: ImageTexture = ImageTexture.create_from_image(img)
	scaled_tex.resource_name = key
	_scaled_ui_textures[cache_key] = scaled_tex
	return scaled_tex


func get_scaled_icon_texture(key: String, target_px: int) -> Texture2D:
	return get_prescaled_ui_texture(key, target_px, target_px)


func get_recessed_parchment_slot_texture() -> Texture2D:
	if _recessed_parchment_slot_tex != null:
		return _recessed_parchment_slot_tex
	const TW: int = 96
	const TH: int = 36
	var img := Image.create(TW, TH, false, Image.FORMAT_RGBA8)
	var base_c: Color = color_of("paper_well_bg", Color("#EFE6D5"))
	var rim_dark: Color = color_of("ebony_wood", Color("#3A312B"))
	var rim_brass: Color = color_of("bronze_gold", Color("#9C7A44"))
	var shade_top: Color = base_c.darkened(0.11)
	var hi_bot: Color = base_c.lightened(0.05)
	for y in range(TH):
		for x in range(TW):
			if x == 0 or y == 0 or x == TW - 1 or y == TH - 1:
				img.set_pixel(x, y, rim_dark)
			elif x == 1 or y == 1 or x == TW - 2 or y == TH - 2:
				img.set_pixel(x, y, rim_brass if (x == TW - 2 or y == TH - 2) else rim_dark.lightened(0.16))
			elif y == 2 or y == 3 or x == 2:
				img.set_pixel(x, y, shade_top)
			elif y == TH - 3:
				img.set_pixel(x, y, hi_bot)
			else:
				var grain: float = float((((x * 37) ^ (y * 17)) % 9) - 4) * 0.004
				img.set_pixel(x, y, Color(
					clampf(base_c.r + grain, 0.0, 1.0),
					clampf(base_c.g + grain, 0.0, 1.0),
					clampf(base_c.b + grain - 0.002, 0.0, 1.0),
					1.0
				))
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	tex.resource_name = "Surface_Recessed_Parchment_Slot"
	_recessed_parchment_slot_tex = tex
	return tex


func get_parchment_popup_texture() -> Texture2D:
	if _parchment_popup_tex != null:
		return _parchment_popup_tex
	const TW: int = 96
	const TH: int = 96
	var img := Image.create(TW, TH, false, Image.FORMAT_RGBA8)
	var base_c: Color = color_of("paper_tooltip_bg", Color("#F7F2E7"))
	var outer_c: Color = color_of("ebony_wood", Color("#3A312B"))
	var inner_c: Color = color_of("bronze_gold", Color("#9C7A44"))
	var hi_c: Color = base_c.lightened(0.04)
	var sh_c: Color = base_c.darkened(0.06)
	for y in range(TH):
		for x in range(TW):
			if x == 0 or y == 0 or x == TW - 1 or y == TH - 1:
				img.set_pixel(x, y, outer_c)
			elif x == 1 or y == 1 or x == TW - 2 or y == TH - 2:
				img.set_pixel(x, y, inner_c)
			elif x == 2 or y == 2:
				img.set_pixel(x, y, hi_c)
			elif x == TW - 3 or y == TH - 3:
				img.set_pixel(x, y, sh_c)
			else:
				var grain: float = float((((x * 29) ^ (y * 53)) % 9) - 4) * 0.003
				img.set_pixel(x, y, Color(
					clampf(base_c.r + grain, 0.0, 1.0),
					clampf(base_c.g + grain, 0.0, 1.0),
					clampf(base_c.b + grain - 0.002, 0.0, 1.0),
					1.0
				))
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	tex.resource_name = "Surface_Parchment_Popup"
	_parchment_popup_tex = tex
	return tex


func get_checkbox_texture(checked: bool, disabled: bool = false) -> Texture2D:
	var cache_key: String = "%s_%s" % ["on" if checked else "off", "dis" if disabled else "en"]
	if _checkbox_textures.has(cache_key):
		return _checkbox_textures[cache_key] as Texture2D
	const SZ: int = 20
	var img := Image.create(SZ, SZ, false, Image.FORMAT_RGBA8)
	var rim_dark: Color = color_of("ebony_dark", Color("#221B17"))
	var rim_bronze: Color = color_of("bronze_gold", Color("#9C7A44"))
	var well_bg: Color = color_of("ebony_wood", Color("#3A312B"))
	var well_shade: Color = well_bg.darkened(0.24)
	var well_hi: Color = well_bg.lightened(0.14)
	for y in range(SZ):
		for x in range(SZ):
			if x == 0 or y == 0 or x == SZ - 1 or y == SZ - 1:
				img.set_pixel(x, y, rim_dark)
			elif x == 1 or y == 1:
				img.set_pixel(x, y, rim_dark.lightened(0.08))
			elif x == SZ - 2 or y == SZ - 2:
				img.set_pixel(x, y, rim_bronze.darkened(0.15))
			elif y == 2 or x == 2:
				img.set_pixel(x, y, well_shade)
			elif y == SZ - 3 or x == SZ - 3:
				img.set_pixel(x, y, well_hi)
			else:
				var grain: float = float((((x * 13) + (y * 23)) % 5) - 2) * 0.008
				img.set_pixel(x, y, Color(
					clampf(well_bg.r + grain, 0.0, 1.0),
					clampf(well_bg.g + grain, 0.0, 1.0),
					clampf(well_bg.b + grain, 0.0, 1.0),
					1.0
				))
	if checked:
		var mark_tex: Texture2D = get_texture("UI_Glyph_Check_Cinnabar")
		if mark_tex != null:
			var mark_raw: Image = mark_tex.get_image()
			if mark_raw != null and not mark_raw.is_empty():
				var mark_img: Image = mark_raw.duplicate() as Image
				if mark_img.is_compressed():
					mark_img.decompress()
				if mark_img.get_format() != Image.FORMAT_RGBA8:
					mark_img.convert(Image.FORMAT_RGBA8)
				mark_img.resize(16, 16, Image.INTERPOLATE_LANCZOS)
				img.blend_rect(mark_img, Rect2i(0, 0, 16, 16), Vector2i(2, 2))
	if disabled:
		for y in range(SZ):
			for x in range(SZ):
				var c: Color = img.get_pixel(x, y)
				c.a *= 0.45
				img.set_pixel(x, y, c)
	img.generate_mipmaps()
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	tex.resource_name = "Surface_CheckBox_" + cache_key
	_checkbox_textures[cache_key] = tex
	return tex


func get_scrollbar_track_texture(vertical: bool) -> Texture2D:
	var cache_key: String = "track_v" if vertical else "track_h"
	if _scrollbar_textures.has(cache_key):
		return _scrollbar_textures[cache_key] as Texture2D
	var tw: int = 8 if vertical else 32
	var th: int = 32 if vertical else 8
	var img := Image.create(tw, th, false, Image.FORMAT_RGBA8)
	var base_c: Color = color_of("ebony_dark", Color("#221B17"))
	var rail_c: Color = color_of("ebony_wood", Color("#3A312B"))
	for y in range(th):
		for x in range(tw):
			var is_edge: bool = (x == 0 or x == tw - 1) if vertical else (y == 0 or y == th - 1)
			var col: Color = Color(rail_c.r, rail_c.g, rail_c.b, 0.42) if is_edge else Color(base_c.r, base_c.g, base_c.b, 0.28)
			img.set_pixel(x, y, col)
	img.generate_mipmaps()
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	tex.resource_name = "Surface_ScrollTrack_" + cache_key
	_scrollbar_textures[cache_key] = tex
	return tex


func get_scrollbar_grabber_texture(vertical: bool, state: String = "normal") -> Texture2D:
	var cache_key: String = "grab_%s_%s" % ["v" if vertical else "h", state]
	if _scrollbar_textures.has(cache_key):
		return _scrollbar_textures[cache_key] as Texture2D
	var tw: int = 8 if vertical else 32
	var th: int = 32 if vertical else 8
	var img := Image.create(tw, th, false, Image.FORMAT_RGBA8)
	var mult: float = 1.0
	if state == "hover":
		mult = 1.14
	elif state == "pressed":
		mult = 0.84
	var bronze: Color = color_of("bronze_gold", Color("#9C7A44"))
	var hi: Color = bronze.lightened(0.22)
	var sh: Color = bronze.darkened(0.26)
	for y in range(th):
		for x in range(tw):
			var col: Color = bronze
			if (x == 0 or y == 0):
				col = hi
			elif (x == tw - 1 or y == th - 1):
				col = sh
			col = Color(clampf(col.r * mult, 0.0, 1.0), clampf(col.g * mult, 0.0, 1.0), clampf(col.b * mult, 0.0, 1.0), 0.94)
			img.set_pixel(x, y, col)
	img.generate_mipmaps()
	var tex: ImageTexture = ImageTexture.create_from_image(img)
	tex.resource_name = "Surface_ScrollGrabber_" + cache_key
	_scrollbar_textures[cache_key] = tex
	return tex


func get_parchment_fiber_texture() -> Texture2D:
	if _parchment_fiber_tex != null:
		return _parchment_fiber_tex
	const TILE_SZ: int = 128
	var img := Image.create(TILE_SZ, TILE_SZ, false, Image.FORMAT_RGBA8)
	var base_r: int = 251
	var base_g: int = 244
	var base_b: int = 224
	for y in range(TILE_SZ):
		var laid_rib: int = 0
		if (y % 8) == 0:
			laid_rib = -3
		elif (y % 8) == 4:
			laid_rib = 1
		for x in range(TILE_SZ):
			var h1: int = ((x * 73856093) ^ (y * 19349663)) & 255
			var h2: int = ((x * 83492791) + (y * 2971215073)) & 255
			var delta: int = laid_rib
			if (h1 % 11) == 0:
				delta -= 4
			elif (h1 % 13) == 0:
				delta -= 2
			elif (h1 % 17) == 0:
				delta += 2
			if (h2 % 47) == 0:
				delta -= 5
			var r_v: int = clampi(base_r + delta, 236, 254)
			var g_v: int = clampi(base_g + delta - 1, 224, 249)
			var b_v: int = clampi(base_b + delta - 2, 200, 230)
			img.set_pixel(x, y, Color8(r_v, g_v, b_v, 255))

	# Add subtle wrapped silk-straw paper fibers (seamless modulo 128)
	for f_idx in range(36):
		var fx0: int = (f_idx * 37 + 19) % TILE_SZ
		var fy0: int = (f_idx * 53 + 7) % TILE_SZ
		var flen: int = 6 + (f_idx % 7)
		var horiz: bool = (f_idx % 3) != 0
		var tint_d: int = -7 if (f_idx % 2) == 0 else -5
		for step in range(flen):
			var px: int = (fx0 + (step if horiz else (step / 2))) % TILE_SZ
			var py: int = (fy0 + (0 if horiz else step)) % TILE_SZ
			var c: Color = img.get_pixel(px, py)
			var nr: int = clampi(int(roundf(c.r * 255.0)) + tint_d, 232, 254)
			var ng: int = clampi(int(roundf(c.g * 255.0)) + tint_d - 1, 218, 249)
			var nb: int = clampi(int(roundf(c.b * 255.0)) + tint_d - 2, 194, 230)
			img.set_pixel(px, py, Color8(nr, ng, nb, 255))

	_parchment_fiber_tex = ImageTexture.create_from_image(img)
	return _parchment_fiber_tex


func get_raised_brass_tab_texture() -> Texture2D:
	if _raised_brass_tab_tex != null:
		return _raised_brass_tab_tex
	const TW: int = 96
	const TH: int = 34
	var img := Image.create(TW, TH, false, Image.FORMAT_RGBA8)
	var hi_c := Color(0.918, 0.816, 0.620, 1.0)
	var hi_soft := Color(0.875, 0.757, 0.525, 1.0)
	var dark_edge := Color(0.310, 0.231, 0.114, 1.0)
	var mid_edge := Color(0.451, 0.341, 0.176, 1.0)
	for y in range(TH):
		var ty: float = float(y) / float(TH - 1)
		for x in range(TW):
			if y == 0 or x == 0:
				img.set_pixel(x, y, hi_c)
				continue
			if y == 1 or x == 1:
				img.set_pixel(x, y, hi_soft)
				continue
			if y == TH - 1 or x == TW - 1:
				img.set_pixel(x, y, dark_edge)
				continue
			if y == TH - 2 or x == TW - 2:
				img.set_pixel(x, y, mid_edge)
				continue
			var grain: float = float(((x * 13 + y * 29) % 7) - 3) * 0.004
			var r_v: float = clampf(0.847 - ty * 0.155 + grain, 0.0, 1.0)
			var g_v: float = clampf(0.729 - ty * 0.180 + grain, 0.0, 1.0)
			var b_v: float = clampf(0.486 - ty * 0.190 + grain, 0.0, 1.0)
			img.set_pixel(x, y, Color(r_v, g_v, b_v, 1.0))
	_raised_brass_tab_tex = ImageTexture.create_from_image(img)
	return _raised_brass_tab_tex


func _try_load_real_png(entry: Dictionary) -> Array:
	var names: Array = [String(entry["filename"])]
	for al in entry.get("aliases", []):
		var als: String = String(al)
		if not names.has(als):
			names.append(als)
	var fn0: String = String(entry["filename"])
	if not fn0.ends_with(".png.png") and not names.has(fn0 + ".png"):
		names.append(fn0 + ".png")

	var subdir: String = String(entry.get("subdir", ""))
	var subdirs: Array = []
	if not subdir.is_empty():
		for sd in [subdir, subdir.to_lower(), subdir.capitalize()]:
			if not subdirs.has(sd):
				subdirs.append(sd)

	var candidates: Array = []
	for n in names:
		var ns: String = String(n)
		for sd in subdirs:
			candidates.append(ART_ROOT_DIR + String(sd) + "/" + ns)
		candidates.append(ART_ROOT_DIR + ns)
		candidates.append("res://assets/" + ns)

	for cand_v in candidates:
		var res_path: String = String(cand_v)
		if ResourceLoader.exists(res_path):
			var loaded_res: Resource = ResourceLoader.load(res_path)
			if loaded_res is Texture2D:
				return [_finalize_loaded_texture(loaded_res as Texture2D, entry), res_path]
		var abs_path: String = ProjectSettings.globalize_path(res_path)
		if FileAccess.file_exists(abs_path):
			var img := Image.new()
			var err: int = img.load(abs_path)
			if err == OK and not img.is_empty():
				var tex: Texture2D = ImageTexture.create_from_image(img)
				return [_finalize_loaded_texture(tex, entry), res_path]
	return [null, ""]


func _build_procedural_texture(entry: Dictionary) -> Texture2D:
	var key: String = String(entry["key"])
	var cat: String = String(entry.get("category", ""))
	var w: int = int(entry.get("width", 128))
	var h: int = int(entry.get("height", 128))
	var gw: int = int(entry.get("gen_width", mini(w, PROCEDURAL_GEN_SCALE_THRESHOLD)))
	var gh: int = int(entry.get("gen_height", mini(h, PROCEDURAL_GEN_SCALE_THRESHOLD)))

	var img: Image
	match key:
		"Sea_Map_EastAsia_Base":
			img = _gen_sea_map_base(gw, gh)
			return ImageTexture.create_from_image(img)
		"UI_Panel_Drawer_Main":
			img = _gen_panel_drawer(w, h)
		"UI_Btn_Primary_Bronze_Normal":
			img = _gen_bevel_button(w, h, color_of("bronze_gold"), color_of("bronze_bright"), color_of("bronze_dark"), Color(0.95, 0.90, 0.78))
		"UI_Btn_Secondary_Wood_Normal":
			img = _gen_bevel_button(w, h, color_of("ebony_wood"), Color(0.45, 0.37, 0.31), color_of("ebony_dark"), color_of("bronze_gold"))
		"UI_HUD_TopBar_Base":
			img = _gen_hud_topbar(w, h)
		"Icon_HUD_Currency_Silver":
			img = _gen_silver_sycee(128, 128)
		"Map_Node_Waypoint_Normal":
			img = _gen_waypoint(128, 128, false)
		"Map_Node_Waypoint_Active":
			img = _gen_waypoint(128, 128, true)
		"UI_Badge_Fleet_Player":
			img = _gen_badge_plaque(w, h, Color(0.93, 0.88, 0.76), Color(0.76, 0.62, 0.37), color_of("bronze_gold"))
		"UI_Badge_Fleet_Merchant":
			img = _gen_badge_plaque(w, h, Color(0.24, 0.21, 0.19), Color(0.42, 0.37, 0.33), Color(0.14, 0.12, 0.11))
		"UI_Badge_Fleet_Hostile":
			img = _gen_badge_plaque(w, h, Color(0.62, 0.22, 0.18), Color(0.76, 0.34, 0.28), Color(0.38, 0.12, 0.10))
		_:
			if cat == "ship":
				img = _gen_ship_emblem(gw, gh, String(entry.get("ship_type_id", "")))
			elif cat == "port":
				img = _gen_port_landmark(gw, gh, int(entry.get("tier", 1)))
			elif cat == "good":
				img = _gen_good_icon(128, 128, String(entry.get("good_id", "")), int(entry.get("tier", 1)))
			else:
				img = _gen_badge_plaque(gw, gh, color_of("parchment_card"), color_of("bronze_gold"), color_of("charcoal_ink"))

	if img.get_width() != w or img.get_height() != h:
		img.resize(w, h, Image.INTERPOLATE_BILINEAR)
	return ImageTexture.create_from_image(img)


func _make_fallback_chip(w: int, h: int, _tag: String) -> Texture2D:
	var img := _gen_badge_plaque(w, h, color_of("parchment_card"), color_of("bronze_gold"), color_of("charcoal_ink"))
	return ImageTexture.create_from_image(img)


func _gen_sea_map_base(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var base_sea: Color = color_of("sea_parchment_base")
	var deep_sea: Color = color_of("sea_parchment_deep")
	img.fill(base_sea)

	# 淡墨緯線與航海羅盤斜線
	var grid_col := Color(0.58, 0.52, 0.43, 0.25)
	var rhumb_col := Color(0.55, 0.48, 0.38, 0.18)
	var step_x: int = maxi(40, w / 16)
	var step_y: int = maxi(40, h / 12)
	for gx in range(step_x, w, step_x):
		img.fill_rect(Rect2i(gx, 0, 1, h), grid_col)
	for gy in range(step_y, h, step_y):
		img.fill_rect(Rect2i(0, gy, w, 1), grid_col)

	# 幾條東南海域斜向羅盤線
	_draw_line_px(img, w / 2, h / 2, 0, 0, rhumb_col)
	_draw_line_px(img, w / 2, h / 2, w - 1, 0, rhumb_col)
	_draw_line_px(img, w / 2, h / 2, 0, h - 1, rhumb_col)
	_draw_line_px(img, w / 2, h / 2, w - 1, h - 1, rhumb_col)

	# 繪製東亞與南洋抽象水墨陸塊輪廓（對齊 sea_map_layout.json 3200x2400 等比縮小到 w*h）
	var land_fill: Color = color_of("land_ink_tint")
	var land_edge: Color = Color(0.46, 0.40, 0.33, 0.85)
	var sx: float = float(w) / 3200.0
	var sy: float = float(h) / 2400.0

	var landmasses: Array = [
		# 中華本土與中南半島大陸塊（依 3200x2400 港口西側／北側配置）
		PackedVector2Array([
			Vector2(0, 0), Vector2(2150, 0), Vector2(2180, 360), Vector2(1980, 520),
			Vector2(2040, 720), Vector2(1960, 940), Vector2(1830, 1100),
			Vector2(1700, 1265), Vector2(1540, 1210), Vector2(1380, 1340),
			Vector2(1335, 1580), Vector2(1260, 1790), Vector2(990, 1660),
			Vector2(860, 1880), Vector2(915, 2060), Vector2(760, 2120),
			Vector2(560, 1760), Vector2(0, 1680)
		]),
		# 朝鮮半島
		PackedVector2Array([
			Vector2(2180, 0), Vector2(2460, 0), Vector2(2410, 280),
			Vector2(2320, 365), Vector2(2230, 320), Vector2(2200, 180)
		]),
		# 日本列島（九州－本州）
		PackedVector2Array([
			Vector2(2560, 480), Vector2(2680, 390), Vector2(2960, 310),
			Vector2(3050, 410), Vector2(2870, 500), Vector2(2610, 595), Vector2(2545, 540)
		]),
		# 台灣
		PackedVector2Array([
			Vector2(2175, 1020), Vector2(2245, 1045), Vector2(2225, 1175),
			Vector2(2165, 1165), Vector2(2150, 1090)
		]),
		# 呂宋／菲律賓群島
		PackedVector2Array([
			Vector2(2150, 1460), Vector2(2250, 1490), Vector2(2280, 1680),
			Vector2(2170, 1730), Vector2(2135, 1590)
		]),
		# 婆羅洲
		PackedVector2Array([
			Vector2(1780, 1860), Vector2(1980, 1890), Vector2(2040, 2090),
			Vector2(1820, 2140), Vector2(1720, 2010)
		]),
		# 蘇門答臘與爪哇
		PackedVector2Array([
			Vector2(690, 1980), Vector2(940, 2140), Vector2(1180, 2240),
			Vector2(1490, 2245), Vector2(1510, 2325), Vector2(1140, 2335),
			Vector2(860, 2220), Vector2(650, 2050)
		]),
	]
	for poly_v in landmasses:
		var poly: PackedVector2Array = poly_v
		var scaled := PackedVector2Array()
		for pt in poly:
			scaled.append(Vector2(pt.x * sx, pt.y * sy))
		_fill_polygon_px(img, scaled, land_fill, land_edge)

	# 四邊淡墨海圖框與羅盤花紋
	_draw_circle_ring(img, int(350.0 * sx), int(2180.0 * sy), 24, 2, deep_sea.darkened(0.25))
	_draw_circle_ring(img, int(2860.0 * sx), int(2140.0 * sy), 34, 2, Color(0.52, 0.43, 0.31, 0.45))
	img.fill_rect(Rect2i(0, 0, w, 4), land_edge)
	img.fill_rect(Rect2i(0, h - 4, w, 4), land_edge)
	img.fill_rect(Rect2i(0, 0, 4, h), land_edge)
	img.fill_rect(Rect2i(w - 4, 0, 4, h), land_edge)
	return img


func _gen_panel_drawer(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var paper: Color = color_of("parchment_bg")
	var inner_paper: Color = color_of("parchment_card")
	var wood: Color = color_of("ebony_wood")
	var dark: Color = color_of("ebony_dark")
	var gold: Color = color_of("bronze_gold")
	var bright: Color = color_of("bronze_bright")
	img.fill(wood)
	# 左上 45° 高光斜角、右下深褐陰影
	img.fill_rect(Rect2i(0, 0, w, 4), bright)
	img.fill_rect(Rect2i(0, 0, 4, h), bright)
	img.fill_rect(Rect2i(0, h - 4, w, 4), dark)
	img.fill_rect(Rect2i(w - 4, 0, 4, h), dark)
	# 青銅內嵌框
	img.fill_rect(Rect2i(8, 8, w - 16, h - 16), gold)
	img.fill_rect(Rect2i(11, 11, w - 22, h - 22), dark)
	img.fill_rect(Rect2i(13, 13, w - 26, h - 26), paper)
	img.fill_rect(Rect2i(18, 18, w - 36, h - 36), inner_paper)
	return img


func _gen_bevel_button(w: int, h: int, body: Color, hi: Color, sh: Color, rim: Color) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(body)
	# 頂底漸層感（純矩形分層）
	img.fill_rect(Rect2i(0, 0, w, h / 3), body.lightened(0.06))
	img.fill_rect(Rect2i(0, h * 2 / 3, w, h - h * 2 / 3), body.darkened(0.08))
	# 左上 45° 高光與右下暗影
	img.fill_rect(Rect2i(0, 0, w, 3), hi)
	img.fill_rect(Rect2i(0, 0, 3, h), hi)
	img.fill_rect(Rect2i(0, h - 4, w, 4), sh)
	img.fill_rect(Rect2i(w - 4, 0, 4, h), sh)
	# 內框細線＋四角銅釘
	img.fill_rect(Rect2i(6, 6, w - 12, 1), rim)
	img.fill_rect(Rect2i(6, h - 7, w - 12, 1), rim)
	img.fill_rect(Rect2i(6, 6, 1, h - 12), rim)
	img.fill_rect(Rect2i(w - 7, 6, 1, h - 12), rim)
	for px in [11, w - 15]:
		for py in [11, h - 15]:
			img.fill_rect(Rect2i(px, py, 4, 4), hi)
	return img


func _gen_hud_topbar(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var wood: Color = color_of("ebony_wood")
	var dark: Color = color_of("ebony_dark")
	var gold: Color = color_of("bronze_gold")
	var bright: Color = color_of("bronze_bright")
	img.fill(wood)
	img.fill_rect(Rect2i(0, 0, w, 2), bright)
	img.fill_rect(Rect2i(0, 2, w, 6), wood.lightened(0.05))
	img.fill_rect(Rect2i(0, h - 6, w, 3), gold)
	img.fill_rect(Rect2i(0, h - 3, w, 3), dark)
	return img


func _gen_badge_plaque(w: int, h: int, fill_c: Color, hi_c: Color, rim_c: Color) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	img.fill_rect(Rect2i(2, 2, w - 4, h - 4), fill_c)
	img.fill_rect(Rect2i(2, 2, w - 4, 4), hi_c)
	img.fill_rect(Rect2i(2, 2, 4, h - 4), hi_c)
	img.fill_rect(Rect2i(2, h - 6, w - 4, 4), rim_c)
	img.fill_rect(Rect2i(w - 6, 2, 4, h - 4), rim_c)
	img.fill_rect(Rect2i(7, 7, w - 14, 2), rim_c)
	img.fill_rect(Rect2i(7, h - 9, w - 14, 2), rim_c)
	return img


func _gen_silver_sycee(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var cx: int = w / 2
	var cy: int = h / 2
	var ink: Color = color_of("charcoal_ink")
	var silver_body := Color(0.84, 0.87, 0.90)
	var silver_hi := Color(0.96, 0.98, 1.0)
	var silver_sh := Color(0.55, 0.60, 0.65)
	_draw_filled_ellipse(img, cx, cy + 8, 44, 24, ink)
	_draw_filled_ellipse(img, cx, cy + 8, 40, 20, silver_sh)
	_draw_filled_ellipse(img, cx, cy + 2, 36, 16, silver_body)
	_draw_filled_ellipse(img, cx, cy - 6, 20, 12, ink)
	_draw_filled_ellipse(img, cx, cy - 6, 17, 9, silver_hi)
	return img


func _gen_waypoint(w: int, h: int, is_active: bool) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var cx: int = w / 2
	var cy: int = h / 2
	if is_active:
		var gold: Color = color_of("bronze_gold")
		var bright: Color = color_of("bronze_bright")
		var ink: Color = color_of("charcoal_ink")
		# 外環＋內環雙圈羅盤，中央完全透明挖空 (alpha=0)
		_draw_circle_ring(img, cx, cy, 56, 6, ink)
		_draw_circle_ring(img, cx, cy, 54, 4, bright)
		_draw_circle_ring(img, cx, cy, 44, 3, gold)
		# 八方羅盤指針
		img.fill_rect(Rect2i(cx - 4, 2, 8, 16), bright)
		img.fill_rect(Rect2i(cx - 4, h - 18, 8, 16), gold)
		img.fill_rect(Rect2i(2, cy - 4, 16, 8), bright)
		img.fill_rect(Rect2i(w - 18, cy - 4, 16, 8), gold)
	else:
		var slate := Color(0.45, 0.40, 0.35, 0.90)
		var ring := Color(0.86, 0.80, 0.69, 0.85)
		_draw_filled_circle(img, cx, cy, 24, slate)
		_draw_filled_circle(img, cx, cy, 18, ring)
		_draw_filled_circle(img, cx, cy, 9, Color(0, 0, 0, 0))
	return img


func _gen_port_landmark(w: int, h: int, tier: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var ink: Color = color_of("charcoal_ink")
	var wood: Color = color_of("ebony_wood")
	var roof_c: Color = Color(0.32, 0.36, 0.40) if tier < 3 else (Color(0.55, 0.28, 0.24) if tier == 3 else color_of("bronze_gold"))
	var wall_c: Color = color_of("parchment_card")
	var sea_stone := Color(0.62, 0.56, 0.48)
	var red_flag: Color = color_of("vermilion_red")
	var cx: int = w / 2

	# 底座石碼頭
	var pier_w: int = 44 + tier * 12
	img.fill_rect(Rect2i(cx - pier_w / 2, h - 28, pier_w, 12), ink)
	img.fill_rect(Rect2i(cx - pier_w / 2 + 2, h - 26, pier_w - 4, 8), sea_stone)

	# 依 Lv1–Lv5 逐層堆疊屋舍、閣樓、城門與旌旗
	var stories: int = clampi(tier, 1, 5)
	for lv in range(stories):
		var bw: int = 72 - lv * 10
		var bh: int = 14
		var bx: int = cx - bw / 2
		var by: int = h - 40 - lv * 15
		img.fill_rect(Rect2i(bx, by, bw, bh), ink)
		img.fill_rect(Rect2i(bx + 2, by + 2, bw - 4, bh - 4), wall_c if lv % 2 == 0 else color_of("parchment_bg"))
		# 飛簷瓦頂
		var rw: int = bw + 12
		var rx: int = cx - rw / 2
		img.fill_rect(Rect2i(rx, by - 5, rw, 6), ink)
		img.fill_rect(Rect2i(rx + 2, by - 4, rw - 4, 4), roof_c)

	# Lv3+ 側邊塔樓或碼頭貨棧；Lv4+ 外城垣；Lv5 朱雀頂與旌旗
	if tier >= 3:
		img.fill_rect(Rect2i(cx - 48, h - 52, 16, 24), ink)
		img.fill_rect(Rect2i(cx - 46, h - 50, 12, 20), wood)
	if tier >= 4:
		img.fill_rect(Rect2i(cx + 32, h - 56, 18, 28), ink)
		img.fill_rect(Rect2i(cx + 34, h - 54, 14, 24), wood)
	if tier >= 5:
		img.fill_rect(Rect2i(cx - 2, h - 42 - stories * 15, 4, 16), ink)
		img.fill_rect(Rect2i(cx + 2, h - 42 - stories * 15, 16, 9), red_flag)
	return img


func _gen_ship_emblem(w: int, h: int, ship_type_id: String) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var ink: Color = color_of("charcoal_ink")
	var hull_c: Color = color_of("ebony_wood")
	var sail_c: Color = Color(0.87, 0.80, 0.66)
	var trim_c: Color = color_of("bronze_gold")
	var cx: int = w / 2
	var hull_y: int = h - 38

	var masts: int = 2
	var hull_w: int = 76
	match ship_type_id:
		"niaochuan":
			masts = 2
			hull_w = 72
			sail_c = Color(0.84, 0.72, 0.52)
		"shachuan":
			masts = 3
			hull_w = 82
			sail_c = Color(0.80, 0.75, 0.62)
		"fuchuan":
			masts = 3
			hull_w = 88
			sail_c = Color(0.68, 0.25, 0.20)
			trim_c = color_of("bronze_bright")
		"guangchuan":
			masts = 3
			hull_w = 80
			hull_c = Color(0.22, 0.19, 0.18)
			sail_c = Color(0.34, 0.42, 0.48)
		"galleon":
			masts = 3
			hull_w = 94
			sail_c = Color(0.93, 0.90, 0.83)
			trim_c = color_of("vermilion_red")
		"sekibune":
			masts = 1
			hull_w = 68
			sail_c = Color(0.88, 0.85, 0.78)
		"geobukseon":
			masts = 2
			hull_w = 78
			hull_c = Color(0.28, 0.31, 0.30)
			sail_c = Color(0.46, 0.48, 0.44)
		"lancaran":
			masts = 2
			hull_w = 84
			sail_c = Color(0.76, 0.60, 0.36)

	# 船體梯形／船首翹角
	for row in range(18):
		var shrink: int = row / 2
		var rw: int = hull_w - shrink * 2
		var rx: int = cx - rw / 2
		img.fill_rect(Rect2i(rx, hull_y + row, rw, 1), ink)
		if row > 1 and row < 16:
			img.fill_rect(Rect2i(rx + 2, hull_y + row, rw - 4, 1), hull_c)
	img.fill_rect(Rect2i(cx - hull_w / 2 + 2, hull_y + 3, hull_w - 4, 3), trim_c)
	# 船尾樓／船首尖
	img.fill_rect(Rect2i(cx - hull_w / 2 - 4, hull_y - 8, 14, 10), ink)
	img.fill_rect(Rect2i(cx - hull_w / 2 - 2, hull_y - 6, 10, 6), hull_c)
	if ship_type_id == "geobukseon":
		_draw_filled_ellipse(img, cx, hull_y - 4, hull_w / 2 - 6, 12, ink)
		_draw_filled_ellipse(img, cx, hull_y - 4, hull_w / 2 - 9, 9, trim_c)

	# 桅與帆
	var spacing: int = 24
	var start_x: int = cx - (masts - 1) * spacing / 2
	for m_i in range(masts):
		var mx: int = start_x + m_i * spacing
		var mast_h: int = 56 if m_i == masts / 2 else 44
		img.fill_rect(Rect2i(mx - 2, hull_y - mast_h, 4, mast_h), ink)
		var sw: int = 22 if masts <= 2 else 18
		var sh: int = mast_h - 14
		var sx0: int = mx - sw / 2
		var sy0: int = hull_y - mast_h + 6
		img.fill_rect(Rect2i(sx0, sy0, sw, sh), ink)
		img.fill_rect(Rect2i(sx0 + 2, sy0 + 2, sw - 4, sh - 4), sail_c)
		# 竹骨帆橫筋
		for rib in range(1, 4):
			var ry: int = sy0 + (sh * rib) / 4
			img.fill_rect(Rect2i(sx0 + 1, ry, sw - 2, 1), ink)
		if ship_type_id == "galleon" and m_i == 1:
			img.fill_rect(Rect2i(mx - 1, sy0 + 4, 2, sh - 8), trim_c)
			img.fill_rect(Rect2i(sx0 + 4, sy0 + sh / 2 - 1, sw - 8, 2), trim_c)

	# 旗幟
	img.fill_rect(Rect2i(cx + 2, hull_y - 64, 14, 7), color_of("vermilion_red"))
	return img


func _gen_good_icon(w: int, h: int, good_id: String, tier: int) -> Image:
	var bg: Color = color_of("parchment_card")
	var frame_hi: Color = color_of("bronze_bright") if tier >= 3 else (color_of("bronze_gold") if tier == 2 else Color(0.55, 0.48, 0.40))
	var frame_sh: Color = color_of("vermilion_red") if tier >= 3 else color_of("charcoal_ink")
	var img := _gen_badge_plaque(w, h, bg, frame_hi, frame_sh)
	var ink: Color = color_of("charcoal_ink")
	var cx: int = w / 2
	var cy: int = h / 2

	match good_id:
		"rice":
			_draw_filled_ellipse(img, cx, cy + 12, 28, 14, ink)
			_draw_filled_ellipse(img, cx, cy + 10, 24, 10, Color(0.45, 0.56, 0.62))
			_draw_filled_ellipse(img, cx, cy, 20, 12, Color(0.98, 0.96, 0.90))
		"salt":
			_draw_triangle_px(img, Vector2(cx, cy - 22), Vector2(cx - 28, cy + 20), Vector2(cx + 28, cy + 20), ink)
			_draw_triangle_px(img, Vector2(cx, cy - 17), Vector2(cx - 22, cy + 17), Vector2(cx + 22, cy + 17), Color(0.95, 0.97, 0.99))
		"tea":
			_draw_filled_circle(img, cx, cy + 4, 24, ink)
			_draw_filled_circle(img, cx, cy + 4, 20, Color(0.32, 0.50, 0.34))
			_draw_filled_ellipse(img, cx, cy - 16, 8, 14, Color(0.42, 0.65, 0.38))
		"sugar":
			for ox in [-14, 2, 16]:
				img.fill_rect(Rect2i(cx + ox - 8, cy - 14, 16, 28), ink)
				img.fill_rect(Rect2i(cx + ox - 6, cy - 12, 12, 24), Color(0.94, 0.87, 0.72))
		"timber":
			for oy in [-12, 8]:
				for ox in [-16, 4]:
					_draw_filled_circle(img, cx + ox, cy + oy, 11, ink)
					_draw_filled_circle(img, cx + ox, cy + oy, 8, Color(0.68, 0.48, 0.30))
		"bricks":
			for row in range(3):
				var shift: int = 10 if row % 2 == 1 else 0
				for col in range(-1, 2):
					var bx: int = cx + col * 20 - 8 + shift / 2
					var by: int = cy - 18 + row * 14
					img.fill_rect(Rect2i(bx, by, 18, 12), ink)
					img.fill_rect(Rect2i(bx + 2, by + 2, 14, 8), Color(0.68, 0.34, 0.26))
		"ore":
			_draw_triangle_px(img, Vector2(cx - 6, cy - 22), Vector2(cx - 28, cy + 14), Vector2(cx + 20, cy + 18), ink)
			_draw_triangle_px(img, Vector2(cx + 8, cy - 14), Vector2(cx - 14, cy + 18), Vector2(cx + 28, cy + 12), Color(0.42, 0.45, 0.50))
			img.fill_rect(Rect2i(cx - 4, cy - 4, 10, 6), Color(0.84, 0.70, 0.38))
		"hemp":
			for i in range(-2, 3):
				img.fill_rect(Rect2i(cx + i * 8 - 3, cy - 22, 6, 44), Color(0.66, 0.58, 0.38))
			img.fill_rect(Rect2i(cx - 20, cy - 3, 40, 6), ink)
		"raw_silk":
			_draw_filled_ellipse(img, cx, cy, 26, 18, ink)
			_draw_filled_ellipse(img, cx, cy, 22, 14, Color(0.95, 0.93, 0.85))
			_draw_filled_ellipse(img, cx, cy, 9, 6, Color(0.82, 0.78, 0.68))
		"spices":
			_draw_filled_circle(img, cx, cy + 4, 22, ink)
			_draw_filled_circle(img, cx, cy + 4, 18, Color(0.64, 0.30, 0.18))
			img.fill_rect(Rect2i(cx - 10, cy - 24, 20, 10), color_of("bronze_gold"))
		"meat":
			_draw_filled_ellipse(img, cx - 4, cy, 24, 16, ink)
			_draw_filled_ellipse(img, cx - 4, cy, 20, 12, Color(0.72, 0.28, 0.24))
			img.fill_rect(Rect2i(cx + 14, cy - 4, 14, 8), Color(0.95, 0.92, 0.86))
		"liquor":
			_draw_filled_circle(img, cx, cy + 8, 22, ink)
			_draw_filled_circle(img, cx, cy + 8, 18, Color(0.32, 0.24, 0.20))
			img.fill_rect(Rect2i(cx - 8, cy - 24, 16, 16), ink)
			img.fill_rect(Rect2i(cx - 10, cy - 26, 20, 6), color_of("vermilion_red"))
		"tools":
			img.fill_rect(Rect2i(cx - 4, cy - 20, 8, 44), Color(0.45, 0.32, 0.22))
			img.fill_rect(Rect2i(cx - 22, cy - 22, 44, 14), ink)
			img.fill_rect(Rect2i(cx - 19, cy - 19, 38, 8), Color(0.64, 0.68, 0.74))
		"cloth":
			img.fill_rect(Rect2i(cx - 24, cy - 18, 48, 36), ink)
			img.fill_rect(Rect2i(cx - 21, cy - 15, 42, 30), Color(0.32, 0.45, 0.56))
			img.fill_rect(Rect2i(cx - 21, cy - 2, 42, 4), color_of("parchment_card"))
		"tung_oil":
			_draw_filled_circle(img, cx, cy + 10, 20, ink)
			_draw_filled_circle(img, cx, cy + 10, 16, Color(0.76, 0.56, 0.22))
			_draw_filled_circle(img, cx, cy - 14, 11, ink)
			_draw_filled_circle(img, cx, cy - 14, 8, Color(0.84, 0.64, 0.26))
		"weapons":
			_draw_line_px(img, cx - 22, cy + 22, cx + 22, cy - 22, ink)
			_draw_line_px(img, cx + 22, cy + 22, cx - 22, cy - 22, ink)
			_draw_filled_circle(img, cx + 18, cy - 18, 6, Color(0.68, 0.72, 0.76))
			_draw_filled_circle(img, cx - 18, cy - 18, 6, Color(0.68, 0.72, 0.76))
		"porcelain":
			_draw_filled_ellipse(img, cx, cy + 6, 18, 22, ink)
			_draw_filled_ellipse(img, cx, cy + 6, 15, 19, Color(0.96, 0.97, 0.99))
			img.fill_rect(Rect2i(cx - 9, cy - 24, 18, 12), Color(0.24, 0.40, 0.68))
			img.fill_rect(Rect2i(cx - 12, cy + 2, 24, 6), Color(0.24, 0.40, 0.68))
		"silk":
			# Icon_Good_SilkFabric.png — 華美捲綢＋金邊
			img.fill_rect(Rect2i(cx - 26, cy - 18, 52, 36), ink)
			img.fill_rect(Rect2i(cx - 23, cy - 15, 46, 30), Color(0.66, 0.24, 0.26))
			img.fill_rect(Rect2i(cx - 23, cy - 4, 46, 8), color_of("bronze_bright"))
			_draw_filled_circle(img, cx - 20, cy, 8, color_of("parchment_bg"))
		"lacquerware":
			_draw_filled_ellipse(img, cx, cy + 4, 24, 18, ink)
			_draw_filled_ellipse(img, cx, cy + 4, 20, 14, Color(0.58, 0.14, 0.12))
			_draw_filled_ellipse(img, cx, cy - 2, 12, 6, color_of("bronze_bright"))
		"cannons":
			img.fill_rect(Rect2i(cx - 26, cy - 10, 48, 20), ink)
			img.fill_rect(Rect2i(cx - 23, cy - 7, 42, 14), Color(0.32, 0.34, 0.36))
			_draw_filled_circle(img, cx - 8, cy + 14, 10, color_of("ebony_wood"))
		_:
			_draw_filled_circle(img, cx, cy, 18, frame_hi)

	# 右上角階層品級印點（T1:1點, T2:2點, T3:3點）
	for dot_i in range(clampi(tier, 1, 3)):
		img.fill_rect(Rect2i(w - 18 - dot_i * 10, 12, 7, 7), frame_sh)
	return img


func _draw_filled_circle(img: Image, cx: int, cy: int, r: int, col: Color) -> void:
	var iw: int = img.get_width()
	var ih: int = img.get_height()
	var r2: int = r * r
	for dy in range(-r, r + 1):
		var py: int = cy + dy
		if py < 0 or py >= ih:
			continue
		var dx_max: int = int(sqrt(float(maxi(0, r2 - dy * dy))))
		var x0: int = maxi(0, cx - dx_max)
		var x1: int = mini(iw - 1, cx + dx_max)
		if x1 >= x0:
			img.fill_rect(Rect2i(x0, py, x1 - x0 + 1, 1), col)


func _draw_circle_ring(img: Image, cx: int, cy: int, r_outer: int, thickness: int, col: Color) -> void:
	var iw: int = img.get_width()
	var ih: int = img.get_height()
	var r_in: int = maxi(0, r_outer - thickness)
	var ro2: int = r_outer * r_outer
	var ri2: int = r_in * r_in
	for dy in range(-r_outer, r_outer + 1):
		var py: int = cy + dy
		if py < 0 or py >= ih:
			continue
		for dx in range(-r_outer, r_outer + 1):
			var px: int = cx + dx
			if px < 0 or px >= iw:
				continue
			var d2: int = dx * dx + dy * dy
			if d2 <= ro2 and d2 >= ri2:
				img.set_pixel(px, py, col)


func _draw_filled_ellipse(img: Image, cx: int, cy: int, rx: int, ry: int, col: Color) -> void:
	if rx <= 0 or ry <= 0:
		return
	var iw: int = img.get_width()
	var ih: int = img.get_height()
	var rx2: int = rx * rx
	var ry2: int = ry * ry
	var lim: int = rx2 * ry2
	for dy in range(-ry, ry + 1):
		var py: int = cy + dy
		if py < 0 or py >= ih:
			continue
		for dx in range(-rx, rx + 1):
			var px: int = cx + dx
			if px >= 0 and px < iw and (dx * dx * ry2 + dy * dy * rx2) <= lim:
				img.set_pixel(px, py, col)


func _draw_triangle_px(img: Image, a: Vector2, b: Vector2, c: Vector2, col: Color) -> void:
	var tri := PackedVector2Array([a, b, c])
	var min_x: int = maxi(0, int(floor(minf(a.x, minf(b.x, c.x)))))
	var max_x: int = mini(img.get_width() - 1, int(ceil(maxf(a.x, maxf(b.x, c.x)))))
	var min_y: int = maxi(0, int(floor(minf(a.y, minf(b.y, c.y)))))
	var max_y: int = mini(img.get_height() - 1, int(ceil(maxf(a.y, maxf(b.y, c.y)))))
	for py in range(min_y, max_y + 1):
		for px in range(min_x, max_x + 1):
			var p := Vector2(float(px) + 0.5, float(py) + 0.5)
			if Geometry2D.is_point_in_polygon(p, tri):
				img.set_pixel(px, py, col)


func _fill_polygon_px(img: Image, poly: PackedVector2Array, fill_c: Color, edge_c: Color) -> void:
	if poly.size() < 3:
		return
	var iw: int = img.get_width()
	var ih: int = img.get_height()
	var min_x: float = poly[0].x
	var max_x: float = poly[0].x
	var min_y: float = poly[0].y
	var max_y: float = poly[0].y
	for pt in poly:
		min_x = minf(min_x, pt.x)
		max_x = maxf(max_x, pt.x)
		min_y = minf(min_y, pt.y)
		max_y = maxf(max_y, pt.y)
	var x0: int = maxi(0, int(floor(min_x)))
	var x1: int = mini(iw - 1, int(ceil(max_x)))
	var y0: int = maxi(0, int(floor(min_y)))
	var y1: int = mini(ih - 1, int(ceil(max_y)))
	for py in range(y0, y1 + 1):
		for px in range(x0, x1 + 1):
			var p := Vector2(float(px) + 0.5, float(py) + 0.5)
			if Geometry2D.is_point_in_polygon(p, poly):
				img.set_pixel(px, py, fill_c)
	for idx in range(poly.size()):
		var p_a: Vector2 = poly[idx]
		var p_b: Vector2 = poly[(idx + 1) % poly.size()]
		_draw_line_px(img, int(round(p_a.x)), int(round(p_a.y)), int(round(p_b.x)), int(round(p_b.y)), edge_c)


func _draw_line_px(img: Image, x0: int, y0: int, x1: int, y1: int, col: Color) -> void:
	var iw: int = img.get_width()
	var ih: int = img.get_height()
	var dx: int = absi(x1 - x0)
	var dy: int = -absi(y1 - y0)
	var sx: int = 1 if x0 < x1 else -1
	var sy: int = 1 if y0 < y1 else -1
	var err: int = dx + dy
	var cx: int = x0
	var cy: int = y0
	while true:
		if cx >= 0 and cx < iw and cy >= 0 and cy < ih:
			img.set_pixel(cx, cy, col)
		if cx == x1 and cy == y1:
			break
		var e2: int = err * 2
		if e2 >= dy:
			err += dy
			cx += sx
		if e2 <= dx:
			err += dx
			cy += sy

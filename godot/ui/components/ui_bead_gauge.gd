class_name UIBeadGauge
extends HBoxContainer
## 五態算盤／青花瓷珠量表（UI_EXT_04 預切單珠，全面取代塑膠 ProgressBar）。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

const BEAD_KEYS: Array[String] = [
	"UI_Gauge_Bead_0_EmptyWood",
	"UI_Gauge_Bead_1_CinnabarRed",
	"UI_Gauge_Bead_2_AmberOchre",
	"UI_Gauge_Bead_3_MalachiteGreen",
	"UI_Gauge_Bead_4_CobaltPorcelain",
]

const DEFAULT_BEAD_COUNT: int = 5
const DEFAULT_BEAD_PX: int = 22
const BEAD_SEP_PX: int = 4
const VALUE_GAP_PX: int = 8
const LABEL_FONT_SIZE: int = 14
const PCT_MAX: int = 100
const THRESHOLD_CINNABAR_PCT: int = 25
const THRESHOLD_AMBER_PCT: int = 55
const THRESHOLD_MALACHITE_PCT: int = 85

var _assets: AssetProvider = null
var _bead_nodes: Array[TextureRect] = []
var _value_lbl: Label = null
var _bead_count: int = DEFAULT_BEAD_COUNT
var _bead_px: int = DEFAULT_BEAD_PX


func setup(
		assets: AssetProvider,
		tb: ThemeBuilder,
		pct: int = 0,
		bead_count: int = DEFAULT_BEAD_COUNT,
		bead_px: int = DEFAULT_BEAD_PX,
		value_text: String = "",
		force_state: int = -1) -> void:
	name = "UIBeadGauge"
	_assets = assets
	_bead_count = maxi(1, bead_count)
	_bead_px = clampi(bead_px, 16, 24)
	add_theme_constant_override("separation", BEAD_SEP_PX)

	for ch in get_children():
		remove_child(ch)
		ch.queue_free()
	_bead_nodes.clear()

	for i in range(_bead_count):
		var tr := TextureRect.new()
		tr.name = "Bead_%d" % i
		tr.custom_minimum_size = Vector2(float(_bead_px), float(_bead_px))
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		add_child(tr)
		_bead_nodes.append(tr)

	_value_lbl = Label.new()
	_value_lbl.name = "BeadValueLabel"
	_value_lbl.visible = not value_text.is_empty()
	_value_lbl.text = value_text
	_value_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tb.apply_bold_numeric_font(_value_lbl)
	_value_lbl.add_theme_font_size_override("font_size", LABEL_FONT_SIZE)
	_value_lbl.add_theme_color_override("font_color", assets.color_of("charcoal_ink", Color("#1E1815")))
	add_child(_value_lbl)

	set_value_pct(pct, value_text, force_state)


func set_value_pct(pct: int, value_text: String = "", force_state: int = -1) -> void:
	if _assets == null or _bead_nodes.is_empty():
		return
	var clamped_pct: int = clampi(pct, 0, PCT_MAX)
	var lit_count: int = 0
	if clamped_pct > 0:
		lit_count = clampi((clamped_pct * _bead_count + PCT_MAX - 1) / PCT_MAX, 1, _bead_count)
	var active_state: int = force_state
	if active_state < 1 or active_state > 4:
		if clamped_pct <= THRESHOLD_CINNABAR_PCT:
			active_state = 1
		elif clamped_pct <= THRESHOLD_AMBER_PCT:
			active_state = 2
		elif clamped_pct <= THRESHOLD_MALACHITE_PCT:
			active_state = 3
		else:
			active_state = 4

	var empty_tex: Texture2D = _assets.get_scaled_icon_texture(BEAD_KEYS[0], _bead_px)
	var lit_tex: Texture2D = _assets.get_scaled_icon_texture(BEAD_KEYS[active_state], _bead_px)
	for i in range(_bead_nodes.size()):
		_bead_nodes[i].texture = lit_tex if i < lit_count else empty_tex

	if _value_lbl != null:
		_value_lbl.text = value_text
		_value_lbl.visible = not value_text.is_empty()
		if _value_lbl.visible:
			var pad_l: int = VALUE_GAP_PX - BEAD_SEP_PX
			if pad_l > 0:
				_value_lbl.custom_minimum_size.x = 0.0


func get_bead_nodes() -> Array[TextureRect]:
	return _bead_nodes


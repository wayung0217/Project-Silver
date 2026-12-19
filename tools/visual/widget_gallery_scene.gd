extends Control
## G8B Batch 1「全積木陳列室（widget_gallery）」視覺驗收場景。
## 一次展示 7 大器物積木、主次按鈕四態、貼皮原生控制項（OptionButton / PopupMenu 預覽 /
## CheckBox / LineEdit / VScrollBar / TooltipPanel 預覽）及右側竹紙立櫃框層次。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UITabBar = preload("res://ui/components/ui_tab_bar.gd")
const UICompactCoinButton = preload("res://ui/components/ui_compact_coin_button.gd")
const UIBeadGauge = preload("res://ui/components/ui_bead_gauge.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UISealBadge = preload("res://ui/components/ui_seal_badge.gd")

const VIEWPORT_W: float = 1920.0
const VIEWPORT_H: float = 1080.0
const MODAL_X: float = 56.0
const MODAL_Y: float = 48.0
const MODAL_W: float = 1448.0
const MODAL_H: float = 984.0
const SIDEBAR_X: float = 1536.0
const SIDEBAR_Y: float = 48.0
const SIDEBAR_W: float = 340.0
const SIDEBAR_H: float = 984.0

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _state_tag: String = "normal"


func build_gallery(assets: AssetProvider, tb: ThemeBuilder, state_tag: String = "normal") -> void:
	name = "WidgetGalleryRoot"
	_assets = assets
	_tb = tb
	_state_tag = state_tag
	theme = _tb.theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	custom_minimum_size = Vector2(VIEWPORT_W, VIEWPORT_H)

	var is_stress: bool = (state_tag == "stress")
	var is_empty: bool = (state_tag == "empty")

	# 1. 海圖底板 + 暖深墨 55% 壓暗遮罩（皆標記 ui_decorative）
	var bg_map := TextureRect.new()
	bg_map.name = "BgSeaMap"
	bg_map.texture = _assets.get_texture("Sea_Map_EastAsia_Base")
	bg_map.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg_map.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	bg_map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg_map.add_to_group("ui_decorative")
	add_child(bg_map)

	var backdrop := ColorRect.new()
	backdrop.name = "ModalBackdropDim"
	backdrop.color = UIMotion.BACKDROP_COLOR
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.add_to_group("ui_decorative")
	add_child(backdrop)

	# 2. 中央宣紙主彈窗（UI_Panel_Drawer_Main，safe_inset=34，內距 40）
	var modal := PanelContainer.new()
	modal.name = "WidgetGalleryModalFrame"
	modal.position = Vector2(MODAL_X, MODAL_Y)
	modal.size = Vector2(MODAL_W, MODAL_H)
	modal.custom_minimum_size = Vector2(MODAL_W, MODAL_H)
	modal.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Drawer_Main", [42, 42, 40, 40]))
	add_child(modal)

	var main_v := VBoxContainer.new()
	main_v.name = "GalleryMainVBox"
	main_v.add_theme_constant_override("separation", 18)
	modal.add_child(main_v)

	# 積木 1：UIPlaqueHeader
	var plaque := UIPlaqueHeader.new()
	plaque.setup(
		_assets,
		_tb,
		"廣東十三行萬利通海運大商號 — 器物積木總陳列台與極限長文防爆框檢視" if is_stress else ("明代器物積木陳列室 · 空倉態" if is_empty else "明代器物積木總陳列室"),
		"大明嘉靖 · 雙軌媒材與全域貼皮檢定" if is_stress else "淡底重器 · 左上受光與無損 Mipmaps",
		true
	)
	main_v.add_child(plaque)

	# 積木 2：UITabBar
	var tab_bar := UITabBar.new()
	var tabs_data: Array = [
		{"id": "market", "label": "萬港雙價商貿大總帳" if is_stress else "雙價市集"},
		{"id": "shipyard", "label": "官辦造船與艦隊整編" if is_stress else "官辦造船"},
		{"id": "warehouse", "label": "遠洋商棧儲運名冊" if is_stress else "商棧儲運"},
		{"id": "ledger", "label": "本號銀兩收支冊" if is_stress else "帳冊明細"},
	]
	tab_bar.setup(_assets, _tb, tabs_data, 0, false)
	main_v.add_child(tab_bar)

	# 雙欄內容舞台
	var columns := HBoxContainer.new()
	columns.name = "GalleryColumns"
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 24)
	main_v.add_child(columns)

	# 左欄（占寬約 61%）：UIPaperGridFrame + 算珠 + 銅牌 + 朱印 + 主次按鈕四態
	var left_col := VBoxContainer.new()
	left_col.name = "LeftShowcaseCol"
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.55
	left_col.add_theme_constant_override("separation", 18)
	columns.add_child(left_col)

	var paper_grid := UIPaperGridFrame.new()
	paper_grid.setup(_assets, _tb, [
		{"text": "貨品與供需珠", "expand": true, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"text": "快速買賣銅牌", "min_w": 292, "align": HORIZONTAL_ALIGNMENT_CENTER},
		{"text": "朱印", "min_w": 52, "align": HORIZONTAL_ALIGNMENT_CENTER},
	])
	left_col.add_child(paper_grid)

	var goods_rows: Array = [
		{"key": "Icon_Good_SilkFabric", "name": "湖州上等生絲緞匹" if is_stress else "生絲", "pct": 0 if is_empty else 92, "val": "0%" if is_empty else "92%", "buy": "◀ 118.4", "sell": "114.2 ▶", "dis": is_empty, "seal": "空倉" if is_empty else "急單"},
		{"key": "Icon_Good_Porcelain", "name": "景德鎮青花官窯瓷器" if is_stress else "青花瓷", "pct": 0 if is_empty else 72, "val": "0%" if is_empty else "72%", "buy": "◀ 86.0", "sell": "82.5 ▶", "dis": is_empty, "seal": "空倉" if is_empty else "外埠專造"},
		{"key": "Icon_Good_Tea", "name": "武夷松蘿焙火茗茶" if is_stress else "茶葉", "pct": 0 if is_empty else 44, "val": "0%" if is_empty else "44%", "buy": "◀ 24.8", "sell": "22.1 ▶", "dis": true, "seal": "空倉" if is_empty else "緊缺"},
		{"key": "Icon_Good_Rice", "name": "太湖精白官倉粳米" if is_stress else "粳米", "pct": 0 if is_empty else 18, "val": "0%" if is_empty else "18%", "buy": "◀ 10.6", "sell": "9.8 ▶", "dis": is_empty, "seal": "空倉" if is_empty else "特產"},
	]
	var grid_body: VBoxContainer = paper_grid.body_container()
	for idx in range(goods_rows.size()):
		var g: Dictionary = goods_rows[idx]
		if idx > 0:
			var r_div := UIInkDivider.new()
			r_div.setup(_assets, 8, 1)
			grid_body.add_child(r_div)

		var row := HBoxContainer.new()
		row.name = "SampleGoodRow_%d" % idx
		row.add_theme_constant_override("separation", 10)
		grid_body.add_child(row)

		var icon := TextureRect.new()
		icon.texture = _assets.get_scaled_icon_texture(String(g["key"]), 36)
		icon.custom_minimum_size = Vector2(36.0, 36.0)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.add_to_group("ui_decorative")
		row.add_child(icon)

		var name_gauge := VBoxContainer.new()
		name_gauge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_gauge.add_theme_constant_override("separation", 4)
		row.add_child(name_gauge)

		var nm_lbl := Label.new()
		nm_lbl.text = String(g["name"])
		nm_lbl.clip_text = true
		nm_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		nm_lbl.add_theme_font_override("font", _tb.bold_font())
		nm_lbl.add_theme_font_size_override("font_size", 16)
		nm_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		name_gauge.add_child(nm_lbl)

		var gauge := UIBeadGauge.new()
		gauge.setup(_assets, _tb, int(g["pct"]), 5, 20, String(g["val"]))
		name_gauge.add_child(gauge)

		var coin_buy := UICompactCoinButton.new()
		coin_buy.name = "CoinBuy_%d" % idx
		coin_buy.setup(_assets, _tb, String(g["buy"]), bool(g["dis"]), "單筆買入範例", 104)
		row.add_child(coin_buy)

		var coin_sell := UICompactCoinButton.new()
		coin_sell.name = "CoinSell_%d" % idx
		coin_sell.setup(_assets, _tb, String(g["sell"]), false, "單筆賣出範例", 104)
		row.add_child(coin_sell)

		var coin_max := UICompactCoinButton.new()
		coin_max.name = "CoinMax_%d" % idx
		coin_max.setup(_assets, _tb, "最大", bool(g["dis"]), "依艙容與銀兩買滿", 68)
		row.add_child(coin_max)

		var seal := UISealBadge.new()
		seal.setup(_assets, _tb, String(g["seal"]), 44)
		row.add_child(seal)

	# 分隔線 + 主次按鈕四態矩陣
	var mid_div := UIInkDivider.new()
	mid_div.setup(_assets, 10, 4)
	left_col.add_child(mid_div)

	var btn_title := Label.new()
	btn_title.text = "鍛打青銅主鈕與胡桃木次鈕四態"
	btn_title.add_theme_font_override("font", _tb.bold_font())
	btn_title.add_theme_font_size_override("font_size", 17)
	btn_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	left_col.add_child(btn_title)

	var primary_row := HBoxContainer.new()
	primary_row.add_theme_constant_override("separation", 12)
	left_col.add_child(primary_row)
	for st_info in [
		{"lbl": "常態定造", "mod": UIMotion.MODULATE_NORMAL, "dis": false},
		{"lbl": "懸停亮澤", "mod": UIMotion.MODULATE_HOVER, "dis": false},
		{"lbl": "按沉回饋", "mod": UIMotion.MODULATE_PRESSED, "dis": false},
		{"lbl": "暫不可行", "mod": Color(0.82, 0.80, 0.76, 0.72), "dis": true},
	]:
		var b := Button.new()
		b.text = String(st_info["lbl"])
		b.custom_minimum_size = Vector2(148.0, 44.0)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tb.style_primary_button(b, [16, 16, 6, 6], "full")
		b.add_theme_font_size_override("font_size", 16)
		b.disabled = bool(st_info["dis"])
		b.modulate = st_info["mod"] as Color
		primary_row.add_child(b)

	var secondary_row := HBoxContainer.new()
	secondary_row.add_theme_constant_override("separation", 12)
	left_col.add_child(secondary_row)
	for st_info2 in [
		{"lbl": "烏木常態", "mod": UIMotion.MODULATE_NORMAL, "dis": false},
		{"lbl": "烏木懸停", "mod": UIMotion.MODULATE_HOVER, "dis": false},
		{"lbl": "烏木按沉", "mod": UIMotion.MODULATE_PRESSED, "dis": false},
		{"lbl": "烏木置灰", "mod": Color(0.82, 0.80, 0.76, 0.72), "dis": true},
	]:
		var b2 := Button.new()
		b2.text = String(st_info2["lbl"])
		b2.custom_minimum_size = Vector2(148.0, 44.0)
		b2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tb.style_secondary_button(b2, [16, 16, 6, 6], "full")
		b2.add_theme_font_size_override("font_size", 16)
		b2.disabled = bool(st_info2["dis"])
		b2.modulate = st_info2["mod"] as Color
		secondary_row.add_child(b2)

	# 器物工藝摘要條（平衡左下半留白節奏，維持約 48% 呼吸區）
	var spec_card := UIPaperGridFrame.new()
	spec_card.name = "CraftSpecSummaryCard"
	spec_card.setup(_assets, _tb, [
		{"text": "雙軌媒材與光影", "expand": true, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"text": "無損資產對帳", "expand": true, "align": HORIZONTAL_ALIGNMENT_LEFT},
		{"text": "字型基準", "expand": true, "align": HORIZONTAL_ALIGNMENT_LEFT},
	])
	left_col.add_child(spec_card)

	var spec_row := HBoxContainer.new()
	spec_row.add_theme_constant_override("separation", 18)
	spec_card.body_container().add_child(spec_row)
	for sp_item in [
		{"k": "左上四十五度受光", "v": "九宮格與三宮格防拉歪"},
		{"k": "單一資產總表", "v": "%d 項正式真圖齊備" % _assets.asset_count()},
		{"k": "實機載入字體", "v": _tb.font_display_name()},
	]:
		var cell := VBoxContainer.new()
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.add_theme_constant_override("separation", 4)
		spec_row.add_child(cell)
		var ck := Label.new()
		ck.text = String(sp_item["k"])
		ck.add_theme_font_override("font", _tb.bold_font())
		ck.add_theme_font_size_override("font_size", 15)
		ck.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
		cell.add_child(ck)
		var cv := Label.new()
		cv.text = String(sp_item["v"])
		cv.add_theme_font_size_override("font_size", 14)
		cv.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
		cell.add_child(cv)

	# 右欄（占寬約 39%）：全套貼皮原生控制項展示
	var right_col := VBoxContainer.new()
	right_col.name = "RightControlsCol"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.size_flags_stretch_ratio = 1.0
	right_col.add_theme_constant_override("separation", 14)
	columns.add_child(right_col)

	var ctrl_hdr := Label.new()
	ctrl_hdr.text = "全域原生控制項貼皮"
	ctrl_hdr.add_theme_font_override("font", _tb.bold_font())
	ctrl_hdr.add_theme_font_size_override("font_size", 17)
	ctrl_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	right_col.add_child(ctrl_hdr)

	var hdr_div := UIInkDivider.new()
	hdr_div.setup(_assets, 8, 2)
	right_col.add_child(hdr_div)

	# OptionButton（內凹胡桃木槽 + 青銅小箭頭）
	var opt := OptionButton.new()
	opt.name = "SkinnedOptionButton"
	opt.custom_minimum_size = Vector2(0.0, 40.0)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.clip_text = true
	opt.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	opt.add_item("泉州刺桐總埠 · 大明海關直屬市舶司" if is_stress else "香港自由港")
	opt.add_item("廣州黃埔港")
	opt.add_item("福州馬尾港")
	opt.selected = 0
	right_col.add_child(opt)

	# 展開下拉選單（PopupMenu 同款貼皮靜態預覽）
	var popup_preview := PanelContainer.new()
	popup_preview.name = "PopupMenuPreviewCard"
	popup_preview.add_theme_stylebox_override("panel", _tb.make_popup_panel_stylebox(10, 8))
	right_col.add_child(popup_preview)

	var pop_v := VBoxContainer.new()
	pop_v.add_theme_constant_override("separation", 6)
	popup_preview.add_child(pop_v)

	var pop_sel := PanelContainer.new()
	pop_sel.add_theme_stylebox_override("panel", _tb.make_popup_hover_stylebox())
	pop_v.add_child(pop_sel)
	var pop_sel_lbl := Label.new()
	pop_sel_lbl.text = "泉州刺桐總埠" if is_stress else "香港自由港"
	pop_sel_lbl.add_theme_font_override("font", _tb.bold_font())
	pop_sel_lbl.add_theme_font_size_override("font_size", 15)
	pop_sel_lbl.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	pop_sel.add_child(pop_sel_lbl)

	var pop_div := UIInkDivider.new()
	pop_div.setup(_assets, 8, 1)
	pop_v.add_child(pop_div)

	for port_name in ["廣州黃埔港", "福州馬尾港"]:
		var pl := Label.new()
		pl.text = port_name
		pl.add_theme_font_size_override("font_size", 15)
		pl.add_theme_color_override("font_color", Color("#2B2623"))
		pop_v.add_child(pl)

	# CheckBox 勾選／未勾選
	var cb_row := HBoxContainer.new()
	cb_row.add_theme_constant_override("separation", 20)
	right_col.add_child(cb_row)

	var cb_on := CheckBox.new()
	cb_on.text = "自動進塢修補"
	cb_on.button_pressed = true
	cb_row.add_child(cb_on)

	var cb_off := CheckBox.new()
	cb_off.text = "忽略急單"
	cb_off.button_pressed = false
	cb_row.add_child(cb_off)

	# LineEdit 宣紙輸入格
	var le := LineEdit.new()
	le.name = "SkinnedLineEdit"
	le.custom_minimum_size = Vector2(0.0, 38.0)
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	le.text = "廣東十三行萬利通遠洋聯合商隊第一旗艦船隊" if is_stress else "萬利通號"
	le.placeholder_text = "輸入商號稱謂"
	right_col.add_child(le)

	# ScrollContainer 展示纖細青銅烏木 VScrollBar（精準高度避免末列切字）
	var scroll_title := Label.new()
	scroll_title.text = "名冊長清單捲軸範例"
	scroll_title.add_theme_font_override("font", _tb.bold_font())
	scroll_title.add_theme_font_size_override("font_size", 15)
	scroll_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	right_col.add_child(scroll_title)

	var scroll_wrap := PanelContainer.new()
	scroll_wrap.custom_minimum_size = Vector2(0.0, 168.0)
	scroll_wrap.add_theme_stylebox_override("panel", _tb.make_line_edit_stylebox())
	right_col.add_child(scroll_wrap)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0.0, 156.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_ALWAYS
	scroll_wrap.add_child(scroll)

	var sc_v := VBoxContainer.new()
	sc_v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc_v.add_theme_constant_override("separation", 6)
	scroll.add_child(sc_v)

	var sample_entries: Array[String] = [
		"寧波雙嶼港 — 絲茶匯聚之地",
		"泉州刺桐港 — 瓷器出海大埠",
		"月港海澄縣 — 南洋商船集結",
		"馬尼拉呂宋 — 銀兩貿易重鎮",
		"會安廣南港 — 香料轉運樞紐",
		"長崎平戶港 — 銅銀往來良港",
		"那霸琉球港 — 東海航道驛站",
		"大城暹羅港 — 蘇木稻米之府",
	]
	for s_line in sample_entries:
		var sl := Label.new()
		sl.text = s_line
		sl.custom_minimum_size = Vector2(0.0, 26.0)
		sl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		sl.clip_text = true
		sl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		sl.add_theme_font_size_override("font_size", 14)
		sl.add_theme_color_override("font_color", Color("#2B2623"))
		sc_v.add_child(sl)

	# TooltipPanel 古宣紙小箋預覽
	var tip_card := PanelContainer.new()
	tip_card.name = "TooltipPreviewCard"
	tip_card.add_theme_stylebox_override("panel", _tb.make_tooltip_panel_stylebox())
	right_col.add_child(tip_card)

	var tip_lbl := Label.new()
	tip_lbl.text = "宣紙箋註：懸停於銅牌與印章時，皆以此紙箋呈現細則。"
	tip_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tip_lbl.add_theme_font_size_override("font_size", 14)
	tip_lbl.add_theme_color_override("font_color", Color("#2B2623"))
	tip_card.add_child(tip_lbl)

	# 3. 右側窄邊竹紙立櫃專框（UI_Panel_Sidebar_Fleet，safe_inset=30，內距 34）
	var sidebar := PanelContainer.new()
	sidebar.name = "WidgetGallerySidebarFrame"
	sidebar.position = Vector2(SIDEBAR_X, SIDEBAR_Y)
	sidebar.size = Vector2(SIDEBAR_W, SIDEBAR_H)
	sidebar.custom_minimum_size = Vector2(SIDEBAR_W, SIDEBAR_H)
	sidebar.add_theme_stylebox_override("panel", _assets.build_configured_stylebox("UI_Panel_Sidebar_Fleet", [34, 34, 34, 34]))
	add_child(sidebar)

	var sb_v := VBoxContainer.new()
	sb_v.name = "SidebarShowcaseVBox"
	sb_v.add_theme_constant_override("separation", 16)
	sidebar.add_child(sb_v)

	var sb_title := Label.new()
	sb_title.text = "竹紙船隊立櫃"
	sb_title.add_theme_font_override("font", _tb.bold_font())
	sb_title.add_theme_font_size_override("font_size", 20)
	sb_title.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sb_v.add_child(sb_title)

	var sb_sub := Label.new()
	sb_sub.text = "與主宣紙彈窗拉開冷暖深淺層次"
	sb_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sb_sub.add_theme_font_size_override("font_size", 14)
	sb_sub.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	sb_v.add_child(sb_sub)

	var sb_tabs := UITabBar.new()
	sb_tabs.setup(_assets, _tb, [
		{"id": "list", "label": "總覽"},
		{"id": "detail", "label": "艦況"},
	], 1, true)
	sb_v.add_child(sb_tabs)

	var sb_div1 := UIInkDivider.new()
	sb_div1.setup(_assets, 10, 4)
	sb_v.add_child(sb_div1)

	# 10 顆算珠四態色階示範
	var gauge_hdr := Label.new()
	gauge_hdr.text = "五態算盤圓珠量表"
	gauge_hdr.add_theme_font_override("font", _tb.bold_font())
	gauge_hdr.add_theme_font_size_override("font_size", 16)
	gauge_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sb_v.add_child(gauge_hdr)

	for g_spec in [
		{"name": "青花充盈（船體）", "pct": 94, "val": "94%"},
		{"name": "松石穩健（士氣）", "pct": 76, "val": "76%"},
		{"name": "琥珀警戒（艙載）", "pct": 48, "val": "48%"},
		{"name": "硃砂危急（淡水）", "pct": 20, "val": "20%"},
	]:
		var g_wrap := VBoxContainer.new()
		g_wrap.add_theme_constant_override("separation", 6)
		sb_v.add_child(g_wrap)

		var gl := Label.new()
		gl.text = String(g_spec["name"])
		gl.add_theme_font_size_override("font_size", 14)
		gl.add_theme_color_override("font_color", Color("#2B2623"))
		g_wrap.add_child(gl)

		var gg := UIBeadGauge.new()
		gg.setup(_assets, _tb, int(g_spec["pct"]), 8, 20, String(g_spec["val"]))
		g_wrap.add_child(gg)

	var sb_div2 := UIInkDivider.new()
	sb_div2.setup(_assets, 10, 4)
	sb_v.add_child(sb_div2)

	var seal_hdr := Label.new()
	seal_hdr.text = "動態朱印徽章"
	seal_hdr.add_theme_font_override("font", _tb.bold_font())
	seal_hdr.add_theme_font_size_override("font_size", 16)
	seal_hdr.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sb_v.add_child(seal_hdr)

	var seal_row := HBoxContainer.new()
	seal_row.add_theme_constant_override("separation", 16)
	sb_v.add_child(seal_row)
	for stxt in ["旗艦", "急單", "官督商辦", "外埠專造"]:
		var sb_badge := UISealBadge.new()
		sb_badge.setup(_assets, _tb, stxt, 46)
		seal_row.add_child(sb_badge)

	var sb_div3 := UIInkDivider.new()
	sb_div3.setup(_assets, 10, 4)
	sb_v.add_child(sb_div3)

	var ship_card := UIPaperGridFrame.new()
	ship_card.setup(_assets, _tb)
	sb_v.add_child(ship_card)

	var sc_body: VBoxContainer = ship_card.body_container()
	var ship_img := TextureRect.new()
	ship_img.texture = _assets.get_scaled_icon_texture("Ship_Fuchuan_Map", 120)
	ship_img.custom_minimum_size = Vector2(120.0, 110.0)
	ship_img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	ship_img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	ship_img.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	ship_img.add_to_group("ui_decorative")
	sc_body.add_child(ship_img)

	var ship_lbl := Label.new()
	ship_lbl.text = "福船 · 廣東水師護航旗艦" if is_stress else "福船 · 遠洋旗艦"
	ship_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ship_lbl.clip_text = true
	ship_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	ship_lbl.add_theme_font_override("font", _tb.bold_font())
	ship_lbl.add_theme_font_size_override("font_size", 15)
	ship_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	sc_body.add_child(ship_lbl)

	var action_row := HBoxContainer.new()
	action_row.add_theme_constant_override("separation", 10)
	sb_v.add_child(action_row)

	var act_a := UICompactCoinButton.new()
	act_a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	act_a.setup(_assets, _tb, "整修艦體", false)
	action_row.add_child(act_a)

	var act_b := UICompactCoinButton.new()
	act_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	act_b.setup(_assets, _tb, "出航巡弋", false)
	action_row.add_child(act_b)

	var font_note := Label.new()
	font_note.text = "字體：%s" % _tb.font_display_name()
	font_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	font_note.add_theme_font_size_override("font_size", 14)
	font_note.add_theme_color_override("font_color", _assets.color_of("secondary_ink"))
	sb_v.add_child(font_note)

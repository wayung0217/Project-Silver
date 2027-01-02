extends Control
## M6 世界大海圖與輕量等角城內景雙畫面主控（1920×1080 無底欄設計）：
## 1. HUD-1 頂部全寬狀態列（嘉靖紀年節氣、庫銀、聲望、帳房(F)、城內出海圖、流速、系統）；
## 2. HUD-2 右側常駐船隊專欄（x=1560, w=360，大海圖與城內景共用）＋ 左中互斥彈窗舞台；
## 3. 世界大海圖（Camera2D 漫遊、F12 校準、港口浮窗與《大航海家》式左右鍵互動）；
## 4. 輕量 2:1 等角城內景（9 座建築分流至市場／城情／住宅／工坊及 5 座未開放印匾）。

const World = preload("res://core/world/world.gd")
const SeaChart = preload("res://core/world/sea_chart.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const GameSession = preload("res://ui/services/game_session.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPaperGridFrame = preload("res://ui/components/ui_paper_grid_frame.gd")
const UIPlaqueHeader = preload("res://ui/components/ui_plaque_header.gd")
const UIInkDivider = preload("res://ui/components/ui_ink_divider.gd")
const TopHudBar = preload("res://ui/world_map/top_hud_bar.gd")
const SeaMapCanvas = preload("res://ui/world_map/sea_map_canvas.gd")
const PortInfoPopup = preload("res://ui/world_map/port_info_popup.gd")
const FleetSidebar = preload("res://ui/world_map/fleet_sidebar.gd")
const CityInteriorView = preload("res://ui/world_map/city_interior_view.gd")
const MarketTradeModal = preload("res://ui/world_map/market_trade_modal.gd")
const AccountingModal = preload("res://ui/world_map/accounting_modal.gd")
const Accounting = preload("res://core/economy/accounting.gd")
const CityInfoModal = preload("res://ui/world_map/city_info_modal.gd")
const PlayerHousingModal = preload("res://ui/world_map/player_housing_modal.gd")
const PlayerWorkshopModal = preload("res://ui/world_map/player_workshop_modal.gd")
const ShipyardModal = preload("res://ui/world_map/shipyard_modal.gd")
const WarehouseModal = preload("res://ui/world_map/warehouse_modal.gd")
const AutoRouteModal = preload("res://ui/world_map/auto_route_modal.gd")
const YamenTreasuryModal = preload("res://ui/world_map/yamen_treasury_modal.gd")
const BrokerGuildModal = preload("res://ui/world_map/broker_guild_modal.gd")
const TradeCirclePermitModal = preload("res://ui/world_map/trade_circle_permit_modal.gd")
const PlaceholderModal = preload("res://ui/world_map/placeholder_modal.gd")
const NavalCombatModal = preload("res://ui/world_map/naval_combat_modal.gd")
const TavernModal = preload("res://ui/world_map/tavern_modal.gd")
const BattleReportModal = preload("res://ui/world_map/battle_report_modal.gd")
const DepartureConfirmPopup = preload("res://ui/world_map/departure_confirm_popup.gd")
const NotificationFeed = preload("res://ui/world_map/notification_feed.gd")
const CombatStatusTag = preload("res://ui/world_map/combat_status_tag.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const SaveLoadModal = preload("res://ui/common/save_load_modal.gd")
const DevConsolePanel = preload("res://ui/world_map/dev_console_panel.gd")

const MAIN_MENU_SCENE_PATH: String = "res://ui/main_menu/main_menu.tscn"
const VIEW_SEAMAP: String = "seamap"
const VIEW_CITY: String = "city"
const MODAL_ACCOUNTING: String = "accounting"
const MODAL_MARKET_TRADE: String = "market_trade"
const MODAL_DANGER_WARNING: String = "danger_warning"
const MODAL_DISPATCH_AUTOROUTE: String = "dispatch_autoroute"
const MODAL_CITY_INFO: String = "city_info"
const MODAL_CITY_HOUSING: String = "city_housing"
const MODAL_CITY_WORKSHOP: String = "city_workshop"
const MODAL_CITY_WAREHOUSE: String = "city_warehouse"
const MODAL_SHIPYARD: String = "shipyard_fleet"
const MODAL_CITY_YAMEN: String = "city_yamen_treasury"
const MODAL_CITY_GUILD: String = "city_broker_guild"
const MODAL_TRADE_CIRCLE_PERMIT: String = "trade_circle_permit"
const MODAL_NAVAL_COMBAT: String = "naval_combat"
const MODAL_CITY_TAVERN: String = "city_tavern"
const MODAL_BATTLE_REPORT: String = "battle_report"
## 訊息匣橫幅離右側船隊欄之水平間距、離頂欄之垂直間距（px，版面常數）。
const NOTICE_FEED_MARGIN_PX: float = 16.0
const NOTICE_FEED_TOP_GAP_PX: float = 14.0
## 交戰小浮牌離左緣／頂欄之間距（px，版面常數）。
const COMBAT_TAG_LEFT_PX: float = 16.0

const DRAG_CLICK_THRESHOLD_PX: float = 6.0
const RIGHT_CLICK_DRAG_THRESHOLD_PX: float = 18.0
const ZOOM_STEP_FACTOR: float = 1.12
const MSEC_PER_SEC: float = 1000.0
const TOAST_DURATION_SEC: float = 2.8
const OPENING_TOAST_DURATION_SEC: float = 8.0

var _assets: AssetProvider = null
var _tb: ThemeBuilder = null
var _session: GameSession = null

var _map_canvas: SeaMapCanvas = null
var _camera: Camera2D = null
var _hud_layer: CanvasLayer = null
var _top_bar: TopHudBar = null
var _cal_bar: PanelContainer = null
var _city_view_slot: Control = null
var _city_sidebar_backdrop: Control = null
var _city_interior: CityInteriorView = null
var _toast_tween: Tween = null
var _port_info_popup: PortInfoPopup = null
var _modal_stage: Control = null
var _fleet_sidebar: FleetSidebar = null
var _market_modal: MarketTradeModal = null
var _accounting_modal: AccountingModal = null
var _city_info_modal: CityInfoModal = null
var _player_housing_modal: PlayerHousingModal = null
var _player_workshop_modal: PlayerWorkshopModal = null
var _warehouse_modal: WarehouseModal = null
var _shipyard_modal: ShipyardModal = null
var _auto_route_modal: AutoRouteModal = null
var _yamen_modal: YamenTreasuryModal = null
var _broker_guild_modal: BrokerGuildModal = null
var _trade_circle_permit_modal: TradeCirclePermitModal = null
var _naval_combat_modal: NavalCombatModal = null
var _tavern_modal: TavernModal = null
var _battle_report_modal: BattleReportModal = null
var _notice_feed: NotificationFeed = null
var _combat_tag: CombatStatusTag = null
var _placeholder_modal: PlaceholderModal = null
var _system_menu_modal: SystemMenuModal = null
var _save_load_modal: SaveLoadModal = null
var _dev_console_panel: DevConsolePanel = null
var _departure_confirm_popup: DepartureConfirmPopup = null
var _pending_departure: Dictionary = {}
var _suppress_dev_panel_refresh: bool = false
var _danger_plaque: Control = null
var _danger_backdrop: ColorRect = null
var _danger_frame: PanelContainer = null
var _danger_body_lbl: Label = null
var _toast_panel: PanelContainer = null
var _toast_lbl: Label = null
var _toast_timer: float = 0.0
var _last_toast_message: String = ""
var _last_accounting_refresh_day: int = -1
var _saved_speed_before_sys_menu: int = -1
var _saved_speed_before_combat: int = -1
var _alert_strip: HBoxContainer = null
var _btn_ready_ships_badge: Button = null
var _btn_financial_crisis_badge: Button = null
var _crisis_overlay: Control = null
var _crisis_dim: ColorRect = null
var _crisis_card: PanelContainer = null
var _crisis_body_lbl: Label = null
var _crisis_relief_lbl: Label = null
var _crisis_msg_lbl: Label = null
var _btn_crisis_cash_relief: Button = null
var _btn_crisis_permit_relief: Button = null
var _last_autosave_day: int = 0
var _last_auto_route_preview_sig: String = ""
var _known_player_battle_ids: Dictionary = {}
var _known_ready_ship_orders: Dictionary = {}
const FoundingBookletPanel = preload("res://ui/world_map/founding_booklet_panel.gd")
var _guide_bar: FoundingBookletPanel = null
var _guide_step_lbls: Array = []
var _guide_close_btn: Button = null
var _guide_active: bool = false
var _guide_dismissed: bool = false
var _guide_home_start_pts: int = 0
var _guide_step_done: Array[bool] = [false, false, false, false]
var _guide_departed_once: bool = false
var _guide_built_once: bool = false

var _view_mode: String = VIEW_SEAMAP
var _current_city_id: String = ""
var _active_modal_id: String = ""
var _market_context: Dictionary = {}

var _map_w: float = 3200.0
var _map_h: float = 2400.0
var _min_zoom: float = 0.45
var _max_zoom: float = 1.80
var _pan_speed: float = 950.0

var _calibration_mode: bool = false
var _dragging_node_id: String = ""
var _pointer_down: bool = false
var _pointer_button: int = 0
var _pointer_down_screen: Vector2 = Vector2.ZERO
var _pointer_last_screen: Vector2 = Vector2.ZERO
var _pointer_dragged: bool = false
var _rc_down: bool = false
var _rc_down_screen: Vector2 = Vector2.ZERO
var _pending_reroute_waypoints: Array = []
var _last_player_fleet_statuses: Dictionary = {}
var _last_player_fleet_queued_dests: Dictionary = {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS

	_assets = UiRegistry.get_assets()
	_tb = UiRegistry.get_theme_builder()
	theme = _tb.theme()

	var existing: RefCounted = UiRegistry.get_session()
	if existing is GameSession and (existing as GameSession).is_ready():
		_session = existing as GameSession
	else:
		_session = GameSession.new()
		var s_res: Dictionary = _session.start_new_game()
		if bool(s_res.get("ok", false)):
			UiRegistry.set_session(_session)

	var lay: Dictionary = _session.layout()
	_map_w = float(int(lay.get("map_width", 3200)))
	_map_h = float(int(lay.get("map_height", 2400)))
	_min_zoom = float(int(lay.get("camera_min_zoom_percent", 45))) / 100.0
	_max_zoom = float(int(lay.get("camera_max_zoom_percent", 180))) / 100.0
	_pan_speed = float(int(lay.get("camera_pan_speed_px", 950)))

	_build_scene_nodes()
	_apply_loaded_view_state()
	_sync_known_player_battles()
	_sync_known_ready_ship_orders()
	_last_autosave_day = maxi(0, _current_world_day())
	var is_brand_new_game: bool = (
		_session != null
		and _session.is_ready()
		and _session.world() != null
		and _session.world().current_tick() == 0
		and (_session.view_state_hints().get("camera", {}) as Dictionary).is_empty()
	)
	if is_brand_new_game:
		_session.set_sim_speed(0)
	_top_bar.set_view_mode(_view_mode)
	_top_bar.refresh(_session)
	if _fleet_sidebar != null:
		_fleet_sidebar.refresh()
	if is_brand_new_game:
		show_toast("已於開局首日暫停整備：可先進港市採買特產、右鍵點擊外港（或點港口卡「派船前往」）啟航，按空白鍵開始推進時間", OPENING_TOAST_DURATION_SEC)
		_activate_first_voyage_guide()
	AudioSvc.enter_world_playlist_static()


func _build_scene_nodes() -> void:
	_map_canvas = SeaMapCanvas.new()
	_map_canvas.name = "SeaMapCanvas"
	add_child(_map_canvas)
	_map_canvas.setup(_assets, _tb, _session)

	_camera = Camera2D.new()
	_camera.name = "MapCamera"
	_camera.enabled = true
	_camera.limit_left = 0
	_camera.limit_top = 0
	_camera.limit_right = int(_map_w) + int(round(float(_assets.fleet_sidebar_width()) / clampf(float(int(_session.layout().get("camera_min_zoom_percent", 45))) / 100.0, 0.25, 1.0)))
	_camera.limit_bottom = int(_map_h)
	var def_zoom: float = float(int(_session.layout().get("camera_default_zoom_percent", 90))) / 100.0
	def_zoom = clampf(def_zoom, _min_zoom, _max_zoom)
	_camera.zoom = Vector2(def_zoom, def_zoom)
	add_child(_camera)

	_hud_layer = CanvasLayer.new()
	_hud_layer.name = "HudLayer"
	_hud_layer.layer = 10
	add_child(_hud_layer)

	var hud_root := Control.new()
	hud_root.name = "HudRoot"
	hud_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.theme = _tb.theme()
	_hud_layer.add_child(hud_root)

	var top_h: float = float(_assets.hud_topbar_height())
	var sb_w: float = float(_assets.fleet_sidebar_width())

	_build_city_view_slot(hud_root, top_h, sb_w)
	_build_calibration_bar(hud_root, top_h, sb_w)

	_port_info_popup = PortInfoPopup.new()
	_port_info_popup.name = "PortInfoPopup"
	hud_root.add_child(_port_info_popup)
	_port_info_popup.setup(_session, _assets, _tb)
	_port_info_popup.enter_city_requested.connect(enter_city_view)
	_port_info_popup.depart_requested.connect(_on_popup_depart_requested)
	_port_info_popup.market_requested.connect(_on_popup_market_requested)
	_port_info_popup.fleet_selected_requested.connect(_on_popup_fleet_selected)
	_port_info_popup.popup_closed.connect(_on_port_info_popup_closed)

	_modal_stage = Control.new()
	_modal_stage.name = "LeftCenterModalStage"
	_modal_stage.anchor_left = 0.0
	_modal_stage.anchor_right = 1.0
	_modal_stage.anchor_top = 0.0
	_modal_stage.anchor_bottom = 1.0
	_modal_stage.offset_left = 0.0
	_modal_stage.offset_right = -sb_w
	_modal_stage.offset_top = top_h
	_modal_stage.offset_bottom = 0.0
	_modal_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(_modal_stage)

	_accounting_modal = AccountingModal.new()
	_accounting_modal.name = "AccountingModal"
	_modal_stage.add_child(_accounting_modal)
	_accounting_modal.setup(_session, _assets, _tb)
	_accounting_modal.modal_closed.connect(_on_accounting_modal_closed)
	_accounting_modal.port_focus_requested.connect(_on_accounting_port_focus_requested)

	_market_modal = MarketTradeModal.new()
	_market_modal.name = "MarketTradeModal"
	_modal_stage.add_child(_market_modal)
	_market_modal.setup(_session, _assets, _tb)
	_market_modal.modal_closed.connect(_on_market_modal_closed)
	_market_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_market_modal.open_warehouse_requested.connect(_on_modal_open_warehouse_requested)
	_market_modal.open_broker_guild_requested.connect(_on_market_broker_guild_requested)

	_city_info_modal = CityInfoModal.new()
	_city_info_modal.name = "CityInfoModal"
	_modal_stage.add_child(_city_info_modal)
	_city_info_modal.setup(_session, _assets, _tb)
	_city_info_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_INFO))

	_player_housing_modal = PlayerHousingModal.new()
	_player_housing_modal.name = "PlayerHousingModal"
	_modal_stage.add_child(_player_housing_modal)
	_player_housing_modal.setup(_session, _assets, _tb)
	_player_housing_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_HOUSING))
	_player_housing_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_player_housing_modal.open_warehouse_requested.connect(_on_modal_open_warehouse_requested)
	_player_housing_modal.city_build_requested.connect(_on_modal_city_build_requested)

	_player_workshop_modal = PlayerWorkshopModal.new()
	_player_workshop_modal.name = "PlayerWorkshopModal"
	_modal_stage.add_child(_player_workshop_modal)
	_player_workshop_modal.setup(_session, _assets, _tb)
	_player_workshop_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_WORKSHOP))
	_player_workshop_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_player_workshop_modal.open_warehouse_requested.connect(_on_modal_open_warehouse_requested)
	_player_workshop_modal.city_build_requested.connect(_on_modal_city_build_requested)

	_warehouse_modal = WarehouseModal.new()
	_warehouse_modal.name = "WarehouseModal"
	_modal_stage.add_child(_warehouse_modal)
	_warehouse_modal.setup(_session, _assets, _tb)
	_warehouse_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_WAREHOUSE))
	_warehouse_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_warehouse_modal.navigate_modal_requested.connect(_on_warehouse_navigate_requested)
	_warehouse_modal.fleet_selection_sync_requested.connect(_on_shipyard_fleet_sync)
	_warehouse_modal.dispatch_fleet_to_port_requested.connect(_on_warehouse_dispatch_fleet_requested)

	_shipyard_modal = ShipyardModal.new()
	_shipyard_modal.name = "ShipyardModal"
	_modal_stage.add_child(_shipyard_modal)
	_shipyard_modal.setup(_session, _assets, _tb)
	_shipyard_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_SHIPYARD))
	_shipyard_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_shipyard_modal.fleet_selection_sync_requested.connect(_on_shipyard_fleet_sync)

	_auto_route_modal = AutoRouteModal.new()
	_auto_route_modal.name = "AutoRouteModal"
	_modal_stage.add_child(_auto_route_modal)
	_auto_route_modal.setup(_session, _assets, _tb)
	_auto_route_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_DISPATCH_AUTOROUTE))
	_auto_route_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_auto_route_modal.fleet_selection_sync_requested.connect(_on_shipyard_fleet_sync)
	_auto_route_modal.unload_non_route_cargo_requested.connect(_on_auto_route_unload_non_route_cargo)
	_auto_route_modal.sell_non_route_cargo_requested.connect(_on_auto_route_sell_non_route_cargo)

	_yamen_modal = YamenTreasuryModal.new()
	_yamen_modal.name = "YamenTreasuryModal"
	_modal_stage.add_child(_yamen_modal)
	_yamen_modal.setup(_session, _assets, _tb)
	_yamen_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_YAMEN))
	_yamen_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_yamen_modal.open_warehouse_requested.connect(_on_modal_open_warehouse_requested)

	_broker_guild_modal = BrokerGuildModal.new()
	_broker_guild_modal.name = "BrokerGuildModal"
	_modal_stage.add_child(_broker_guild_modal)
	_broker_guild_modal.setup(_session, _assets, _tb)
	_broker_guild_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_GUILD))
	_broker_guild_modal.open_autoroute_requested.connect(_on_guild_open_autoroute_requested)
	_broker_guild_modal.focus_port_requested.connect(_on_guild_focus_port_requested)

	_trade_circle_permit_modal = TradeCirclePermitModal.new()
	_trade_circle_permit_modal.name = "TradeCirclePermitModal"
	_modal_stage.add_child(_trade_circle_permit_modal)
	_trade_circle_permit_modal.setup(_session, _assets, _tb)
	_trade_circle_permit_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_TRADE_CIRCLE_PERMIT))
	_trade_circle_permit_modal.focus_port_requested.connect(_on_guild_focus_port_requested)

	_naval_combat_modal = NavalCombatModal.new()
	_naval_combat_modal.name = "NavalCombatModal"
	_modal_stage.add_child(_naval_combat_modal)
	_naval_combat_modal.setup(_session, _assets, _tb)
	_naval_combat_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_NAVAL_COMBAT))
	_naval_combat_modal.world_state_mutated.connect(_on_drawer_world_mutated)
	_naval_combat_modal.battle_report_requested.connect(_on_naval_battle_report_requested)

	_tavern_modal = TavernModal.new()
	_tavern_modal.name = "TavernModal"
	_modal_stage.add_child(_tavern_modal)
	_tavern_modal.setup(_session, _assets, _tb)
	_tavern_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_CITY_TAVERN))
	_tavern_modal.world_state_mutated.connect(_on_drawer_world_mutated)

	_battle_report_modal = BattleReportModal.new()
	_battle_report_modal.name = "BattleReportModal"
	_modal_stage.add_child(_battle_report_modal)
	_battle_report_modal.setup(_session, _assets, _tb)
	_battle_report_modal.modal_closed.connect(func() -> void: _on_submodal_closed(MODAL_BATTLE_REPORT))

	_placeholder_modal = PlaceholderModal.new()
	_placeholder_modal.name = "PlaceholderModal"
	_modal_stage.add_child(_placeholder_modal)
	_placeholder_modal.setup(_assets, _tb)
	_placeholder_modal.modal_closed.connect(_on_placeholder_modal_closed)

	_build_danger_warning_plaque(_modal_stage)

	var sb_bg := TextureRect.new()
	sb_bg.name = "CitySidebarBackdrop"
	sb_bg.visible = false
	sb_bg.anchor_left = 1.0
	sb_bg.anchor_right = 1.0
	sb_bg.anchor_top = 0.0
	sb_bg.anchor_bottom = 1.0
	sb_bg.offset_left = -sb_w
	sb_bg.offset_right = 0.0
	sb_bg.offset_top = top_h
	sb_bg.offset_bottom = 0.0
	sb_bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sb_bg.stretch_mode = TextureRect.STRETCH_TILE
	sb_bg.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	sb_bg.texture = _assets.get_texture("City_BaseMap_02_Fujian_MountainBay_Land")
	sb_bg.modulate = Color(0.84, 0.81, 0.75, 1.0)
	sb_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sb_bg.add_to_group("ui_decorative")
	hud_root.add_child(sb_bg)
	_city_sidebar_backdrop = sb_bg

	_fleet_sidebar = FleetSidebar.new()
	_fleet_sidebar.name = "FleetSidebar"
	hud_root.add_child(_fleet_sidebar)
	_fleet_sidebar.setup(_session, _assets, _tb)
	_fleet_sidebar.selected_fleet_changed.connect(_on_fleet_sidebar_selected)
	_fleet_sidebar.open_modal_requested.connect(_on_sidebar_modal_requested)
	_fleet_sidebar.open_shipyard_requested.connect(_on_sidebar_shipyard_requested)
	_fleet_sidebar.open_naval_combat_requested.connect(_on_sidebar_naval_combat_requested)
	if _fleet_sidebar.has_signal("open_auto_route_requested"):
		_fleet_sidebar.connect("open_auto_route_requested", _on_fleet_sidebar_auto_route_requested)
	_fleet_sidebar.good_focused.connect(_on_sidebar_good_focused)
	_fleet_sidebar.world_state_mutated.connect(_on_drawer_world_mutated)
	_tb.attach_drop_shadow(_fleet_sidebar, Vector2(-6.0, 0.0), 14, Color(0.071, 0.055, 0.043, 0.48), 2)

	_top_bar = TopHudBar.new()
	_top_bar.name = "TopHudBar"
	hud_root.add_child(_top_bar)
	_top_bar.setup(_assets, _tb)
	_top_bar.speed_selected.connect(_on_speed_selected)
	_top_bar.accounting_requested.connect(_on_accounting_requested)
	_top_bar.reputation_requested.connect(_on_reputation_requested)
	_top_bar.exit_to_seamap_requested.connect(return_to_seamap)
	_top_bar.system_menu_requested.connect(open_system_menu)
	_tb.attach_drop_shadow(_top_bar, Vector2(0.0, 5.0), 12, Color(0.071, 0.055, 0.043, 0.52), 0)

	_system_menu_modal = SystemMenuModal.new()
	_system_menu_modal.name = "SystemMenuModal"
	hud_root.add_child(_system_menu_modal)
	_system_menu_modal.setup(_assets, _tb)
	_system_menu_modal.resume_requested.connect(func() -> void: close_system_menu(true))
	_system_menu_modal.save_requested.connect(func() -> void: open_save_load_modal(SaveLoadModal.MODE_SAVE))
	_system_menu_modal.load_requested.connect(func() -> void: open_save_load_modal(SaveLoadModal.MODE_LOAD))
	_system_menu_modal.return_to_menu_confirmed.connect(_on_return_to_menu)
	_system_menu_modal.quit_game_confirmed.connect(_on_quit_game)

	_save_load_modal = SaveLoadModal.new()
	_save_load_modal.name = "InGameSaveLoadModal"
	hud_root.add_child(_save_load_modal)
	_save_load_modal.setup(_assets, _tb, UiRegistry.get_save_manager())
	_save_load_modal.modal_closed.connect(_on_save_load_modal_closed)
	_save_load_modal.save_completed.connect(_on_in_game_save_completed)
	_save_load_modal.load_completed.connect(_on_in_game_load_completed)

	_dev_console_panel = DevConsolePanel.new()
	_dev_console_panel.name = "DevConsolePanel"
	hud_root.add_child(_dev_console_panel)
	_dev_console_panel.setup(_session, _assets, _tb)
	_dev_console_panel.world_state_mutated.connect(_on_drawer_world_mutated)
	_dev_console_panel.advance_days_requested.connect(_on_dev_advance_days_requested)
	_dev_console_panel.naval_battle_triggered.connect(open_naval_combat_modal)
	_dev_console_panel.fleet_hint_provider = func() -> String: return _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""

	_departure_confirm_popup = DepartureConfirmPopup.new()
	_departure_confirm_popup.name = "DepartureConfirmPopup"
	hud_root.add_child(_departure_confirm_popup)
	_departure_confirm_popup.setup(_assets, _tb)
	_departure_confirm_popup.confirm_requested.connect(func() -> void: confirm_pending_departure())
	_departure_confirm_popup.cancel_requested.connect(func() -> void: _pending_departure.clear())

	_build_urgent_hover_card(hud_root)
	_build_toast_banner(hud_root, top_h, sb_w)
	_build_stage2_hud(hud_root, top_h, sb_w)
	_build_first_voyage_guide(hud_root, top_h)
	_build_persistent_alert_strip(hud_root, top_h)


func _build_stage2_hud(hud_root: Control, top_h: float, _sb_w: float) -> void:
	var st_cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
	var st_mx: float = float(int(st_cfg.get("steward_bubble_margin_x", 18)))
	var st_mb: float = float(int(st_cfg.get("steward_bubble_margin_bottom", 18)))
	var st_bsz: float = float(int(st_cfg.get("steward_bubble_size", 62)))
	var st_gap: float = float(int(st_cfg.get("steward_drawer_gap", 12)))
	var st_tw: float = float(int(st_cfg.get("steward_toast_width", NotificationFeed.BANNER_W_PX)))
	var st_dw: float = float(int(st_cfg.get("steward_drawer_width", NotificationFeed.DEFAULT_DRAWER_W_PX)))
	var st_dh: float = float(int(st_cfg.get("steward_drawer_height", NotificationFeed.DEFAULT_DRAWER_H_PX)))
	var feed_w: float = maxf(st_dw, st_bsz + st_gap + st_tw)
	var feed_h: float = st_bsz + st_gap + st_dh

	_notice_feed = NotificationFeed.new()
	_notice_feed.name = "NotificationFeed"
	_notice_feed.anchor_left = 0.0
	_notice_feed.anchor_right = 0.0
	_notice_feed.anchor_top = 1.0
	_notice_feed.anchor_bottom = 1.0
	_notice_feed.offset_left = st_mx
	_notice_feed.offset_right = st_mx + feed_w
	_notice_feed.offset_top = -(st_mb + feed_h)
	_notice_feed.offset_bottom = -st_mb
	hud_root.add_child(_notice_feed)
	## 訊息匣置於中央彈窗層之下，避免開窗時氣泡與總匣蓋住彈窗標題與關閉扣。
	hud_root.move_child(_notice_feed, _modal_stage.get_index())
	_notice_feed.setup(_session, _assets, _tb)
	_notice_feed.notice_activated.connect(_on_notice_activated)

	## 保留既有節點以維持外部／測試引用相容，實際交戰籤改由左下掌櫃泡泡統一承載。
	_combat_tag = CombatStatusTag.new()
	_combat_tag.name = "CombatStatusTag"
	_combat_tag.anchor_left = 0.0
	_combat_tag.anchor_right = 0.0
	_combat_tag.anchor_top = 0.0
	_combat_tag.anchor_bottom = 0.0
	_combat_tag.offset_left = COMBAT_TAG_LEFT_PX
	_combat_tag.offset_top = top_h + NOTICE_FEED_TOP_GAP_PX
	hud_root.add_child(_combat_tag)
	_combat_tag.setup(_session, _assets, _tb)
	_combat_tag.visible = false
	_combat_tag.expand_requested.connect(func(bid: String) -> void: open_naval_combat_modal(bid))


func _sync_steward_combat_tag() -> void:
	if _combat_tag != null:
		_combat_tag.visible = false
	if _notice_feed == null or _session == null or not _session.is_ready():
		return
	var modal_open: bool = (_naval_combat_modal != null and _naval_combat_modal.visible) or (not _active_modal_id.is_empty())
	if _active_modal_id == MODAL_BATTLE_REPORT:
		_notice_feed.visible = false
	elif _view_mode == VIEW_SEAMAP or _view_mode == VIEW_CITY:
		_notice_feed.visible = true
	if _guide_bar != null and _guide_active:
		_guide_bar.visible = (_view_mode == VIEW_SEAMAP) and (not modal_open)
	var ids: Array = _session.player_active_battle_ids()
	if ids.is_empty() or modal_open:
		_notice_feed.set_active_combat_tag(false, "")
		return
	var bid: String = _session.combat_focus_battle_id()
	var v: Dictionary = _session.naval_combat_view(bid)
	if not bool(v.get("ok", false)):
		_notice_feed.set_active_combat_tag(false, "")
		return
	var near: int = int(v.get("nearest_distance", -1))
	var txt: String = "交戰中　我方（%d）海寇（%d）距離 %s — 點此指揮" % [
		(v["player_ships"] as Array).size(),
		(v["enemy_ships"] as Array).size(),
		(str(near) if near >= 0 else "—"),
	]
	if ids.size() > 1:
		txt += "　另有（%d）場" % (ids.size() - 1)
	var target_bid: String = bid
	_notice_feed.set_active_combat_tag(true, txt, func() -> void: open_naval_combat_modal(target_bid))


func open_naval_combat_modal(battle_id: String = "") -> void:
	open_exclusive_modal(MODAL_NAVAL_COMBAT, {"battle_id": battle_id})


func open_battle_report_modal(battle_id: String) -> void:
	open_exclusive_modal(MODAL_BATTLE_REPORT, {"battle_id": battle_id})


func _on_naval_battle_report_requested(battle_id: String) -> void:
	if battle_id.is_empty():
		return
	if _active_modal_id == MODAL_BATTLE_REPORT and _battle_report_modal != null and _battle_report_modal.visible:
		return
	open_battle_report_modal(battle_id)


func _on_sidebar_naval_combat_requested(battle_id: String) -> void:
	open_naval_combat_modal(battle_id)


func _on_fleet_sidebar_auto_route_requested(fleet_id: String) -> void:
	open_auto_route_modal(fleet_id)


## 訊息匣橫幅點擊：依目標類型開啟對應畫面（不強制彈窗，僅玩家點擊時）。
func _on_notice_activated(nid: int) -> void:
	var n: Dictionary = _session.notice_by_id(nid)
	if n.is_empty():
		return
	var tk: String = String(n.get("target_kind", ""))
	var tid: String = String(n.get("target_id", ""))
	if tk == "battle_report":
		open_battle_report_modal(tid)
	elif tk == "battle_live":
		open_naval_combat_modal(tid)
	elif tk == "shipyard":
		open_shipyard_modal(tid, _resolve_preferred_docked_fleet_id(tid), 0)
	elif tk == "yamen":
		open_exclusive_modal(MODAL_CITY_YAMEN, {"port_id": tid})
	elif tk == "auto_route":
		open_auto_route_modal(tid)
	elif tk == "accounting" or tk == "monthly":
		open_exclusive_modal(MODAL_ACCOUNTING)
	elif tk == "workshop":
		open_exclusive_modal(MODAL_CITY_WORKSHOP, {"port_id": tid})
	elif tk == "warehouse":
		open_exclusive_modal(MODAL_CITY_WAREHOUSE, {"port_id": tid})
	elif tk == "housing":
		open_exclusive_modal(MODAL_CITY_HOUSING, {"port_id": tid})
	elif tk == "financial_crisis":
		open_financial_crisis_modal(tid)
	elif tk == "founding_booklet":
		if _view_mode != VIEW_SEAMAP:
			return_to_seamap()
		if _session != null:
			_session.set_founding_booklet_collapsed(false)
			if tid == "volume_2":
				_session.set_founding_booklet_active_volume(2)
		_refresh_first_voyage_guide()
	elif tk == "port" and not tid.is_empty():
		_focus_camera_on_node(tid)
		if _port_info_popup != null and _view_mode == VIEW_SEAMAP:
			open_port_info_popup(tid)


func _build_city_view_slot(hud_root: Control, top_h: float, sb_w: float) -> void:
	_city_view_slot = Control.new()
	_city_view_slot.name = "CityViewSlot"
	_city_view_slot.visible = false
	_city_view_slot.anchor_left = 0.0
	_city_view_slot.anchor_right = 1.0
	_city_view_slot.anchor_top = 0.0
	_city_view_slot.anchor_bottom = 1.0
	_city_view_slot.offset_left = 0.0
	_city_view_slot.offset_right = 0.0
	_city_view_slot.offset_top = top_h
	_city_view_slot.offset_bottom = 0.0
	_city_view_slot.mouse_filter = Control.MOUSE_FILTER_STOP
	hud_root.add_child(_city_view_slot)

	_city_interior = CityInteriorView.new()
	_city_interior.name = "CityInteriorView"
	_city_view_slot.add_child(_city_interior)
	_city_interior.setup(_session, _assets, _tb)
	_city_interior.set_right_hud_inset(sb_w)
	_city_interior.set_modal_open_checker(Callable(self, "is_any_upper_modal_open"))
	_city_interior.building_route_requested.connect(_on_city_building_route_requested)
	_city_interior.docked_fleet_clicked.connect(_on_city_docked_fleet_clicked)
	_city_interior.world_state_mutated.connect(_on_drawer_world_mutated)
	_city_interior.open_broker_acquisition_requested.connect(_on_city_open_broker_acquisition)
	_city_interior.build_mode_changed.connect(func(_enabled: bool) -> void: _sync_hud_overlay_positions())


func _build_danger_warning_plaque(stage: Control) -> void:
	_danger_plaque = Control.new()
	_danger_plaque.name = "DangerWarningPlaque"
	_danger_plaque.visible = false
	_danger_plaque.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_danger_plaque.mouse_filter = Control.MOUSE_FILTER_STOP
	stage.add_child(_danger_plaque)

	_danger_backdrop = ColorRect.new()
	_danger_backdrop.name = "DangerWarningBackdrop"
	_danger_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_danger_backdrop.color = UIMotion.BACKDROP_COLOR
	_danger_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_danger_backdrop.add_to_group("ui_decorative")
	_danger_plaque.add_child(_danger_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_danger_plaque.add_child(center)

	_danger_frame = PanelContainer.new()
	_danger_frame.name = "DangerWarningFrame"
	_danger_frame.custom_minimum_size = Vector2(540.0, 0.0)
	_danger_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_danger_frame)
	center.add_child(_danger_frame)

	var shell_vb := VBoxContainer.new()
	shell_vb.add_theme_constant_override("separation", 12)
	_danger_frame.add_child(shell_vb)

	var hdr_plaque := UIPlaqueHeader.new()
	hdr_plaque.name = "DangerPlaqueHeader"
	hdr_plaque.setup(_assets, _tb, "船體受損禁航", "", true, false)
	hdr_plaque.close_requested.connect(close_active_modal)
	shell_vb.add_child(hdr_plaque)

	var btn_x: Button = hdr_plaque.get_close_button()
	if btn_x != null:
		btn_x.name = "BtnCloseDangerPlaque"

	var paper_frame := UIPaperGridFrame.new()
	paper_frame.name = "DangerBodyPaperFrame"
	paper_frame.setup(_assets, _tb, [], false)
	shell_vb.add_child(paper_frame)

	var vb: VBoxContainer = paper_frame.body_container()
	vb.add_theme_constant_override("separation", 16)

	_danger_body_lbl = Label.new()
	_danger_body_lbl.name = "DangerBodyLabel"
	_danger_body_lbl.text = "船隊船體損毀過重，須先入塢修繕方能出航。\n\n請於右側船隊欄安排修繕（庫銀不足時可緊急賒修），修妥後即可拔錨。"
	_danger_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_danger_body_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_danger_body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_danger_body_lbl.add_theme_font_size_override("font_size", 15)
	_danger_body_lbl.add_theme_color_override("font_color", _assets.color_of("charcoal_ink"))
	vb.add_child(_danger_body_lbl)

	var btn_ack := Button.new()
	btn_ack.name = "BtnAckDangerWarning"
	btn_ack.text = "知悉"
	btn_ack.custom_minimum_size = Vector2(140.0, 38.0)
	btn_ack.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_tb.style_primary_button(btn_ack, [14, 4], "regular")
	UIMotion.attach_button_feedback(btn_ack)
	btn_ack.pressed.connect(close_active_modal)
	vb.add_child(btn_ack)



func _build_calibration_bar(hud_root: Control, top_h: float, sb_w: float) -> void:
	_cal_bar = PanelContainer.new()
	_cal_bar.name = "F12CalibrationBar"
	_cal_bar.visible = false
	_cal_bar.anchor_left = 0.0
	_cal_bar.anchor_right = 1.0
	_cal_bar.anchor_top = 0.0
	_cal_bar.anchor_bottom = 0.0
	_cal_bar.offset_left = 12.0
	_cal_bar.offset_right = -sb_w - 12.0
	_cal_bar.offset_top = top_h + 6.0
	_cal_bar.offset_bottom = top_h + 52.0
	_cal_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_ebony_plaque_banner(_cal_bar, 16, 8)
	hud_root.add_child(_cal_bar)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	_cal_bar.add_child(hb)

	var info := Label.new()
	info.text = "【F12 海圖座標校準】左鍵拖曳任一港口或航點對位（即時重繪航道）："
	info.add_theme_color_override("font_color", _assets.color_of("hud_text_ivory"))
	info.add_theme_font_override("font", _tb.bold_font())
	info.add_theme_font_size_override("font_size", 14)
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(info)

	var btn_save := Button.new()
	btn_save.name = "BtnSaveLayout"
	btn_save.text = "儲存座標至 JSON"
	btn_save.custom_minimum_size = Vector2(0.0, 28.0)
	btn_save.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_primary_button(btn_save, [10, 2])
	btn_save.pressed.connect(_on_save_calibration_pressed)
	hb.add_child(btn_save)

	var btn_reset := Button.new()
	btn_reset.name = "BtnResetLayout"
	btn_reset.text = "重置預設"
	btn_reset.custom_minimum_size = Vector2(0.0, 28.0)
	btn_reset.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(btn_reset, [10, 2])
	btn_reset.pressed.connect(_on_reset_calibration_pressed)
	hb.add_child(btn_reset)

	var btn_close := Button.new()
	btn_close.name = "BtnCloseCal"
	btn_close.text = "結束校準 (F12)"
	btn_close.custom_minimum_size = Vector2(0.0, 28.0)
	btn_close.add_theme_font_size_override("font_size", 13)
	_tb.style_compact_secondary_button(btn_close, [10, 2])
	btn_close.pressed.connect(toggle_calibration_mode)
	hb.add_child(btn_close)


func _build_toast_banner(hud_root: Control, top_h: float, sb_w: float) -> void:
	_toast_panel = PanelContainer.new()
	_toast_panel.name = "ToastBanner"
	_toast_panel.visible = false
	_toast_panel.anchor_left = 0.5
	_toast_panel.anchor_right = 0.5
	_toast_panel.anchor_top = 0.0
	_toast_panel.anchor_bottom = 0.0
	_toast_panel.offset_left = -280.0 - sb_w * 0.5
	_toast_panel.offset_right = 280.0 - sb_w * 0.5
	_toast_panel.offset_top = top_h + 14.0
	_toast_panel.offset_bottom = top_h + 14.0
	_toast_panel.custom_minimum_size = Vector2(460.0, 44.0)
	_toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tb.style_ebony_plaque_banner(_toast_panel, 22, 10)
	hud_root.add_child(_toast_panel)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 10)
	_toast_panel.add_child(hb)

	var seal := PanelContainer.new()
	var seal_sb := StyleBoxFlat.new()
	seal_sb.bg_color = _assets.color_of("vermilion_red")
	seal_sb.border_color = _assets.color_of("toast_border")
	seal_sb.border_width_left = 1
	seal_sb.border_width_top = 1
	seal_sb.border_width_right = 1
	seal_sb.border_width_bottom = 1
	seal_sb.corner_radius_top_left = 2
	seal_sb.corner_radius_top_right = 2
	seal_sb.corner_radius_bottom_left = 2
	seal_sb.corner_radius_bottom_right = 2
	seal_sb.content_margin_left = 7.0
	seal_sb.content_margin_right = 7.0
	seal_sb.content_margin_top = 2.0
	seal_sb.content_margin_bottom = 2.0
	seal.add_theme_stylebox_override("panel", seal_sb)
	seal.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hb.add_child(seal)

	var seal_lbl := Label.new()
	seal_lbl.text = "【提示】"
	seal_lbl.add_theme_font_override("font", _tb.bold_font())
	seal_lbl.add_theme_font_size_override("font_size", 12)
	seal_lbl.add_theme_color_override("font_color", _assets.color_of("toast_text"))
	seal.add_child(seal_lbl)

	_toast_lbl = Label.new()
	_toast_lbl.name = "ToastLabel"
	_toast_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_toast_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_toast_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toast_lbl.custom_minimum_size = Vector2(280.0, 0.0)
	_toast_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	_toast_lbl.add_theme_font_override("font", _tb.bold_font())
	_toast_lbl.add_theme_font_size_override("font_size", 15)
	_toast_lbl.add_theme_color_override("font_color", _assets.color_of("toast_text"))
	hb.add_child(_toast_lbl)


func _hide_toast() -> void:
	_toast_timer = 0.0
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
		_toast_tween = null
	if _toast_panel != null:
		if UIMotion.is_instant() or not _toast_panel.visible:
			_toast_panel.visible = false
			_toast_panel.modulate.a = 1.0
		else:
			_toast_tween = _toast_panel.create_tween()
			_toast_tween.tween_property(_toast_panel, "modulate:a", 0.0, 0.16)
			_toast_tween.tween_callback(func() -> void:
				if _toast_panel != null:
					_toast_panel.visible = false
					_toast_panel.modulate.a = 1.0
			)


func show_toast(msg: String, duration_sec: float = TOAST_DURATION_SEC) -> void:
	_last_toast_message = msg
	if _toast_lbl == null or _toast_panel == null:
		return
	var top_h: float = float(_assets.hud_topbar_height())
	var sb_w: float = float(_assets.fleet_sidebar_width())
	var tall_modal: bool = (
		_active_modal_id == MODAL_MARKET_TRADE
		or _active_modal_id == MODAL_ACCOUNTING
		or _active_modal_id == MODAL_SHIPYARD
		or _active_modal_id == MODAL_DISPATCH_AUTOROUTE
		or _active_modal_id == MODAL_CITY_WAREHOUSE
		or _active_modal_id == MODAL_CITY_HOUSING
		or _active_modal_id == MODAL_CITY_WORKSHOP
	)
	if tall_modal:
		_tb.style_ebony_plaque_banner(_toast_panel, 18, 6)
		_toast_panel.offset_left = -280.0 - sb_w * 0.5
		_toast_panel.offset_right = 280.0 - sb_w * 0.5
		_toast_panel.offset_top = top_h + 10.0
		_toast_panel.offset_bottom = top_h + 10.0
		_toast_panel.custom_minimum_size = Vector2(360.0, 36.0)
	elif _view_mode == VIEW_CITY:
		_tb.style_ebony_plaque_banner(_toast_panel, 18, 8)
		var vp_w_t: float = get_viewport_rect().size.x if is_inside_tree() else 1920.0
		var usable_t_w: float = maxf(360.0, vp_w_t - sb_w)
		var half_t_w: float = clampf(usable_t_w * 0.28, 220.0, 290.0)
		var city_toast_top: float = top_h + 62.0
		_toast_panel.offset_left = -half_t_w - sb_w * 0.5
		_toast_panel.offset_right = half_t_w - sb_w * 0.5
		_toast_panel.offset_top = city_toast_top
		_toast_panel.offset_bottom = city_toast_top
		_toast_panel.custom_minimum_size = Vector2(half_t_w * 2.0, 42.0)
		if _toast_lbl != null:
			_toast_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_toast_lbl.custom_minimum_size = Vector2(maxf(200.0, half_t_w * 2.0 - 120.0), 0.0)
	else:
		_tb.style_ebony_plaque_banner(_toast_panel, 22, 10)
		_toast_panel.offset_left = -280.0 - sb_w * 0.5
		_toast_panel.offset_right = 280.0 - sb_w * 0.5
		_toast_panel.offset_top = top_h + 14.0
		_toast_panel.offset_bottom = top_h + 14.0
		_toast_panel.custom_minimum_size = Vector2(460.0, 44.0)
		if _toast_lbl != null:
			_toast_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
			_toast_lbl.custom_minimum_size = Vector2(280.0, 0.0)
	var t_col: Color = _assets.color_of("toast_text")
	if ("獲利" in msg or "賺" in msg or "成交" in msg or "成功" in msg or "已售" in msg or "售出" in msg) and not ("虧" in msg or "失敗" in msg or "不敷" in msg):
		t_col = Color("#D8F0DE")
	elif "虧" in msg or "失敗" in msg or "不敷" in msg or "無法" in msg or "不足" in msg:
		t_col = Color("#F5C4BE")
	_toast_lbl.add_theme_color_override("font_color", t_col)
	_toast_lbl.text = msg
	_toast_panel.reset_size()
	if _toast_tween != null and _toast_tween.is_valid():
		_toast_tween.kill()
		_toast_tween = null
	_toast_panel.visible = true
	_toast_panel.move_to_front()
	if UIMotion.is_instant():
		_toast_panel.modulate.a = 1.0
	else:
		_toast_panel.modulate.a = 0.0
		_toast_tween = _toast_panel.create_tween()
		_toast_tween.tween_property(_toast_panel, "modulate:a", 1.0, 0.14)
	_toast_timer = maxf(0.5, duration_sec)


func _process(delta: float) -> void:
	if _toast_timer > 0.0:
		_toast_timer -= delta
		if _toast_timer <= 0.0:
			_hide_toast()

	if _map_canvas != null:
		_map_canvas.tick_transient_highlights(delta)

	# WASD / 方向鍵鏡頭平移（彈窗、系統選單開啟或城內景時停用）
	var modal_open: bool = not _active_modal_id.is_empty()
	var sys_overlay_open: bool = _is_system_overlay_open()
	if not modal_open and not sys_overlay_open and _view_mode == VIEW_SEAMAP:
		var pan_dir := Vector2.ZERO
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			pan_dir.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			pan_dir.x += 1.0
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			pan_dir.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			pan_dir.y += 1.0
		if pan_dir != Vector2.ZERO and _camera != null:
			var step: Vector2 = pan_dir.normalized() * (_pan_speed / _camera.zoom.x) * delta
			_set_camera_position(_camera.position + step)

	# 推進模擬時鐘（每幀最多 1 tick）；海戰實景視窗開啟時與大地圖時間軸完全解耦
	var combat_open: bool = _naval_combat_modal != null and _naval_combat_modal.visible
	if not combat_open and _session != null and _session.is_ready():
		var delta_ms: int = int(round(delta * MSEC_PER_SEC))
		var adv: Dictionary = _session.update_scheduler(delta_ms)
		_handle_tick_result(adv)


func _current_world_day() -> int:
	if _session != null and _session.world() != null:
		return int(_session.world().current_day())
	return -1


func refresh_ui() -> void:
	_check_player_fleet_arrival_sfx()
	if _top_bar != null:
		_top_bar.refresh(_session)
	if _fleet_sidebar != null:
		_fleet_sidebar.refresh()
	_refresh_persistent_alert_badges()
	if _map_canvas != null and _view_mode == VIEW_SEAMAP:
		if _fleet_sidebar != null:
			_map_canvas.set_selected_fleet(_fleet_sidebar.selected_fleet_id())
		_map_canvas.refresh_fleets()
		_sync_map_auto_route_preview("")
	if _port_info_popup != null and _port_info_popup.visible:
		_port_info_popup.refresh()
	if _city_interior != null and _view_mode == VIEW_CITY:
		_city_interior.refresh()
	if _market_modal != null and _market_modal.visible:
		_market_modal.refresh()
	if _city_info_modal != null and _city_info_modal.visible:
		_city_info_modal.refresh()
	if _player_housing_modal != null and _player_housing_modal.visible:
		_player_housing_modal.refresh()
	if _player_workshop_modal != null and _player_workshop_modal.visible:
		_player_workshop_modal.refresh()
	if _warehouse_modal != null and _warehouse_modal.visible:
		_warehouse_modal.refresh()
	if _shipyard_modal != null and _shipyard_modal.visible:
		_shipyard_modal.refresh()
	if _auto_route_modal != null and _auto_route_modal.visible:
		_auto_route_modal.refresh()
	if _yamen_modal != null and _yamen_modal.visible:
		_yamen_modal.refresh()
	if _broker_guild_modal != null and _broker_guild_modal.visible:
		_broker_guild_modal.refresh()
	if _trade_circle_permit_modal != null and _trade_circle_permit_modal.visible:
		_trade_circle_permit_modal.refresh()
	if _naval_combat_modal != null and _naval_combat_modal.visible:
		_naval_combat_modal.refresh()
	if _tavern_modal != null and _tavern_modal.visible:
		_tavern_modal.refresh()
	if _battle_report_modal != null and _battle_report_modal.visible:
		_battle_report_modal.refresh()
	if _notice_feed != null:
		_notice_feed.refresh()
	_sync_steward_combat_tag()
	_refresh_first_voyage_guide()
	if _accounting_modal != null and _accounting_modal.visible:
		var cur_day: int = _current_world_day()
		if cur_day != _last_accounting_refresh_day:
			_last_accounting_refresh_day = cur_day
			_accounting_modal.refresh()
	if not _suppress_dev_panel_refresh and _dev_console_panel != null and _dev_console_panel.visible:
		_dev_console_panel.refresh()


func _is_auto_route_unsaved_open() -> bool:
	if _auto_route_modal == null or not _auto_route_modal.visible:
		return false
	if _auto_route_modal.has_method("is_unsaved_overlay_open"):
		return bool(_auto_route_modal.call("is_unsaved_overlay_open"))
	var ctrls: Dictionary = _auto_route_modal.get_controls()
	var ov: Control = ctrls.get("unsaved_overlay", null) as Control
	return ov != null and ov.visible


func _close_auto_route_unsaved_overlay() -> void:
	if _auto_route_modal == null:
		return
	var ctrls: Dictionary = _auto_route_modal.get_controls()
	var ov: Control = ctrls.get("unsaved_overlay", null) as Control
	if ov != null:
		ov.visible = false


func _close_topmost_business_modal_step() -> void:
	if _active_modal_id == MODAL_DISPATCH_AUTOROUTE and _auto_route_modal != null and _auto_route_modal.visible:
		_auto_route_modal.close_modal(false)
		if not _is_auto_route_unsaved_open():
			_active_modal_id = ""
		return
	close_active_modal()


## REQ-10 全域右鍵放開 5 層單步退出狀態機（僅於滑鼠右鍵放開且位移 <= 6px 時觸發，單次嚴格只退一層）
func _handle_global_right_click_exit() -> bool:
	# 第 1 層：最上層小型確認與警示框
	if _save_load_modal != null and _save_load_modal.visible:
		_save_load_modal.close_modal()
		return true
	if is_departure_confirm_open():
		cancel_pending_departure()
		return true
	if _is_auto_route_unsaved_open():
		_close_auto_route_unsaved_overlay()
		return true
	if _active_modal_id == MODAL_DANGER_WARNING or (_danger_plaque != null and _danger_plaque.visible):
		close_active_modal()
		return true
	# 第 2 層：業務彈窗或系統選單（海戰彈窗沿用既有安全收合關閉規則）
	if _system_menu_modal != null and _system_menu_modal.visible:
		close_system_menu(true)
		return true
	if not _active_modal_id.is_empty():
		_close_topmost_business_modal_step()
		return true
	# 第 3 層：港口資訊浮窗（禁止穿透到底層海圖派船）
	if _port_info_popup != null and _port_info_popup.visible:
		close_port_info_popup()
		return true
	# 第 4 層：城內景（先退建造放置模式，再退回大海圖）
	if _view_mode == VIEW_CITY:
		if _city_interior != null and _city_interior.handle_escape():
			return true
		return_to_seamap()
		return true
	# 第 5 層：大海圖底層無浮窗時放行給海圖右鍵調度；點空海無事發生（絕不開系統選單）
	return false


func _input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_RIGHT:
		return
	if mb.pressed:
		_rc_down = true
		_rc_down_screen = mb.position
		return
	if not _rc_down:
		return
	_rc_down = false
	if mb.position.distance_to(_rc_down_screen) > DRAG_CLICK_THRESHOLD_PX:
		return
	if _handle_global_right_click_exit():
		_pointer_down = false
		_dragging_node_id = ""
		if get_viewport() != null:
			get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if is_dev_console_hotkey_event(event) and not _is_text_input_focused():
		if _session != null and _session.is_dev_console_allowed():
			toggle_dev_console_panel()
			if get_viewport() != null:
				get_viewport().set_input_as_handled()
			return
	var sys_overlay_open: bool = _is_system_overlay_open()
	if sys_overlay_open:
		if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
			if (event as InputEventKey).keycode == KEY_ESCAPE:
				if _save_load_modal != null and _save_load_modal.visible:
					_save_load_modal.close_modal()
				elif _system_menu_modal != null and _system_menu_modal.visible:
					close_system_menu(true)
				get_viewport().set_input_as_handled()
		return

	var modal_open: bool = not _active_modal_id.is_empty()
	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var ke: InputEventKey = event as InputEventKey
		if _is_text_input_focused() and ke.keycode != KEY_ESCAPE:
			return
		if ke.keycode == KEY_F:
			toggle_accounting_modal()
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_B:
			if not modal_open and not _is_text_input_focused() and _view_mode == VIEW_CITY and _city_interior != null:
				_city_interior.toggle_build_mode()
				get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_R:
			if not modal_open and not _is_text_input_focused() and _view_mode == VIEW_CITY and _city_interior != null and _city_interior.is_build_mode():
				_city_interior.rotate_build_facing()
				get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_ESCAPE:
			if is_departure_confirm_open():
				cancel_pending_departure()
				get_viewport().set_input_as_handled()
				return
			if _is_auto_route_unsaved_open():
				_close_auto_route_unsaved_overlay()
				get_viewport().set_input_as_handled()
				return
			if modal_open:
				_close_topmost_business_modal_step()
				get_viewport().set_input_as_handled()
				return
			elif _port_info_popup != null and _port_info_popup.visible:
				close_port_info_popup()
				get_viewport().set_input_as_handled()
				return
			elif _view_mode == VIEW_CITY:
				if _city_interior != null and _city_interior.handle_escape():
					get_viewport().set_input_as_handled()
					return
				return_to_seamap()
				get_viewport().set_input_as_handled()
				return
			else:
				open_system_menu()
				get_viewport().set_input_as_handled()
				return
		elif ke.keycode == KEY_F12:
			if not modal_open and _view_mode == VIEW_SEAMAP:
				toggle_calibration_mode()
				get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_SPACE:
			if _session != null:
				_saved_speed_before_combat = -1
				if _top_bar != null:
					_top_bar.set_combat_paused_prev_speed(-1)
				_session.toggle_pause()
				_top_bar.refresh(_session)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_1:
			_on_speed_selected(1)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_2:
			_on_speed_selected(2)
			get_viewport().set_input_as_handled()
			return
		elif ke.keycode == KEY_3:
			_on_speed_selected(3)
			get_viewport().set_input_as_handled()
			return

	if modal_open or _view_mode != VIEW_SEAMAP:
		return

	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_apply_zoom(_camera.zoom.x * ZOOM_STEP_FACTOR)
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_apply_zoom(_camera.zoom.x / ZOOM_STEP_FACTOR)
			return
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and mb.double_click and not _calibration_mode and _map_canvas != null:
			var wp_dbl: Vector2 = _map_canvas.get_local_mouse_position()
			var dbl_hit: String = _map_canvas.find_node_at_pos(wp_dbl)
			if not dbl_hit.is_empty() and _session != null and _session.is_port_node(dbl_hit):
				_pointer_down = false
				_pointer_dragged = false
				_dragging_node_id = ""
				handle_map_left_click(dbl_hit, true)
				get_viewport().set_input_as_handled()
				return
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_pointer_down = true
				_pointer_button = mb.button_index
				_pointer_down_screen = mb.position
				_pointer_last_screen = mb.position
				_pointer_dragged = false
				_dragging_node_id = ""
				if _calibration_mode and mb.button_index == MOUSE_BUTTON_LEFT and _map_canvas != null:
					var wp: Vector2 = _map_canvas.get_local_mouse_position()
					_dragging_node_id = _map_canvas.find_node_at_pos(wp)
			else:
				if _pointer_down and mb.button_index == _pointer_button:
					if _dragging_node_id.is_empty() and not _pointer_dragged and _map_canvas != null:
						var wp_up: Vector2 = _map_canvas.get_local_mouse_position()
						if mb.button_index == MOUSE_BUTTON_LEFT:
							var badge_hit: Dictionary = _map_canvas.find_badge_at_pos(wp_up)
							if not badge_hit.is_empty():
								handle_map_left_click(String(badge_hit["node_id"]), false, badge_hit)
							else:
								var ship_hit: Dictionary = _map_canvas.find_player_ship_at_pos(wp_up)
								if not ship_hit.is_empty():
									handle_map_left_click(
										String(ship_hit["node_id"]),
										false,
										{"node_id": ship_hit["node_id"], "kind": "player", "fleet_id": ship_hit["fleet_id"]}
									)
								else:
									var hit: String = _map_canvas.find_node_at_pos(wp_up)
									handle_map_left_click(hit, false)
						elif mb.button_index == MOUSE_BUTTON_RIGHT:
							var r_hit: String = _map_canvas.find_node_strict_at_pos(wp_up)
							if not r_hit.is_empty():
								handle_map_right_click(r_hit)
								get_viewport().set_input_as_handled()
					_pointer_down = false
					_dragging_node_id = ""

	elif event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		if not _calibration_mode and _map_canvas != null:
			var local_mouse: Vector2 = _map_canvas.get_local_mouse_position()
			var hover_id: String = _map_canvas.find_node_at_pos(local_mouse)
			var prev_hover_id: String = _map_canvas.hovered_node_id()
			_map_canvas.set_hovered_node(hover_id)
			if hover_id != prev_hover_id and not hover_id.is_empty() and _session != null and _session.is_port_node(hover_id):
				AudioSvc.play_sfx_static(HOVER_PORT_SFX_ID)
			_update_urgent_hover_card(_map_canvas.find_urgent_seal_at_pos(local_mouse))
		if _pointer_down:
			var drag_thr: float = RIGHT_CLICK_DRAG_THRESHOLD_PX if _pointer_button == MOUSE_BUTTON_RIGHT else DRAG_CLICK_THRESHOLD_PX
			if mm.position.distance_to(_pointer_down_screen) > drag_thr:
				_pointer_dragged = true
			if not _dragging_node_id.is_empty() and _calibration_mode:
				_map_canvas.set_node_position(_dragging_node_id, _map_canvas.get_local_mouse_position())
			elif _pointer_dragged and _pointer_button != MOUSE_BUTTON_RIGHT and _camera != null:
				var screen_delta: Vector2 = mm.position - _pointer_last_screen
				_set_camera_position(_camera.position - screen_delta / _camera.zoom.x)
			_pointer_last_screen = mm.position


func _apply_zoom(target_zoom: float) -> void:
	if _camera == null:
		return
	var z: float = clampf(target_zoom, _min_zoom, _max_zoom)
	_camera.zoom = Vector2(z, z)
	_set_camera_position(_camera.position)


func _set_camera_position(target_pos: Vector2) -> void:
	if _camera == null:
		return
	var vp_sz: Vector2 = get_viewport_rect().size
	if vp_sz.x <= 0.0 or vp_sz.y <= 0.0:
		vp_sz = Vector2(1920.0, 1080.0)
	var half_w: float = (vp_sz.x * 0.5) / _camera.zoom.x
	var half_h: float = (vp_sz.y * 0.5) / _camera.zoom.y
	var sb_world_w: float = float(_assets.fleet_sidebar_width()) / _camera.zoom.x if _assets != null else 0.0
	var east_pad_w: float = 96.0 / _camera.zoom.x
	var max_world_x: float = _map_w + sb_world_w + east_pad_w
	var cx: float = max_world_x * 0.5 if half_w * 2.0 >= max_world_x else clampf(target_pos.x, half_w, max_world_x - half_w)
	var cy: float = _map_h * 0.5 if half_h * 2.0 >= _map_h else clampf(target_pos.y, half_h, _map_h - half_h)
	_camera.position = Vector2(cx, cy)


func _focus_camera_on_node(node_id: String) -> void:
	if _session == null:
		return
	var p: Vector2 = _session.node_pixel_pos(node_id)
	_set_camera_position(p)


func _on_drawer_world_mutated(status_msg: String) -> void:
	refresh_ui()
	_refresh_first_voyage_guide()
	if _active_modal_id == MODAL_DANGER_WARNING and _session != null and _session.is_ready() and _fleet_sidebar != null:
		var sel_fid: String = _fleet_sidebar.selected_fleet_id()
		var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid) if not sel_fid.is_empty() else null
		if fl == null or not _session.world().fleet_requires_mandatory_repair(fl):
			close_active_modal()
	if _accounting_modal != null and _accounting_modal.visible:
		_last_accounting_refresh_day = _current_world_day()
		_accounting_modal.refresh()
	if not status_msg.is_empty():
		show_toast(status_msg)


func toggle_calibration_mode() -> void:
	_calibration_mode = not _calibration_mode
	if _map_canvas != null:
		_map_canvas.set_calibration_mode(_calibration_mode)
	if _cal_bar != null:
		_cal_bar.visible = _calibration_mode
	show_toast("已開啟 F12 海圖座標校準模式" if _calibration_mode else "已關閉 F12 海圖座標校準模式")


func _on_save_calibration_pressed() -> void:
	if _session == null or _map_canvas == null:
		return
	var save_res: Dictionary = _session.save_sea_map_layout(_map_canvas.get_node_positions())
	if bool(save_res.get("ok", false)):
		show_toast("已儲存 22 節點座標至 sea_map_layout.json")
	else:
		show_toast("儲存失敗：%s" % String(save_res.get("error", "")))


func _on_reset_calibration_pressed() -> void:
	if _session == null or _map_canvas == null:
		return
	_session.reset_layout_to_defaults()
	_map_canvas.reset_positions_from_session()
	show_toast("已重置節點座標（尚未寫回檔案）")


func _on_speed_selected(speed_level: int) -> void:
	if _session != null:
		_saved_speed_before_combat = -1
		if _top_bar != null:
			_top_bar.set_combat_paused_prev_speed(-1)
		_session.set_sim_speed(speed_level)
		_top_bar.refresh(_session)


func _on_accounting_requested() -> void:
	toggle_accounting_modal()


func _on_reputation_requested() -> void:
	open_trade_circle_permit_modal()


func _check_player_fleet_arrival_sfx() -> void:
	if _session == null or not _session.is_ready():
		return
	var w: World = _session.world()
	if w == null:
		return
	var next_statuses: Dictionary = {}
	var next_queued: Dictionary = {}
	for fl_v in w.fleet_registry().list_fleets():
		var fl: Fleet.FleetInstance = fl_v
		if fl == null or fl.owner_account_ref.size() <= Fleet.ACCT_TYPE_POS:
			continue
		if String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]).to_upper() != "PLAYER":
			continue
		var fid: String = fl.fleet_id
		var st: String = String(fl.status)
		next_statuses[fid] = st
		next_queued[fid] = String(fl.queued_destination_id)
		if _last_player_fleet_statuses.has(fid):
			var prev_st: String = String(_last_player_fleet_statuses[fid])
			if prev_st == Fleet.STATUS_SAILING and st == Fleet.STATUS_DOCKED:
				var ar: Variant = w.get_player_auto_route(fid)
				var is_auto_enabled: bool = (ar != null and ar.has_method("enabled") and bool(ar.call("enabled")))
				if not is_auto_enabled:
					AudioSvc.play_sfx_static("SFX_Ship_Arrive")
			elif prev_st == Fleet.STATUS_DOCKED and st == Fleet.STATUS_SAILING:
				var prev_q_dest: String = String(_last_player_fleet_queued_dests.get(fid, ""))
				if not prev_q_dest.is_empty():
					AudioSvc.play_sfx_static("SFX_Ship_Depart")
					show_toast("%s 作業完成，已自動拔錨前往%s" % [_session.fleet_display_name(fl), _session.node_name_zh(prev_q_dest)])
	_last_player_fleet_statuses = next_statuses
	_last_player_fleet_queued_dests = next_queued


func _sync_hud_overlay_positions() -> void:
	if _combat_tag != null:
		_combat_tag.visible = false
	if _notice_feed != null:
		var st_cfg: Dictionary = _assets.manifest_config() if _assets != null else {}
		var st_mx: float = float(int(st_cfg.get("steward_bubble_margin_x", 18)))
		var st_mb: float = float(int(st_cfg.get("steward_bubble_margin_bottom", 18)))
		var st_bsz: float = float(int(st_cfg.get("steward_bubble_size", 62)))
		var st_gap: float = float(int(st_cfg.get("steward_drawer_gap", 12)))
		var st_tw: float = float(int(st_cfg.get("steward_toast_width", NotificationFeed.BANNER_W_PX)))
		var st_dw: float = float(int(st_cfg.get("steward_drawer_width", NotificationFeed.DEFAULT_DRAWER_W_PX)))
		var st_dh: float = float(int(st_cfg.get("steward_drawer_height", NotificationFeed.DEFAULT_DRAWER_H_PX)))
		var feed_w: float = maxf(st_dw, st_bsz + st_gap + st_tw)
		var feed_h: float = st_bsz + st_gap + st_dh
		var bottom_pad: float = st_mb
		if _view_mode == VIEW_CITY and _city_interior != null and _city_interior.is_build_mode():
			bottom_pad = maxf(bottom_pad, _city_interior.get_build_toolbar_clearance_px() + st_gap)
		_notice_feed.offset_left = st_mx
		_notice_feed.offset_right = st_mx + feed_w
		_notice_feed.offset_top = -(bottom_pad + feed_h)
		_notice_feed.offset_bottom = -bottom_pad


func enter_city_view(city_id: String) -> void:
	if city_id.is_empty():
		return
	if _session != null and _session.is_ready() and not _session.has_live_port_access(city_id):
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		show_toast("須有本號船隊停泊或已設商棧方可進入%s城內" % _session.node_name_zh(city_id))
		return
	if _calibration_mode:
		toggle_calibration_mode()
	close_port_info_popup()
	close_active_modal()
	if _map_canvas != null:
		_map_canvas.set_hovered_node("")
	_view_mode = VIEW_CITY
	_current_city_id = city_id
	_sync_hud_overlay_positions()
	if _map_canvas != null:
		_map_canvas.visible = false
	if _city_view_slot != null:
		_city_view_slot.visible = true
	if _city_sidebar_backdrop != null:
		_city_sidebar_backdrop.visible = false
	if _city_interior != null:
		_city_interior.open_city(city_id)
	if _top_bar != null:
		_top_bar.set_view_mode(VIEW_CITY)
		_top_bar.refresh(_session)
	if _guide_bar != null:
		_guide_bar.visible = false
	if _toast_panel != null:
		var t_top: float = float(_assets.hud_topbar_height()) + 112.0
		_toast_panel.offset_top = t_top
		_toast_panel.offset_bottom = t_top


func return_to_seamap() -> void:
	close_active_modal()
	_view_mode = VIEW_SEAMAP
	_current_city_id = ""
	_sync_hud_overlay_positions()
	if _city_view_slot != null:
		_city_view_slot.visible = false
	if _city_sidebar_backdrop != null:
		_city_sidebar_backdrop.visible = false
	if _map_canvas != null:
		_map_canvas.visible = true
		_last_auto_route_preview_sig = ""
		_map_canvas.refresh_fleets()
		_sync_map_auto_route_preview("")
	if _top_bar != null:
		_top_bar.set_view_mode(VIEW_SEAMAP)
		_top_bar.refresh(_session)
	if _guide_bar != null and _guide_active:
		_guide_bar.visible = (_view_mode == VIEW_SEAMAP) and _active_modal_id.is_empty()
	if _toast_panel != null:
		var t_top: float = float(_assets.hud_topbar_height()) + 14.0
		_toast_panel.offset_top = t_top
		_toast_panel.offset_bottom = t_top
	_refresh_first_voyage_guide()


func view_mode() -> String:
	return _view_mode


func current_city_id() -> String:
	return _current_city_id


func active_modal_id() -> String:
	return _active_modal_id


func market_context() -> Dictionary:
	return _market_context.duplicate(true)


func last_toast_message() -> String:
	return _last_toast_message


func open_port_info_popup(port_id: String) -> void:
	if _port_info_popup == null or port_id.is_empty():
		return
	if _view_mode != VIEW_SEAMAP:
		return
	if _fleet_sidebar != null:
		_port_info_popup.set_selected_fleet_id(_fleet_sidebar.selected_fleet_id())
	_port_info_popup.open_for_port(port_id)


func close_port_info_popup() -> void:
	if _port_info_popup != null and _port_info_popup.visible:
		_port_info_popup.close_popup()


func _on_port_info_popup_closed() -> void:
	if _map_canvas != null:
		_map_canvas.set_selected_node("")


func _on_popup_depart_requested(port_id: String) -> void:
	if port_id.is_empty() or _session == null or not _session.is_ready():
		return
	handle_map_right_click(port_id)


func _on_city_open_broker_acquisition(port_id: String, _target_kind: String, _target_id: String) -> void:
	var cid: String = port_id if not port_id.is_empty() else _current_city_id
	open_exclusive_modal(MODAL_CITY_GUILD, {
		"city_id": cid,
		"observer_port_id": cid,
		"tab_idx": BrokerGuildModal.TAB_PROPERTY_ACQ,
	})
	if _broker_guild_modal != null and not cid.is_empty():
		_broker_guild_modal.set_acq_port_id(cid)


func _on_warehouse_dispatch_fleet_requested(port_id: String) -> void:
	if port_id.is_empty():
		return
	close_active_modal()
	if _view_mode != VIEW_SEAMAP:
		return_to_seamap()
	_on_popup_depart_requested(port_id)


func _on_auto_route_unload_non_route_cargo(fleet_id: String, port_id: String) -> void:
	if _session == null or not _session.is_ready():
		return
	var res: Dictionary = _session.execute_unload_non_route_cargo_to_warehouse(fleet_id, port_id)
	var msg: String = String(res.get("message", res.get("error", "")))
	if bool(res.get("ok", false)):
		if bool(res.get("did_transfer", int(res.get("total_raw", 0)) > 0)):
			AudioSvc.play_sfx_static("SFX_Cargo_Transfer")
		else:
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		if not msg.is_empty():
			show_toast(msg)
		refresh_ui()
		if _auto_route_modal != null and _auto_route_modal.visible:
			_auto_route_modal.refresh()
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		if not msg.is_empty():
			show_toast(msg)


func _on_auto_route_sell_non_route_cargo(fleet_id: String, port_id: String) -> void:
	if _session == null or not _session.is_ready():
		return
	var res: Dictionary = _session.execute_sell_non_route_cargo_at_port(fleet_id, port_id)
	var msg: String = String(res.get("message", res.get("error", "")))
	if bool(res.get("ok", false)):
		if bool(res.get("did_transfer", int(res.get("total_raw", 0)) > 0)):
			AudioSvc.play_sfx_static("SFX_Coin_Chime")
		else:
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		if not msg.is_empty():
			show_toast(msg)
		refresh_ui()
		if _auto_route_modal != null and _auto_route_modal.visible:
			_auto_route_modal.refresh()
	else:
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		if not msg.is_empty():
			show_toast(msg)


func _on_popup_market_requested(port_id: String) -> void:
	if port_id.is_empty():
		return
	if _session == null or not _session.is_ready() or _session.world() == null:
		return
	var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""
	if not sel_fid.is_empty():
		var sel_fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid)
		if sel_fl != null and sel_fl.status == Fleet.STATUS_DOCKED and String(sel_fl.current_port_id) == port_id:
			open_market_trade_modal(port_id, sel_fid, GameSession.CHANNEL_MARKET_SHIP)
			return
	var docked: Array = _session.docked_player_fleets_at(port_id)
	if not docked.is_empty():
		var fid: String = String((docked[0] as Fleet.FleetInstance).fleet_id)
		if _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(fid, true)
		open_market_trade_modal(port_id, fid, GameSession.CHANNEL_MARKET_SHIP)
		return
	if _session.world().get_player_warehouse(port_id, _session.player_id()) != null:
		open_market_trade_modal(port_id, "", GameSession.CHANNEL_MARKET_WH)
		return
	AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
	show_toast("此港無我方駐船亦無商棧，請先派船停泊後再行交易")


func _on_popup_fleet_selected(fleet_id: String) -> void:
	if _fleet_sidebar != null and not fleet_id.is_empty():
		_fleet_sidebar.select_fleet(fleet_id, true)


func _on_city_docked_fleet_clicked(fleet_id: String) -> void:
	if _fleet_sidebar != null and not fleet_id.is_empty():
		_fleet_sidebar.select_fleet(fleet_id, true)


func _on_city_building_route_requested(modal_id: String, ctx: Dictionary) -> void:
	var cid: String = String(ctx.get("city_id", _current_city_id))
	if modal_id == MODAL_MARKET_TRADE:
		var fid: String = ""
		if _session != null and _session.is_ready():
			var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""
			if not sel_fid.is_empty():
				var sel_fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid)
				if sel_fl != null and sel_fl.status == Fleet.STATUS_DOCKED and String(sel_fl.current_port_id) == cid:
					fid = sel_fid
			if fid.is_empty():
				var docked: Array = _session.docked_player_fleets_at(cid)
				if not docked.is_empty():
					fid = String((docked[0] as Fleet.FleetInstance).fleet_id)
					if _fleet_sidebar != null:
						_fleet_sidebar.select_fleet(fid, true)
		var ch: String = GameSession.CHANNEL_MARKET_SHIP if not fid.is_empty() else GameSession.CHANNEL_MARKET_WH
		open_market_trade_modal(cid, fid, ch)
		return
	if modal_id == MODAL_CITY_WAREHOUSE:
		var wh_fid: String = _resolve_preferred_docked_fleet_id(cid)
		open_warehouse_modal(cid, wh_fid)
		return
	if modal_id == MODAL_SHIPYARD:
		var sy_fid: String = _resolve_preferred_docked_fleet_id(cid)
		open_shipyard_modal(cid, sy_fid)
		return
	var pass_opts: Dictionary = ctx.duplicate()
	if not cid.is_empty() and not pass_opts.has("city_id"):
		pass_opts["city_id"] = cid
	open_exclusive_modal(modal_id, pass_opts)


func open_market_trade_modal(port_id: String, fleet_id: String, channel: String) -> void:
	open_exclusive_modal(MODAL_MARKET_TRADE, {
		"port_id": port_id,
		"fleet_id": fleet_id,
		"channel": channel,
	})


func open_warehouse_modal(port_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_CITY_WAREHOUSE, {
		"port_id": port_id,
		"fleet_id": fleet_id,
		"tab_idx": tab_idx,
	})


func open_shipyard_modal(port_id: String, fleet_id: String = "", tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_SHIPYARD, {
		"port_id": port_id,
		"fleet_id": fleet_id,
		"tab_idx": tab_idx,
	})


func open_auto_route_modal(fleet_id: String = "") -> void:
	open_exclusive_modal(MODAL_DISPATCH_AUTOROUTE, {
		"fleet_id": fleet_id,
	})


func open_yamen_modal(port_id: String, tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_CITY_YAMEN, {
		"port_id": port_id,
		"tab_idx": tab_idx,
	})


func open_broker_guild_modal(good_id: String = "", tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_CITY_GUILD, {
		"good_id": good_id,
		"tab_idx": tab_idx,
	})


func open_trade_circle_permit_modal(focus_circle_id: String = "") -> void:
	open_exclusive_modal(MODAL_TRADE_CIRCLE_PERMIT, {
		"circle_id": focus_circle_id,
	})


func _auto_pause_for_trade_planning() -> void:
	if _session != null and _session.is_ready() and _session.sim_speed() > 0:
		_session.set_sim_speed(0)
		if _top_bar != null:
			_top_bar.refresh(_session)


func open_exclusive_modal(modal_id: String, opts: Dictionary = {}) -> void:
	if modal_id.is_empty():
		close_active_modal()
		return
	# [A7] 單城機能彈窗（市場／商棧／造船塢／城情／住宅／工坊／市舶司）須滿足 Tier 1 現場駐留或已設商棧
	if modal_id in [
		MODAL_MARKET_TRADE,
		MODAL_CITY_WAREHOUSE,
		MODAL_SHIPYARD,
		MODAL_CITY_INFO,
		MODAL_CITY_HOUSING,
		MODAL_CITY_WORKSHOP,
		MODAL_CITY_YAMEN,
		MODAL_CITY_TAVERN,
	]:
		var target_pid: String = String(opts.get("port_id", opts.get("city_id", _current_city_id)))
		if not target_pid.is_empty() and _session != null and _session.is_ready() and not _session.has_live_port_access(target_pid):
			show_toast("須有本號船隊停泊或已設商棧，方可存取%s城內設施" % _session.node_name_zh(target_pid))
			return
	var keep_combat_spd: bool = (modal_id == MODAL_BATTLE_REPORT and _active_modal_id == MODAL_NAVAL_COMBAT)
	close_active_modal(keep_combat_spd)
	if _guide_bar != null:
		_guide_bar.visible = false
	if _toast_panel != null:
		var t_top: float = float(_assets.hud_topbar_height()) + 112.0
		_toast_panel.offset_top = t_top
		_toast_panel.offset_bottom = t_top
	_hide_toast()
	if _notice_feed != null and _notice_feed.has_method("close_drawer"):
		_notice_feed.close_drawer()
	if modal_id == MODAL_ACCOUNTING:
		if _accounting_modal == null:
			return
		_active_modal_id = MODAL_ACCOUNTING
		_last_accounting_refresh_day = _current_world_day()
		_accounting_modal.open_modal(int(opts.get("tab_idx", -1)))
		return
	if modal_id == MODAL_DANGER_WARNING:
		if _danger_plaque == null:
			return
		_active_modal_id = MODAL_DANGER_WARNING
		if _danger_body_lbl != null:
			var msg_txt: String = String(opts.get("message", "船隊船體損毀過重，須先入塢修繕方能出航。\n\n請於右側船隊欄安排修繕（庫銀不足時可緊急賒修），修妥後即可拔錨。"))
			_danger_body_lbl.text = msg_txt
		_danger_plaque.visible = true
		if _danger_frame != null:
			UIMotion.open_modal(_danger_frame, _danger_backdrop, UIMotion.is_instant())
		return
	if modal_id == MODAL_MARKET_TRADE:
		if _market_modal == null:
			return
		_auto_pause_for_trade_planning()
		var pid: String = String(opts.get("port_id", ""))
		var fid: String = String(opts.get("fleet_id", ""))
		var ch: String = String(opts.get("channel", GameSession.CHANNEL_MARKET_SHIP))
		_market_context = {
			"port_id": pid,
			"fleet_id": fid,
			"channel": ch,
		}
		_active_modal_id = MODAL_MARKET_TRADE
		_market_modal.open_modal(pid, fid, ch)
		_market_context["channel"] = _market_modal.current_channel()
		return
	if modal_id == MODAL_CITY_INFO:
		if _city_info_modal == null:
			return
		var ci_pid: String = String(opts.get("city_id", _current_city_id))
		_active_modal_id = MODAL_CITY_INFO
		_city_info_modal.open_modal(ci_pid)
		return
	if modal_id == MODAL_CITY_HOUSING:
		if _player_housing_modal == null:
			return
		var ph_pid: String = String(opts.get("city_id", _current_city_id))
		var ph_fid: String = String(opts.get("fleet_id", ""))
		if ph_fid.is_empty() and _fleet_sidebar != null:
			ph_fid = _fleet_sidebar.selected_fleet_id()
		if not ph_fid.is_empty():
			_player_housing_modal.sync_selected_fleet(ph_fid)
		_active_modal_id = MODAL_CITY_HOUSING
		_player_housing_modal.open_modal(
			ph_pid,
			opts.get("buildings_override", null),
			String(opts.get("selected_building_id", opts.get("building_id", ""))),
			int(opts.get("default_tab", -1))
		)
		return
	if modal_id == MODAL_CITY_WORKSHOP:
		if _player_workshop_modal == null:
			return
		var pw_pid: String = String(opts.get("city_id", _current_city_id))
		var pw_fid: String = String(opts.get("fleet_id", ""))
		if pw_fid.is_empty() and _fleet_sidebar != null:
			pw_fid = _fleet_sidebar.selected_fleet_id()
		if not pw_fid.is_empty():
			_player_workshop_modal.sync_selected_fleet(pw_fid)
		_active_modal_id = MODAL_CITY_WORKSHOP
		_player_workshop_modal.open_modal(
			pw_pid,
			opts.get("workshops_override", null),
			String(opts.get("selected_building_id", opts.get("building_id", ""))),
			int(opts.get("default_tab", -1))
		)
		return
	if modal_id == MODAL_CITY_WAREHOUSE:
		if _warehouse_modal == null:
			return
		var wh_pid: String = String(opts.get("port_id", opts.get("city_id", _current_city_id)))
		var wh_fid: String = String(opts.get("fleet_id", ""))
		if wh_fid.is_empty() and _fleet_sidebar != null:
			wh_fid = _fleet_sidebar.selected_fleet_id()
		var wh_tab: int = int(opts.get("tab_idx", -1))
		_active_modal_id = MODAL_CITY_WAREHOUSE
		_warehouse_modal.open_modal(wh_pid, wh_fid, wh_tab)
		return
	if modal_id == MODAL_SHIPYARD:
		if _shipyard_modal == null:
			return
		var sy_pid: String = String(opts.get("port_id", opts.get("city_id", _current_city_id)))
		var sy_fid: String = String(opts.get("fleet_id", ""))
		var sy_tab: int = int(opts.get("tab_idx", -1))
		_active_modal_id = MODAL_SHIPYARD
		_shipyard_modal.open_modal(sy_pid, sy_fid, sy_tab)
		return
	if modal_id == MODAL_DISPATCH_AUTOROUTE or modal_id == "dispatch_autoroute_diagnose":
		if _auto_route_modal == null:
			return
		_auto_pause_for_trade_planning()
		var ar_fid: String = String(opts.get("fleet_id", ""))
		if ar_fid.is_empty() and _fleet_sidebar != null:
			ar_fid = _fleet_sidebar.selected_fleet_id()
		_active_modal_id = MODAL_DISPATCH_AUTOROUTE
		if modal_id == "dispatch_autoroute_diagnose" or bool(opts.get("diagnose", false)):
			_auto_route_modal.open_for_diagnose(ar_fid)
		else:
			_auto_route_modal.open_modal(ar_fid)
		return
	if modal_id == MODAL_CITY_YAMEN:
		if _yamen_modal == null:
			return
		var ym_pid: String = String(opts.get("port_id", opts.get("city_id", _current_city_id)))
		if ym_pid.is_empty() and _session != null:
			ym_pid = _session.player_home_port_id()
		var ym_tab: int = int(opts.get("tab_idx", -1))
		_active_modal_id = MODAL_CITY_YAMEN
		_yamen_modal.open_modal(ym_pid, ym_tab)
		return
	if modal_id == MODAL_CITY_GUILD:
		if _broker_guild_modal == null:
			return
		_active_modal_id = MODAL_CITY_GUILD
		_broker_guild_modal.open_modal(opts)
		return
	if modal_id == MODAL_TRADE_CIRCLE_PERMIT:
		if _trade_circle_permit_modal == null:
			return
		_active_modal_id = MODAL_TRADE_CIRCLE_PERMIT
		_trade_circle_permit_modal.open_modal(String(opts.get("circle_id", "")))
		return
	if modal_id == MODAL_NAVAL_COMBAT:
		if _naval_combat_modal == null or _session == null or _session.player_active_battle_ids().is_empty():
			return
		if _saved_speed_before_combat < 0:
			_saved_speed_before_combat = _session.sim_speed()
		_active_modal_id = MODAL_NAVAL_COMBAT
		_naval_combat_modal.open_modal(String(opts.get("battle_id", "")))
		_sync_steward_combat_tag()
		return
	if modal_id == MODAL_CITY_TAVERN:
		if _tavern_modal == null:
			return
		var tv_pid: String = String(opts.get("port_id", opts.get("city_id", _current_city_id)))
		var tv_fid: String = String(opts.get("fleet_id", ""))
		if tv_fid.is_empty():
			tv_fid = _resolve_preferred_docked_fleet_id(tv_pid)
		_active_modal_id = MODAL_CITY_TAVERN
		_tavern_modal.open_modal(tv_pid, tv_fid)
		return
	if modal_id == MODAL_BATTLE_REPORT:
		if _battle_report_modal == null:
			return
		_active_modal_id = MODAL_BATTLE_REPORT
		_battle_report_modal.open_modal(String(opts.get("battle_id", "")))
		_sync_steward_combat_tag()
		return
	if _placeholder_modal == null:
		return
	_active_modal_id = modal_id
	_placeholder_modal.open_modal(modal_id, String(opts.get("subtitle", "")))


func close_active_modal(preserve_combat_speed: bool = false) -> void:
	var prev_mid: String = _active_modal_id
	_active_modal_id = ""
	if _crisis_overlay != null and _crisis_overlay.visible:
		_crisis_overlay.visible = false
	if not preserve_combat_speed and (prev_mid == MODAL_NAVAL_COMBAT or prev_mid == MODAL_BATTLE_REPORT):
		_restore_speed_after_combat()
	if _guide_bar != null and _guide_active:
		_guide_bar.visible = (_view_mode == VIEW_SEAMAP)
	if _market_modal != null and _market_modal.visible:
		_market_modal.close_modal()
	if _accounting_modal != null and _accounting_modal.visible:
		_accounting_modal.close_modal()
	if _city_info_modal != null and _city_info_modal.visible:
		_city_info_modal.close_modal()
	if _player_housing_modal != null and _player_housing_modal.visible:
		_player_housing_modal.close_modal()
	if _player_workshop_modal != null and _player_workshop_modal.visible:
		_player_workshop_modal.close_modal()
	if _warehouse_modal != null and _warehouse_modal.visible:
		_warehouse_modal.close_modal()
	if _shipyard_modal != null and _shipyard_modal.visible:
		_shipyard_modal.close_modal()
	if _auto_route_modal != null and _auto_route_modal.visible:
		_auto_route_modal.close_modal()
	if _yamen_modal != null and _yamen_modal.visible:
		_yamen_modal.close_modal()
	if _broker_guild_modal != null and _broker_guild_modal.visible:
		_broker_guild_modal.close_modal()
	if _trade_circle_permit_modal != null and _trade_circle_permit_modal.visible:
		_trade_circle_permit_modal.close_modal()
	if _naval_combat_modal != null and _naval_combat_modal.visible:
		_naval_combat_modal.close_modal()
	if _tavern_modal != null and _tavern_modal.visible:
		_tavern_modal.close_modal()
	if _battle_report_modal != null and _battle_report_modal.visible:
		_battle_report_modal.close_modal()
	if _placeholder_modal != null and _placeholder_modal.visible:
		_placeholder_modal.close_modal()
	if _danger_plaque != null and _danger_plaque.visible:
		if _danger_frame != null:
			UIMotion.close_modal(_danger_frame, _danger_backdrop, func() -> void:
				if _danger_plaque != null:
					_danger_plaque.visible = false
			, UIMotion.is_instant())
		else:
			_danger_plaque.visible = false


func open_accounting_modal(tab_idx: int = -1) -> void:
	open_exclusive_modal(MODAL_ACCOUNTING, {"tab_idx": tab_idx})


func close_accounting_modal() -> void:
	if _active_modal_id == MODAL_ACCOUNTING or (_accounting_modal != null and _accounting_modal.visible):
		close_active_modal()


func toggle_accounting_modal() -> void:
	if _active_modal_id == MODAL_ACCOUNTING and _accounting_modal != null and _accounting_modal.visible:
		close_active_modal()
	else:
		open_accounting_modal()


const CAMERA_FOCUS_SEC: float = 0.35
const HOVER_PORT_SFX_ID: String = "SFX_UI_TabWood"
const URGENT_CARD_W_PX: int = 440
const URGENT_CARD_MAX_ROWS: int = 6
const URGENT_CARD_FADE_SEC: float = 0.12
const URGENT_CARD_GAP_PX: float = 10.0
const URGENT_CARD_MARGIN_PX: float = 8.0
const URGENT_CARD_INK := Color("#2B2623")
const URGENT_CARD_SUB := Color("#5C4938")
var _urgent_card: UIPaperGridFrame = null
var _urgent_card_title: Label = null
var _urgent_card_rows: Array = []
var _urgent_card_port_id: String = ""


func _build_urgent_hover_card(parent: Control) -> void:
	_urgent_card = UIPaperGridFrame.new()
	_urgent_card.setup(_assets, _tb)
	_urgent_card.name = "UrgentHoverCard"
	_urgent_card.visible = false
	_urgent_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_urgent_card.custom_minimum_size = Vector2(float(URGENT_CARD_W_PX), 0.0)
	_urgent_card.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	parent.add_child(_urgent_card)
	var vb: VBoxContainer = _urgent_card.body_container()
	vb.add_theme_constant_override("separation", 6)
	_urgent_card_title = Label.new()
	_urgent_card_title.name = "UrgentCardTitle"
	_urgent_card_title.add_theme_font_override("font", _tb.bold_font())
	_urgent_card_title.add_theme_font_size_override("font_size", 16)
	_urgent_card_title.add_theme_color_override("font_color", URGENT_CARD_INK)
	vb.add_child(_urgent_card_title)
	for i in range(URGENT_CARD_MAX_ROWS + 1):
		var lbl := Label.new()
		lbl.name = "UrgentCardRow_%d" % i
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.add_theme_font_size_override("font_size", 14)
		lbl.add_theme_color_override("font_color", URGENT_CARD_SUB)
		_tb.apply_numeric_font(lbl)
		lbl.visible = false
		vb.add_child(lbl)
		_urgent_card_rows.append(lbl)


func _update_urgent_hover_card(port_id: String) -> void:
	if _urgent_card == null or _session == null:
		return
	if port_id == _urgent_card_port_id:
		return
	_urgent_card_port_id = port_id
	if port_id.is_empty():
		_urgent_card.visible = false
		return
	var data: Dictionary = _session.port_urgent_hover_card_data(port_id)
	_urgent_card_title.text = "%s　港口急單" % String(data.get("name_zh", ""))
	var rows: Array = data.get("rows", [])
	for i in range(_urgent_card_rows.size()):
		var lbl: Label = _urgent_card_rows[i]
		if i < mini(rows.size(), URGENT_CARD_MAX_ROWS):
			var rd: Dictionary = rows[i]
			var m_txt: String = String(rd.get("standing_mult_text", ""))
			var m_part: String = ("　%s" % m_txt) if not m_txt.is_empty() else ""
			lbl.text = "%s　收購 %s　%s%s　%s　%s" % [
				String(rd.get("name_zh", "")), String(rd.get("unit_price_text", "")), String(rd.get("qty_text", "")),
				m_part, String(rd.get("issuer_text", "")), String(rd.get("days_text", "")),
			]
			lbl.visible = true
		elif i == URGENT_CARD_MAX_ROWS and rows.size() > URGENT_CARD_MAX_ROWS:
			lbl.text = "另有 %d 筆急單" % (rows.size() - URGENT_CARD_MAX_ROWS)
			lbl.visible = true
		elif i == 0 and rows.is_empty():
			lbl.text = "本號船隊或商棧未駐留此港，急單明細尚無即時情報" if not bool(data.get("live", false)) else "本港目前無待辦急單"
			lbl.visible = true
		else:
			lbl.visible = false
	var vp_u: Vector2 = get_viewport_rect().size
	var max_uh: float = maxf(220.0, vp_u.y * 0.55) if vp_u.y > 0.0 else 420.0
	_urgent_card.fit_compact_to_width(float(URGENT_CARD_W_PX), max_uh)
	_place_urgent_card(port_id)
	_urgent_card.visible = true
	if UIMotion.is_instant():
		_urgent_card.modulate.a = 1.0
	else:
		_urgent_card.modulate.a = 0.0
		var fade: Tween = _urgent_card.create_tween()
		fade.tween_property(_urgent_card, "modulate:a", 1.0, URGENT_CARD_FADE_SEC)


func _place_urgent_card(port_id: String) -> void:
	var vp: Vector2 = get_viewport_rect().size
	var max_uh: float = maxf(220.0, vp.y * 0.55) if vp.y > 0.0 else 420.0
	var sz: Vector2 = _urgent_card.fit_compact_to_width(float(URGENT_CARD_W_PX), max_uh)
	var seal_rect: Rect2 = _map_canvas.urgent_seal_rect_of(port_id)
	var xf: Transform2D = _map_canvas.get_global_transform_with_canvas()
	var top_center: Vector2 = xf * (seal_rect.position + Vector2(seal_rect.size.x * 0.5, 0.0))
	var pos := Vector2(top_center.x - sz.x * 0.5, top_center.y - sz.y - URGENT_CARD_GAP_PX)
	var right_limit: float = vp.x - float(_assets.fleet_sidebar_width()) - URGENT_CARD_MARGIN_PX
	var top_limit: float = float(_assets.hud_topbar_height()) + URGENT_CARD_MARGIN_PX
	if pos.y < top_limit:
		var bottom_center: Vector2 = xf * (seal_rect.position + seal_rect.size)
		pos.y = bottom_center.y + URGENT_CARD_GAP_PX
	pos.x = clampf(pos.x, URGENT_CARD_MARGIN_PX, maxf(URGENT_CARD_MARGIN_PX, right_limit - sz.x))
	pos.y = clampf(pos.y, top_limit, maxf(top_limit, vp.y - sz.y - URGENT_CARD_MARGIN_PX))
	_urgent_card.position = pos


func urgent_hover_card() -> Control:
	return _urgent_card


func urgent_hover_card_port_id() -> String:
	return _urgent_card_port_id


const DEPARTURE_ANCHOR_RISE_PX: float = 52.0
var _camera_focus_tween: Tween = null


func _on_accounting_port_focus_requested(city_id: String) -> void:
	_focus_camera_smooth(city_id)
	if _map_canvas != null and _map_canvas.has_method("set_transient_highlight_node"):
		_map_canvas.call("set_transient_highlight_node", city_id)


func _focus_camera_smooth(node_id: String) -> void:
	if _session == null or _camera == null:
		return
	if _camera_focus_tween != null and _camera_focus_tween.is_valid():
		_camera_focus_tween.kill()
	var start_pos: Vector2 = _camera.position
	_set_camera_position(_session.node_pixel_pos(node_id))
	var end_pos: Vector2 = _camera.position
	if UIMotion.is_instant():
		return
	_camera.position = start_pos
	_camera_focus_tween = create_tween()
	_camera_focus_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_camera_focus_tween.tween_property(_camera, "position", end_pos, CAMERA_FOCUS_SEC)


func _on_accounting_modal_closed() -> void:
	if _active_modal_id == MODAL_ACCOUNTING:
		_active_modal_id = ""


func _on_market_modal_closed() -> void:
	if _active_modal_id == MODAL_MARKET_TRADE:
		_active_modal_id = ""


func _on_submodal_closed(modal_id: String) -> void:
	if _active_modal_id == modal_id:
		_active_modal_id = ""
	if modal_id == MODAL_NAVAL_COMBAT or modal_id == MODAL_BATTLE_REPORT:
		_sync_steward_combat_tag()
		if _active_modal_id != MODAL_NAVAL_COMBAT and _active_modal_id != MODAL_BATTLE_REPORT:
			_restore_speed_after_combat()


func _on_placeholder_modal_closed() -> void:
	if _placeholder_modal != null and _active_modal_id == _placeholder_modal.current_modal_id():
		_active_modal_id = ""


func _resolve_preferred_docked_fleet_id(port_id: String) -> String:
	if _session == null or not _session.is_ready() or port_id.is_empty():
		return ""
	var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""
	if not sel_fid.is_empty():
		var sel_fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid)
		if sel_fl != null and sel_fl.status == Fleet.STATUS_DOCKED and String(sel_fl.current_port_id) == port_id:
			return sel_fid
	var docked: Array = _session.docked_player_fleets_at(port_id)
	if not docked.is_empty():
		var first_fid: String = String((docked[0] as Fleet.FleetInstance).fleet_id)
		if _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(first_fid, true)
		return first_fid
	return ""


func _on_popup_warehouse_requested(port_id: String) -> void:
	if port_id.is_empty():
		return
	close_port_info_popup()
	var fid: String = _resolve_preferred_docked_fleet_id(port_id)
	open_warehouse_modal(port_id, fid)


func _on_modal_open_warehouse_requested(city_id: String) -> void:
	if city_id.is_empty():
		return
	close_port_info_popup()
	var fid: String = _resolve_preferred_docked_fleet_id(city_id)
	open_warehouse_modal(city_id, fid)


func _on_modal_city_build_requested(city_id: String, kind: String, sub_id: String) -> void:
	if city_id.is_empty():
		return
	close_active_modal()
	if _view_mode != VIEW_CITY or _current_city_id != city_id:
		enter_city_view(city_id)
	if _view_mode == VIEW_CITY and _current_city_id == city_id and _city_interior != null:
		_city_interior.enter_build_mode_with_selection(kind, sub_id)


func _on_warehouse_navigate_requested(modal_id: String, city_id: String) -> void:
	if modal_id.is_empty() or city_id.is_empty():
		return
	if modal_id == MODAL_MARKET_TRADE:
		var fid: String = _resolve_preferred_docked_fleet_id(city_id)
		var ch: String = GameSession.CHANNEL_MARKET_SHIP if not fid.is_empty() else GameSession.CHANNEL_MARKET_WH
		open_market_trade_modal(city_id, fid, ch)
		return
	if modal_id == MODAL_CITY_WAREHOUSE:
		var wh_fid: String = _resolve_preferred_docked_fleet_id(city_id)
		open_warehouse_modal(city_id, wh_fid)
		return
	open_exclusive_modal(modal_id, {"city_id": city_id})


func _on_popup_shipyard_requested(port_id: String) -> void:
	if port_id.is_empty():
		return
	close_port_info_popup()
	var fid: String = _resolve_preferred_docked_fleet_id(port_id)
	open_shipyard_modal(port_id, fid)


func _on_sidebar_shipyard_requested(port_id: String, fleet_id: String) -> void:
	if port_id.is_empty():
		return
	close_port_info_popup()
	open_shipyard_modal(port_id, fleet_id)


func _on_popup_yamen_requested(port_id: String) -> void:
	if port_id.is_empty():
		return
	close_port_info_popup()
	open_yamen_modal(port_id)


func _on_top_bar_broker_guild_requested() -> void:
	close_port_info_popup()
	open_broker_guild_modal("")


func _on_market_broker_guild_requested(good_id: String) -> void:
	open_broker_guild_modal(good_id, BrokerGuildModal.TAB_ARBITRAGE)


func _on_guild_open_autoroute_requested(buy_city_id: String, sell_city_id: String, good_id: String) -> void:
	var fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""
	if fid.is_empty() and _session != null:
		var pf: Array = _session.all_player_fleets()
		if not pf.is_empty():
			fid = (pf[0] as Fleet.FleetInstance).fleet_id
	open_auto_route_modal(fid)
	if _auto_route_modal != null and not buy_city_id.is_empty() and not sell_city_id.is_empty():
		_auto_route_modal.apply_shuttle_template(buy_city_id, sell_city_id, good_id, "")


func _on_guild_focus_port_requested(city_id: String) -> void:
	if city_id.is_empty():
		return
	close_active_modal()
	if _view_mode != VIEW_SEAMAP:
		return_to_seamap()
	_focus_camera_on_node(city_id)
	if _port_info_popup != null:
		_port_info_popup.open_for_port(city_id)


func _on_shipyard_fleet_sync(fleet_id: String) -> void:
	if _fleet_sidebar != null and not fleet_id.is_empty():
		_fleet_sidebar.select_fleet(fleet_id, true)


func _on_fleet_sidebar_selected(fleet_id: String) -> void:
	if _port_info_popup != null:
		_port_info_popup.set_selected_fleet_id(fleet_id)
	if _active_modal_id == MODAL_MARKET_TRADE:
		_market_context["fleet_id"] = fleet_id
		if _market_modal != null and _market_modal.visible:
			_market_modal.switch_fleet(fleet_id)
			_market_context["channel"] = _market_modal.current_channel()
	elif _active_modal_id == MODAL_CITY_WAREHOUSE:
		if _warehouse_modal != null and _warehouse_modal.visible:
			_warehouse_modal.sync_selected_fleet(fleet_id)
	elif _active_modal_id == MODAL_CITY_HOUSING:
		if _player_housing_modal != null and _player_housing_modal.visible:
			_player_housing_modal.sync_selected_fleet(fleet_id)
	elif _active_modal_id == MODAL_CITY_WORKSHOP:
		if _player_workshop_modal != null and _player_workshop_modal.visible:
			_player_workshop_modal.sync_selected_fleet(fleet_id)
	elif _active_modal_id == MODAL_SHIPYARD:
		if _shipyard_modal != null and _shipyard_modal.visible:
			_shipyard_modal.sync_selected_fleet(fleet_id)
	elif _active_modal_id == MODAL_DISPATCH_AUTOROUTE:
		if _auto_route_modal != null and _auto_route_modal.visible:
			_auto_route_modal.sync_selected_fleet(fleet_id)
	_sync_map_auto_route_preview(fleet_id)
	if _session != null and _session.is_ready() and _map_canvas != null and _view_mode == VIEW_SEAMAP:
		var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(fleet_id)
		if fl != null and fl.status == Fleet.STATUS_SAILING:
			var np: Array = _session.fleet_active_route_node_path(fl)
			if not np.is_empty():
				_map_canvas.set_highlighted_route(np, true)


func _sync_map_auto_route_preview(fleet_id: String = "") -> void:
	if _map_canvas == null or _session == null or not _session.is_ready():
		return
	var target_fid: String = fleet_id
	if target_fid.is_empty() and _fleet_sidebar != null:
		target_fid = _fleet_sidebar.selected_fleet_id()
	if target_fid.is_empty():
		target_fid = _session.player_initial_fleet_id()
	var loop_d: Dictionary = _session.fleet_auto_route_loop_paths(target_fid)
	if bool(loop_d.get("has_route", false)):
		_map_canvas.set_auto_route_loop(
			loop_d.get("legs", []) as Array,
			loop_d.get("stop_port_ids", PackedStringArray()) as PackedStringArray,
			bool(loop_d.get("enabled", false))
		)
	else:
		_map_canvas.clear_auto_route_loop()


func _on_sidebar_modal_requested(modal_id: String) -> void:
	open_exclusive_modal(modal_id)


func _on_sidebar_good_focused(good_id: String) -> void:
	if good_id.is_empty():
		return
	if _active_modal_id == MODAL_MARKET_TRADE and _market_modal != null and _market_modal.visible:
		_market_modal.select_good(good_id)
	if _session != null:
		show_toast("已聚焦貨物：%s" % _session.good_name_zh(good_id))


func handle_map_left_click(node_id: String, is_double_click: bool = false, badge_hit: Dictionary = {}, shift_held: bool = false) -> Dictionary:
	if _session == null or not _session.is_ready():
		return {"ok": false, "action": "not_ready"}
	var is_shift: bool = shift_held or Input.is_key_pressed(KEY_SHIFT)

	var is_player_hit: bool = not badge_hit.is_empty() and (String(badge_hit.get("kind", "")) == "player" or badge_hit.has("fleet_id"))
	if is_player_hit:
		var hit_nid: String = String(badge_hit.get("node_id", node_id))
		var target_fid: String = String(badge_hit.get("fleet_id", ""))
		if target_fid.is_empty() and not hit_nid.is_empty():
			var grp_p: Array = _session.fleets_by_discrete_node().get(hit_nid, {}).get("player_fleets", [])
			if not grp_p.is_empty():
				target_fid = String((grp_p[0] as Fleet.FleetInstance).fleet_id)
		if not target_fid.is_empty() and _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(target_fid, true)
			var sel_fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(target_fid)
			if _map_canvas != null:
				if sel_fl != null and sel_fl.status == Fleet.STATUS_SAILING:
					_map_canvas.set_highlighted_route(_session.fleet_active_route_node_path(sel_fl), true)
				else:
					_map_canvas.clear_highlighted_route()
		if _session.is_port_node(hit_nid):
			if is_double_click:
				if not _session.has_live_port_access(hit_nid):
					if _map_canvas != null:
						_map_canvas.set_selected_node(hit_nid)
					open_port_info_popup(hit_nid)
					show_toast("須有本號船隊停泊或已設商棧方可進入%s城內" % _session.node_name_zh(hit_nid))
					return {"ok": false, "action": "blocked_fog_of_war", "city_id": hit_nid}
				enter_city_view(hit_nid)
				return {"ok": true, "action": "enter_city", "city_id": hit_nid}
			if _map_canvas != null:
				_map_canvas.set_selected_node(hit_nid)
			open_port_info_popup(hit_nid)
		else:
			if _map_canvas != null:
				_map_canvas.set_selected_node(hit_nid)
			close_port_info_popup()
		return {"ok": true, "action": "select_player_fleet", "fleet_id": target_fid, "node_id": hit_nid}

	if node_id.is_empty():
		_pending_reroute_waypoints.clear()
		close_port_info_popup()
		if _map_canvas != null:
			_map_canvas.set_selected_node("")
			_map_canvas.clear_highlighted_route()
		return {"ok": true, "action": "clear"}

	if _session.is_port_node(node_id):
		if is_shift and not _pending_reroute_waypoints.is_empty():
			var sel_fid_p: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else _session.player_initial_fleet_id()
			var fl_p: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid_p) if not sel_fid_p.is_empty() else null
			if fl_p != null and fl_p.status == Fleet.STATUS_DOCKED and fl_p.current_port_id != null:
				var prev_np: PackedStringArray = _session.preview_route_nodes(String(fl_p.current_port_id), node_id, _pending_reroute_waypoints)
				if _map_canvas != null and not prev_np.is_empty():
					_map_canvas.set_highlighted_route(Array(prev_np), false)
				show_toast("已預覽繞航 %s（右鍵點擊目標港即可啟航）" % _session.node_name_zh(node_id))
				return {"ok": true, "action": "preview_reroute", "port_id": node_id, "waypoints": _pending_reroute_waypoints.duplicate()}
		if is_double_click:
			if not _session.has_live_port_access(node_id):
				if _map_canvas != null:
					_map_canvas.set_selected_node(node_id)
				open_port_info_popup(node_id)
				show_toast("須有本號船隊停泊或已設商棧方可進入%s城內" % _session.node_name_zh(node_id))
				return {"ok": false, "action": "blocked_fog_of_war", "city_id": node_id}
			enter_city_view(node_id)
			return {"ok": true, "action": "enter_city", "city_id": node_id}
		if _map_canvas != null:
			_map_canvas.set_selected_node(node_id)
		open_port_info_popup(node_id)
		return {"ok": true, "action": "open_port_popup", "port_id": node_id}

	# 海上要衝：按住 Shift 點選可加入／取消繞航經由點
	if is_shift:
		return _toggle_reroute_waypoint(node_id)

	# 海上航點節點：若該點有我方在航船隊，直接選中該隊並高亮航線
	close_port_info_popup()
	var wp_grp: Array = _session.fleets_by_discrete_node().get(node_id, {}).get("player_fleets", [])
	if not wp_grp.is_empty():
		var wp_fl: Fleet.FleetInstance = wp_grp[0]
		if _fleet_sidebar != null:
			_fleet_sidebar.select_fleet(wp_fl.fleet_id, true)
		if _map_canvas != null:
			_map_canvas.set_selected_node(node_id)
			_map_canvas.set_highlighted_route(_session.fleet_active_route_node_path(wp_fl), true)
		return {"ok": true, "action": "select_player_fleet", "fleet_id": wp_fl.fleet_id, "node_id": node_id}

	if _map_canvas != null:
		_map_canvas.set_selected_node(node_id)
		_map_canvas.clear_highlighted_route()
	return {"ok": true, "action": "select_waypoint", "node_id": node_id}


func _toggle_reroute_waypoint(node_id: String) -> Dictionary:
	var existing_idx: int = _pending_reroute_waypoints.find(node_id)
	var added: bool = false
	if existing_idx >= 0:
		_pending_reroute_waypoints.remove_at(existing_idx)
	else:
		_pending_reroute_waypoints.append(node_id)
		added = true
	var names: PackedStringArray = PackedStringArray()
	for wp_v in _pending_reroute_waypoints:
		names.append(_session.node_name_zh(String(wp_v)))
	var msg: String = (
		"已排定繞航要衝：%s（右鍵目標港啟航，點擊空白海面清除）" % "、".join(names)
		if not names.is_empty()
		else "已清除待繞航要衝"
	)
	show_toast(msg)
	if _map_canvas != null:
		_map_canvas.set_transient_highlight_node(node_id)
		var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else _session.player_initial_fleet_id()
		var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(sel_fid) if not sel_fid.is_empty() else null
		if fl != null and fl.status == Fleet.STATUS_DOCKED and fl.current_port_id != null and not _pending_reroute_waypoints.is_empty():
			var leg_prev: PackedStringArray = _session.preview_route_nodes(String(fl.current_port_id), String(_pending_reroute_waypoints[_pending_reroute_waypoints.size() - 1]), _pending_reroute_waypoints.slice(0, _pending_reroute_waypoints.size() - 1))
			if not leg_prev.is_empty():
				_map_canvas.set_highlighted_route(Array(leg_prev), false)
		else:
			_map_canvas.clear_highlighted_route()
	return {"ok": true, "action": "queue_waypoint" if added else "unqueue_waypoint", "node_id": node_id, "waypoints": _pending_reroute_waypoints.duplicate(), "message": msg}


func _is_player_auto_route_enabled(world: World, fleet_id: String) -> bool:
	if world == null or fleet_id.is_empty():
		return false
	var ar: Variant = world.get_player_auto_route(fleet_id)
	return ar != null and ar.has_method("enabled") and bool(ar.call("enabled"))


func _anchor_screen_for_node(node_id: String) -> Vector2:
	if _map_canvas == null or _session == null:
		return Vector2.INF
	var dest_world: Vector2 = _session.node_pixel_pos(node_id)
	return _map_canvas.get_global_transform_with_canvas() * dest_world - Vector2(0.0, DEPARTURE_ANCHOR_RISE_PX)


func _fleet_effective_stay_info(fl: Fleet.FleetInstance) -> Dictionary:
	var world: World = _session.world() if _session != null else null
	if fl == null or world == null or fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		return {"state_key": "ready", "label": "", "remaining_hours": 0}
	var cur_tick: int = world.current_tick()
	if fl.is_repairing(cur_tick):
		return {
			"state_key": "repair",
			"label": "船塢修繕中",
			"remaining_hours": maxi(1, fl.repair_complete_tick - cur_tick),
		}
	var origin_id: String = String(fl.current_port_id)
	var is_cp: bool = _session.is_chokepoint_node(origin_id)
	var eff_min_stay: int = 0 if is_cp else _session.port_min_stay_ticks()
	var zero_stay: bool = is_cp or bool(world.config().get("zero_port_stay_without_cargo", false))
	var earliest: int = fl.earliest_departure_tick(eff_min_stay, zero_stay)
	if cur_tick < earliest:
		var rem_h: int = maxi(1, earliest - cur_tick)
		var is_shallow: bool = (not is_cp) and _session.city_harbor_depth(origin_id) == "shallow"
		var is_lighterage: bool = (
			is_shallow
			and fl.has_deep_draft_ship
			and fl.min_depart_tick_floor > fl.arrived_tick + eff_min_stay
			and cur_tick < fl.min_depart_tick_floor
		)
		if is_lighterage:
			return {"state_key": "lighterage", "label": "駁船轉運中", "remaining_hours": rem_h}
		return {"state_key": "loading", "label": "靠港裝卸中", "remaining_hours": rem_h}
	return {"state_key": "ready", "label": "", "remaining_hours": 0}


func _estimate_lighterage_penalty(world: World, fl: Fleet.FleetInstance, dest_id: String) -> Dictionary:
	var out: Dictionary = {"extra_hours": 0, "fee_raw": 0}
	if world == null or fl == null or not _session.is_port_node(dest_id):
		return out
	var hlm: Variant = world.harbor_lighterage_manager()
	if hlm == null:
		return out
	var pen: Dictionary = hlm.estimate_arrival_penalty(fl.has_deep_draft_ship, fl.deep_draft_cargo_capacity, dest_id)
	out["extra_hours"] = int(pen.get("extra_ticks", 0))
	out["fee_raw"] = int(pen.get("fee_raw", 0))
	return out


func _preview_dispatch_any_node(fl: Fleet.FleetInstance, dest_id: String, waypoints: Array) -> Dictionary:
	var world: World = _session.world() if _session != null else null
	if world == null or fl == null or fl.current_port_id == null:
		return {"ok": false, "error": "route_unavailable"}
	var origin_id: String = String(fl.current_port_id)
	if origin_id == dest_id:
		return {"ok": false, "error": "same_node"}
	var mn: Variant = world.maritime_network()
	var sc: SeaChart = world.sea_chart()
	var r_res: Dictionary
	if mn != null:
		if not waypoints.is_empty():
			r_res = mn.route_via_waypoints(origin_id, dest_id, waypoints)
		else:
			r_res = mn.shortest_route_fast(origin_id, dest_id)
	else:
		if not waypoints.is_empty():
			r_res = sc.route_via_waypoints(origin_id, dest_id, waypoints)
		else:
			r_res = sc.shortest_route_any_node(origin_id, dest_id)
	if not bool(r_res.get("ok", false)):
		return r_res
	var route: Dictionary = r_res["route"]
	var eff_speed: PackedInt64Array = world.fleet_effective_speed(fl)
	var min_voy_t: int = int(world.config().get("min_voyage_ticks", 1))
	var vt_res: Dictionary = SeaChart.compute_voyage_ticks(route["total"], eff_speed, min_voy_t)
	if not bool(vt_res.get("ok", false)):
		return {"ok": false, "error": "voyage_calc_failed"}
	var pen: Dictionary = _estimate_lighterage_penalty(world, fl, dest_id)
	return {
		"ok": true,
		"voyage_ticks": int(vt_res["value"]),
		"lighterage_extra_ticks": int(pen["extra_hours"]),
		"lighterage_fee_raw": int(pen["fee_raw"]),
	}


func handle_map_right_click(node_id: String, shift_held: bool = false) -> Dictionary:
	if node_id.is_empty() or _session == null or not _session.is_ready():
		return {"ok": false, "action": "noop"}
	var is_shift: bool = shift_held or Input.is_key_pressed(KEY_SHIFT)

	# 保留 Shift + 右鍵於海上要衝排入繞航途經點
	if is_shift and _session.is_chokepoint_node(node_id):
		return _toggle_reroute_waypoint(node_id)

	var world: World = _session.world()
	var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else _session.player_initial_fleet_id()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(sel_fid) if not sel_fid.is_empty() else null
	if fl == null:
		var all_pf: Array = _session.all_player_fleets()
		if not all_pf.is_empty():
			fl = all_pf[0] as Fleet.FleetInstance
			sel_fid = fl.fleet_id
	if fl == null:
		return {"ok": false, "action": "noop"}

	var use_wps: Array = _pending_reroute_waypoints.duplicate()
	var dest_zh: String = _session.node_name_zh(node_id)

	# M3：航行中船隊右鍵全 31 節點一律進入中途改道確認（已廢除舊版有商棧開市捷徑）
	if fl.status == Fleet.STATUS_SAILING:
		if fl.in_combat:
			var cb_msg: String = "交戰中無法改道"
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			show_toast(cb_msg)
			return {"ok": false, "action": "blocked_in_combat", "node_id": node_id, "message": cb_msg}
		var rpv: Dictionary = _session.preview_player_fleet_reroute(fl.fleet_id, node_id, use_wps)
		if not bool(rpv.get("ok", false)):
			var blk_msg: String = "航路受阻，無法前往"
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			show_toast(blk_msg)
			return {"ok": false, "action": "reroute_blocked", "node_id": node_id, "message": blk_msg}
		var branch: String = String(rpv.get("chosen_branch", "forward"))
		var pivot_id: String = String(rpv.get("pivot_node_id", ""))
		var eta_ticks: int = int(rpv.get("eta_ticks", 1))
		var pauses_auto: bool = bool(rpv.get("pauses_auto_route", false))
		var r_pen: Dictionary = _estimate_lighterage_penalty(world, fl, node_id)
		var r_light_h: int = int(r_pen["extra_hours"])
		var r_light_raw: int = int(r_pen["fee_raw"])
		_pending_departure = {
			"mode": "reroute",
			"fleet_id": fl.fleet_id,
			"fleet_name": _session.fleet_display_name(fl),
			"origin": "",
			"origin_zh": "",
			"destination": node_id,
			"destination_zh": dest_zh,
			"waypoints": use_wps,
			"is_reroute": not use_wps.is_empty(),
			"chosen_branch": branch,
			"pivot_node_id": pivot_id,
			"pivot_node_zh": _session.node_name_zh(pivot_id) if not pivot_id.is_empty() else "前方節點",
			"voyage_ticks": eta_ticks,
			"voyage_text": _session.format_ticks_duration(eta_ticks),
			"lighterage_extra_hours": r_light_h,
			"lighterage_fee_raw": r_light_raw,
			"lighterage_fee_text": _session.format_money_raw(r_light_raw, GameSession.HUD_SILVER_DECIMALS),
			"pauses_auto_route": pauses_auto,
		}
		if _departure_confirm_popup != null:
			_departure_confirm_popup.open_popup(_pending_departure, _anchor_screen_for_node(node_id))
		return {
			"ok": true,
			"action": "confirm_reroute",
			"fleet_id": fl.fleet_id,
			"destination": node_id,
			"waypoints": use_wps,
			"chosen_branch": branch,
			"pivot_node_id": pivot_id,
			"eta_ticks": eta_ticks,
			"pauses_auto_route": pauses_auto,
		}

	if fl.status != Fleet.STATUS_DOCKED or fl.current_port_id == null:
		var st_msg: String = "%s目前不在港內停泊，無法立即派船前往%s" % [_session.fleet_display_name(fl), dest_zh]
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		show_toast(st_msg)
		return {"ok": false, "action": "blocked_not_docked", "message": st_msg}

	var cur_node: String = String(fl.current_port_id)
	# M1：右鍵點擊目前駐留節點
	if cur_node == node_id:
		if _session.is_port_node(node_id):
			open_market_trade_modal(node_id, fl.fleet_id, "market_ship")
			return {
				"ok": true,
				"action": "open_market",
				"channel": "market_ship",
				"port_id": node_id,
				"fleet_id": fl.fleet_id,
			}
		var cp_msg: String = "目前駐留於此要衝，右鍵其他港口或要衝即可拔錨"
		show_toast(cp_msg)
		return {"ok": false, "action": "chokepoint_current", "node_id": node_id, "message": cp_msg}

	if not fl.has_min_crew_to_depart:
		var crew_msg: String = "%s水手不足，無法出航前往%s，請先至酒館補齊水手" % [_session.fleet_display_name(fl), dest_zh]
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		show_toast(crew_msg)
		return {"ok": false, "action": "blocked_crew", "port_id": node_id, "fleet_id": fl.fleet_id, "message": crew_msg}

	var cur_tick: int = world.current_tick()
	# 船體損毀禁航（未在修繕中）
	if not fl.is_repairing(cur_tick) and world.fleet_requires_mandatory_repair(fl):
		var warn_msg: String = "船隊「%s」船體損毀過重，須先入塢修繕方能出航。\n\n請於右側船隊欄安排修繕（庫銀不足時可緊急賒修），修妥後即可拔錨。" % _session.fleet_display_name(fl)
		open_exclusive_modal(MODAL_DANGER_WARNING, {"message": warn_msg, "fleet_id": fl.fleet_id})
		return {"ok": false, "action": "blocked_red_hull", "port_id": node_id, "fleet_id": fl.fleet_id, "message": warn_msg}

	var pv: Dictionary = _preview_dispatch_any_node(fl, node_id, use_wps)
	if not bool(pv.get("ok", false)):
		var blk_msg2: String = "航路受阻，無法前往"
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		show_toast(blk_msg2)
		return {"ok": false, "action": "route_blocked", "node_id": node_id, "message": blk_msg2}

	var voy_ticks: int = int(pv.get("voyage_ticks", 0))
	var light_extra_h: int = int(pv.get("lighterage_extra_ticks", 0))
	var light_fee_raw: int = int(pv.get("lighterage_fee_raw", 0))
	var ar_enabled: bool = _is_player_auto_route_enabled(world, fl.fleet_id)
	var stay_info: Dictionary = _fleet_effective_stay_info(fl)
	var stay_key: String = String(stay_info.get("state_key", "ready"))

	# M2：靠港裝卸／駁船轉運／船塢修繕倒數中 -> 彈出明確 Toast 提示並開啟預約自動啟航確認框
	if stay_key != "ready":
		var act_lbl: String = String(stay_info.get("label", "作業中"))
		var rem_h: int = int(stay_info.get("remaining_hours", 1))
		if stay_key == "repair":
			show_toast("船隊維修中，尚餘 %d 小時" % rem_h)
		var q_msg: String = (
			"%s，尚餘 %d 小時。確認後將改為預約前往%s，於完成時自動啟航。" % [act_lbl, rem_h, dest_zh]
			if not fl.queued_destination_id.is_empty()
			else "%s，尚餘 %d 小時。確認後將於完成時自動啟航。" % [act_lbl, rem_h]
		)
		_pending_departure = {
			"mode": "queue",
			"fleet_id": fl.fleet_id,
			"fleet_name": _session.fleet_display_name(fl),
			"origin": cur_node,
			"origin_zh": _session.node_name_zh(cur_node),
			"destination": node_id,
			"destination_zh": dest_zh,
			"waypoints": use_wps,
			"is_reroute": not use_wps.is_empty(),
			"voyage_ticks": voy_ticks,
			"voyage_text": _session.format_ticks_duration(voy_ticks),
			"lighterage_extra_hours": light_extra_h,
			"lighterage_fee_raw": light_fee_raw,
			"lighterage_fee_text": _session.format_money_raw(light_fee_raw, GameSession.HUD_SILVER_DECIMALS),
			"can_depart_now": false,
			"cooldown_reason": stay_key,
			"remaining_hours": rem_h,
			"active_activity_label": act_lbl,
			"queue_message": q_msg,
			"pauses_auto_route": ar_enabled,
		}
		if _departure_confirm_popup != null:
			_departure_confirm_popup.open_popup(_pending_departure, _anchor_screen_for_node(node_id))
		return {
			"ok": true,
			"action": "confirm_queue",
			"fleet_id": fl.fleet_id,
			"origin": cur_node,
			"destination": node_id,
			"waypoints": use_wps,
			"voyage_ticks": voy_ticks,
			"lighterage_extra_hours": light_extra_h,
			"lighterage_fee_raw": light_fee_raw,
			"cooldown_reason": stay_key,
			"remaining_hours": rem_h,
			"message": q_msg,
		}

	# M1：可立即啟航
	_pending_departure = {
		"mode": "depart",
		"fleet_id": fl.fleet_id,
		"fleet_name": _session.fleet_display_name(fl),
		"origin": cur_node,
		"origin_zh": _session.node_name_zh(cur_node),
		"destination": node_id,
		"destination_zh": dest_zh,
		"waypoints": use_wps,
		"is_reroute": not use_wps.is_empty(),
		"voyage_ticks": voy_ticks,
		"voyage_text": _session.format_ticks_duration(voy_ticks),
		"lighterage_extra_hours": light_extra_h,
		"lighterage_fee_raw": light_fee_raw,
		"lighterage_fee_text": _session.format_money_raw(light_fee_raw, GameSession.HUD_SILVER_DECIMALS),
		"can_depart_now": true,
		"cooldown_reason": "",
		"remaining_hours": 0,
		"cooldown_message": "",
		"pauses_auto_route": ar_enabled,
	}

	var needs_confirm: bool = ar_enabled or light_fee_raw > 0 or light_extra_h > 0 or not use_wps.is_empty()
	if not needs_confirm:
		return confirm_pending_departure()

	if _departure_confirm_popup != null:
		_departure_confirm_popup.open_popup(_pending_departure, _anchor_screen_for_node(node_id))
	return {
		"ok": true,
		"action": "confirm_departure",
		"fleet_id": fl.fleet_id,
		"origin": cur_node,
		"destination": node_id,
		"waypoints": use_wps,
		"voyage_ticks": voy_ticks,
		"lighterage_extra_hours": light_extra_h,
		"lighterage_fee_raw": light_fee_raw,
		"can_depart_now": true,
		"cooldown_reason": "",
		"remaining_hours": 0,
		"pauses_auto_route": ar_enabled,
		"message": "",
	}


func confirm_pending_departure() -> Dictionary:
	if _pending_departure.is_empty() or _session == null or not _session.is_ready():
		return {"ok": false, "action": "noop", "message": "目前無待確認航次"}
	var pend: Dictionary = _pending_departure.duplicate(true)
	var mode: String = String(pend.get("mode", "depart"))
	var fid: String = String(pend.get("fleet_id", ""))
	var dest_id: String = String(pend.get("destination", ""))
	var cur_port: String = String(pend.get("origin", ""))
	var use_wps: Array = pend.get("waypoints", []) as Array
	var world: World = _session.world()
	var fl: Fleet.FleetInstance = world.fleet_registry().get_fleet(fid)
	if fl == null:
		cancel_pending_departure()
		return {"ok": false, "action": "depart_failed", "message": "找不到指定船隊"}

	if mode == "queue":
		var q_res: Dictionary = _session.queue_player_fleet_departure(fid, dest_id, use_wps)
		if not bool(q_res.get("ok", false)):
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			var q_err: String = "預約啟航失敗"
			if String(q_res.get("error", "")) == Fleet.ERR_HULL_TOO_DAMAGED:
				q_err = "船體損毀過重，須先入塢修繕"
			show_toast(q_err)
			return {"ok": false, "action": "queue_failed", "message": q_err}
		_pending_departure.clear()
		if _departure_confirm_popup != null:
			_departure_confirm_popup.close_popup(false)
		_pending_reroute_waypoints.clear()
		_resume_normal_speed_if_paused()
		refresh_ui()
		var q_ok_msg: String = "%s 已預約前往%s，將於作業完成後自動啟航" % [_session.fleet_display_name(fl), _session.node_name_zh(dest_id)]
		show_toast(q_ok_msg)
		return {
			"ok": true,
			"action": "queued",
			"fleet_id": fl.fleet_id,
			"origin": cur_port,
			"destination": dest_id,
			"waypoints": use_wps,
			"message": q_ok_msg,
		}

	if mode == "reroute":
		var rr_res: Dictionary = _session.reroute_player_sailing_fleet(fid, dest_id, use_wps)
		if not bool(rr_res.get("ok", false)):
			AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
			var rr_err: String = "交戰中無法改道" if String(rr_res.get("error", "")) == "fleet_in_combat" else "航路受阻，無法前往"
			show_toast(rr_err)
			return {"ok": false, "action": "reroute_failed", "message": rr_err}
		_pending_departure.clear()
		if _departure_confirm_popup != null:
			_departure_confirm_popup.close_popup(false)
		AudioSvc.play_sfx_static("SFX_Ship_Depart")
		_pending_reroute_waypoints.clear()
		var rr_np: Array = _session.fleet_active_route_node_path(fl)
		if _map_canvas != null and not rr_np.is_empty():
			_map_canvas.set_highlighted_route(rr_np, true)
		_last_player_fleet_statuses[fl.fleet_id] = Fleet.STATUS_SAILING
		_resume_normal_speed_if_paused()
		refresh_ui()
		var rr_msg: String = "%s 已改道前往%s" % [_session.fleet_display_name(fl), _session.node_name_zh(dest_id)]
		show_toast(rr_msg)
		return {
			"ok": true,
			"action": "rerouted",
			"fleet_id": fl.fleet_id,
			"destination": dest_id,
			"waypoints": use_wps,
			"node_path": rr_np,
			"message": rr_msg,
		}

	# mode == "depart"
	var cur_tick: int = world.current_tick()
	if not fl.is_repairing(cur_tick) and world.fleet_requires_mandatory_repair(fl):
		cancel_pending_departure()
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var rh_msg: String = "船體損毀過重，須先入塢修繕"
		show_toast(rh_msg)
		return {"ok": false, "action": "blocked_red_hull", "message": rh_msg}
	var stay_c: Dictionary = _fleet_effective_stay_info(fl)
	var stay_k: String = String(stay_c.get("state_key", "ready"))
	if stay_k != "ready":
		var rem_h: int = int(stay_c.get("remaining_hours", 1))
		var stay_msg: String = "%s %s，尚餘 %d 小時方可離港" % [_session.fleet_display_name(fl), String(stay_c.get("label", "作業中")), rem_h]
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		show_toast(stay_msg)
		return {"ok": false, "action": "blocked_cooldown", "reason": stay_k, "remaining_hours": rem_h, "message": stay_msg}

	var pv: Dictionary = _preview_dispatch_any_node(fl, dest_id, use_wps)
	var dep_res: Dictionary = world.player_depart_fleet(fl.fleet_id, dest_id, use_wps)
	if not bool(dep_res.get("ok", false)):
		AudioSvc.play_sfx_static("SFX_UI_BlockedWood")
		var err_s: String = String(dep_res.get("error", "出航失敗"))
		show_toast(err_s)
		return {"ok": false, "action": "depart_failed", "message": err_s}

	if _is_player_auto_route_enabled(world, fl.fleet_id):
		world.pause_player_auto_route(fl.fleet_id)

	_pending_departure.clear()
	if _departure_confirm_popup != null:
		_departure_confirm_popup.close_popup(false)
	AudioSvc.play_sfx_static("SFX_Ship_Depart")
	_pending_reroute_waypoints.clear()

	var route_np: Array = _session.fleet_active_route_node_path(fl)
	if _map_canvas != null and not route_np.is_empty():
		_map_canvas.set_highlighted_route(route_np, true)
	if dest_id != _session.player_home_port_id():
		_guide_departed_once = true
	_last_player_fleet_statuses[fl.fleet_id] = Fleet.STATUS_SAILING
	_last_player_fleet_queued_dests[fl.fleet_id] = ""
	_resume_normal_speed_if_paused()
	refresh_ui()
	_refresh_first_voyage_guide()
	var voy_ticks: int = int(pv.get("voyage_ticks", 0))
	var dep_msg: String = "%s 已拔錨%s%s（預計航程 %s）" % [
		_session.fleet_display_name(fl),
		"繞航 " if not use_wps.is_empty() else "直航 ",
		_session.node_name_zh(dest_id),
		_session.format_ticks_duration(voy_ticks),
	]
	if int(pv.get("lighterage_extra_ticks", 0)) > 0:
		dep_msg += "，含淺港駁船轉運，加時 %d 小時" % int(pv.get("lighterage_extra_ticks", 0))
	show_toast(dep_msg)
	return {
		"ok": true,
		"action": "departed",
		"fleet_id": fl.fleet_id,
		"origin": cur_port,
		"destination": dest_id,
		"waypoints": use_wps,
		"node_path": route_np,
		"voyage_ticks": voy_ticks,
		"message": dep_msg,
	}


func cancel_pending_departure() -> void:
	_pending_departure.clear()
	if _departure_confirm_popup != null:
		_departure_confirm_popup.close_popup(false)


func is_departure_confirm_open() -> bool:
	return _departure_confirm_popup != null and _departure_confirm_popup.visible


func get_departure_confirm_popup() -> DepartureConfirmPopup:
	return _departure_confirm_popup


func _is_system_overlay_open() -> bool:
	var sm_open: bool = _system_menu_modal != null and _system_menu_modal.visible
	var sl_open: bool = _save_load_modal != null and _save_load_modal.visible
	return sm_open or sl_open


func is_any_upper_modal_open() -> bool:
	return _is_system_overlay_open() or (not _active_modal_id.is_empty()) or is_departure_confirm_open() or _is_auto_route_unsaved_open()


func capture_ui_view_state() -> Dictionary:
	var sel_fid: String = _fleet_sidebar.selected_fleet_id() if _fleet_sidebar != null else ""
	if sel_fid.is_empty() and _session != null:
		sel_fid = _session.player_initial_fleet_id()
	var foc_pid: String = ""
	if _view_mode == VIEW_CITY and not _current_city_id.is_empty():
		foc_pid = _current_city_id
	elif _port_info_popup != null and _port_info_popup.visible:
		foc_pid = _port_info_popup.current_port_id()
	if foc_pid.is_empty() and _session != null:
		foc_pid = _session.player_home_port_id()
	var cam_d: Dictionary = {}
	if _camera != null:
		cam_d = {
			"x": int(round(_camera.position.x)),
			"y": int(round(_camera.position.y)),
			"zoom_milli": int(round(_camera.zoom.x * 1000.0)),
		}
	return {
		"selected_fleet_id": sel_fid,
		"focused_port_id": foc_pid,
		"camera": cam_d,
	}


func _apply_loaded_view_state() -> void:
	if _session == null or not _session.is_ready():
		return
	_guide_dismissed = false
	if _session.has_method("get_founding_booklet_state_summary"):
		var fb_st: Dictionary = _session.get_founding_booklet_state_summary()
		_guide_dismissed = bool(fb_st.get("collapsed", false))
	_guide_active = true
	if _guide_bar != null:
		_guide_bar.visible = (_view_mode == VIEW_SEAMAP)
		_refresh_first_voyage_guide()
	var hints: Dictionary = _session.view_state_hints()
	var cam_v: Variant = hints.get("camera", {})
	var has_saved_cam: bool = cam_v is Dictionary and not (cam_v as Dictionary).is_empty()
	if has_saved_cam:
		var cam: Dictionary = cam_v as Dictionary
		if cam.has("zoom_milli"):
			_apply_zoom(float(int(cam["zoom_milli"])) / 1000.0)
		if cam.has("x") and cam.has("y"):
			_set_camera_position(Vector2(float(int(cam["x"])), float(int(cam["y"]))))
		else:
			_focus_camera_on_node(_session.player_home_port_id())
	else:
		_focus_camera_on_node(_session.player_home_port_id())

	var world_ref: World = _session.world()
	if world_ref != null and _fleet_sidebar != null:
		var sel_fid: String = String(hints.get("selected_fleet_id", ""))
		var target_fid: String = ""
		if not sel_fid.is_empty() and world_ref.fleet_registry().get_fleet(sel_fid) != null:
			target_fid = sel_fid
		else:
			var init_fid: String = _session.player_initial_fleet_id()
			if not init_fid.is_empty() and world_ref.fleet_registry().get_fleet(init_fid) != null:
				target_fid = init_fid
		if not target_fid.is_empty() and (has_saved_cam or target_fid != _fleet_sidebar.selected_fleet_id()):
			_fleet_sidebar.select_fleet(target_fid, has_saved_cam)


func open_system_menu() -> void:
	if _save_load_modal != null and _save_load_modal.visible:
		_save_load_modal.visible = false
	if _session != null and _saved_speed_before_sys_menu < 0:
		_saved_speed_before_sys_menu = _session.sim_speed()
		_session.set_sim_speed(0)
		if _top_bar != null:
			_top_bar.refresh(_session)
	if _system_menu_modal != null:
		if _session != null and _session.is_ready():
			_system_menu_modal.set_world_seed(_session.effective_seed())
			if _system_menu_modal.has_method("set_rival_summary") and _session.has_method("get_rival_setup_summary"):
				_system_menu_modal.set_rival_summary(_session.get_rival_setup_summary())
		_system_menu_modal.open_modal()


func close_system_menu(restore_speed: bool = true) -> void:
	if _system_menu_modal != null:
		_system_menu_modal.close_modal()
	if _save_load_modal != null:
		_save_load_modal.visible = false
	if restore_speed and _saved_speed_before_sys_menu >= 0 and _session != null:
		_session.set_sim_speed(_saved_speed_before_sys_menu)
		if _top_bar != null:
			_top_bar.refresh(_session)
	_saved_speed_before_sys_menu = -1


func open_save_load_modal(mode: String) -> void:
	if _session != null and _saved_speed_before_sys_menu < 0:
		_saved_speed_before_sys_menu = _session.sim_speed()
		_session.set_sim_speed(0)
		if _top_bar != null:
			_top_bar.refresh(_session)
	if _system_menu_modal != null:
		_system_menu_modal.visible = false
	if _save_load_modal != null:
		_save_load_modal.open_modal(mode, _session, capture_ui_view_state(), true)


func _on_save_load_modal_closed() -> void:
	if _system_menu_modal != null:
		_system_menu_modal.open_modal()


func _format_slot_zh(slot_id: String) -> String:
	if slot_id.begins_with("auto_"):
		return "自動卷宗 %s" % slot_id.trim_prefix("auto_")
	if slot_id.begins_with("slot_"):
		return "手動卷宗 %s" % slot_id.trim_prefix("slot_")
	return slot_id


func _on_in_game_save_completed(slot_id: String, res: Dictionary) -> void:
	if _save_load_modal != null and bool(res.get("integrity_ok", true)):
		_save_load_modal.visible = false
		close_system_menu(true)
	var slot_zh: String = _format_slot_zh(slot_id)
	if not bool(res.get("integrity_ok", true)):
		var warn_zh: String = String(res.get("integrity_warning_zh", "五大守恆與會計紅線告警"))
		show_toast("已寫入%s，但偵測到帳務異常：%s" % [slot_zh, warn_zh], OPENING_TOAST_DURATION_SEC * 1.2)
	else:
		show_toast("已儲存進度至%s" % slot_zh)


func _resume_normal_speed_if_paused() -> void:
	if _session != null and _session.is_ready() and _session.sim_speed() == 0:
		_session.set_sim_speed(1)
		if _top_bar != null:
			_top_bar.refresh(_session)


func _sync_known_player_battles() -> void:
	_known_player_battle_ids.clear()
	if _session == null or not _session.is_ready():
		return
	for bid_v in _session.player_active_battle_ids():
		_known_player_battle_ids[String(bid_v)] = true


func _check_new_player_battles() -> void:
	if _session == null or not _session.is_ready():
		return
	var cur_ids: Array = _session.player_active_battle_ids()
	var new_bid: String = ""
	var next_known: Dictionary = {}
	for bid_v in cur_ids:
		var bid: String = String(bid_v)
		next_known[bid] = true
		if new_bid.is_empty() and not _known_player_battle_ids.has(bid):
			new_bid = bid
	_known_player_battle_ids = next_known
	if new_bid.is_empty():
		return
	var v: Dictionary = _session.naval_combat_view(new_bid)
	var is_auto_del: bool = bool(v.get("auto_delegate", false))
	var allow_auto_cont: bool = SystemMenuModal.read_combat_auto_continue_setting() and is_auto_del
	if not allow_auto_cont:
		# 船隊遇襲瞬間記錄戰前倍速並自動暫停時間，同步頂欄流速按鈕，鳴笛通知玩家指揮
		if _saved_speed_before_combat < 0:
			_saved_speed_before_combat = _session.sim_speed()
		if _session.sim_speed() > 0:
			_session.set_sim_speed(0)
		if _top_bar != null:
			_top_bar.set_combat_paused_prev_speed(_saved_speed_before_combat)
			_top_bar.refresh(_session)
	AudioSvc.play_sfx_static("SFX_Notice_Alert")
	_sync_steward_combat_tag()
	if _notice_feed != null:
		_notice_feed.refresh()
	var msg: String = "我方船隊遭遇海寇襲擊，已自動暫停時間，請點擊左下戰況籤指揮應戰"
	if bool(v.get("ok", false)):
		var fleet_nm: String = String(v.get("fleet_name", "我方船隊"))
		var pirate_nm: String = String(v.get("pirate_name", "海寇"))
		if allow_auto_cont:
			msg = "緊急軍報：%s 遭遇%s襲擊，已由副官代管並繼續航行" % [fleet_nm, pirate_nm]
		else:
			msg = "緊急軍報：%s 遭遇%s襲擊，已交戰暫停時間，請立即指揮應戰" % [fleet_nm, pirate_nm]
	show_toast(msg, OPENING_TOAST_DURATION_SEC)


func _sync_known_ready_ship_orders() -> void:
	_known_ready_ship_orders.clear()
	if _session == null or not _session.is_ready():
		return
	for od_v in _session.ready_player_ship_orders():
		var od: Dictionary = od_v as Dictionary
		var oid: String = String(od.get("order_id", ""))
		if not oid.is_empty():
			_known_ready_ship_orders[oid] = true


func _check_new_ready_ship_orders() -> void:
	if _session == null or not _session.is_ready():
		return
	var next_known: Dictionary = {}
	var newly_ready: Array = []
	for od_v in _session.ready_player_ship_orders():
		var od: Dictionary = od_v as Dictionary
		var oid: String = String(od.get("order_id", ""))
		if oid.is_empty():
			continue
		next_known[oid] = true
		if not _known_ready_ship_orders.has(oid):
			newly_ready.append(od)
	_known_ready_ship_orders = next_known
	_refresh_persistent_alert_badges()
	if newly_ready.is_empty():
		return
	var first_od: Dictionary = newly_ready[0] as Dictionary
	var msg: String = "新船竣工：%s的「%s」已完工，請前往船塢領船" % [
		String(first_od.get("port_name_zh", "")),
		String(first_od.get("ship_type_name_zh", "")),
	]
	if newly_ready.size() > 1:
		msg = "新船竣工：%s的「%s」等 %d 艘已完工，請前往船塢領船" % [
			String(first_od.get("port_name_zh", "")),
			String(first_od.get("ship_type_name_zh", "")),
			newly_ready.size(),
		]
	AudioSvc.play_sfx_static("SFX_Notice_Alert")
	show_toast(msg, OPENING_TOAST_DURATION_SEC)


func _on_in_game_load_completed(slot_id: String, res: Dictionary) -> void:
	if _save_load_modal != null:
		_save_load_modal.visible = false
	if _system_menu_modal != null:
		_system_menu_modal.visible = false
	_saved_speed_before_sys_menu = -1
	_saved_speed_before_combat = -1
	close_active_modal()
	close_port_info_popup()
	if _view_mode != VIEW_SEAMAP:
		return_to_seamap()
	_last_autosave_day = maxi(0, _current_world_day())
	_last_accounting_refresh_day = -1
	_sync_known_player_battles()
	_sync_known_ready_ship_orders()
	refresh_ui()
	_apply_loaded_view_state()
	if _top_bar != null:
		_top_bar.refresh(_session)
	var slot_zh: String = _format_slot_zh(slot_id)
	if not bool(res.get("integrity_ok", true)):
		var warn_zh: String = String(res.get("integrity_warning_zh", "五大守恆與會計紅線告警"))
		show_toast("已讀取%s（帳務提醒：%s）" % [slot_zh, warn_zh], OPENING_TOAST_DURATION_SEC * 1.2)
	else:
		show_toast("已讀取存檔：%s" % slot_zh)


func _format_tick_warning_zh(raw_warn: String) -> String:
	if _session == null or _session.world() == null:
		return raw_warn
	if raw_warn.begins_with("fleet="):
		var colon_i: int = raw_warn.find(": ")
		if colon_i > 6:
			var fid: String = raw_warn.substr(6, colon_i - 6)
			var body: String = raw_warn.substr(colon_i + 2)
			var fl: Fleet.FleetInstance = _session.world().fleet_registry().get_fleet(fid)
			if fl == null:
				return ""
			if fl.owner_account_ref.size() <= Fleet.ACCT_TYPE_POS or String(fl.owner_account_ref[Fleet.ACCT_TYPE_POS]).to_upper() != "PLAYER":
				return ""
			var fl_name: String = _session.fleet_display_name(fl)
			if "queued departure to " in body and "cancelled" in body:
				var after_to: String = body.substr(body.find("queued departure to ") + 20)
				var sp_i: int = after_to.find(" ")
				var dest_id: String = after_to.substr(0, sp_i) if sp_i > 0 else after_to
				var dest_zh: String = _session.node_name_zh(dest_id)
				if "hull red zone" in body:
					return "%s 預約前往%s已取消：船體損毀過重，須先入塢修繕" % [fl_name, dest_zh]
				if "insufficient crew" in body:
					return "%s 預約前往%s已取消：水手不足，無法啟航" % [fl_name, dest_zh]
				return "%s 預約前往%s已取消，請重新指派航向" % [fl_name, dest_zh]
			var low_b: String = body.to_lower()
			if low_b.begins_with("auto_route error") or low_b.begins_with("auto_route depart error"):
				if "hull" in low_b:
					return "%s 航務提醒：船體損壞過重無法離港，請先入塢修繕" % fl_name
				if "crew" in low_b:
					return "%s 航務提醒：水手不足無法離港，請先至酒館補員" % fl_name
				if "valueerror" in low_b:
					return "%s 航務提醒：自動航線零頭數量或參數異常，請點擊「診斷改線」檢視" % fl_name
				return "%s 航務提醒：自動航線執行異常已暫停，請點擊「診斷改線」檢視" % fl_name
			return "%s 航務提醒：%s" % [fl_name, body]
	return ""


func _surface_last_tick_warnings() -> void:
	if _session == null or not _session.is_ready() or _session.world() == null:
		return
	var warns: Array = _session.world().last_tick_warnings()
	for w_v in warns:
		var zh: String = _format_tick_warning_zh(String(w_v))
		if not zh.is_empty():
			show_toast(zh, OPENING_TOAST_DURATION_SEC * 0.65)


func _handle_tick_result(adv: Dictionary) -> void:
	if bool(adv.get("advanced", false)):
		refresh_ui()
		_check_new_player_battles()
		_check_new_ready_ship_orders()
		_surface_last_tick_warnings()
	if bool(adv.get("day_completed", false)):
		var completed_day: int = int(adv.get("completed_day_index", -1))
		var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
		var interval_d: int = maxi(1, save_mgr.autosave_interval_days()) if save_mgr != null else 30
		if completed_day > 0 and (completed_day % interval_d) == 0 and completed_day != _last_autosave_day:
			_last_autosave_day = completed_day
			var auto_res: Dictionary = trigger_autosave_now()
			if bool(auto_res.get("ok", false)):
				show_toast("已自動保存月初帳冊進度")
		if completed_day >= GameSession.FIVE_YEAR_REVIEW_DAY and _session != null and not _session.has_shown_five_year_review():
			_session.mark_five_year_review_shown()
			open_five_year_review_modal()


func trigger_autosave_now(saved_unix_sec: int = 0, force_sync: bool = false) -> Dictionary:
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	if save_mgr == null or _session == null or not _session.is_ready():
		return {"ok": false, "error": "尚無可自動存檔的遊戲進度"}
	if force_sync:
		return save_mgr.save_autosave(_session, capture_ui_view_state(), saved_unix_sec)
	return save_mgr.save_autosave_async(_session, capture_ui_view_state(), saved_unix_sec)


func step_tick_with_hooks() -> Dictionary:
	if _session == null or not _session.is_ready():
		return {"ok": false, "advanced": false, "error": "遊戲尚未載妥"}
	var adv: Dictionary = _session.step_tick()
	_handle_tick_result(adv)
	return adv


func _exit_tree() -> void:
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	if save_mgr != null:
		save_mgr.wait_for_pending_autosave()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and _session != null:
		_session.flush_ai_audit_logger()


func _on_return_to_menu() -> void:
	if _session != null:
		_session.flush_ai_audit_logger()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	if save_mgr != null:
		save_mgr.wait_for_pending_autosave()
	UiRegistry.set_session(null)
	if is_inside_tree() and get_tree() != null and get_tree().current_scene != null:
		get_tree().change_scene_to_file(MAIN_MENU_SCENE_PATH)


func _on_quit_game() -> void:
	if _session != null:
		_session.flush_ai_audit_logger()
	var save_mgr: SaveSlotManager = UiRegistry.get_save_manager()
	if save_mgr != null:
		save_mgr.wait_for_pending_autosave()
	if is_inside_tree() and get_tree() != null:
		get_tree().quit()


func get_session() -> GameSession:
	return _session


func get_camera() -> Camera2D:
	return _camera


func get_top_bar() -> TopHudBar:
	return _top_bar


func get_map_canvas() -> SeaMapCanvas:
	return _map_canvas


func get_port_info_popup() -> PortInfoPopup:
	return _port_info_popup


func get_fleet_sidebar() -> FleetSidebar:
	return _fleet_sidebar


func get_modal_stage() -> Control:
	return _modal_stage


func get_placeholder_modal() -> Control:
	return _placeholder_modal


func get_system_menu_modal() -> SystemMenuModal:
	return _system_menu_modal


func get_save_load_modal() -> SaveLoadModal:
	return _save_load_modal


func get_danger_warning_plaque() -> Control:
	return _danger_plaque


func get_city_view_slot() -> Control:
	return _city_view_slot


func get_city_interior() -> CityInteriorView:
	return _city_interior


func get_market_modal() -> MarketTradeModal:
	return _market_modal


func get_accounting_modal() -> AccountingModal:
	return _accounting_modal


func get_city_info_modal() -> CityInfoModal:
	return _city_info_modal


func get_player_housing_modal() -> PlayerHousingModal:
	return _player_housing_modal


func get_player_workshop_modal() -> PlayerWorkshopModal:
	return _player_workshop_modal


func get_warehouse_modal() -> WarehouseModal:
	return _warehouse_modal


func get_shipyard_modal() -> ShipyardModal:
	return _shipyard_modal


func get_auto_route_modal() -> AutoRouteModal:
	return _auto_route_modal


func get_yamen_modal() -> YamenTreasuryModal:
	return _yamen_modal


func get_naval_combat_modal() -> NavalCombatModal:
	return _naval_combat_modal


func get_tavern_modal() -> TavernModal:
	return _tavern_modal


func get_battle_report_modal() -> BattleReportModal:
	return _battle_report_modal


func get_notice_feed() -> NotificationFeed:
	return _notice_feed


func get_combat_tag() -> Control:
	if _notice_feed != null and _notice_feed.has_method("get_combat_status_button"):
		var btn: Control = _notice_feed.get_combat_status_button() as Control
		if btn != null:
			return btn
	return _combat_tag


func get_broker_guild_modal() -> BrokerGuildModal:
	return _broker_guild_modal


func get_trade_circle_permit_modal() -> TradeCirclePermitModal:
	return _trade_circle_permit_modal


func get_toast_panel() -> PanelContainer:
	return _toast_panel


func is_calibration_bar_visible() -> bool:
	return _cal_bar != null and _cal_bar.visible


static func is_dev_console_hotkey_event(event: InputEvent) -> bool:
	if not (event is InputEventKey):
		return false
	var k: InputEventKey = event as InputEventKey
	if not k.pressed or k.echo:
		return false
	if k.ctrl_pressed or k.alt_pressed or k.meta_pressed:
		return false
	return (
		k.keycode == KEY_QUOTELEFT
		or k.physical_keycode == KEY_QUOTELEFT
		or k.unicode == 0x60
		or k.unicode == 0xFF40
	)


func _is_text_input_focused() -> bool:
	if not is_inside_tree() or get_viewport() == null:
		return false
	var focused: Control = get_viewport().gui_get_focus_owner()
	return focused != null and (focused is LineEdit or focused is TextEdit)


func toggle_dev_console_panel() -> void:
	if _dev_console_panel == null or _session == null or not _session.is_dev_console_allowed():
		return
	_dev_console_panel.toggle_panel()


func get_dev_console_panel() -> DevConsolePanel:
	return _dev_console_panel


func _on_dev_advance_days_requested(days: int) -> void:
	if _session == null or not _session.is_ready() or not _session.is_dev_console_allowed():
		return
	var tpd: int = maxi(1, _session.ticks_per_day())
	var total_ticks: int = maxi(1, days) * tpd
	var completed: int = 0
	var err_msg: String = ""
	_suppress_dev_panel_refresh = true
	for _i in range(total_ticks):
		var adv: Dictionary = step_tick_with_hooks()
		if not bool(adv.get("ok", false)):
			err_msg = String(adv.get("error", "推進時刻失敗"))
			break
		completed += 1
	_suppress_dev_panel_refresh = false
	refresh_ui()
	if _accounting_modal != null and _accounting_modal.visible:
		_last_accounting_refresh_day = _current_world_day()
		_accounting_modal.refresh()
	if _dev_console_panel != null and _dev_console_panel.visible:
		_dev_console_panel.refresh()
		if err_msg.is_empty():
			_dev_console_panel.set_status_message("已快進 +%d 日（共 %d ticks）" % [days, completed], true)
		else:
			_dev_console_panel.set_status_message("快進中斷：%s" % err_msg, false)
	if err_msg.is_empty():
		show_toast("開發者測試：已快進 +%d 日（%d ticks）" % [days, completed])
	else:
		show_toast("快進中斷：%s" % err_msg)


const GUIDE_BOTTOM_MARGIN_PX: float = 14.0
const GUIDE_DONE_COLOR := Color("#EAD09E")
const GUIDE_TODO_COLOR := Color("#EDE4D3")


func _build_first_voyage_guide(hud_root: Control, _top_h: float) -> void:
	var sb_w: float = float(_assets.fleet_sidebar_width()) if _assets != null else 320.0
	var right_margin: float = sb_w + 18.0
	_guide_bar = FoundingBookletPanel.new()
	_guide_bar.setup(_assets, _tb)
	_guide_bar.visible = false
	_guide_bar.anchor_left = 1.0
	_guide_bar.anchor_right = 1.0
	_guide_bar.anchor_top = 1.0
	_guide_bar.anchor_bottom = 1.0
	_guide_bar.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_guide_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_guide_bar.offset_left = -right_margin
	_guide_bar.offset_right = -right_margin
	_guide_bar.offset_top = -GUIDE_BOTTOM_MARGIN_PX
	_guide_bar.offset_bottom = -GUIDE_BOTTOM_MARGIN_PX
	_guide_bar.collapse_changed.connect(func(col: bool) -> void:
		_guide_dismissed = col
		if _session != null:
			_session.set_founding_booklet_collapsed(col)
			_guide_bar.apply_data(_session.evaluate_founding_booklet(true))
	)
	_guide_bar.volume_changed.connect(func(vol: int) -> void:
		if _session != null and _session.set_founding_booklet_active_volume(vol):
			_guide_bar.apply_data(_session.evaluate_founding_booklet(true))
	)
	hud_root.add_child(_guide_bar)
	if _modal_stage != null:
		hud_root.move_child(_guide_bar, _modal_stage.get_index())
	_guide_step_lbls.clear()
	_guide_close_btn = _guide_bar.find_child("BtnCloseFirstVoyageGuide", true, false) as Button


func _owner_matches_player(owner_v: Variant, p_ref: Array) -> bool:
	if not (owner_v is Array) or p_ref.size() < 2:
		return false
	var ow: Array = owner_v as Array
	return ow.size() >= 2 and String(ow[0]) == String(p_ref[0]) and String(ow[1]) == String(p_ref[1])


func _extract_owner_account(item_v: Variant) -> Variant:
	if item_v is Dictionary:
		return (item_v as Dictionary).get("owner_account", [])
	if item_v is Object:
		var obj: Object = item_v as Object
		if obj.has_method("get"):
			var v: Variant = obj.get("owner_account")
			if v is Array:
				return v
		if obj.has_method("owner_account"):
			return obj.call("owner_account")
	return []


func _should_guide_auto_dismiss() -> bool:
	return false


func _persist_guide_dismissed() -> void:
	if _session == null:
		return
	if _session.has_method("set_founding_booklet_collapsed"):
		_session.set_founding_booklet_collapsed(true)
	if _session.has_method("dismiss_first_voyage_guide"):
		_session.call("dismiss_first_voyage_guide")
	elif _session.has_method("set_guide_dismissed"):
		_session.call("set_guide_dismissed", true)


func _activate_first_voyage_guide() -> void:
	if _guide_bar == null or _session == null or not _session.is_ready():
		return
	_guide_active = true
	var fb_d: Dictionary = _session.evaluate_founding_booklet(true)
	_guide_dismissed = bool(fb_d.get("collapsed", false))
	_guide_bar.visible = (_view_mode == VIEW_SEAMAP)
	_guide_bar.apply_data(fb_d)
	_sync_guide_steps_from_data(fb_d)


func _sync_guide_steps_from_data(fb_d: Dictionary) -> void:
	var v1: Array = fb_d.get("vol1_rows", []) as Array
	for i in range(4):
		_guide_step_done[i] = (i < v1.size()) and bool((v1[i] as Dictionary).get("achieved", false))


func _refresh_first_voyage_guide() -> void:
	if not _guide_active or _guide_bar == null or _session == null or not _session.is_ready():
		return
	var modal_open: bool = (_naval_combat_modal != null and _naval_combat_modal.visible) or (not _active_modal_id.is_empty())
	_guide_bar.visible = (_view_mode == VIEW_SEAMAP) and (not modal_open)
	if not _guide_bar.visible:
		return
	var fb_d: Dictionary = _session.evaluate_founding_booklet(false)
	_guide_dismissed = bool(fb_d.get("collapsed", false))
	_guide_bar.apply_data(fb_d)
	_sync_guide_steps_from_data(fb_d)


func toggle_founding_booklet(collapsed: bool) -> void:
	_guide_dismissed = collapsed
	if _session != null:
		_session.set_founding_booklet_collapsed(collapsed)
	if _guide_bar != null:
		_guide_bar.apply_data(_session.evaluate_founding_booklet(true) if _session != null else {"collapsed": collapsed})


func dismiss_first_voyage_guide() -> void:
	toggle_founding_booklet(true)
	_persist_guide_dismissed()


func get_first_voyage_guide_bar() -> Control:
	return _guide_bar


func first_voyage_guide_state() -> Dictionary:
	var fb_d: Dictionary = _session.get_founding_booklet_state_summary() if (_session != null and _session.is_ready()) else {}
	return {
		"active": _guide_active,
		"dismissed": _guide_dismissed,
		"collapsed": _guide_bar.is_collapsed() if _guide_bar != null else _guide_dismissed,
		"visible": _guide_bar != null and _guide_bar.visible,
		"active_volume": int(fb_d.get("active_volume", 1)),
		"volume2_unlocked": bool(fb_d.get("volume2_unlocked", false)),
		"steps_done": _guide_step_done.duplicate(),
	}


func saved_speed_before_combat() -> int:
	return _saved_speed_before_combat


func _restore_speed_after_combat() -> void:
	if _saved_speed_before_combat < 0 or _session == null or not _session.is_ready():
		return
	if not _session.player_active_battle_ids().is_empty():
		return
	var target_spd: int = _saved_speed_before_combat
	_saved_speed_before_combat = -1
	_session.set_sim_speed(target_spd)
	if _top_bar != null:
		_top_bar.set_combat_paused_prev_speed(-1)
		_top_bar.refresh(_session)


func _build_persistent_alert_strip(hud_root: Control, top_h: float) -> void:
	_alert_strip = HBoxContainer.new()
	_alert_strip.name = "PersistentAlertStrip"
	_alert_strip.anchor_left = 0.0
	_alert_strip.anchor_right = 0.0
	_alert_strip.anchor_top = 0.0
	_alert_strip.anchor_bottom = 0.0
	_alert_strip.offset_left = 18.0
	_alert_strip.offset_top = top_h + 12.0
	_alert_strip.add_theme_constant_override("separation", 10)
	_alert_strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(_alert_strip)
	if _modal_stage != null:
		hud_root.move_child(_alert_strip, _modal_stage.get_index())

	_btn_ready_ships_badge = Button.new()
	_btn_ready_ships_badge.name = "BtnReadyShipsBadge"
	_btn_ready_ships_badge.text = "新船待領（0）"
	_btn_ready_ships_badge.visible = false
	_btn_ready_ships_badge.custom_minimum_size = Vector2(146.0, 34.0)
	_btn_ready_ships_badge.add_theme_font_override("font", _tb.bold_font())
	_btn_ready_ships_badge.add_theme_font_size_override("font_size", 14)
	_btn_ready_ships_badge.tooltip_text = "點擊立即開啟該港造船廠領取已竣工新船"
	_tb.style_primary_button(_btn_ready_ships_badge, [12, 4], "compact")
	UIMotion.attach_button_feedback(_btn_ready_ships_badge)
	_btn_ready_ships_badge.pressed.connect(_on_ready_ships_badge_pressed)
	_alert_strip.add_child(_btn_ready_ships_badge)

	_btn_financial_crisis_badge = Button.new()
	_btn_financial_crisis_badge.name = "BtnFinancialCrisisBadge"
	_btn_financial_crisis_badge.text = "財政危機"
	_btn_financial_crisis_badge.visible = false
	_btn_financial_crisis_badge.custom_minimum_size = Vector2(138.0, 34.0)
	_btn_financial_crisis_badge.add_theme_font_override("font", _tb.bold_font())
	_btn_financial_crisis_badge.add_theme_font_size_override("font_size", 14)
	_btn_financial_crisis_badge.tooltip_text = "點擊檢視欠款明細、預估維持費與官府急難救濟途徑"
	_tb.style_danger_button(_btn_financial_crisis_badge, [12, 4], "compact")
	UIMotion.attach_button_feedback(_btn_financial_crisis_badge)
	_btn_financial_crisis_badge.pressed.connect(func() -> void: open_financial_crisis_modal(_current_city_id))
	_alert_strip.add_child(_btn_financial_crisis_badge)

	_refresh_persistent_alert_badges()


func _refresh_persistent_alert_badges() -> void:
	if _session == null or not _session.is_ready():
		return
	var ready_list: Array = _session.ready_player_ship_orders()
	if _btn_ready_ships_badge != null:
		var r_cnt: int = ready_list.size()
		_btn_ready_ships_badge.visible = r_cnt > 0
		if r_cnt > 0:
			var first_od: Dictionary = ready_list[0] as Dictionary
			_btn_ready_ships_badge.text = "新船待領（%d）" % r_cnt
			_btn_ready_ships_badge.tooltip_text = "點擊開啟%s造船廠領取已竣工新船" % String(first_od.get("port_name_zh", "本港"))
	if _btn_financial_crisis_badge != null:
		var fc: Dictionary = _session.get_financial_crisis_status(_current_city_id)
		var in_c: bool = bool(fc.get("in_crisis", false))
		_btn_financial_crisis_badge.visible = in_c
		if in_c:
			var is_neg: bool = bool(fc.get("is_negative_cash", false))
			_btn_financial_crisis_badge.text = "庫銀告急" if is_neg else "財政危機"
			_btn_financial_crisis_badge.tooltip_text = "庫銀 %s，船隻（%d），點擊檢視欠款與官府救濟" % [
				String(fc.get("cash_text", "0.00 兩")),
				int(fc.get("ship_count", 0)),
			]
	if _crisis_overlay != null and _crisis_overlay.visible:
		_refresh_financial_crisis_modal(_current_city_id)


func _on_ready_ships_badge_pressed() -> void:
	if _session == null or not _session.is_ready():
		return
	var ready_list: Array = _session.ready_player_ship_orders()
	if ready_list.is_empty():
		_refresh_persistent_alert_badges()
		return
	var first_od: Dictionary = ready_list[0] as Dictionary
	var pid: String = String(first_od.get("port_id", _current_city_id))
	open_shipyard_modal(pid, _resolve_preferred_docked_fleet_id(pid), 0)


func _ensure_financial_crisis_modal() -> void:
	if _crisis_overlay != null or _modal_stage == null:
		return
	_crisis_overlay = Control.new()
	_crisis_overlay.name = "FinancialCrisisModal"
	_crisis_overlay.visible = false
	_crisis_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_crisis_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_modal_stage.add_child(_crisis_overlay)

	_crisis_dim = ColorRect.new()
	_crisis_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_crisis_dim.color = UIMotion.BACKDROP_COLOR
	_crisis_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_crisis_dim.add_to_group("ui_decorative")
	_crisis_overlay.add_child(_crisis_dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_crisis_overlay.add_child(center)

	_crisis_card = PanelContainer.new()
	_crisis_card.name = "FinancialCrisisFrame"
	_crisis_card.custom_minimum_size = Vector2(560.0, 0.0)
	_crisis_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_crisis_card)
	center.add_child(_crisis_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_crisis_card.add_child(vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "財政危機與急難救濟", "", true, true)
	plaque.close_requested.connect(close_financial_crisis_modal)
	vb.add_child(plaque)

	var div_c := UIInkDivider.new()
	div_c.setup(_assets, 8, 1)
	vb.add_child(div_c)

	_crisis_body_lbl = Label.new()
	_crisis_body_lbl.name = "FinancialCrisisBodyLabel"
	_crisis_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_crisis_body_lbl.add_theme_font_size_override("font_size", 14)
	_crisis_body_lbl.add_theme_color_override("font_color", Color("#1E1815"))
	_tb.apply_numeric_font(_crisis_body_lbl)
	vb.add_child(_crisis_body_lbl)

	_crisis_relief_lbl = Label.new()
	_crisis_relief_lbl.name = "FinancialCrisisReliefLabel"
	_crisis_relief_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_crisis_relief_lbl.add_theme_font_size_override("font_size", 13)
	_crisis_relief_lbl.add_theme_color_override("font_color", Color("#5C4938"))
	_tb.apply_numeric_font(_crisis_relief_lbl)
	vb.add_child(_crisis_relief_lbl)

	_crisis_msg_lbl = Label.new()
	_crisis_msg_lbl.name = "FinancialCrisisMessageLabel"
	_crisis_msg_lbl.visible = false
	_crisis_msg_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_crisis_msg_lbl.add_theme_font_size_override("font_size", 13)
	_crisis_msg_lbl.add_theme_color_override("font_color", Color("#2D6A4F"))
	vb.add_child(_crisis_msg_lbl)

	var act_hb := HBoxContainer.new()
	act_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	act_hb.add_theme_constant_override("separation", 12)
	vb.add_child(act_hb)

	_btn_crisis_cash_relief = Button.new()
	_btn_crisis_cash_relief.name = "BtnClaimEmergencyCashRelief"
	_btn_crisis_cash_relief.text = "申領急難週轉"
	_btn_crisis_cash_relief.custom_minimum_size = Vector2(150.0, 36.0)
	_btn_crisis_cash_relief.add_theme_font_size_override("font_size", 14)
	_tb.style_primary_button(_btn_crisis_cash_relief, [12, 4], "regular")
	UIMotion.attach_button_feedback(_btn_crisis_cash_relief)
	_btn_crisis_cash_relief.pressed.connect(func() -> void:
		if _session == null:
			return
		var res: Dictionary = _session.execute_emergency_cash_relief(_current_city_id)
		_show_crisis_result_msg(res)
		refresh_ui()
	)
	act_hb.add_child(_btn_crisis_cash_relief)

	_btn_crisis_permit_relief = Button.new()
	_btn_crisis_permit_relief.name = "BtnClaimEmergencyPermitRelief"
	_btn_crisis_permit_relief.text = "申領緊急商引"
	_btn_crisis_permit_relief.custom_minimum_size = Vector2(150.0, 36.0)
	_btn_crisis_permit_relief.add_theme_font_size_override("font_size", 14)
	_tb.style_secondary_button(_btn_crisis_permit_relief, [12, 4], "regular")
	UIMotion.attach_button_feedback(_btn_crisis_permit_relief)
	_btn_crisis_permit_relief.pressed.connect(func() -> void:
		if _session == null:
			return
		var res: Dictionary = _session.execute_emergency_permit_relief(_current_city_id)
		_show_crisis_result_msg(res)
		refresh_ui()
	)
	act_hb.add_child(_btn_crisis_permit_relief)


func _show_crisis_result_msg(res: Dictionary) -> void:
	if _crisis_msg_lbl == null:
		return
	var ok: bool = bool(res.get("ok", false))
	_crisis_msg_lbl.text = String(res.get("message", res.get("error", "")))
	_crisis_msg_lbl.add_theme_color_override("font_color", Color("#2D6A4F") if ok else Color("#A63D33"))
	_crisis_msg_lbl.visible = not _crisis_msg_lbl.text.is_empty()


func _refresh_financial_crisis_modal(city_id: String = "") -> void:
	if _session == null or _crisis_body_lbl == null or _crisis_relief_lbl == null:
		return
	var fc: Dictionary = _session.get_financial_crisis_status(city_id)
	var rel: Dictionary = fc.get("relief", {}) as Dictionary
	_crisis_body_lbl.text = "目前庫銀：%s\n在籍船隻（%d）\n預估每日維持費：%s" % [
		String(fc.get("cash_text", "0.00 兩")),
		int(fc.get("ship_count", 0)),
		String(fc.get("daily_upkeep_est_text", "0.00 兩")),
	]
	_crisis_relief_lbl.text = "官府可用週轉公庫：%s　本次預估實撥：%s\n已申領次數：%d（上限 %d）　冷卻尚餘 %d 日\n本圈商引積分：%d（門檻 %d）" % [
		String(rel.get("available_pool_text", "0.00 兩")),
		String(rel.get("estimated_payout_text", "0.00 兩")),
		int(rel.get("grants_used", 0)),
		int(rel.get("max_grants", 3)),
		int(rel.get("cooldown_days_remaining", 0)),
		int(rel.get("standing_points", 0)),
		int(rel.get("standing_floor_points", 50)),
	]
	if _btn_crisis_cash_relief != null:
		var can_cash: bool = bool(rel.get("can_claim_cash", false))
		_btn_crisis_cash_relief.disabled = not can_cash
		var cash_rsn: String = String(rel.get("cash_block_reason", "")).strip_edges()
		if not can_cash and cash_rsn.is_empty():
			if int(rel.get("cooldown_days_remaining", 0)) > 0:
				cash_rsn = "紓困冷卻尚餘 %d 日" % int(rel.get("cooldown_days_remaining", 0))
			elif int(rel.get("grants_used", 0)) >= int(rel.get("max_grants", 3)):
				cash_rsn = "已達紓困申領次數上限（%d）" % int(rel.get("max_grants", 3))
			elif int(rel.get("standing_points", 0)) < int(rel.get("standing_floor_points", 50)):
				cash_rsn = "商引積分不足（需 %d）" % int(rel.get("standing_floor_points", 50))
			else:
				cash_rsn = "官府公庫餘額不足或目前不符合紓困條件"
		_btn_crisis_cash_relief.tooltip_text = "" if can_cash else cash_rsn
		UIMotion.sync_button_state(_btn_crisis_cash_relief)
	if _btn_crisis_permit_relief != null:
		var can_perm: bool = bool(rel.get("can_claim_permit", false))
		_btn_crisis_permit_relief.disabled = not can_perm
		var perm_rsn: String = String(rel.get("permit_block_reason", "")).strip_edges()
		if not can_perm and perm_rsn.is_empty():
			perm_rsn = "目前不符合免引急救紓困條件（可能冷卻中、已領滿或尚具有效商引）"
		_btn_crisis_permit_relief.tooltip_text = "" if can_perm else perm_rsn
		UIMotion.sync_button_state(_btn_crisis_permit_relief)


func open_financial_crisis_modal(city_id: String = "") -> void:
	_ensure_financial_crisis_modal()
	if _crisis_overlay == null:
		return
	if _crisis_msg_lbl != null:
		_crisis_msg_lbl.visible = false
	_refresh_financial_crisis_modal(city_id if not city_id.is_empty() else _current_city_id)
	_crisis_overlay.visible = true
	UIMotion.open_modal(_crisis_card, _crisis_dim, UIMotion.is_instant())


func close_financial_crisis_modal() -> void:
	if _crisis_overlay != null and _crisis_overlay.visible:
		UIMotion.close_modal(_crisis_card, _crisis_dim, func() -> void:
			_crisis_overlay.visible = false
		, UIMotion.is_instant())


func get_alert_badges() -> Dictionary:
	return {
		"strip": _alert_strip,
		"ready_ships_badge": _btn_ready_ships_badge,
		"financial_crisis_badge": _btn_financial_crisis_badge,
		"crisis_overlay": _crisis_overlay,
	}


var _five_year_overlay: Control = null
var _five_year_dim: ColorRect = null
var _five_year_card: PanelContainer = null
var _five_year_body_lbl: Label = null


func _ensure_five_year_review_modal() -> void:
	if _five_year_overlay != null or _modal_stage == null:
		return
	_five_year_overlay = Control.new()
	_five_year_overlay.name = "FiveYearReviewOverlay"
	_five_year_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_five_year_overlay.visible = false
	_five_year_overlay.z_index = 95
	_modal_stage.add_child(_five_year_overlay)

	_five_year_dim = ColorRect.new()
	_five_year_dim.name = "FiveYearReviewDim"
	_five_year_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_five_year_dim.color = Color(0.055, 0.039, 0.027, 0.55)
	_five_year_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_five_year_dim.add_to_group("ui_decorative")
	_five_year_overlay.add_child(_five_year_dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_five_year_overlay.add_child(center)

	_five_year_card = PanelContainer.new()
	_five_year_card.name = "FiveYearReviewFrame"
	_five_year_card.custom_minimum_size = Vector2(560.0, 0.0)
	_five_year_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_tb.style_parchment_panel(_five_year_card)
	center.add_child(_five_year_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_five_year_card.add_child(vb)

	var plaque := UIPlaqueHeader.new()
	plaque.setup(_assets, _tb, "五年商戰結算回顧", "", true, true)
	plaque.close_requested.connect(close_five_year_review_modal)
	vb.add_child(plaque)

	var div_f := UIInkDivider.new()
	div_f.setup(_assets, 8, 1)
	vb.add_child(div_f)

	_five_year_body_lbl = Label.new()
	_five_year_body_lbl.name = "FiveYearReviewBodyLabel"
	_five_year_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_five_year_body_lbl.add_theme_font_size_override("font_size", 14)
	_five_year_body_lbl.add_theme_color_override("font_color", Color("#1E1815"))
	_tb.apply_numeric_font(_five_year_body_lbl)
	vb.add_child(_five_year_body_lbl)

	var act_hb := HBoxContainer.new()
	act_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	act_hb.add_theme_constant_override("separation", 12)
	vb.add_child(act_hb)

	var btn_cont := Button.new()
	btn_cont.name = "BtnFiveYearContinuePlay"
	btn_cont.text = "繼續遊玩"
	btn_cont.custom_minimum_size = Vector2(148.0, 38.0)
	btn_cont.add_theme_font_size_override("font_size", 15)
	_tb.style_compact_primary_button(btn_cont, [16, 6])
	UIMotion.attach_button_feedback(btn_cont)
	btn_cont.pressed.connect(close_five_year_review_modal)
	act_hb.add_child(btn_cont)


func open_five_year_review_modal() -> void:
	_ensure_five_year_review_modal()
	if _five_year_overlay == null or _session == null or not _session.is_ready():
		return
	var s: Dictionary = _session.build_five_year_review_summary()
	var lines: PackedStringArray = PackedStringArray()
	lines.append("商號「%s」歷經五年海貿（第 %d 日），謹呈階段總覽：" % [
		String(s.get("firm_name", "大明海商")),
		int(s.get("day", GameSession.FIVE_YEAR_REVIEW_DAY)),
	])
	lines.append("淨資產：%s　庫銀：%s" % [
		String(s.get("net_worth_text", "0.00 兩")),
		String(s.get("cash_text", "0.00 兩")),
	])
	lines.append("天下商號排名：第 %d 名（共 %d 家）" % [
		int(s.get("rank", 0)),
		int(s.get("total_firms", 0)),
	])
	lines.append("船隊（%d）　艦船（%d）　商棧（%d）" % [
		int(s.get("fleet_count", 0)),
		int(s.get("ship_count", 0)),
		int(s.get("warehouse_count", 0)),
	])
	lines.append("工坊（%d）　民居（%d）" % [
		int(s.get("workshop_count", 0)),
		int(s.get("housing_count", 0)),
	])
	lines.append("本回顧僅彈出一次，您可安心繼續經營海貿沙盒。")
	_five_year_body_lbl.text = "\n".join(lines)
	if _session.sim_speed() > 0:
		_session.set_sim_speed(0)
		if _top_bar != null:
			_top_bar.refresh(_session)
	_five_year_overlay.visible = true
	UIMotion.open_modal(_five_year_card, _five_year_dim, UIMotion.is_instant())


func close_five_year_review_modal() -> void:
	if _five_year_overlay != null and _five_year_overlay.visible:
		UIMotion.close_modal(_five_year_card, _five_year_dim, func() -> void:
			_five_year_overlay.visible = false
		, UIMotion.is_instant())


func get_five_year_review_overlay() -> Control:
	return _five_year_overlay






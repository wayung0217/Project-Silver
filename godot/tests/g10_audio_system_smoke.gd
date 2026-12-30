extends SceneTree
## G10 音樂與音效系統專項無頭驗收測試：
## 1. audio_config.json StrictJson 零浮點檢查與 26 個正式音檔存在性／非空 AudioStream 載入驗證。
## 2. 2 個已取消環境音（AMB_Ocean / AMB_HarborCity）空路徑安全容錯零報錯。
## 3. 三態配樂狀態機：MAIN_MENU → WORLD_PLAYLIST（3 首洗牌不連號且進出城不重播）
##    → TavernModal 開啟 AMB_Tavern／關閉停止 → 模擬 42.5s 後開啟 NavalCombatModal（暫停保留秒數＋海戰曲）
##    → 關閉 NavalCombatModal（自 >= 42.0s 接續，絕非 0.0s）。
## 4. 50ms 同音效防連點節流、火砲彈種千分比音高變化。
## 5. SystemMenuModal 與 MainMenu 2×2 青銅尺木槽音量控制與隔離 audio_settings.json 寫入／重讀 100% 還原。
## 6. 確認音訊設定完全獨立於 WorldSave，零浮點、零原生 HSlider。

const StrictJson = preload("res://core/io/strict_json.gd")
const AudioSvc = preload("res://ui/services/audio_manager.gd")
const UiRegistry = preload("res://ui/services/ui_registry.gd")
const UIMotion = preload("res://ui/services/ui_motion.gd")
const UIPhysicalBar = preload("res://ui/components/ui_physical_bar.gd")
const UIAudioSettingsGrid = preload("res://ui/components/ui_audio_settings_grid.gd")
const SystemMenuModal = preload("res://ui/world_map/system_menu_modal.gd")
const MainMenuScene = preload("res://ui/main_menu/main_menu.tscn")

const TEST_SETTINGS_PATH: String = "user://test_g10_audio_settings.json"

var _checks: int = 0
var _fails: int = 0


func _assert(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		push_error("[FAIL] " + msg)
	else:
		print("[OK] " + msg)


func _initialize() -> void:
	UIMotion.set_instant_mode(true)
	AudioSvc.set_headless_force_mock(true)
	if FileAccess.file_exists(TEST_SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS_PATH))

	var am := AudioSvc.new()
	am.name = "AudioManagerTestInstance"
	root.add_child(am)
	am.initialize(AudioSvc.CONFIG_PATH, TEST_SETTINGS_PATH)

	# 1. StrictJson 零浮點檢查
	var cfg_txt: String = FileAccess.get_file_as_string(AudioSvc.CONFIG_PATH)
	var parsed: Dictionary = StrictJson.parse(cfg_txt, false)
	_assert(bool(parsed.get("ok", false)), "audio_config.json 通過 StrictJson 零浮點解析")
	var cfg: Dictionary = parsed.get("value", {}) as Dictionary

	# 2. 驗證 4 條匯流排與 8 聲道 SFX 池
	for bn in ["Master", "BGM", "Ambience", "SFX"]:
		_assert(AudioServer.get_bus_index(bn) != -1, "匯流排存在：%s" % bn)
	_assert(am.get_sfx_pool_size() == 8, "SFX 播放池為 8 聲道")

	# 3. 26 個正式音檔存在性與非空 AudioStream 載入驗證
	var bgm_d: Dictionary = cfg.get("bgm", {}) as Dictionary
	_assert(bgm_d.size() == 5, "BGM 登記數 == 5")
	for bid_v in bgm_d.keys():
		var bid: String = String(bid_v)
		var b_def: Dictionary = bgm_d[bid] as Dictionary
		var p: String = String(b_def.get("path", ""))
		var want_loop: bool = bool(b_def.get("loop", false))
		_assert(FileAccess.file_exists(p), "BGM 檔案存在：%s" % p)
		var st: AudioStream = am.load_audio_stream(p, want_loop)
		_assert(st != null, "BGM 可載入為非空 AudioStream：%s" % bid)
		if st is AudioStreamOggVorbis:
			_assert((st as AudioStreamOggVorbis).loop == want_loop, "BGM loop 屬性正確：%s=%s" % [bid, str(want_loop)])

	var amb_d: Dictionary = cfg.get("ambience", {}) as Dictionary
	_assert(amb_d.size() == 3, "Ambience 登記數 == 3")
	_assert(String((amb_d.get("AMB_Ocean", {}) as Dictionary).get("path", "X")).is_empty(), "AMB_Ocean 已取消且為空路徑")
	_assert(String((amb_d.get("AMB_HarborCity", {}) as Dictionary).get("path", "X")).is_empty(), "AMB_HarborCity 已取消且為空路徑")
	var tavern_path: String = String((amb_d.get("AMB_Tavern", {}) as Dictionary).get("path", ""))
	_assert(FileAccess.file_exists(tavern_path), "AMB_Tavern 檔案存在")
	_assert(am.load_audio_stream(tavern_path, true) != null, "AMB_Tavern 可載入為非空 AudioStream")

	var sfx_d: Dictionary = cfg.get("sfx", {}) as Dictionary
	_assert(sfx_d.size() == 20, "SFX 登記數 == 20")
	for sid_v in sfx_d.keys():
		var sid: String = String(sid_v)
		var sp: String = String((sfx_d[sid] as Dictionary).get("path", ""))
		_assert(FileAccess.file_exists(sp), "SFX 檔案存在：%s" % sid)
		var sst: AudioStream = am.load_audio_stream(sp, false)
		_assert(sst != null, "SFX 可載入為非空 AudioStream：%s" % sid)

	# 4. 三態配樂狀態機與海戰原秒數接續
	am.enter_main_menu()
	_assert(am.get_bgm_state() == AudioSvc.STATE_MAIN_MENU, "進入 MAIN_MENU 狀態")
	_assert(am.get_current_bgm_id() == "BGM_MainMenu", "主選單曲目為 BGM_MainMenu")

	# 進入大海圖巡航歌單
	am.enter_world_playlist()
	_assert(am.get_bgm_state() == AudioSvc.STATE_WORLD_PLAYLIST, "進入 WORLD_PLAYLIST 狀態")
	_assert(not am.is_menu_player_playing(), "切入世界巡航後主選單 _menu_player 已停止（無殘留重播）")
	var first_world: String = am.get_world_track_id()
	_assert(first_world.begins_with("BGM_World_"), "巡航曲目合法：%s" % first_world)

	# 驗證多次呼叫 enter_world_playlist（進出城市、開關彈窗）不重播、不換曲
	am.simulate_world_position_sec(42.5)
	am.enter_world_playlist()
	_assert(am.get_world_track_id() == first_world, "重複進入 WORLD_PLAYLIST 不重設曲目")

	# 驗證已取消環境音空路徑安全容錯
	am.set_ambience("AMB_Ocean")
	_assert(am.get_active_ambience_id().is_empty(), "AMB_Ocean 空路徑安全靜默略過")
	am.set_ambience("AMB_HarborCity")
	_assert(am.get_active_ambience_id().is_empty(), "AMB_HarborCity 空路徑安全靜默略過")

	# 酒館環境音開關
	am.set_ambience("AMB_Tavern")
	_assert(am.get_active_ambience_id() == "AMB_Tavern", "開啟酒館啟動 AMB_Tavern")
	am.stop_ambience()
	_assert(am.get_active_ambience_id().is_empty(), "關閉酒館停止 AMB_Tavern")

	# 模擬推進至 42.5s 後開啟海戰覆蓋層
	am.enter_naval_combat_overlay()
	_assert(am.get_bgm_state() == AudioSvc.STATE_NAVAL_COMBAT_OVERLAY, "開啟海戰進入 NAVAL_COMBAT_OVERLAY")
	_assert(am.get_current_bgm_id() == "BGM_NavalCombat", "海戰曲目為 BGM_NavalCombat")
	_assert(am.is_world_paused(), "海戰期間巡航曲標記暫停")
	_assert(am.get_saved_world_position_sec() >= 42.0, "海戰保存巡航秒數 >= 42.0s (got %.2f)" % am.get_saved_world_position_sec())

	# 關閉海戰覆蓋層，斷言原秒數恢復
	am.exit_naval_combat_overlay()
	_assert(am.get_bgm_state() == AudioSvc.STATE_WORLD_PLAYLIST, "關閉海戰回到 WORLD_PLAYLIST")
	_assert(not am.is_world_paused(), "關閉海戰解除巡航暫停")
	_assert(am.get_world_track_id() == first_world, "恢復原先巡航曲目")
	_assert(am.get_saved_world_position_sec() >= 42.0, "接續秒數 >= 42.0s（非 0.0s）")

	# 驗證背景戰報通知音不切歌
	am.reset_sfx_history()
	_assert(am.play_sfx("SFX_Notice_Alert"), "背景戰報播放 SFX_Notice_Alert 成功")
	_assert(am.get_bgm_state() == AudioSvc.STATE_WORLD_PLAYLIST, "背景戰報不中斷巡航配樂")

	# 5. 50ms 同音效節流冷卻與火砲彈種千分比音高變化
	am.reset_sfx_history()
	var ok1: bool = am.play_sfx("SFX_UI_BronzeClick")
	var ok2: bool = am.play_sfx("SFX_UI_BronzeClick")
	_assert(ok1 and not ok2, "50ms 內重複播放同 SFX 被節流攔截")

	am.reset_sfx_history()
	_assert(am.play_sfx("SFX_Combat_Cannon", "round_shot"), "實心彈火砲音效觸發")
	var p_round: int = am.get_last_sfx_pitch_permille()
	_assert(p_round >= 940 and p_round <= 1000, "實心彈音高範圍 940..1000 (got %d)" % p_round)

	am.reset_sfx_history()
	_assert(am.play_sfx("SFX_Combat_Cannon", "grape_shot"), "霰彈火砲音效觸發")
	var p_grape: int = am.get_last_sfx_pitch_permille()
	_assert(p_grape >= 1120 and p_grape <= 1220, "霰彈音高範圍 1120..1220 (got %d)" % p_grape)

	# 6. 隔離 user://audio_settings.json 持久化與還原
	am.set_volume_pct("master", 60, true)
	am.set_volume_pct("bgm", 45, true)
	am.set_volume_pct("ambience", 30, true)
	am.set_volume_pct("sfx", 90, true)
	_assert(FileAccess.file_exists(TEST_SETTINGS_PATH), "隔離 audio_settings.json 已寫入")
	var set_txt: String = FileAccess.get_file_as_string(TEST_SETTINGS_PATH)
	var set_parsed: Dictionary = StrictJson.parse(set_txt, false)
	_assert(bool(set_parsed.get("ok", false)), "audio_settings.json 通過 StrictJson 零浮點檢查")

	var am2 := AudioSvc.new()
	am2.name = "AudioManagerReloadTest"
	root.add_child(am2)
	am2.initialize(AudioSvc.CONFIG_PATH, TEST_SETTINGS_PATH)
	_assert(am2.get_volume_pct("master") == 60, "重讀還原 master == 60%")
	_assert(am2.get_volume_pct("bgm") == 45, "重讀還原 bgm == 45%")
	_assert(am2.get_volume_pct("ambience") == 30, "重讀還原 ambience == 30%")
	_assert(am2.get_volume_pct("sfx") == 90, "重讀還原 sfx == 90%")

	# 7. UI 檢查：SystemMenuModal 與 MainMenu 2×2 青銅尺木槽（無原生 HSlider）
	var assets = UiRegistry.get_assets()
	var tb = UiRegistry.get_theme_builder()
	var sys_modal := SystemMenuModal.new()
	root.add_child(sys_modal)
	sys_modal.setup(assets, tb)
	var sys_grid: UIAudioSettingsGrid = sys_modal.get_audio_grid()
	_assert(sys_grid != null, "SystemMenuModal 內建 UIAudioSettingsGrid")
	_assert(_count_hsliders(sys_modal) == 0, "SystemMenuModal 零原生 HSlider")
	var sfx_bar: UIPhysicalBar = sys_grid.get_bar("sfx")
	_assert(sfx_bar != null, "SystemMenuModal 具 sfx UIPhysicalBar")
	sys_modal.queue_free()

	var main_menu: Control = MainMenuScene.instantiate()
	root.add_child(main_menu)
	await process_frame
	_assert(_count_hsliders(main_menu) == 0, "MainMenu 零原生 HSlider")
	var opts_btn: Button = (main_menu.call("get_menu_buttons") as Dictionary).get("options", null) as Button
	_assert(opts_btn != null and not opts_btn.disabled and opts_btn.text == "選項設定", "MainMenu 選項設定按鈕啟用")
	main_menu.call("open_audio_modal")
	var mm_modal: Control = main_menu.call("get_audio_modal") as Control
	_assert(mm_modal != null and mm_modal.visible, "MainMenu 選項設定彈窗可開啟")
	main_menu.queue_free()

	# 清理測試暫存
	am2.queue_free()
	am.queue_free()
	UiRegistry.clear()
	if FileAccess.file_exists(TEST_SETTINGS_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_SETTINGS_PATH))

	print("==================================================")
	print("G10 AUDIO SYSTEM SMOKE: checks=%d fails=%d" % [_checks, _fails])
	print("==================================================")
	quit(1 if _fails > 0 else 0)


func _count_hsliders(node: Node) -> int:
	var n: int = 1 if node is HSlider else 0
	for ch in node.get_children():
		n += _count_hsliders(ch)
	return n

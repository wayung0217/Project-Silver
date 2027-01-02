extends Node
## 《白銀世紀》G10 集中式音訊服務（Autoload: AudioManager）。
## 職責：
## 1. 四軌匯流排（Master / BGM / Ambience / SFX）防呆建立與百分比→分貝換算。
## 2. 三態配樂狀態機（MAIN_MENU / WORLD_PLAYLIST / NAVAL_COMBAT_OVERLAY）。
##    - WORLD_PLAYLIST 三首不重複洗牌輪播（新輪首曲 != 上輪末曲，獨立表現層 RNG）。
##    - NAVAL_COMBAT_OVERLAY 僅在點開 NavalCombatModal 時觸發：巡航曲 800ms 淡出後原地暫停，
##      關閉或戰畢時海戰曲 800ms 淡出停止，巡航曲自暫停原秒數 1000ms 淡入接續。
## 3. 環境底噪（Ambience）切換與空路徑安全忽略（AMB_Ocean / AMB_HarborCity 目前為 ""）。
## 4. 8 聲道 SFX 輪詢播放池、50ms 同音效防連點節流、整數千分比音高微調。
## 5. 雙軌載入器（優先 ResourceLoader；退回 AudioStreamOggVorbis / AudioStreamWAV load_from_buffer）。
## 6. 無頭測試安全護欄（保留完整記憶體狀態追蹤，跳過無音效卡硬體輸出）。
## 7. 玩家個人設定獨立儲存於 user://audio_settings.json（純整數，嚴禁寫入 WorldSave）。

const StrictJson = preload("res://core/io/strict_json.gd")

const CONFIG_PATH: String = "res://ui/config/audio_config.json"
const DEFAULT_SETTINGS_PATH: String = "user://audio_settings.json"

const BUS_MASTER: String = "Master"
const BUS_BGM: String = "BGM"
const BUS_AMBIENCE: String = "Ambience"
const BUS_SFX: String = "SFX"

const STATE_NONE: int = -1
const STATE_MAIN_MENU: int = 0
const STATE_WORLD_PLAYLIST: int = 1
const STATE_NAVAL_COMBAT_OVERLAY: int = 2

const MIN_DB: float = -60.0
const FULL_DB: float = 0.0
const SILENT_DB: float = -80.0

signal volumes_changed(volumes: Dictionary)
signal bgm_state_changed(new_state: int, track_id: String)

static var _instance: Node = null
static var _headless_force_mock: bool = false

var _config: Dictionary = {}
var _timings_ms: Dictionary = {}
var _bgm_defs: Dictionary = {}
var _world_playlist_ids: Array[String] = []
var _ambience_defs: Dictionary = {}
var _sfx_defs: Dictionary = {}
var _stream_cache: Dictionary = {}
var _cannon_pitch_ranges: Dictionary = {}
var _default_pitch_min_pm: int = 970
var _default_pitch_max_pm: int = 1030
var _sfx_pool_size: int = 8
var _volume_step_pct: int = 5
var _throttle_ms: int = 50

var _volumes_pct: Dictionary = {
	"master": 85,
	"bgm": 70,
	"ambience": 65,
	"sfx": 80,
}
var _settings_path: String = DEFAULT_SETTINGS_PATH

var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

var _bgm_state: int = STATE_NONE
var _current_bgm_id: String = ""
var _playlist_queue: Array[String] = []
var _last_playlist_track: String = ""
var _world_track_id: String = ""
var _world_paused: bool = false
var _saved_world_pos_sec: float = 0.0
var _world_gap_remaining_ms: int = 0
var _world_gap_active: bool = false
var _world_gap_paused: bool = false
var _mock_world_pos_sec: float = 0.0

var _active_ambience_id: String = ""
var _ambience_paused: bool = false

var _world_player: AudioStreamPlayer = null
var _menu_player: AudioStreamPlayer = null
var _combat_player: AudioStreamPlayer = null
var _ambience_player: AudioStreamPlayer = null
var _sfx_players: Array[AudioStreamPlayer] = []
var _sfx_next_idx: int = 0

var _bgm_tween: Tween = null
var _menu_fade_tween: Tween = null
var _combat_tween: Tween = null
var _amb_tween: Tween = null

var _sfx_last_ms: Dictionary = {}
var _last_sfx_id: String = ""
var _last_sfx_pitch_pm: int = 1000
var _sfx_play_count: Dictionary = {}
var _is_initialized: bool = false
var _is_muted_for_headless: bool = false


func _ready() -> void:
	_instance = self
	initialize(CONFIG_PATH, DEFAULT_SETTINGS_PATH)


func _exit_tree() -> void:
	_kill_tween(_bgm_tween)
	_kill_tween(_menu_fade_tween)
	_kill_tween(_combat_tween)
	_kill_tween(_amb_tween)
	_bgm_tween = null
	_menu_fade_tween = null
	_combat_tween = null
	_amb_tween = null
	if _instance == self:
		_instance = null


func initialize(config_path: String = CONFIG_PATH, settings_path: String = DEFAULT_SETTINGS_PATH) -> void:
	if _is_initialized and settings_path == _settings_path:
		return
	_is_initialized = true
	_settings_path = settings_path
	_is_muted_for_headless = _detect_headless()
	_rng.randomize()
	ensure_buses()
	_load_config(config_path)
	load_settings(_settings_path)
	_apply_all_bus_volumes()
	_setup_players()


func _detect_headless() -> bool:
	return (
		_headless_force_mock
		or DisplayServer.get_name() == "headless"
		or AudioServer.get_driver_name() == "Dummy"
	)


static func ensure_buses() -> void:
	for bus_name in [BUS_BGM, BUS_AMBIENCE, BUS_SFX]:
		if AudioServer.get_bus_index(bus_name) == -1:
			var idx: int = AudioServer.bus_count
			AudioServer.add_bus(idx)
			AudioServer.set_bus_name(idx, bus_name)
			AudioServer.set_bus_send(idx, BUS_MASTER)


func _load_config(config_path: String) -> void:
	_config = {}
	var txt: String = FileAccess.get_file_as_string(config_path)
	if txt.is_empty():
		push_warning("AudioManager: 找不到音訊設定檔 %s" % config_path)
		return
	var parsed: Dictionary = StrictJson.parse(txt, false)
	if not bool(parsed.get("ok", false)):
		push_error("AudioManager: 音訊設定檔解析失敗 %s (%s)" % [config_path, String(parsed.get("error", ""))])
		return
	_config = parsed.get("value", {}) as Dictionary

	var def_vols: Dictionary = _config.get("default_volumes_pct", {}) as Dictionary
	for k in ["master", "bgm", "ambience", "sfx"]:
		if def_vols.has(k):
			_volumes_pct[k] = clampi(int(def_vols[k]), 0, 100)

	_volume_step_pct = maxi(1, int(_config.get("volume_step_pct", 5)))
	_timings_ms = _config.get("timings_ms", {}) as Dictionary
	_throttle_ms = maxi(0, int(_timings_ms.get("sfx_throttle_ms", 50)))
	_sfx_pool_size = maxi(1, int(_config.get("sfx_pool_size", 8)))

	var dp: Dictionary = _config.get("default_pitch_range_permille", {}) as Dictionary
	_default_pitch_min_pm = maxi(100, int(dp.get("min", 970)))
	_default_pitch_max_pm = maxi(_default_pitch_min_pm, int(dp.get("max", 1030)))
	_cannon_pitch_ranges = _config.get("cannon_pitch_ranges_permille", {}) as Dictionary

	_bgm_defs = _config.get("bgm", {}) as Dictionary
	_ambience_defs = _config.get("ambience", {}) as Dictionary
	_sfx_defs = _config.get("sfx", {}) as Dictionary

	_world_playlist_ids.clear()
	for tid_v in _config.get("world_playlist", []):
		var tid: String = String(tid_v)
		if not tid.is_empty():
			_world_playlist_ids.append(tid)


func _setup_players() -> void:
	if not _sfx_players.is_empty():
		return
	_menu_player = AudioStreamPlayer.new()
	_menu_player.name = "BgmMenuPlayer"
	_menu_player.bus = BUS_BGM
	_menu_player.volume_db = FULL_DB
	add_child(_menu_player)

	_world_player = AudioStreamPlayer.new()
	_world_player.name = "BgmWorldPlayer"
	_world_player.bus = BUS_BGM
	_world_player.volume_db = FULL_DB
	_world_player.finished.connect(_on_world_track_finished)
	add_child(_world_player)

	_combat_player = AudioStreamPlayer.new()
	_combat_player.name = "BgmCombatPlayer"
	_combat_player.bus = BUS_BGM
	_combat_player.volume_db = SILENT_DB
	add_child(_combat_player)

	_ambience_player = AudioStreamPlayer.new()
	_ambience_player.name = "AmbiencePlayer"
	_ambience_player.bus = BUS_AMBIENCE
	_ambience_player.volume_db = SILENT_DB
	add_child(_ambience_player)

	for i in range(_sfx_pool_size):
		var sp := AudioStreamPlayer.new()
		sp.name = "SfxPlayer_%d" % i
		sp.bus = BUS_SFX
		sp.volume_db = FULL_DB
		add_child(sp)
		_sfx_players.append(sp)


func _process(delta: float) -> void:
	if _bgm_state == STATE_WORLD_PLAYLIST and _world_gap_active and not _world_gap_paused:
		_world_gap_remaining_ms -= int(round(delta * 1000.0))
		if _world_gap_remaining_ms <= 0:
			_world_gap_active = false
			_world_gap_remaining_ms = 0
			_play_next_world_track()


# ==============================================================================
# 雙軌音檔載入器（支援未預生 .import 與無頭 Linux CI）
# ==============================================================================

func load_audio_stream(res_path: String, want_loop: bool = false) -> AudioStream:
	if res_path.is_empty():
		return null
	var cache_key: String = "%s|loop=%d" % [res_path, 1 if want_loop else 0]
	if _stream_cache.has(cache_key):
		return _stream_cache[cache_key] as AudioStream

	var stream: AudioStream = null
	if ResourceLoader.exists(res_path):
		var loaded: Resource = ResourceLoader.load(res_path)
		if loaded is AudioStream:
			stream = (loaded as AudioStream).duplicate() as AudioStream

	if stream == null and FileAccess.file_exists(res_path):
		var ext: String = res_path.get_extension().to_lower()
		var raw: PackedByteArray = FileAccess.get_file_as_bytes(res_path)
		if not raw.is_empty():
			if ext == "ogg":
				stream = AudioStreamOggVorbis.load_from_buffer(raw)
			elif ext == "wav":
				stream = _load_wav_from_buffer(raw)

	if stream == null:
		return null

	if stream is AudioStreamOggVorbis:
		(stream as AudioStreamOggVorbis).loop = want_loop
	elif stream is AudioStreamWAV:
		(stream as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_FORWARD if want_loop else AudioStreamWAV.LOOP_DISABLED

	_stream_cache[cache_key] = stream
	return stream


func _load_wav_from_buffer(raw: PackedByteArray) -> AudioStreamWAV:
	# 優先使用 Godot 內建解析器；若失敗或版本差異則退回標準 16-bit PCM 解析。
	var wav: AudioStreamWAV = AudioStreamWAV.load_from_buffer(raw)
	if wav != null and not wav.data.is_empty():
		return wav
	if raw.size() < 44:
		return null
	if raw.slice(0, 4).get_string_from_ascii() != "RIFF" or raw.slice(8, 12).get_string_from_ascii() != "WAVE":
		return null
	var pos: int = 12
	var channels: int = 1
	var sample_rate: int = 44100
	var bits_per_sample: int = 16
	var audio_format: int = 1
	var data_bytes: PackedByteArray = PackedByteArray()
	while pos + 8 <= raw.size():
		var chunk_id: String = raw.slice(pos, pos + 4).get_string_from_ascii()
		var chunk_size: int = raw.decode_u32(pos + 4)
		var data_start: int = pos + 8
		if chunk_id == "fmt " and chunk_size >= 16 and data_start + 16 <= raw.size():
			audio_format = raw.decode_u16(data_start)
			channels = raw.decode_u16(data_start + 2)
			sample_rate = raw.decode_u32(data_start + 4)
			bits_per_sample = raw.decode_u16(data_start + 14)
		elif chunk_id == "data":
			var end_pos: int = mini(raw.size(), data_start + chunk_size)
			data_bytes = raw.slice(data_start, end_pos)
			break
		pos = data_start + chunk_size + (chunk_size & 1)
	if data_bytes.is_empty() or audio_format != 1:
		return null
	var out := AudioStreamWAV.new()
	out.mix_rate = sample_rate
	out.stereo = (channels >= 2)
	out.format = AudioStreamWAV.FORMAT_16_BITS if bits_per_sample == 16 else AudioStreamWAV.FORMAT_8_BITS
	out.data = data_bytes
	return out


func clear_stream_cache() -> void:
	_stream_cache.clear()


# ==============================================================================
# 三態配樂狀態機
# ==============================================================================

func _timing_sec(key: String, fallback_ms: int) -> float:
	if _is_muted_for_headless:
		return 0.0
	return float(maxi(0, int(_timings_ms.get(key, fallback_ms)))) / 1000.0


func _kill_tween(tw: Tween) -> void:
	if tw != null and tw.is_valid():
		tw.kill()


func enter_main_menu() -> void:
	if _bgm_state == STATE_MAIN_MENU:
		return
	var fade_out_sec: float = _timing_sec("world_fade_out_ms", 1000)
	var fade_in_sec: float = _timing_sec("main_menu_fade_in_ms", 800)

	_kill_tween(_bgm_tween)
	_kill_tween(_menu_fade_tween)
	_kill_tween(_combat_tween)
	_world_gap_active = false
	_world_gap_paused = false
	_world_gap_remaining_ms = 0
	_world_paused = false
	_saved_world_pos_sec = 0.0
	_mock_world_pos_sec = 0.0

	if _combat_player != null:
		_combat_player.stop()
	if _world_player != null:
		if _world_player.playing and fade_out_sec > 0.0 and is_inside_tree():
			_bgm_tween = create_tween()
			_bgm_tween.tween_property(_world_player, "volume_db", SILENT_DB, fade_out_sec)
			_bgm_tween.chain().tween_callback(func() -> void:
				if is_instance_valid(_world_player) and _bgm_state == STATE_MAIN_MENU:
					_world_player.stop()
					_world_player.stream_paused = false)
		else:
			_world_player.stop()
			_world_player.stream_paused = false

	_bgm_state = STATE_MAIN_MENU
	_current_bgm_id = "BGM_MainMenu"
	var def: Dictionary = _bgm_defs.get("BGM_MainMenu", {}) as Dictionary
	var path: String = String(def.get("path", ""))
	var want_loop: bool = bool(def.get("loop", true))
	var stream: AudioStream = load_audio_stream(path, want_loop)
	if _menu_player != null and stream != null and not _is_muted_for_headless:
		_menu_player.stream = stream
		_menu_player.volume_db = SILENT_DB if fade_in_sec > 0.0 else FULL_DB
		_menu_player.play(0.0)
		if fade_in_sec > 0.0 and is_inside_tree():
			_menu_fade_tween = create_tween()
			_menu_fade_tween.tween_property(_menu_player, "volume_db", FULL_DB, fade_in_sec)
	bgm_state_changed.emit(_bgm_state, _current_bgm_id)


func enter_world_playlist() -> void:
	# 進出城市、開關一般彈窗皆不得中斷或重頭播放巡航配樂。
	if _bgm_state == STATE_WORLD_PLAYLIST:
		return
	if _bgm_state == STATE_NAVAL_COMBAT_OVERLAY:
		exit_naval_combat_overlay()
		return

	var menu_fade_out_sec: float = _timing_sec("main_menu_fade_out_ms", 1000)
	_kill_tween(_menu_fade_tween)
	if _menu_player != null:
		if _menu_player.playing and menu_fade_out_sec > 0.0 and is_inside_tree():
			_menu_fade_tween = create_tween()
			_menu_fade_tween.tween_property(_menu_player, "volume_db", SILENT_DB, menu_fade_out_sec)
			_menu_fade_tween.chain().tween_callback(func() -> void:
				if is_instance_valid(_menu_player) and _bgm_state != STATE_MAIN_MENU:
					_menu_player.stop())
		else:
			_menu_player.stop()

	_bgm_state = STATE_WORLD_PLAYLIST
	_world_paused = false
	_world_gap_active = false
	_world_gap_paused = false
	_play_next_world_track()


func _refill_playlist_queue() -> void:
	_playlist_queue.clear()
	if _world_playlist_ids.is_empty():
		return
	var pool: Array[String] = _world_playlist_ids.duplicate()
	# Fisher-Yates 洗牌（獨立表現層 RNG，不觸碰模擬核心 RNG）
	for i in range(pool.size() - 1, 0, -1):
		var j: int = _rng.randi_range(0, i)
		var tmp: String = pool[i]
		pool[i] = pool[j]
		pool[j] = tmp
	# 新一輪首曲不得與上一輪末曲相同
	if pool.size() > 1 and not _last_playlist_track.is_empty() and pool[0] == _last_playlist_track:
		var swap_idx: int = _rng.randi_range(1, pool.size() - 1)
		var t: String = pool[0]
		pool[0] = pool[swap_idx]
		pool[swap_idx] = t
	_playlist_queue = pool


func _play_next_world_track() -> void:
	if _world_playlist_ids.is_empty():
		return
	if _playlist_queue.is_empty():
		_refill_playlist_queue()
	if _playlist_queue.is_empty():
		return
	var next_id: String = _playlist_queue.pop_front()
	_last_playlist_track = next_id
	_world_track_id = next_id
	_current_bgm_id = next_id
	_saved_world_pos_sec = 0.0
	_mock_world_pos_sec = 0.0
	_world_paused = false

	var fade_in_sec: float = _timing_sec("world_fade_in_ms", 1000)
	var def: Dictionary = _bgm_defs.get(next_id, {}) as Dictionary
	var path: String = String(def.get("path", ""))
	var stream: AudioStream = load_audio_stream(path, false)
	if _world_player != null and stream != null and not _is_muted_for_headless:
		_world_player.stop()
		_world_player.stream_paused = false
		_world_player.stream = stream
		_world_player.volume_db = SILENT_DB if fade_in_sec > 0.0 else FULL_DB
		_world_player.play(0.0)
		if fade_in_sec > 0.0 and is_inside_tree():
			_kill_tween(_bgm_tween)
			_bgm_tween = create_tween()
			_bgm_tween.tween_property(_world_player, "volume_db", FULL_DB, fade_in_sec)
	bgm_state_changed.emit(_bgm_state, _current_bgm_id)


func _on_world_track_finished() -> void:
	if _bgm_state != STATE_WORLD_PLAYLIST or _world_paused:
		return
	var min_gap: int = maxi(0, int(_timings_ms.get("world_gap_min_ms", 8000)))
	var max_gap: int = maxi(min_gap, int(_timings_ms.get("world_gap_max_ms", 12000)))
	_world_gap_remaining_ms = _rng.randi_range(min_gap, max_gap)
	_world_gap_active = true
	_world_gap_paused = false


func enter_naval_combat_overlay() -> void:
	if _bgm_state == STATE_NAVAL_COMBAT_OVERLAY:
		return
	if _bgm_state == STATE_NONE:
		_bgm_state = STATE_WORLD_PLAYLIST

	var world_out_sec: float = _timing_sec("combat_world_fade_out_ms", 800)
	var combat_in_sec: float = _timing_sec("combat_fade_in_ms", 500)

	_kill_tween(_bgm_tween)
	_kill_tween(_combat_tween)

	# 完整保留巡航曲當前秒數（或暫停曲間靜默計時器）
	_world_paused = true
	if _world_gap_active:
		_world_gap_paused = true
	if _is_muted_for_headless:
		_saved_world_pos_sec = _mock_world_pos_sec
	elif _world_player != null:
		_saved_world_pos_sec = _world_player.get_playback_position()
		if _world_player.playing and world_out_sec > 0.0 and is_inside_tree():
			_bgm_tween = create_tween()
			_bgm_tween.tween_property(_world_player, "volume_db", SILENT_DB, world_out_sec)
			_bgm_tween.chain().tween_callback(func() -> void:
				if is_instance_valid(_world_player) and _world_paused:
					_saved_world_pos_sec = _world_player.get_playback_position()
					_world_player.stream_paused = true)
		else:
			_world_player.stream_paused = true

	_bgm_state = STATE_NAVAL_COMBAT_OVERLAY
	_current_bgm_id = "BGM_NavalCombat"
	var def: Dictionary = _bgm_defs.get("BGM_NavalCombat", {}) as Dictionary
	var path: String = String(def.get("path", ""))
	var want_loop: bool = bool(def.get("loop", true))
	var stream: AudioStream = load_audio_stream(path, want_loop)
	if _combat_player != null and stream != null and not _is_muted_for_headless:
		_combat_player.stream = stream
		_combat_player.volume_db = SILENT_DB if combat_in_sec > 0.0 else FULL_DB
		_combat_player.play(0.0)
		if combat_in_sec > 0.0 and is_inside_tree():
			_combat_tween = create_tween()
			_combat_tween.tween_property(_combat_player, "volume_db", FULL_DB, combat_in_sec)
	bgm_state_changed.emit(_bgm_state, _current_bgm_id)


func exit_naval_combat_overlay() -> void:
	if _bgm_state != STATE_NAVAL_COMBAT_OVERLAY:
		return

	var combat_out_sec: float = _timing_sec("combat_fade_out_ms", 800)
	var resume_in_sec: float = _timing_sec("combat_world_resume_fade_in_ms", 1000)

	_kill_tween(_bgm_tween)
	_kill_tween(_combat_tween)

	if _combat_player != null:
		if _combat_player.playing and combat_out_sec > 0.0 and is_inside_tree():
			_combat_tween = create_tween()
			_combat_tween.tween_property(_combat_player, "volume_db", SILENT_DB, combat_out_sec)
			_combat_tween.chain().tween_callback(func() -> void:
				if is_instance_valid(_combat_player):
					_combat_player.stop())
		else:
			_combat_player.stop()

	_bgm_state = STATE_WORLD_PLAYLIST
	_world_paused = false
	_current_bgm_id = _world_track_id

	if _world_gap_active:
		_world_gap_paused = false
	elif _world_player != null and not _is_muted_for_headless:
		_world_player.stream_paused = false
		if not _world_player.playing and _world_player.stream != null:
			_world_player.play(_saved_world_pos_sec)
		_world_player.volume_db = SILENT_DB if resume_in_sec > 0.0 else FULL_DB
		if resume_in_sec > 0.0 and is_inside_tree():
			_bgm_tween = create_tween()
			_bgm_tween.tween_property(_world_player, "volume_db", FULL_DB, resume_in_sec)
	elif _is_muted_for_headless:
		_mock_world_pos_sec = _saved_world_pos_sec

	bgm_state_changed.emit(_bgm_state, _current_bgm_id)


# ==============================================================================
# 環境底噪（Ambience）切換
# ==============================================================================

func set_ambience(amb_id: String, fade_ms_override: int = -1) -> void:
	if amb_id == _active_ambience_id:
		return
	var def: Dictionary = _ambience_defs.get(amb_id, {}) as Dictionary
	var path: String = String(def.get("path", "")).strip_edges()
	var want_loop: bool = bool(def.get("loop", true))
	var fade_sec: float = (
		(0.0 if _is_muted_for_headless else float(fade_ms_override) / 1000.0)
		if fade_ms_override >= 0
		else _timing_sec("tavern_amb_fade_in_ms", 500)
	)

	_kill_tween(_amb_tween)
	if amb_id.is_empty() or path.is_empty():
		# 已取消的環境音（AMB_Ocean / AMB_HarborCity）靜默忽略，不刷 warning。
		_stop_ambience_internal(_timing_sec("tavern_amb_fade_out_ms", 500) if fade_ms_override < 0 else fade_sec)
		_active_ambience_id = ""
		return

	var stream: AudioStream = load_audio_stream(path, want_loop)
	if stream == null:
		_stop_ambience_internal(fade_sec)
		_active_ambience_id = ""
		return

	_active_ambience_id = amb_id
	_ambience_paused = false
	if _ambience_player != null and not _is_muted_for_headless:
		_ambience_player.stream = stream
		_ambience_player.volume_db = SILENT_DB if fade_sec > 0.0 else FULL_DB
		_ambience_player.play(0.0)
		if fade_sec > 0.0 and is_inside_tree():
			_amb_tween = create_tween()
			_amb_tween.tween_property(_ambience_player, "volume_db", FULL_DB, fade_sec)


func stop_ambience(fade_ms_override: int = -1) -> void:
	var fade_sec: float = (
		(0.0 if _is_muted_for_headless else float(fade_ms_override) / 1000.0)
		if fade_ms_override >= 0
		else _timing_sec("tavern_amb_fade_out_ms", 500)
	)
	_stop_ambience_internal(fade_sec)
	_active_ambience_id = ""


func _stop_ambience_internal(fade_sec: float) -> void:
	_kill_tween(_amb_tween)
	if _ambience_player == null:
		return
	if _ambience_player.playing and fade_sec > 0.0 and is_inside_tree():
		_amb_tween = create_tween()
		_amb_tween.tween_property(_ambience_player, "volume_db", SILENT_DB, fade_sec)
		_amb_tween.chain().tween_callback(func() -> void:
			if is_instance_valid(_ambience_player):
				_ambience_player.stop())
	else:
		_ambience_player.stop()


# ==============================================================================
# 8 聲道 SFX 播放池與防爆音節流
# ==============================================================================

func play_sfx(sfx_id: String, pitch_variant: String = "") -> bool:
	if sfx_id.is_empty():
		return false
	var def: Dictionary = _sfx_defs.get(sfx_id, {}) as Dictionary
	var path: String = String(def.get("path", "")).strip_edges()
	if path.is_empty():
		return false

	var now_ms: int = Time.get_ticks_msec()
	if _throttle_ms > 0 and _sfx_last_ms.has(sfx_id):
		var prev_ms: int = int(_sfx_last_ms[sfx_id])
		if now_ms - prev_ms < _throttle_ms:
			return false
	_sfx_last_ms[sfx_id] = now_ms

	var p_min: int = _default_pitch_min_pm
	var p_max: int = _default_pitch_max_pm
	if sfx_id == "SFX_Combat_Cannon":
		var key: String = pitch_variant if _cannon_pitch_ranges.has(pitch_variant) else "default"
		if _cannon_pitch_ranges.has(key):
			var rg: Dictionary = _cannon_pitch_ranges[key] as Dictionary
			p_min = maxi(100, int(rg.get("min", p_min)))
			p_max = maxi(p_min, int(rg.get("max", p_max)))

	var pitch_pm: int = _rng.randi_range(p_min, p_max)
	_last_sfx_id = sfx_id
	_last_sfx_pitch_pm = pitch_pm
	_sfx_play_count[sfx_id] = int(_sfx_play_count.get(sfx_id, 0)) + 1

	if _is_muted_for_headless or _sfx_players.is_empty():
		return true

	var stream: AudioStream = load_audio_stream(path, false)
	if stream == null:
		return false

	var player: AudioStreamPlayer = _sfx_players[_sfx_next_idx]
	_sfx_next_idx = (_sfx_next_idx + 1) % _sfx_players.size()
	player.stop()
	player.stream = stream
	player.pitch_scale = float(pitch_pm) / 1000.0
	player.play(0.0)
	return true


# ==============================================================================
# 音量設定讀寫（純整數百分比，獨立 user://audio_settings.json）
# ==============================================================================

func get_volume_pct(channel: String) -> int:
	return clampi(int(_volumes_pct.get(channel, 80)), 0, 100)


func get_all_volumes_pct() -> Dictionary:
	return _volumes_pct.duplicate()


func get_volume_step_pct() -> int:
	return _volume_step_pct


func set_volume_pct(channel: String, pct: int, save_now: bool = true) -> void:
	if not _volumes_pct.has(channel):
		return
	var clamped: int = clampi(pct, 0, 100)
	_volumes_pct[channel] = clamped
	_apply_bus_volume(channel, clamped)
	if save_now:
		save_settings(_settings_path)
	volumes_changed.emit(_volumes_pct.duplicate())


func _apply_all_bus_volumes() -> void:
	ensure_buses()
	for ch in ["master", "bgm", "ambience", "sfx"]:
		_apply_bus_volume(ch, get_volume_pct(ch))


func _channel_to_bus_name(channel: String) -> String:
	match channel:
		"master":
			return BUS_MASTER
		"bgm":
			return BUS_BGM
		"ambience":
			return BUS_AMBIENCE
		"sfx":
			return BUS_SFX
		_:
			return ""


func _apply_bus_volume(channel: String, pct: int) -> void:
	var bus_name: String = _channel_to_bus_name(channel)
	if bus_name.is_empty():
		return
	var idx: int = AudioServer.get_bus_index(bus_name)
	if idx == -1:
		return
	if pct <= 0:
		AudioServer.set_bus_mute(idx, true)
		AudioServer.set_bus_volume_db(idx, MIN_DB)
	else:
		AudioServer.set_bus_mute(idx, false)
		var linear: float = clampf(float(pct) / 100.0, 0.0001, 1.0)
		AudioServer.set_bus_volume_db(idx, maxf(MIN_DB, linear_to_db(linear)))


func set_settings_path(path: String) -> void:
	_settings_path = path.strip_edges() if not path.strip_edges().is_empty() else DEFAULT_SETTINGS_PATH


func save_settings(path: String = "") -> bool:
	var target: String = path if not path.is_empty() else _settings_path
	var payload: Dictionary = {
		"schema_version": 1,
		"master": get_volume_pct("master"),
		"bgm": get_volume_pct("bgm"),
		"ambience": get_volume_pct("ambience"),
		"sfx": get_volume_pct("sfx"),
	}
	var f: FileAccess = FileAccess.open(target, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(payload, "  "))
	f.close()
	return true


func load_settings(path: String = "") -> bool:
	var target: String = path if not path.is_empty() else _settings_path
	if not FileAccess.file_exists(target):
		return false
	var txt: String = FileAccess.get_file_as_string(target)
	if txt.is_empty():
		return false
	var parsed: Dictionary = StrictJson.parse(txt, false)
	if not bool(parsed.get("ok", false)):
		return false
	var d: Dictionary = parsed.get("value", {}) as Dictionary
	for ch in ["master", "bgm", "ambience", "sfx"]:
		if d.has(ch):
			_volumes_pct[ch] = clampi(int(d[ch]), 0, 100)
	_apply_all_bus_volumes()
	volumes_changed.emit(_volumes_pct.duplicate())
	return true


# ==============================================================================
# 狀態查詢與測試輔助（不碰模擬核心）
# ==============================================================================

func get_bgm_state() -> int:
	return _bgm_state


func get_current_bgm_id() -> String:
	return _current_bgm_id


func get_world_track_id() -> String:
	return _world_track_id


func is_world_paused() -> bool:
	return _world_paused


func is_menu_player_playing() -> bool:
	return _menu_player != null and _menu_player.playing


func has_active_menu_fade_tween() -> bool:
	return _menu_fade_tween != null and _menu_fade_tween.is_valid()


func get_saved_world_position_sec() -> float:
	return _saved_world_pos_sec


func is_world_gap_active() -> bool:
	return _world_gap_active


func is_world_gap_paused() -> bool:
	return _world_gap_paused


func get_active_ambience_id() -> String:
	return _active_ambience_id


func get_last_sfx_id() -> String:
	return _last_sfx_id


func get_last_sfx_pitch_permille() -> int:
	return _last_sfx_pitch_pm


func get_sfx_play_count(sfx_id: String) -> int:
	return int(_sfx_play_count.get(sfx_id, 0))


func reset_sfx_history() -> void:
	_sfx_last_ms.clear()
	_sfx_play_count.clear()
	_last_sfx_id = ""
	_last_sfx_pitch_pm = 1000


func get_config_data() -> Dictionary:
	return _config


func simulate_world_position_sec(sec: float) -> void:
	_mock_world_pos_sec = maxf(0.0, sec)
	if _world_player != null and _world_player.playing and not _world_player.stream_paused:
		_world_player.seek(_mock_world_pos_sec)


func simulate_world_track_finished() -> void:
	_on_world_track_finished()


func get_sfx_pool_size() -> int:
	return _sfx_players.size()


# ==============================================================================
# 空指標安全靜態入口（供無 Autoload 之獨立單元測試與 UI 元件呼叫）
# ==============================================================================

static func get_instance() -> Node:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	var ml: MainLoop = Engine.get_main_loop()
	if ml is SceneTree:
		var tree: SceneTree = ml as SceneTree
		if tree.root != null and tree.root.has_node("AudioManager"):
			_instance = tree.root.get_node("AudioManager")
			return _instance
	return null


static func play_sfx_static(sfx_id: String, pitch_variant: String = "") -> bool:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("play_sfx"):
		return bool(inst.call("play_sfx", sfx_id, pitch_variant))
	return false


static func enter_main_menu_static() -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("enter_main_menu"):
		inst.call("enter_main_menu")


static func enter_world_playlist_static() -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("enter_world_playlist"):
		inst.call("enter_world_playlist")


static func enter_naval_combat_overlay_static() -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("enter_naval_combat_overlay"):
		inst.call("enter_naval_combat_overlay")


static func exit_naval_combat_overlay_static() -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("exit_naval_combat_overlay"):
		inst.call("exit_naval_combat_overlay")


static func set_ambience_static(amb_id: String, fade_ms_override: int = -1) -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("set_ambience"):
		inst.call("set_ambience", amb_id, fade_ms_override)


static func stop_ambience_static(fade_ms_override: int = -1) -> void:
	var inst: Node = get_instance()
	if inst != null and inst.has_method("stop_ambience"):
		inst.call("stop_ambience", fade_ms_override)


static func set_headless_force_mock(enabled: bool) -> void:
	_headless_force_mock = enabled

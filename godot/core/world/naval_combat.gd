extends RefCounted
## 並行海戰戰術子系統（Stage 2 / G9B — 1:1 移植 Python src/silver_sim/naval_combat.py）。
##
## 核心規格：
## - 1D 海距座標軸 x ∈ [axis_min, axis_max]，全數以 BigFrac 精確運算（零浮點、零寫死船型 ID）。
## - 每 1 Tick 所有 ACTIVE_COMBAT 存活船隻同步計算位移與火力，結尾統一套用（零先手偏袒）。
## - 單船脫離標記為 ESCAPED_STANDBY（絕不拆隊）；護航艦沉沒時按艙容佔比核銷隨船貨物。
## - 戰後船帆自動重置；生擒依 ship_type.capturable 且總船數 < max_ships_per_fleet。
## - 剿匪賞銀自所屬通商圈 GOV 依可用餘額實支（零印鈔）；完整序列化含 "enabled" 與確定性 LCG。

const IntFrac = preload("res://core/num/int_frac.gd")
const BigFrac = preload("res://core/num/big_frac.gd")
const Ledger = preload("res://core/economy/ledger.gd")
const Fleet = preload("res://core/shipping/fleet.gd")
const HullRepair = preload("res://core/shipping/hull_repair.gd")

const ORDER_BOARD: String = "board"
const ORDER_SKIRMISH: String = "skirmish"
const ORDER_RETREAT: String = "retreat"

const AMMO_SOLID: String = "solid"
const AMMO_CHAIN: String = "chain"
const AMMO_GRAPE: String = "grape"
const ALL_AMMO_TYPES: Array[String] = [AMMO_SOLID, AMMO_CHAIN, AMMO_GRAPE]

const SHIP_ACTIVE: String = "active_combat"
const SHIP_ESCAPED: String = "escaped_standby"
const SHIP_SUNK: String = "sunk"
const SHIP_SURRENDERED: String = "surrendered"
const SHIP_DERELICT: String = "derelict"

const MOTIVE_RAIDER: String = "raider"
const MOTIVE_CONVOY: String = "convoy"

const SIDE_PLAYER: String = "player"
const SIDE_PIRATE: String = "pirate"
const TRADER_TYPE_STR: String = "trader"

## 純整數 LCG 參數（與 Python _DetRng 完全一致，32-bit 遮罩無溢位）。
const DEFAULT_LCG_SEED: int = 9876543
const LCG_MULT: int = 1664525
const LCG_INC: int = 1013904223
const LCG_MASK: int = 0xFFFFFFFF
const PCT_MOD: int = 100
const BPS_SCALE: int = 10000
const MILLI_SCALE: int = 1000

## 預設設定常數（來源：economy_rules.json / naval_combat.py 規格已定）。
const DEFAULT_AXIS_MIN: int = -100
const DEFAULT_AXIS_MAX: int = 100
const DEFAULT_DEFENDER_START_X: int = -38
const DEFAULT_ATTACKER_START_X: int = 38
const DEFAULT_BOARDING_RANGE: int = 15
const DEFAULT_OPEN_DIST_MULT_BPS: int = 12000
const DEFAULT_RAIDER_OPEN_DIST_MULT_BPS: int = 8500
const DEFAULT_OPEN_DIST_UNARMED_FALLBACK: int = 40
const DEFAULT_RETREAT_AXIS_PAD: int = 120
const RAIDER_STAGE1_INTERCEPT_DIST: int = 25  # G43-P8 海盜階段一截帆控距門檻（海丈）
const DEFAULT_MID_CANNON_RANGE: int = 60
const DEFAULT_LONG_CANNON_RANGE: int = 85
const DEFAULT_SKIRMISH_HEAVY_MIN: int = 65
const DEFAULT_SKIRMISH_HEAVY_MAX: int = 80
const DEFAULT_SKIRMISH_LIGHT_MIN: int = 35
const DEFAULT_SKIRMISH_LIGHT_MAX: int = 55
const DEFAULT_SKIRMISH_TRIG_HEAVY: int = 60
const DEFAULT_SKIRMISH_TRIG_LIGHT: int = 25
const DEFAULT_MOVE_SCALE_MILLI: int = 6500
const DEFAULT_SAIL_MAX_HP: int = 100
const DEFAULT_FIRST_ROUND_DEF_BPS: int = 7500
const DEFAULT_ALLY_COVER_FIRE_BPS: int = 7000
const DEFAULT_DISENGAGE_BASE_BPS: int = 4500
const DEFAULT_DISENGAGE_RETREAT_BONUS_BPS: int = 1500
const DEFAULT_DISENGAGE_MIN_BPS: int = 2000
const DEFAULT_DISENGAGE_MAX_BPS: int = 9000
const DEFAULT_DISENGAGE_FAIL_PITY_THR: int = 2
const DEFAULT_DISENGAGE_FAIL_PITY_BONUS_BPS: int = 2500
const DEFAULT_DISENGAGE_REBOARD_IMM_TICKS: int = 1
const DEFAULT_DISENGAGE_BASE: int = 45
const DEFAULT_DISENGAGE_MIN: int = 20
const DEFAULT_DISENGAGE_MAX: int = 90
const DEFAULT_ARMORY_COST_TICK: int = 12
const DEFAULT_ARMORY_COST_DEATH: int = 50
const DEFAULT_SURRENDER_CREW_LOW_PCT: int = 25
const DEFAULT_SURRENDER_HULL_PCT: int = 50
const DEFAULT_SURRENDER_MELEE_DISADV_BPS: int = 5000
const DEFAULT_RAIDER_CHAIN_SAIL_PCT: int = 40
const DEFAULT_RAIDER_HOLD_SOLID_HULL_PCT: int = 45
const DEFAULT_RAIDER_BOARD_RATIO_BPS: int = 10500
const DEFAULT_RAIDER_RETREAT_HULL_PCT: int = 25
const DEFAULT_MAX_SHIPS_PER_FLEET: int = 8
const DEFAULT_IMMUNITY_TICKS: int = 24
const DEFAULT_STANDING_PER_SHIP: int = 35
const DEFAULT_MAX_BATTLE_TICKS: int = 96
const DEFAULT_MAX_REPORTS_KEPT: int = 120
const DEFAULT_AI_UNARMED_MARGIN: int = 20
const DEFAULT_PIRATE_CHAIN_SAIL_THR: int = 45
const DEFAULT_HIT_BASE_PCT: int = 85
const DEFAULT_HIT_MIN_PCT: int = 35
const DEFAULT_HIT_MAX_PCT: int = 95
const DEFAULT_HIT_REF_RANGE: int = 50
const DEFAULT_EVADE_SPEED_MULT: int = 18
const DEFAULT_GRAPE_HIT_BONUS_PCT: int = 10
const MAX_ROUND_EVENTS_KEPT: int = 40
const SKIRMISH_BAND_PAD_BOARD_MAX: int = 5
const SKIRMISH_BAND_PAD_BOARD_MIN: int = 1
const SKIRMISH_BAND_PAD_RANGE: int = 5
const SKIRMISH_BAND_WIDTH: int = 10
const SKIRMISH_BAND_TRIG_PAD: int = 5
const ARMORY_PTS_PER_ARMED: int = 100
const HEAVY_FALLBACK_CANNON_THR: int = 6
const DISENGAGE_SPEED_BONUS_BPS_MULT: int = 3000
const DISENGAGE_CREW_BONUS_BPS_MULT: int = 1500
const AI_RANSOM_MIN_ROUNDS: int = 3
const SENTINEL_LARGE_DIST: int = 999
const LOG_TAIL_RANSOM: int = 4
const LOG_TAIL_FINAL: int = 5
const HALF_DIV: int = 2
const EMERGENCY_CONTRIB_KEY: String = "buy_order_official_emergency"
const MEMO_RANSOM_PREFIX: String = "pirate_ransom:"
const MEMO_BOUNTY_PREFIX: String = "naval_bounty:"


class CombatShipState extends RefCounted:
	var ship_id: String = ""
	var ship_type_id: String = ""
	var ship_type: Dictionary = {}
	var side: String = SIDE_PLAYER
	var x: Array = []
	var hull_raw: int = 0
	var max_hull_raw: int = 1
	var hull_scale: int = 100
	var sail_hp: int = 100
	var crew: int = 0
	var start_crew: int = 0
	var status: String = SHIP_ACTIVE
	var order: String = ORDER_SKIRMISH
	var ammo: String = AMMO_SOLID
	var pinned_target_id: String = ""
	var pinned_by_ids: Dictionary = {}
	var cargo_capacity: Array = []
	var is_heavy_cannon: bool = false
	var manual_target_id: String = ""
	var targetable: bool = true
	var captain_combat_stat: int = 0
	var melee_partner_id: String = ""
	var melee_first_round_defender: bool = false
	var disengage_fail_streak: int = 0
	var reboard_immune_ticks: int = 0
	var reboard_immune_enemy_id: String = ""
	var crew_skill_disengage_bonus_bps: int = 0


class BattleState extends RefCounted:
	var battle_id: String = ""
	var started_tick: int = 0
	var location_label: String = ""
	var bucket_id: int = 0
	var circle_gov_id: String = ""
	var merchant_fleet_id: String = ""
	var pirate_band_id: String = ""
	var pirate_name_zh: String = ""
	var merchant_owner_type: String = ""
	var merchant_owner_id: String = ""
	var merchant_armory_pts: int = 0
	var pirate_armory_pts: int = 0
	var merchant_ships: Array = []
	var pirate_ships: Array = []
	var rounds_elapsed: int = 0
	var auto_delegate: bool = false
	var pending_ransom: bool = false
	var resolved: bool = false
	var outcome: String = ""
	var logs: Array = []
	var round_events: Array = []
	var open_dist: int = 76
	var axis_limit: int = 100
	var attacker_motive: String = MOTIVE_RAIDER
	var defender_motive: String = MOTIVE_CONVOY


var _config: Dictionary = {}
var _money_scale: int = 10000
var _qty_scale: int = 100
var _ship_types: Dictionary = {}
var _rng_state: int = DEFAULT_LCG_SEED
var _battle_seq: int = 0
var _capture_seq: int = 0
var _active_battles: Dictionary = {}
var _battle_reports: Array = []
var _pending_combat_lost_goods_raw: Dictionary = {}

var _total_battles_started: int = 0
var _total_battles_resolved: int = 0
var _total_crew_combat_lost: int = 0
var _total_crew_captured_joined: int = 0
var _total_merchant_ships_sunk: int = 0
var _total_pirate_ships_defeated: int = 0
var _total_pirate_ships_captured: int = 0
var _total_bounty_paid_raw: int = 0
var _total_ransom_cash_raw: int = 0
var _total_cargo_lost_raw_by_good: Dictionary = {}
var _total_battles_by_outcome: Dictionary = {}


func _init(
		p_config: Dictionary,
		p_money_scale: int,
		p_qty_scale: int,
		p_ship_types: Dictionary,
		p_rng_seed: int = DEFAULT_LCG_SEED) -> void:
	_config = p_config.duplicate(true)
	_money_scale = p_money_scale
	_qty_scale = p_qty_scale
	_ship_types = p_ship_types.duplicate()
	_rng_state = p_rng_seed & LCG_MASK


static func _parse_bf(v: Variant, fallback: Array) -> Array:
	if v == null:
		return fallback
	if v is Array and BigFrac.is_valid(v):
		return v as Array
	if v is PackedInt64Array and IntFrac.is_valid(v as PackedInt64Array):
		return BigFrac.from_int_frac(v as PackedInt64Array)
	return BigFrac.from_variant(v)


static func _parse_bps_or_frac(raw: Dictionary, bps_key: String, frac_key: String, fallback: Array) -> Array:
	if raw.has(bps_key):
		return BigFrac.make_ints(int(raw[bps_key]), BPS_SCALE)
	if raw.has(frac_key):
		return _parse_bf(raw[frac_key], fallback)
	return fallback


static func _parse_milli_or_frac(raw: Dictionary, milli_key: String, frac_key: String, fallback: Array) -> Array:
	if raw.has(milli_key):
		return BigFrac.make_ints(int(raw[milli_key]), MILLI_SCALE)
	if raw.has(frac_key):
		return _parse_bf(raw[frac_key], fallback)
	return fallback


static func make_config(raw: Dictionary, enabled_override: Variant = null) -> Dictionary:
	var is_enabled: bool = bool(raw.get("enabled", true)) if enabled_override == null else bool(enabled_override)
	var default_ammo: Dictionary = {
		AMMO_SOLID: {
			"hull": BigFrac.one(),
			"sail": BigFrac.make_ints(3, 20),
			"crew": BigFrac.make_ints(3, 10),
			"max_range": DEFAULT_LONG_CANNON_RANGE,
		},
		AMMO_CHAIN: {
			"hull": BigFrac.make_ints(1, 5),
			"sail": BigFrac.make_ints(13, 10),
			"crew": BigFrac.make_ints(1, 10),
			"max_range": DEFAULT_LONG_CANNON_RANGE,
		},
		AMMO_GRAPE: {
			"hull": BigFrac.make_ints(1, 4),
			"sail": BigFrac.make_ints(1, 5),
			"crew": BigFrac.make_ints(9, 5),
			"max_range": DEFAULT_MID_CANNON_RANGE,
		},
	}
	var ammo_specs: Dictionary = {}
	var raw_ammo: Variant = raw.get("ammo_multipliers", null)
	if raw_ammo is Dictionary:
		for at in ALL_AMMO_TYPES:
			var entry_v: Variant = (raw_ammo as Dictionary).get(at, null)
			if entry_v is Dictionary:
				var e: Dictionary = entry_v as Dictionary
				var def_e: Dictionary = default_ammo[at] as Dictionary
				ammo_specs[at] = {
					"hull": _parse_bf(e.get("hull", null), def_e["hull"] as Array),
					"sail": _parse_bf(e.get("sail", null), def_e["sail"] as Array),
					"crew": _parse_bf(e.get("crew", null), def_e["crew"] as Array),
					"max_range": int(e.get("max_range", int(def_e["max_range"]))),
				}
	if ammo_specs.size() != ALL_AMMO_TYPES.size():
		ammo_specs = default_ammo

	var heavy_types: Dictionary = {}
	var raw_heavy: Variant = raw.get("heavy_cannon_ship_types", [])
	if raw_heavy is Array:
		for h_v in (raw_heavy as Array):
			heavy_types[String(h_v)] = true

	return {
		"enabled": is_enabled,
		"axis_min": int(raw.get("axis_min", DEFAULT_AXIS_MIN)),
		"axis_max": int(raw.get("axis_max", DEFAULT_AXIS_MAX)),
		"defender_start_x": int(raw.get("defender_start_x", DEFAULT_DEFENDER_START_X)),
		"attacker_start_x": int(raw.get("attacker_start_x", DEFAULT_ATTACKER_START_X)),
		"boarding_range": int(raw.get("boarding_range", DEFAULT_BOARDING_RANGE)),
		"open_dist_range_mult_bps": int(raw.get("open_dist_range_mult_bps", DEFAULT_OPEN_DIST_MULT_BPS)),
		"raider_open_dist_range_mult_bps": int(raw.get("raider_open_dist_range_mult_bps", DEFAULT_RAIDER_OPEN_DIST_MULT_BPS)),
		"open_dist_unarmed_fallback": int(raw.get("open_dist_unarmed_fallback", DEFAULT_OPEN_DIST_UNARMED_FALLBACK)),
		"retreat_axis_pad": int(raw.get("retreat_axis_pad", DEFAULT_RETREAT_AXIS_PAD)),
		"mid_cannon_range": int(raw.get("mid_cannon_range", DEFAULT_MID_CANNON_RANGE)),
		"long_cannon_range": int(raw.get("long_cannon_range", DEFAULT_LONG_CANNON_RANGE)),
		"heavy_cannon_ship_types": heavy_types,
		"skirmish_heavy_min_range": int(raw.get("skirmish_heavy_min_range", DEFAULT_SKIRMISH_HEAVY_MIN)),
		"skirmish_heavy_max_range": int(raw.get("skirmish_heavy_max_range", DEFAULT_SKIRMISH_HEAVY_MAX)),
		"skirmish_light_min_range": int(raw.get("skirmish_light_min_range", DEFAULT_SKIRMISH_LIGHT_MIN)),
		"skirmish_light_max_range": int(raw.get("skirmish_light_max_range", DEFAULT_SKIRMISH_LIGHT_MAX)),
		"skirmish_retreat_trigger_heavy": int(raw.get("skirmish_retreat_trigger_heavy", DEFAULT_SKIRMISH_TRIG_HEAVY)),
		"skirmish_retreat_trigger_light": int(raw.get("skirmish_retreat_trigger_light", DEFAULT_SKIRMISH_TRIG_LIGHT)),
		"skirmish_fallback_speed_mult": _parse_bps_or_frac(raw, "skirmish_fallback_speed_mult_bps", "skirmish_fallback_speed_mult", BigFrac.make_ints(7, 10)),
		"skirmish_broadside_damage_mult": _parse_bf(raw.get("skirmish_broadside_damage_mult", null), BigFrac.make_ints(23, 20)),
		"move_cells_to_axis_scale": _parse_milli_or_frac(raw, "move_cells_to_axis_scale_milli", "move_cells_to_axis_scale", BigFrac.make_ints(DEFAULT_MOVE_SCALE_MILLI, MILLI_SCALE)),
		"sail_max_hp": int(raw.get("sail_max_hp", DEFAULT_SAIL_MAX_HP)),
		"sail_speed_base_ratio": _parse_bf(raw.get("sail_speed_base_ratio", null), BigFrac.make_ints(1, 4)),
		"sail_speed_variable_ratio": _parse_bf(raw.get("sail_speed_variable_ratio", null), BigFrac.make_ints(3, 4)),
		"ammo_specs": ammo_specs,
		"base_hull_damage_per_cannon": _parse_milli_or_frac(raw, "base_hull_damage_per_cannon_milli", "base_hull_damage_per_cannon", BigFrac.make_ints(11, 10)),
		"base_sail_damage_per_cannon": _parse_milli_or_frac(raw, "base_sail_damage_per_cannon_milli", "base_sail_damage_per_cannon", BigFrac.make_ints(9, 10)),
		"base_crew_shrapnel_per_cannon": _parse_milli_or_frac(raw, "base_crew_shrapnel_per_cannon_milli", "base_crew_shrapnel_per_cannon", BigFrac.make_ints(1, 4)),
		"hull_yellow_firepower_mult": _parse_bf(raw.get("hull_yellow_firepower_mult", null), BigFrac.make_ints(7, 10)),
		"hull_red_firepower_mult": _parse_bf(raw.get("hull_red_firepower_mult", null), BigFrac.make_ints(2, 5)),
		"anti_boarding_shrapnel_mult": _parse_bf(raw.get("anti_boarding_shrapnel_mult", null), BigFrac.make_ints(1, 2)),
		"anti_boarding_melee_mult": _parse_bf(raw.get("anti_boarding_melee_mult", null), BigFrac.make_ints(3, 20)),
		"unarmed_boarding_power_mult": _parse_bf(raw.get("unarmed_boarding_power_mult", null), BigFrac.make_ints(7, 20)),
		"unarmed_casualty_mult": _parse_bf(raw.get("unarmed_casualty_mult", null), BigFrac.make_ints(3, 2)),
		"boarding_base_casualty_rate": _parse_bps_or_frac(raw, "melee_base_rate_bps", "boarding_base_casualty_rate", BigFrac.make_ints(2, 25)),
		"first_round_boarding_defense_mult_bps": int(raw.get("first_round_boarding_defense_mult_bps", DEFAULT_FIRST_ROUND_DEF_BPS)),
		"ally_cover_fire_mult_bps": int(raw.get("ally_cover_fire_mult_bps", DEFAULT_ALLY_COVER_FIRE_BPS)),
		"disengage_base_bps": int(raw.get("disengage_base_bps", DEFAULT_DISENGAGE_BASE_BPS)),
		"disengage_retreat_bonus_bps": int(raw.get("disengage_retreat_bonus_bps", DEFAULT_DISENGAGE_RETREAT_BONUS_BPS)),
		"disengage_min_bps": int(raw.get("disengage_min_bps", DEFAULT_DISENGAGE_MIN_BPS)),
		"disengage_max_bps": int(raw.get("disengage_max_bps", DEFAULT_DISENGAGE_MAX_BPS)),
		"disengage_fail_pity_threshold": int(raw.get("disengage_fail_pity_threshold", DEFAULT_DISENGAGE_FAIL_PITY_THR)),
		"disengage_fail_pity_bonus_bps": int(raw.get("disengage_fail_pity_bonus_bps", DEFAULT_DISENGAGE_FAIL_PITY_BONUS_BPS)),
		"disengage_reboard_immunity_ticks": int(raw.get("disengage_reboard_immunity_ticks", DEFAULT_DISENGAGE_REBOARD_IMM_TICKS)),
		"disengage_base_chance_pct": int(raw.get("disengage_base_chance_pct", DEFAULT_DISENGAGE_BASE)),
		"disengage_min_chance_pct": int(raw.get("disengage_min_chance_pct", DEFAULT_DISENGAGE_MIN)),
		"disengage_max_chance_pct": int(raw.get("disengage_max_chance_pct", DEFAULT_DISENGAGE_MAX)),
		"armory_cost_per_armed_tick": int(raw.get("armory_cost_per_armed_tick", DEFAULT_ARMORY_COST_TICK)),
		"armory_cost_per_armed_death": int(raw.get("armory_cost_per_armed_death", DEFAULT_ARMORY_COST_DEATH)),
		"surrender_crew_ratio": _parse_bf(raw.get("surrender_crew_ratio", null), BigFrac.make_ints(1, 4)),
		"surrender_crew_low_pct": int(raw.get("surrender_crew_low_pct", DEFAULT_SURRENDER_CREW_LOW_PCT)),
		"surrender_hull_pct": int(raw.get("surrender_hull_pct", DEFAULT_SURRENDER_HULL_PCT)),
		"surrender_melee_disadvantage_bps": int(raw.get("surrender_melee_disadvantage_bps", DEFAULT_SURRENDER_MELEE_DISADV_BPS)),
		"raider_chain_sail_threshold_pct": int(raw.get("raider_chain_sail_threshold_pct", DEFAULT_RAIDER_CHAIN_SAIL_PCT)),
		"raider_hold_solid_hull_pct": int(raw.get("raider_hold_solid_hull_pct", DEFAULT_RAIDER_HOLD_SOLID_HULL_PCT)),
		"raider_boarding_power_ratio_bps": int(raw.get("raider_boarding_power_ratio_bps", DEFAULT_RAIDER_BOARD_RATIO_BPS)),
		"raider_retreat_hull_pct": int(raw.get("raider_retreat_hull_pct", DEFAULT_RAIDER_RETREAT_HULL_PCT)),
		"max_ships_per_fleet": int(raw.get("max_ships_per_fleet", DEFAULT_MAX_SHIPS_PER_FLEET)),
		"ransom_cargo_share": _parse_bf(raw.get("ransom_cargo_share", null), BigFrac.make_ints(2, 5)),
		"ransom_cash_ratio_of_cargo_value": _parse_bf(raw.get("ransom_cash_ratio_of_cargo_value", null), BigFrac.make_ints(1, 4)),
		"ransom_cash_min_taels": _parse_bf(raw.get("ransom_cash_min_taels", null), BigFrac.from_int(200)),
		"ransom_cash_max_taels": _parse_bf(raw.get("ransom_cash_max_taels", null), BigFrac.from_int(5000)),
		"post_battle_immunity_ticks": int(raw.get("post_battle_immunity_ticks", 48)),
		"convoy_outgunned_retreat_enabled": bool(raw.get("convoy_outgunned_retreat_enabled", true)),
		"bounty_per_pirate_ship_taels": _parse_bf(raw.get("bounty_per_pirate_ship_taels", null), BigFrac.from_int(1200)),
		"scuttle_prize_per_ship_taels": _parse_bf(raw.get("scuttle_prize_per_ship_taels", null), BigFrac.from_int(600)),
		"bounty_standing_points_per_ship": int(raw.get("bounty_standing_points_per_ship", DEFAULT_STANDING_PER_SHIP)),
		"max_battle_ticks": int(raw.get("max_battle_ticks", DEFAULT_MAX_BATTLE_TICKS)),
		"max_battle_reports_kept": int(raw.get("max_battle_reports_kept", DEFAULT_MAX_REPORTS_KEPT)),
		"ai_ransom_hull_ratio": _parse_bf(raw.get("ai_ransom_hull_ratio", null), BigFrac.make_ints(2, 5)),
		"ai_ransom_crew_ratio": _parse_bf(raw.get("ai_ransom_crew_ratio", null), BigFrac.make_ints(11, 20)),
		"ai_ransom_unarmed_boarding_margin": int(raw.get("ai_ransom_unarmed_boarding_margin", DEFAULT_AI_UNARMED_MARGIN)),
		"pirate_chain_shot_target_sail_threshold": int(raw.get("pirate_chain_shot_target_sail_threshold", DEFAULT_PIRATE_CHAIN_SAIL_THR)),
		"pirate_grape_shot_crew_ratio": _parse_bf(raw.get("pirate_grape_shot_crew_ratio", null), BigFrac.make_ints(2, 5)),
		"hit_base_pct": int(raw.get("hit_base_pct", DEFAULT_HIT_BASE_PCT)),
		"hit_min_pct": int(raw.get("hit_min_pct", DEFAULT_HIT_MIN_PCT)),
		"hit_max_pct": int(raw.get("hit_max_pct", DEFAULT_HIT_MAX_PCT)),
		"hit_ref_range": int(raw.get("hit_ref_range", DEFAULT_HIT_REF_RANGE)),
		"hit_range_slope": _parse_bf(raw.get("hit_range_slope", null), BigFrac.make_ints(1, 2)),
		"evade_speed_mult": int(raw.get("evade_speed_mult", DEFAULT_EVADE_SPEED_MULT)),
		"evade_boarding_stance_mult": _parse_bf(raw.get("evade_boarding_stance_mult", null), BigFrac.make_ints(1, 2)),
		"grape_hit_bonus_pct": int(raw.get("grape_hit_bonus_pct", DEFAULT_GRAPE_HIT_BONUS_PCT)),
		"captain_hit_stat_slope": _parse_bf(raw.get("captain_hit_stat_slope", null), BigFrac.make_ints(1, 4)),
	}


static func _bf_abs(f: Array) -> Array:
	return BigFrac.neg(f) if BigFrac.sign_of(f) < 0 else f


static func _bf_floor_pos(f: Array) -> int:
	if BigFrac.sign_of(f) <= 0:
		return 0
	return BigFrac.floor_int(f)


static func _bf_ceil_pos(f: Array) -> int:
	if BigFrac.sign_of(f) <= 0:
		return 0
	return BigFrac.ceil_int(f)


static func _bf_clamp(v: Array, lo: Array, hi: Array) -> Array:
	if BigFrac.cmp(v, lo) < 0:
		return lo
	if BigFrac.cmp(v, hi) > 0:
		return hi
	return v


func _money_raw_floor(val: Array) -> int:
	return _bf_floor_pos(BigFrac.mul(val, BigFrac.from_int(_money_scale)))


func _rng_next_int(mod_val: int) -> int:
	if mod_val <= 1:
		return 0
	_rng_state = (_rng_state * LCG_MULT + LCG_INC) & LCG_MASK
	return _rng_state % mod_val


func _rng_next_pct() -> int:
	return _rng_next_int(PCT_MOD)


func config() -> Dictionary:
	return _config


func enabled() -> bool:
	return bool(_config.get("enabled", false))


func set_enabled(val: bool) -> void:
	_config["enabled"] = val


func total_crew_combat_lost() -> int:
	return _total_crew_combat_lost


func total_crew_captured_joined() -> int:
	return _total_crew_captured_joined


func active_battles() -> Array:
	var keys: Array = _active_battles.keys()
	keys.sort()
	var out: Array = []
	for k in keys:
		out.append(_active_battles[k])
	return out


func get_battle(battle_id: String) -> BattleState:
	return _active_battles.get(battle_id, null) as BattleState


func get_battle_for_fleet(fleet_id: String) -> BattleState:
	for b_v in _active_battles.values():
		var b: BattleState = b_v as BattleState
		if b.merchant_fleet_id == fleet_id:
			return b
	return null


func battle_reports() -> Array:
	return _battle_reports.duplicate()


func pending_combat_lost_goods_raw() -> Dictionary:
	return _pending_combat_lost_goods_raw.duplicate()


func consume_pending_combat_lost_goods() -> Dictionary:
	var snap: Dictionary = _pending_combat_lost_goods_raw.duplicate()
	_pending_combat_lost_goods_raw.clear()
	return snap


func _is_heavy_ship_type(spec: Dictionary) -> bool:
	var ht: Dictionary = _config.get("heavy_cannon_ship_types", {}) as Dictionary
	if not ht.is_empty():
		return ht.has(String(spec["ship_type_id"]))
	return int(spec.get("cannons", 0)) >= HEAVY_FALLBACK_CANNON_THR


func _default_order_for_ship(spec: Dictionary) -> String:
	if int(spec.get("cannons", 0)) <= 0:
		return ORDER_RETREAT
	return ORDER_SKIRMISH


func _ship_weapon_range(st: CombatShipState) -> int:
	if int(st.ship_type.get("cannons", 0)) <= 0:
		return 0
	if st.is_heavy_cannon:
		return int(_config["long_cannon_range"])
	return int(_config["mid_cannon_range"])


func _hull_firepower_mult(st: CombatShipState, hull_cfg: Variant) -> Array:
	var ratio: Array = BigFrac.make_ints(maxi(0, st.hull_raw), maxi(1, st.max_hull_raw))
	var red_thr: Array = BigFrac.from_int_frac(hull_cfg["red_zone_mandatory_ratio"] as PackedInt64Array) if hull_cfg is Dictionary else BigFrac.make_ints(1, 5)
	var yel_thr: Array = BigFrac.from_int_frac(hull_cfg["yellow_zone_upper_ratio"] as PackedInt64Array) if hull_cfg is Dictionary else BigFrac.make_ints(3, 5)
	if BigFrac.cmp(ratio, red_thr) <= 0:
		return _config["hull_red_firepower_mult"] as Array
	if BigFrac.cmp(ratio, yel_thr) <= 0:
		return _config["hull_yellow_firepower_mult"] as Array
	return BigFrac.one()


func _sail_speed_mult(sail_hp: int) -> Array:
	var smax: int = int(_config["sail_max_hp"])
	var clamped: int = clampi(sail_hp, 0, smax)
	return BigFrac.add(
		_config["sail_speed_base_ratio"] as Array,
		BigFrac.mul(_config["sail_speed_variable_ratio"] as Array, BigFrac.make_ints(clamped, smax))
	)


func _ship_move_speed(st: CombatShipState, hull_cfg: Variant) -> Array:
	var hull_ratio_if: PackedInt64Array = IntFrac.make(maxi(0, st.hull_raw), maxi(1, st.max_hull_raw))
	var hull_mult_bf: Array = BigFrac.one()
	if hull_cfg is Dictionary and bool((hull_cfg as Dictionary).get("enabled", false)):
		hull_mult_bf = BigFrac.from_int_frac(HullRepair.compute_hull_speed_multiplier(hull_ratio_if, hull_cfg as Dictionary))
	var min_c: int = maxi(1, int(st.ship_type["min_crew"]))
	var crew_mult: Array = BigFrac.one()
	if st.crew < min_c:
		var cr: Array = BigFrac.make_ints(maxi(0, st.crew), min_c)
		var fl: Array = BigFrac.make_ints(1, 2)
		crew_mult = cr if BigFrac.cmp(cr, fl) > 0 else fl
	var sail_mult: Array = _sail_speed_mult(st.sail_hp)
	var base_spd: Array = BigFrac.from_int_frac(st.ship_type["speed_cells_per_tick"] as PackedInt64Array)
	var move_scale: Array = _parse_bf(_config["move_cells_to_axis_scale"], BigFrac.make_ints(DEFAULT_MOVE_SCALE_MILLI, MILLI_SCALE))
	return BigFrac.mul(BigFrac.mul(BigFrac.mul(BigFrac.mul(base_spd, move_scale), hull_mult_bf), crew_mult), sail_mult)


func _ship_weapon_range_spec(spec: Dictionary) -> int:
	if int(spec.get("cannons", 0)) <= 0:
		return 0
	if _is_heavy_ship_type(spec):
		return int(_config["long_cannon_range"])
	return int(_config["mid_cannon_range"])


func _compute_open_dist_and_axis(merchant_ships: Array, pirate_ships: Array, attacker_motive: String = "") -> Array:
	var max_range: int = 0
	for s_v in merchant_ships:
		var sh: Dictionary = s_v as Dictionary
		var r: int = _ship_weapon_range_spec(sh["ship_type"] as Dictionary)
		if r > max_range:
			max_range = r
	for s_v in pirate_ships:
		var sh2: Dictionary = s_v as Dictionary
		var r2: int = _ship_weapon_range_spec(sh2["ship_type"] as Dictionary)
		if r2 > max_range:
			max_range = r2
	var open_dist: int = int(_config["open_dist_unarmed_fallback"])
	if max_range > 0:
		var mult_bps: int = (
			int(_config["raider_open_dist_range_mult_bps"])
			if attacker_motive == MOTIVE_RAIDER
			else int(_config["open_dist_range_mult_bps"])
		)
		open_dist = (max_range * mult_bps + (BPS_SCALE / HALF_DIV)) / BPS_SCALE
	var half_dist: int = open_dist / HALF_DIV
	var axis_limit: int = half_dist + int(_config["retreat_axis_pad"])
	var def_x: int = -half_dist
	var atk_x: int = open_dist - half_dist
	return [open_dist, axis_limit, def_x, atk_x]


func _make_combat_ship(sh: Dictionary, side: String, start_x: int, order: String) -> CombatShipState:
	var spec: Dictionary = sh["ship_type"] as Dictionary
	var cs: CombatShipState = CombatShipState.new()
	cs.ship_id = String(sh["ship_id"])
	cs.ship_type_id = String(spec["ship_type_id"])
	cs.ship_type = spec
	cs.side = side
	cs.x = BigFrac.from_int(start_x)
	cs.hull_raw = int(sh["current_hull_raw"])
	cs.max_hull_raw = int(sh["max_hull_raw"])
	cs.hull_scale = int(sh["hull_scale"])
	cs.sail_hp = int(_config["sail_max_hp"])
	cs.crew = int(sh["crew_count"])
	cs.start_crew = int(sh["crew_count"])
	cs.status = SHIP_ACTIVE
	cs.order = order
	cs.ammo = AMMO_SOLID
	cs.cargo_capacity = BigFrac.from_int_frac(spec["cargo_capacity"] as PackedInt64Array)
	cs.is_heavy_cannon = _is_heavy_ship_type(spec)
	return cs


func start_battle(
		merchant_fleet: Fleet.FleetInstance,
		pirate_band_id: String,
		pirate_name_zh: String,
		pirate_ships: Array,
		pirate_armory_pts: int,
		circle_gov_id: String,
		location_label: String,
		bucket_id: int,
		current_tick: int,
		auto_delegate: bool = false,
		attacker_motive: String = MOTIVE_RAIDER,
		defender_motive: String = MOTIVE_CONVOY) -> BattleState:
	_battle_seq += 1
	var bid: String = "battle_%d_%04d" % [current_tick, _battle_seq]
	var geom: Array = _compute_open_dist_and_axis(merchant_fleet.ships, pirate_ships, attacker_motive)
	var open_dist: int = int(geom[0])
	var axis_limit: int = int(geom[1])
	var def_x: int = int(geom[2])
	var atk_x: int = int(geom[3])
	var b: BattleState = BattleState.new()
	b.battle_id = bid
	b.started_tick = current_tick
	b.location_label = location_label
	b.bucket_id = bucket_id
	b.circle_gov_id = circle_gov_id
	b.merchant_fleet_id = merchant_fleet.fleet_id
	b.pirate_band_id = pirate_band_id
	b.pirate_name_zh = pirate_name_zh
	b.merchant_owner_type = String(merchant_fleet.owner_account_ref[Fleet.ACCT_TYPE_POS])
	b.merchant_owner_id = String(merchant_fleet.owner_account_ref[Fleet.ACCT_ENTITY_POS])
	b.merchant_armory_pts = merchant_fleet.armory_pts
	b.pirate_armory_pts = maxi(0, pirate_armory_pts)
	b.auto_delegate = auto_delegate
	b.open_dist = open_dist
	b.axis_limit = axis_limit
	b.attacker_motive = attacker_motive
	b.defender_motive = defender_motive
	b.logs.append("於%s遭遇%s（海距 %d 海丈）" % [location_label, pirate_name_zh, open_dist])

	for s_v in merchant_fleet.ships:
		var sh: Dictionary = s_v as Dictionary
		var spec: Dictionary = sh["ship_type"] as Dictionary
		b.merchant_ships.append(_make_combat_ship(sh, SIDE_PLAYER, def_x, _default_order_for_ship(spec)))
	var board_thr: Array = BigFrac.make_ints(6, 5)
	for s_v in pirate_ships:
		var sh: Dictionary = s_v as Dictionary
		var spec: Dictionary = sh["ship_type"] as Dictionary
		var b_mult: Array = BigFrac.from_int_frac(spec["boarding_mult"] as PackedInt64Array)
		var p_order: String = ORDER_BOARD if (BigFrac.cmp(b_mult, board_thr) >= 0 or int(spec["cannons"]) < HEAVY_FALLBACK_CANNON_THR) else ORDER_SKIRMISH
		b.pirate_ships.append(_make_combat_ship(sh, SIDE_PIRATE, atk_x, p_order))

	_active_battles[bid] = b
	merchant_fleet.set_active_battle_id(bid)
	_total_battles_started += 1
	return b


func set_ship_order(battle_id: String, ship_id: String, order: String) -> bool:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return false
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.ship_id == ship_id and s.status == SHIP_ACTIVE:
			s.order = order
			return true
	return false


func set_ship_ammo(battle_id: String, ship_id: String, ammo: String) -> bool:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return false
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.ship_id == ship_id and s.status == SHIP_ACTIVE:
			s.ammo = ammo
			return true
	return false


func set_ship_target(battle_id: String, ship_id: String, target_ship_id: String) -> bool:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return false
	var actor: CombatShipState = null
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.ship_id == ship_id and s.status == SHIP_ACTIVE:
			actor = s
			break
	if actor == null:
		return false
	if target_ship_id.is_empty():
		actor.manual_target_id = ""
		return true
	for e_v in b.pirate_ships:
		var e: CombatShipState = e_v as CombatShipState
		if e.ship_id == target_ship_id and e.status == SHIP_ACTIVE and e.targetable:
			actor.manual_target_id = target_ship_id
			return true
	return false


func set_fleet_order(battle_id: String, order: String) -> int:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return 0
	var cnt: int = 0
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.status == SHIP_ACTIVE:
			s.order = order
			cnt += 1
	return cnt


func set_fleet_ammo(battle_id: String, ammo: String) -> int:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return 0
	var cnt: int = 0
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.status == SHIP_ACTIVE:
			s.ammo = ammo
			cnt += 1
	return cnt


func set_auto_delegate(battle_id: String, is_on: bool) -> bool:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return false
	b.auto_delegate = is_on
	return true


func request_ransom(battle_id: String) -> bool:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return false
	b.pending_ransom = true
	return true


func _active_list(ships: Array) -> Array:
	var out: Array = []
	for s_v in ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.status == SHIP_ACTIVE:
			out.append(s)
	return out


func _append_round_event(
		b: BattleState,
		current_tick: int,
		kind: String,
		actor: CombatShipState,
		target: CombatShipState,
		ammo: String = "",
		hull_d: int = 0,
		sail_d: int = 0,
		crew_d: int = 0) -> void:
	b.round_events.append({
		"tick": current_tick,
		"round": b.rounds_elapsed,
		"kind": kind,
		"actor_id": actor.ship_id,
		"actor_name_zh": actor.ship_id,
		"actor_side": actor.side,
		"target_id": target.ship_id if target != null else "",
		"target_name_zh": target.ship_id if target != null else "",
		"target_side": target.side if target != null else "",
		"ammo": ammo,
		"hull_dmg": hull_d,
		"sail_dmg": sail_d,
		"crew_dmg": crew_d,
	})
	while b.round_events.size() > MAX_ROUND_EVENTS_KEPT:
		b.round_events.pop_front()


func _pick_nearest(actor: CombatShipState, enemies: Array) -> CombatShipState:
	if enemies.is_empty():
		return null
	var pool: Array = enemies
	if not actor.pinned_by_ids.is_empty():
		var pinned_alive: Array = []
		for e_v in enemies:
			var e: CombatShipState = e_v as CombatShipState
			if actor.pinned_by_ids.has(e.ship_id):
				pinned_alive.append(e)
		if not pinned_alive.is_empty():
			pool = pinned_alive
	var best: CombatShipState = pool[0] as CombatShipState
	var best_dist: Array = _bf_abs(BigFrac.sub(best.x, actor.x))
	for i in range(1, pool.size()):
		var cand: CombatShipState = pool[i] as CombatShipState
		var cd: Array = _bf_abs(BigFrac.sub(cand.x, actor.x))
		var cmp_d: int = BigFrac.cmp(cd, best_dist)
		if cmp_d < 0 or (cmp_d == 0 and cand.ship_id < best.ship_id):
			best = cand
			best_dist = cd
	return best


func _resolve_target(actor: CombatShipState, enemies: Array) -> CombatShipState:
	if enemies.is_empty():
		return null
	if not actor.pinned_by_ids.is_empty():
		var pinned_alive: Array = []
		for e_v in enemies:
			var e: CombatShipState = e_v as CombatShipState
			if actor.pinned_by_ids.has(e.ship_id):
				pinned_alive.append(e)
		if not pinned_alive.is_empty():
			var best_p: CombatShipState = pinned_alive[0] as CombatShipState
			var best_pd: Array = _bf_abs(BigFrac.sub(best_p.x, actor.x))
			for i in range(1, pinned_alive.size()):
				var cand_p: CombatShipState = pinned_alive[i] as CombatShipState
				var cpd: Array = _bf_abs(BigFrac.sub(cand_p.x, actor.x))
				var cmp_pd: int = BigFrac.cmp(cpd, best_pd)
				if cmp_pd < 0 or (cmp_pd == 0 and cand_p.ship_id < best_p.ship_id):
					best_p = cand_p
					best_pd = cpd
			return best_p
	if not actor.manual_target_id.is_empty():
		for e_v in enemies:
			var e: CombatShipState = e_v as CombatShipState
			if e.ship_id == actor.manual_target_id and e.targetable:
				return e
		actor.manual_target_id = ""
	return _pick_nearest(actor, enemies)


func _calc_boarding_power(ship: CombatShipState, pool_pts: int) -> Array:
	var arm: Array = _calc_armed_counts(ship.crew, pool_pts)
	var c_armed: int = int(arm[0])
	var c_unarmed: int = int(arm[1])
	var unarmed_pwr: Array = _config["unarmed_boarding_power_mult"] as Array
	var b_mult: Array = BigFrac.from_int_frac(ship.ship_type["boarding_mult"] as PackedInt64Array)
	return BigFrac.mul(
		BigFrac.add(BigFrac.from_int(c_armed), BigFrac.mul(BigFrac.from_int(c_unarmed), unarmed_pwr)),
		b_mult
	)


func _calc_side_firepower(ships: Array, hull_cfg: Variant) -> Array:
	var total: Array = BigFrac.zero()
	var one_bf: Array = BigFrac.one()
	for s_v in ships:
		var s: CombatShipState = s_v as CombatShipState
		var cannons_i: int = int(s.ship_type["cannons"])
		if s.status != SHIP_ACTIVE or cannons_i <= 0:
			continue
		var hp_mult: Array = _hull_firepower_mult(s, hull_cfg)
		var min_c: int = maxi(1, int(s.ship_type["min_crew"]))
		var crew_op: Array = BigFrac.min_val(one_bf, BigFrac.make_ints(maxi(0, s.crew), min_c))
		total = BigFrac.add(total, BigFrac.mul(BigFrac.mul(BigFrac.from_int(cannons_i), hp_mult), crew_op))
	return total


func _is_reboard_immune_pair(a: CombatShipState, b: CombatShipState) -> bool:
	if a.reboard_immune_ticks > 0 and a.reboard_immune_enemy_id == b.ship_id:
		return true
	if b.reboard_immune_ticks > 0 and b.reboard_immune_enemy_id == a.ship_id:
		return true
	return false


func _clear_melee_link(s: CombatShipState, all_ships_by_id: Dictionary) -> void:
	var pid: String = s.melee_partner_id
	if not pid.is_empty() and all_ships_by_id.has(pid):
		var partner: CombatShipState = all_ships_by_id[pid] as CombatShipState
		if partner.melee_partner_id == s.ship_id:
			partner.melee_partner_id = ""
			partner.melee_first_round_defender = false
			partner.pinned_target_id = ""
			partner.pinned_by_ids.erase(s.ship_id)
	s.melee_partner_id = ""
	s.melee_first_round_defender = false
	s.pinned_target_id = ""
	s.pinned_by_ids.clear()


func _pick_nearest_ship_in(actor: CombatShipState, pool: Array) -> CombatShipState:
	if pool.is_empty():
		return null
	var best: CombatShipState = pool[0] as CombatShipState
	var best_d: Array = _bf_abs(BigFrac.sub(best.x, actor.x))
	for i in range(1, pool.size()):
		var cand: CombatShipState = pool[i] as CombatShipState
		var cd: Array = _bf_abs(BigFrac.sub(cand.x, actor.x))
		var c: int = BigFrac.cmp(cd, best_d)
		if c < 0 or (c == 0 and cand.ship_id < best.ship_id):
			best = cand
			best_d = cd
	return best


func _pick_unengaged_enemy(actor: CombatShipState, enemies: Array) -> CombatShipState:
	var free: Array = []
	for e_v in enemies:
		var e: CombatShipState = e_v as CombatShipState
		if e.melee_partner_id.is_empty() and not _is_reboard_immune_pair(actor, e):
			free.append(e)
	return _pick_nearest_ship_in(actor, free)


func _apply_motive_ai_for_ship(
		actor: CombatShipState,
		motive: String,
		enemies: Array,
		own_firepower: Array,
		enemy_firepower: Array,
		own_pool_pts: int,
		enemy_pool_pts: int,
		logs: Array = []) -> void:
	if enemies.is_empty():
		return
	var cfg: Dictionary = _config
	if motive == MOTIVE_CONVOY:
		if int(actor.ship_type["cannons"]) <= 0:
			actor.order = ORDER_RETREAT
			return
		if (
			bool(cfg.get("convoy_outgunned_retreat_enabled", true))
			and String(actor.ship_type.get("ship_role", "")) != "warship"
			and BigFrac.cmp(own_firepower, enemy_firepower) < 0
		):
			actor.order = ORDER_RETREAT
			return
		actor.order = ORDER_SKIRMISH
		if actor.melee_partner_id.is_empty():
			var engaged: Array = []
			for e_v in enemies:
				var e: CombatShipState = e_v as CombatShipState
				if not e.melee_partner_id.is_empty():
					engaged.append(e)
			if not engaged.is_empty():
				var cover_tgt: CombatShipState = _pick_nearest_ship_in(actor, engaged)
				actor.manual_target_id = cover_tgt.ship_id
		return

	# 通用劫掠動機（raider）
	var retreat_hull_pct: int = int(cfg["raider_retreat_hull_pct"])
	if actor.hull_raw * PCT_MOD < actor.max_hull_raw * retreat_hull_pct and BigFrac.cmp(own_firepower, enemy_firepower) < 0:
		actor.order = ORDER_RETREAT
		return

	var target: CombatShipState = null
	if not actor.melee_partner_id.is_empty():
		for e_v in enemies:
			var e: CombatShipState = e_v as CombatShipState
			if e.ship_id == actor.melee_partner_id:
				target = e
				break
	else:
		target = _pick_unengaged_enemy(actor, enemies)
		if target == null:
			target = _pick_nearest_ship_in(actor, enemies)
			actor.manual_target_id = target.ship_id
			actor.order = ORDER_SKIRMISH
		else:
			actor.manual_target_id = target.ship_id
	if target == null:
		return

	var prev_order: String = actor.order
	var prev_ammo: String = actor.ammo
	var my_pwr: Array = _calc_boarding_power(actor, own_pool_pts)
	var t_pwr: Array = _calc_boarding_power(target, enemy_pool_pts)
	var can_board_target: bool = target.melee_partner_id.is_empty() and not _is_reboard_immune_pair(actor, target)
	var ratio_bps: int = int(cfg["raider_boarding_power_ratio_bps"])
	var boarding_adv: bool = (
		BigFrac.sign_of(t_pwr) <= 0
		or BigFrac.cmp(BigFrac.mul(my_pwr, BigFrac.from_int(BPS_SCALE)), BigFrac.mul(t_pwr, BigFrac.from_int(ratio_bps))) >= 0
	)
	var target_unarmed: bool = int(target.ship_type["cannons"]) <= 0
	var want_board: bool = target_unarmed or target.sail_hp <= 0 or boarding_adv
	var sail_max: int = int(cfg["sail_max_hp"])
	var t_sail_high: bool = target.sail_hp * PCT_MOD > sail_max * int(cfg["raider_chain_sail_threshold_pct"])
	var t_hull_low: bool = target.hull_raw * PCT_MOD <= target.max_hull_raw * int(cfg["raider_hold_solid_hull_pct"])
	var dist: Array = _bf_abs(BigFrac.sub(target.x, actor.x))
	var stage1_dist_bf: Array = BigFrac.from_int(RAIDER_STAGE1_INTERCEPT_DIST)
	var ammo_specs: Dictionary = cfg["ammo_specs"] as Dictionary
	var grape_max_rng: int = int((ammo_specs[AMMO_GRAPE] as Dictionary)["max_range"])
	var actor_bm: Array = BigFrac.from_int_frac(actor.ship_type["boarding_mult"] as PackedInt64Array)

	if not actor.melee_partner_id.is_empty():
		actor.order = ORDER_BOARD if want_board else ORDER_SKIRMISH
		if t_hull_low:
			actor.ammo = AMMO_CHAIN if t_sail_high else AMMO_GRAPE
		elif t_sail_high:
			actor.ammo = AMMO_CHAIN
		elif (
			BigFrac.cmp(dist, BigFrac.from_int(grape_max_rng)) <= 0
			and BigFrac.cmp(actor_bm, BigFrac.one()) > 0
			and target.crew > 0
		):
			actor.ammo = AMMO_GRAPE
		else:
			actor.ammo = AMMO_SOLID
	elif target.melee_partner_id.is_empty() and t_sail_high and BigFrac.cmp(dist, stage1_dist_bf) > 0:
		# 階段一（斷帆攔截／控距消耗）：目標帆高且尚在 25 海丈外，強制鏈彈削帆；遇帶炮強敵改游鬥不盲衝
		if target_unarmed:
			actor.order = ORDER_BOARD if can_board_target else ORDER_SKIRMISH
		elif not boarding_adv:
			actor.order = ORDER_SKIRMISH
		else:
			actor.order = ORDER_BOARD if can_board_target else ORDER_SKIRMISH
		actor.ammo = AMMO_CHAIN
	else:
		# 階段二（殘帆合圍接舷）：敵帆 <= 40% 或距離 <= 25 海丈
		if want_board and can_board_target:
			actor.order = ORDER_BOARD
		else:
			actor.order = ORDER_SKIRMISH
		if (
			(not t_sail_high)
			and BigFrac.cmp(dist, BigFrac.from_int(grape_max_rng)) <= 0
			and target.crew > 0
		):
			actor.ammo = AMMO_GRAPE
		elif t_hull_low:
			actor.ammo = AMMO_CHAIN if t_sail_high else AMMO_GRAPE
		elif t_sail_high:
			actor.ammo = AMMO_CHAIN
		else:
			actor.ammo = AMMO_SOLID

	if actor.melee_partner_id.is_empty():
		if t_sail_high and BigFrac.cmp(dist, stage1_dist_bf) > 0 and actor.ammo == AMMO_CHAIN and prev_ammo != AMMO_CHAIN:
			if actor.order == ORDER_SKIRMISH:
				logs.append("%s 控距游鬥，改以鏈彈削帆" % actor.ship_id)
			else:
				logs.append("%s 改以鏈彈截帆追擊" % actor.ship_id)
		elif actor.order == ORDER_BOARD and prev_order != ORDER_BOARD and not t_sail_high:
			logs.append("%s 見敵帆受創，發起接舷衝鋒" % actor.ship_id)


func _compute_hit_chance_pct(
		actor: CombatShipState,
		target: CombatShipState,
		dist: Array,
		ammo: String,
		hull_cfg: Variant) -> int:
	var cfg: Dictionary = _config
	var dist_diff: Array = BigFrac.sub(BigFrac.from_int(int(cfg["hit_ref_range"])), dist)
	var dist_mod: int = BigFrac.floor_int(BigFrac.mul(dist_diff, cfg["hit_range_slope"] as Array))
	var raw_scale: Array = _parse_bf(cfg["move_cells_to_axis_scale"], BigFrac.make_ints(DEFAULT_MOVE_SCALE_MILLI, MILLI_SCALE))
	var min_scale: Array = BigFrac.make_ints(1, MILLI_SCALE)
	var scale_div: Array = raw_scale if BigFrac.cmp(raw_scale, min_scale) > 0 else min_scale
	var v_eff: Array = BigFrac.div(_ship_move_speed(target, hull_cfg), scale_div)
	var stance_mult: Array = BigFrac.one()
	if not target.melee_partner_id.is_empty() or not target.pinned_by_ids.is_empty():
		stance_mult = BigFrac.zero()
	elif target.order == ORDER_BOARD:
		stance_mult = cfg["evade_boarding_stance_mult"] as Array
	var evade_mod: int = BigFrac.floor_int(BigFrac.mul(BigFrac.mul(v_eff, BigFrac.from_int(int(cfg["evade_speed_mult"]))), stance_mult))
	var ammo_mod: int = int(cfg["grape_hit_bonus_pct"]) if ammo == AMMO_GRAPE else 0
	var cap_diff: Array = BigFrac.from_int(actor.captain_combat_stat - target.captain_combat_stat)
	var captain_mod: int = BigFrac.floor_int(BigFrac.mul(cap_diff, cfg["captain_hit_stat_slope"] as Array))
	return clampi(
		int(cfg["hit_base_pct"]) + dist_mod - evade_mod + ammo_mod + captain_mod,
		int(cfg["hit_min_pct"]),
		int(cfg["hit_max_pct"])
	)


func _compute_disengage_chance_bps(
		actor: CombatShipState,
		partner: CombatShipState,
		actor_spd: Array,
		hull_cfg: Variant) -> int:
	var cfg: Dictionary = _config
	var one_bf: Array = BigFrac.one()
	var raw_t_spd: Array = _ship_move_speed(partner, hull_cfg)
	var min_t_spd: Array = BigFrac.make_ints(1, 10)
	var t_spd: Array = raw_t_spd if BigFrac.cmp(raw_t_spd, min_t_spd) > 0 else min_t_spd
	var spd_bonus: int = _bf_floor_pos(BigFrac.mul(BigFrac.sub(BigFrac.div(actor_spd, t_spd), one_bf), BigFrac.from_int(DISENGAGE_SPEED_BONUS_BPS_MULT)))
	var crew_ratio: Array = BigFrac.make_ints(maxi(1, actor.crew), maxi(1, partner.crew))
	var crew_bonus: int = _bf_floor_pos(BigFrac.mul(BigFrac.sub(crew_ratio, one_bf), BigFrac.from_int(DISENGAGE_CREW_BONUS_BPS_MULT)))
	var order_bonus: int = int(cfg["disengage_retreat_bonus_bps"]) if actor.order == ORDER_RETREAT else 0
	var pity_bonus: int = int(cfg["disengage_fail_pity_bonus_bps"]) if actor.disengage_fail_streak >= int(cfg["disengage_fail_pity_threshold"]) else 0
	var skill_bonus: int = actor.crew_skill_disengage_bonus_bps
	var raw_bps: int = int(cfg["disengage_base_bps"]) + order_bonus + spd_bonus + crew_bonus + skill_bonus + pity_bonus
	return clampi(raw_bps, int(cfg["disengage_min_bps"]), int(cfg["disengage_max_bps"]))


func _calc_armed_counts(crew: int, armory_pts: int) -> Array:
	if crew <= 0:
		return [0, 0]
	var armed: int = mini(crew, maxi(0, armory_pts) / ARMORY_PTS_PER_ARMED)
	return [armed, crew - armed]


func step_battle_round(battle_id: String, world: Object, current_tick: int) -> Variant:
	var b: BattleState = get_battle(battle_id)
	if b == null or b.resolved:
		return null
	var cfg: Dictionary = _config
	var hr_mgr: Object = world.call("hull_repair_manager")
	var hull_cfg: Variant = hr_mgr.get("config") if hr_mgr != null else null
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	var fleet: Fleet.FleetInstance = fl_reg.get_fleet(b.merchant_fleet_id)

	if b.pending_ransom:
		return _resolve_ransom(b, world, fleet, current_tick)

	var pd: Object = world.call("pirate_director")
	if b.auto_delegate and b.merchant_owner_type == TRADER_TYPE_STR and pd != null and bool((pd.call("config") as Dictionary).get("ai_merchant_auto_ransom_enabled", true)):
		var m_act: Array = _active_list(b.merchant_ships)
		var p_act: Array = _active_list(b.pirate_ships)
		var m_cannons: int = 0
		var p_cannons: int = 0
		var m_det: Array = BigFrac.zero()
		var p_det: Array = BigFrac.zero()
		var low_hull: bool = false
		var low_crew: bool = false
		var is_pinned: bool = false
		var ai_hull_r: Array = cfg["ai_ransom_hull_ratio"] as Array
		var ai_crew_r: Array = cfg["ai_ransom_crew_ratio"] as Array
		for s_v in m_act:
			var s: CombatShipState = s_v as CombatShipState
			m_cannons += int(s.ship_type["cannons"])
			m_det = BigFrac.add(m_det, BigFrac.from_int_frac(s.ship_type["deterrence_rating"] as PackedInt64Array))
			if BigFrac.cmp(BigFrac.make_ints(s.hull_raw, maxi(1, s.max_hull_raw)), ai_hull_r) <= 0:
				low_hull = true
			if BigFrac.cmp(BigFrac.make_ints(s.crew, maxi(1, s.start_crew)), ai_crew_r) <= 0:
				low_crew = true
			if not s.melee_partner_id.is_empty() or not s.pinned_by_ids.is_empty():
				is_pinned = true
		var p_hull_now: int = 0
		var p_hull_max: int = 0
		for s_v in p_act:
			var s: CombatShipState = s_v as CombatShipState
			p_cannons += int(s.ship_type["cannons"])
			p_det = BigFrac.add(p_det, BigFrac.from_int_frac(s.ship_type["deterrence_rating"] as PackedInt64Array))
			p_hull_now += maxi(0, s.hull_raw)
			p_hull_max += maxi(1, s.max_hull_raw)
		var min_dist: Array = BigFrac.from_int(SENTINEL_LARGE_DIST)
		for m_v in m_act:
			var ms: CombatShipState = m_v as CombatShipState
			for p_v in p_act:
				var ps: CombatShipState = p_v as CombatShipState
				var d: Array = _bf_abs(BigFrac.sub(ms.x, ps.x))
				if BigFrac.cmp(d, min_dist) < 0:
					min_dist = d
		var pirate_still_healthy: bool = BigFrac.cmp(BigFrac.make_ints(p_hull_now, maxi(1, p_hull_max)), ai_hull_r) > 0
		var close_thr: Array = BigFrac.from_int(int(cfg["boarding_range"]) + int(cfg["ai_ransom_unarmed_boarding_margin"]))
		var close_threat: bool = BigFrac.cmp(min_dist, close_thr) <= 0 and (
			m_cannons == 0 or (b.merchant_armory_pts == 0 and b.pirate_armory_pts > 0 and pirate_still_healthy)
		)
		var outgunned: bool = (
			BigFrac.cmp(p_det, m_det) > 0
			and p_cannons > m_cannons
			and b.rounds_elapsed >= AI_RANSOM_MIN_ROUNDS
			and BigFrac.cmp(min_dist, BigFrac.from_int(int(cfg["mid_cannon_range"]))) <= 0
		)
		if low_hull or low_crew or is_pinned or close_threat or outgunned:
			return _resolve_ransom(b, world, fleet, current_tick)

	b.rounds_elapsed += 1
	var m_alive: Array = _active_list(b.merchant_ships)
	var p_alive: Array = _active_list(b.pirate_ships)
	if m_alive.is_empty() or p_alive.is_empty():
		return _finalize_battle(b, world, fleet, current_tick)

	var all_alive: Array = m_alive.duplicate()
	all_alive.append_array(p_alive)
	var alive_by_id: Dictionary = {}
	var alive_ids: Dictionary = {}
	for s_v in all_alive:
		var sid_a: String = (s_v as CombatShipState).ship_id
		alive_by_id[sid_a] = s_v
		alive_ids[sid_a] = true

	var axis_min_bf: Array = BigFrac.from_int(-b.axis_limit)
	var axis_max_bf: Array = BigFrac.from_int(b.axis_limit)

	for s_v in all_alive:
		var s: CombatShipState = s_v as CombatShipState
		if not s.melee_partner_id.is_empty():
			var pt_chk: Variant = alive_by_id.get(s.melee_partner_id, null)
			if pt_chk == null or (pt_chk as CombatShipState).melee_partner_id != s.ship_id:
				_clear_melee_link(s, alive_by_id)
		var keep_pins: Dictionary = {}
		for pid_v in s.pinned_by_ids:
			if alive_ids.has(pid_v):
				keep_pins[pid_v] = true
		s.pinned_by_ids = keep_pins
		if not s.pinned_target_id.is_empty() and not alive_ids.has(s.pinned_target_id):
			s.pinned_target_id = ""

	# ---------------- Phase A0: 動機導向 AI 決策 ----------------
	var m_fire: Array = _calc_side_firepower(m_alive, hull_cfg)
	var p_fire: Array = _calc_side_firepower(p_alive, hull_cfg)
	if b.auto_delegate:
		for ms_v in m_alive:
			_apply_motive_ai_for_ship(ms_v as CombatShipState, b.defender_motive, p_alive, m_fire, p_fire, b.merchant_armory_pts, b.pirate_armory_pts, b.logs)
	for ps_v in p_alive:
		_apply_motive_ai_for_ship(ps_v as CombatShipState, b.attacker_motive, m_alive, p_fire, m_fire, b.pirate_armory_pts, b.merchant_armory_pts, b.logs)

	# ---------------- Phase A: 同步位移與脫鉤檢定 ----------------
	var new_x: Dictionary = {}
	var escaped_ids: Dictionary = {}
	var newly_immune_ids: Dictionary = {}
	var just_disengaged_ids: Dictionary = {}
	var boarding_rng_i: int = int(cfg["boarding_range"])
	var boarding_rng_bf: Array = BigFrac.from_int(boarding_rng_i)
	var one_bf: Array = BigFrac.one()
	var neg_one_bf: Array = BigFrac.neg(one_bf)
	var fallback_mult: Array = cfg["skirmish_fallback_speed_mult"] as Array
	var ammo_specs: Dictionary = cfg["ammo_specs"] as Dictionary
	var imm_ticks_cfg: int = int(cfg["disengage_reboard_immunity_ticks"])

	for actor_v in all_alive:
		var actor: CombatShipState = actor_v as CombatShipState
		var enemies: Array = p_alive if actor.side == SIDE_PLAYER else m_alive
		var dir_escape: Array = neg_one_bf if actor.side == SIDE_PLAYER else one_bf
		var spd: Array = _ship_move_speed(actor, hull_cfg)

		if not actor.melee_partner_id.is_empty():
			var partner_v: Variant = alive_by_id.get(actor.melee_partner_id, null)
			if partner_v != null and (actor.order == ORDER_RETREAT or actor.order == ORDER_SKIRMISH):
				var partner: CombatShipState = partner_v as CombatShipState
				var chance_bps: int = _compute_disengage_chance_bps(actor, partner, spd, hull_cfg)
				if _rng_next_int(BPS_SCALE) < chance_bps:
					actor.disengage_fail_streak = 0
					var partner_id: String = partner.ship_id
					_clear_melee_link(actor, alive_by_id)
					actor.reboard_immune_ticks = imm_ticks_cfg
					actor.reboard_immune_enemy_id = partner_id
					newly_immune_ids[actor.ship_id] = true
					just_disengaged_ids[actor.ship_id] = true
					just_disengaged_ids[partner_id] = true
					new_x[actor.ship_id] = BigFrac.add(actor.x, BigFrac.mul(dir_escape, spd))
					b.logs.append("第%d刻：%s成功脫鉤後撤" % [b.rounds_elapsed, actor.ship_id])
					_append_round_event(b, current_tick, "disengage", actor, partner)
				else:
					actor.disengage_fail_streak += 1
					new_x[actor.ship_id] = actor.x
			else:
				new_x[actor.ship_id] = actor.x
			continue

		if just_disengaged_ids.has(actor.ship_id):
			new_x[actor.ship_id] = actor.x
			continue

		var target: CombatShipState = _resolve_target(actor, enemies)
		if actor.order == ORDER_BOARD and target != null:
			if not target.melee_partner_id.is_empty() or _is_reboard_immune_pair(actor, target):
				var alt: CombatShipState = _pick_unengaged_enemy(actor, enemies)
				if alt != null:
					target = alt
					actor.manual_target_id = alt.ship_id
		var dir_enemy: Array = BigFrac.neg(dir_escape)
		if target != null:
			var cmp_x: int = BigFrac.cmp(target.x, actor.x)
			if cmp_x > 0:
				dir_enemy = one_bf
			elif cmp_x < 0:
				dir_enemy = neg_one_bf
		var dist: Array = _bf_abs(BigFrac.sub(target.x, actor.x)) if target != null else BigFrac.from_int(SENTINEL_LARGE_DIST)

		if actor.order == ORDER_BOARD:
			if target != null and target.melee_partner_id.is_empty() and not _is_reboard_immune_pair(actor, target):
				if BigFrac.cmp(dist, boarding_rng_bf) <= 0:
					new_x[actor.ship_id] = actor.x
				else:
					var nx: Array = BigFrac.add(actor.x, BigFrac.mul(dir_enemy, spd))
					if BigFrac.sign_of(dir_enemy) > 0 and BigFrac.cmp(nx, target.x) > 0:
						nx = target.x
					elif BigFrac.sign_of(dir_enemy) < 0 and BigFrac.cmp(nx, target.x) < 0:
						nx = target.x
					new_x[actor.ship_id] = nx
			else:
				new_x[actor.ship_id] = actor.x
		elif actor.order == ORDER_SKIRMISH:
			var r_min: int = int(cfg["skirmish_heavy_min_range"]) if actor.is_heavy_cannon else int(cfg["skirmish_light_min_range"])
			var r_max: int = int(cfg["skirmish_heavy_max_range"]) if actor.is_heavy_cannon else int(cfg["skirmish_light_max_range"])
			var trig: int = int(cfg["skirmish_retreat_trigger_heavy"]) if actor.is_heavy_cannon else int(cfg["skirmish_retreat_trigger_light"])
			if int(actor.ship_type["cannons"]) > 0:
				var a_spec_mv: Dictionary = ammo_specs[actor.ammo] as Dictionary
				var eff_range_mv: int = mini(_ship_weapon_range(actor), int(a_spec_mv["max_range"]))
				r_max = mini(r_max, maxi(boarding_rng_i + SKIRMISH_BAND_PAD_BOARD_MAX, eff_range_mv - SKIRMISH_BAND_PAD_RANGE))
				r_min = mini(r_min, maxi(boarding_rng_i + SKIRMISH_BAND_PAD_BOARD_MIN, r_max - SKIRMISH_BAND_WIDTH))
				trig = mini(trig, maxi(boarding_rng_i, r_min - SKIRMISH_BAND_TRIG_PAD))
			if BigFrac.cmp(dist, BigFrac.from_int(trig)) < 0:
				new_x[actor.ship_id] = BigFrac.add(actor.x, BigFrac.mul(dir_escape, BigFrac.mul(spd, fallback_mult)))
			elif BigFrac.cmp(dist, BigFrac.from_int(r_max)) > 0:
				new_x[actor.ship_id] = BigFrac.add(actor.x, BigFrac.mul(dir_enemy, spd))
			elif BigFrac.cmp(dist, BigFrac.from_int(r_min)) < 0:
				new_x[actor.ship_id] = BigFrac.add(actor.x, BigFrac.mul(dir_escape, BigFrac.mul(spd, fallback_mult)))
			else:
				new_x[actor.ship_id] = actor.x
		else:
			new_x[actor.ship_id] = BigFrac.add(actor.x, BigFrac.mul(dir_escape, spd))

	# 邊界規則：唯有指令為 RETREAT 觸界才會脫戰；SKIRMISH／BOARD 強制鎖在界內
	for actor_v in all_alive:
		var actor: CombatShipState = actor_v as CombatShipState
		var nx: Array = new_x[actor.ship_id] as Array
		if actor.order == ORDER_RETREAT and actor.side == SIDE_PLAYER and BigFrac.cmp(nx, axis_min_bf) <= 0:
			actor.x = axis_min_bf
			escaped_ids[actor.ship_id] = true
		elif actor.order == ORDER_RETREAT and actor.side == SIDE_PIRATE and BigFrac.cmp(nx, axis_max_bf) >= 0:
			actor.x = axis_max_bf
			escaped_ids[actor.ship_id] = true
		else:
			actor.x = _bf_clamp(nx, axis_min_bf, axis_max_bf)

	# ---------------- Phase A2: 嚴格 1v1 接舷鎖定 ----------------
	for actor_v in all_alive:
		var actor: CombatShipState = actor_v as CombatShipState
		if escaped_ids.has(actor.ship_id) or not actor.melee_partner_id.is_empty() or just_disengaged_ids.has(actor.ship_id):
			continue
		if actor.order != ORDER_BOARD:
			continue
		var enemies_raw: Array = p_alive if actor.side == SIDE_PLAYER else m_alive
		var enemies_in: Array = []
		for e_v in enemies_raw:
			var e: CombatShipState = e_v as CombatShipState
			if (
				not escaped_ids.has(e.ship_id)
				and e.melee_partner_id.is_empty()
				and not just_disengaged_ids.has(e.ship_id)
				and not _is_reboard_immune_pair(actor, e)
				and BigFrac.cmp(_bf_abs(BigFrac.sub(e.x, actor.x)), boarding_rng_bf) <= 0
			):
				enemies_in.append(e)
		if enemies_in.is_empty():
			continue
		var t_lock: CombatShipState = null
		if not actor.manual_target_id.is_empty():
			for e_v in enemies_in:
				var e2: CombatShipState = e_v as CombatShipState
				if e2.ship_id == actor.manual_target_id:
					t_lock = e2
					break
		if t_lock == null:
			t_lock = _pick_nearest_ship_in(actor, enemies_in)
		actor.melee_partner_id = t_lock.ship_id
		t_lock.melee_partner_id = actor.ship_id
		actor.pinned_target_id = t_lock.ship_id
		t_lock.pinned_target_id = actor.ship_id
		actor.pinned_by_ids = {t_lock.ship_id: true}
		t_lock.pinned_by_ids = {actor.ship_id: true}
		actor.melee_first_round_defender = false
		var t_pool_lock: int = b.merchant_armory_pts if t_lock.side == SIDE_PLAYER else b.pirate_armory_pts
		var t_arm_lock: Array = _calc_armed_counts(t_lock.crew, t_pool_lock)
		t_lock.melee_first_round_defender = (
			t_lock.order != ORDER_BOARD
			and (int(t_lock.ship_type["cannons"]) > 0 or int(t_arm_lock[0]) > 0)
		)

	# ---------------- Phase B: 同步火力與 1v1 白刃結算 ----------------
	var hull_dmg: Dictionary = {}
	var sail_dmg: Dictionary = {}
	var crew_dmg: Dictionary = {}
	for s_v in all_alive:
		var sid: String = (s_v as CombatShipState).ship_id
		hull_dmg[sid] = 0
		sail_dmg[sid] = 0
		crew_dmg[sid] = 0
	var melee_deaths_m: int = 0
	var melee_deaths_p: int = 0
	var m_armory_spend: int = 0
	var p_armory_spend: int = 0

	var base_hull_d: Array = cfg["base_hull_damage_per_cannon"] as Array
	var base_sail_d: Array = cfg["base_sail_damage_per_cannon"] as Array
	var base_crew_d: Array = cfg["base_crew_shrapnel_per_cannon"] as Array
	var broadside_mult: Array = cfg["skirmish_broadside_damage_mult"] as Array
	var anti_b_shrap: Array = cfg["anti_boarding_shrapnel_mult"] as Array
	var anti_b_melee: Array = cfg["anti_boarding_melee_mult"] as Array
	var unarmed_pwr: Array = cfg["unarmed_boarding_power_mult"] as Array
	var unarmed_cas: Array = cfg["unarmed_casualty_mult"] as Array
	var board_cas_rate: Array = cfg["boarding_base_casualty_rate"] as Array
	var cover_mult: Array = BigFrac.make_ints(int(cfg["ally_cover_fire_mult_bps"]), BPS_SCALE)
	var first_def_mult: Array = BigFrac.make_ints(int(cfg["first_round_boarding_defense_mult_bps"]), BPS_SCALE)

	# 1) 火炮齊射（白刃纏鬥中與全速撤退期間禁止開砲）
	for actor_v in all_alive:
		var actor: CombatShipState = actor_v as CombatShipState
		if escaped_ids.has(actor.ship_id) or not actor.melee_partner_id.is_empty():
			continue
		var cannons_i: int = int(actor.ship_type["cannons"])
		if cannons_i <= 0 or actor.order == ORDER_RETREAT:
			continue
		var enemies_raw: Array = p_alive if actor.side == SIDE_PLAYER else m_alive
		var enemies_in: Array = []
		for e_v in enemies_raw:
			if not escaped_ids.has((e_v as CombatShipState).ship_id):
				enemies_in.append(e_v)
		if enemies_in.is_empty():
			continue
		var target: CombatShipState = _resolve_target(actor, enemies_in)
		if target == null:
			continue
		var dist: Array = _bf_abs(BigFrac.sub(target.x, actor.x))
		var ammo: String = actor.ammo
		var a_spec: Dictionary = ammo_specs[ammo] as Dictionary
		var eff_range: int = mini(_ship_weapon_range(actor), int(a_spec["max_range"]))
		if BigFrac.cmp(dist, BigFrac.from_int(eff_range)) > 0:
			continue

		var hit_pct: int = _compute_hit_chance_pct(actor, target, dist, ammo, hull_cfg)
		if _rng_next_pct() >= hit_pct:
			_append_round_event(b, current_tick, "shot_miss", actor, target, ammo)
			continue

		var hp_mult: Array = _hull_firepower_mult(actor, hull_cfg)
		var min_c: int = maxi(1, int(actor.ship_type["min_crew"]))
		var crew_op: Array = BigFrac.min_val(one_bf, BigFrac.make_ints(maxi(0, actor.crew), min_c))
		var order_mult: Array = broadside_mult if actor.order == ORDER_SKIRMISH else one_bf
		if not target.melee_partner_id.is_empty():
			order_mult = BigFrac.mul(order_mult, cover_mult)
		var scale_mult: Array = BigFrac.mul(BigFrac.mul(hp_mult, crew_op), order_mult)
		var cannons_bf: Array = BigFrac.from_int(cannons_i)

		var h_d: int = _bf_ceil_pos(BigFrac.mul(BigFrac.mul(BigFrac.mul(BigFrac.mul(cannons_bf, base_hull_d), a_spec["hull"] as Array), scale_mult), BigFrac.from_int(target.hull_scale)))
		var s_d: int = _bf_ceil_pos(BigFrac.mul(BigFrac.mul(BigFrac.mul(cannons_bf, base_sail_d), a_spec["sail"] as Array), scale_mult))
		var c_raw: Array = BigFrac.mul(BigFrac.mul(BigFrac.mul(cannons_bf, base_crew_d), a_spec["crew"] as Array), scale_mult)
		if bool(target.ship_type.get("anti_boarding", false)):
			c_raw = BigFrac.mul(c_raw, anti_b_shrap)
		var c_d: int = _bf_floor_pos(c_raw)
		if BigFrac.sign_of(c_raw) > 0 and c_d == 0 and ammo == AMMO_GRAPE:
			c_d = 1

		hull_dmg[target.ship_id] = int(hull_dmg[target.ship_id]) + h_d
		sail_dmg[target.ship_id] = int(sail_dmg[target.ship_id]) + s_d
		crew_dmg[target.ship_id] = int(crew_dmg[target.ship_id]) + c_d
		_append_round_event(b, current_tick, "shot_hit", actor, target, ammo, h_d, s_d, c_d)

	# 2) 嚴格 1v1 接舷白刃
	var arm_cost_tick: int = int(cfg["armory_cost_per_armed_tick"])
	for actor_v in all_alive:
		var actor: CombatShipState = actor_v as CombatShipState
		if escaped_ids.has(actor.ship_id) or actor.melee_partner_id.is_empty():
			continue
		var tgt_v: Variant = alive_by_id.get(actor.melee_partner_id, null)
		if tgt_v == null:
			continue
		var target: CombatShipState = tgt_v as CombatShipState
		if escaped_ids.has(target.ship_id) or target.melee_partner_id != actor.ship_id:
			continue
		var pool_pts: int = b.merchant_armory_pts if actor.side == SIDE_PLAYER else b.pirate_armory_pts
		var actor_arm: Array = _calc_armed_counts(actor.crew, pool_pts)
		var c_armed: int = int(actor_arm[0])
		var c_unarmed: int = int(actor_arm[1])
		var tick_arm_cost: int = c_armed * arm_cost_tick
		if actor.side == SIDE_PLAYER:
			m_armory_spend += tick_arm_cost
		else:
			p_armory_spend += tick_arm_cost

		var power: Array = BigFrac.mul(
			BigFrac.add(BigFrac.from_int(c_armed), BigFrac.mul(BigFrac.from_int(c_unarmed), unarmed_pwr)),
			BigFrac.from_int_frac(actor.ship_type["boarding_mult"] as PackedInt64Array)
		)
		var raw_loss: Array = BigFrac.mul(power, board_cas_rate)
		if bool(target.ship_type.get("anti_boarding", false)):
			raw_loss = BigFrac.mul(raw_loss, anti_b_melee)
		if target.melee_first_round_defender:
			raw_loss = BigFrac.mul(raw_loss, first_def_mult)
		var t_pool: int = b.merchant_armory_pts if target.side == SIDE_PLAYER else b.pirate_armory_pts
		var t_arm: Array = _calc_armed_counts(target.crew, t_pool)
		var t_armed: int = int(t_arm[0])
		var t_unarmed: int = int(t_arm[1])
		if t_armed == 0 and t_unarmed > 0:
			raw_loss = BigFrac.mul(raw_loss, unarmed_cas)
		var m_loss: int = _bf_ceil_pos(raw_loss) if BigFrac.sign_of(raw_loss) > 0 else 0
		crew_dmg[target.ship_id] = int(crew_dmg[target.ship_id]) + m_loss
		if target.side == SIDE_PLAYER:
			melee_deaths_m += mini(m_loss, t_armed)
		else:
			melee_deaths_p += mini(m_loss, t_armed)
		if m_loss > 0:
			_append_round_event(b, current_tick, "melee", actor, target, "", 0, 0, m_loss)

	# ---------------- Phase C: 統一套用本回合結果 ----------------
	var arm_cost_death: int = int(cfg["armory_cost_per_armed_death"])
	m_armory_spend += melee_deaths_m * arm_cost_death
	p_armory_spend += melee_deaths_p * arm_cost_death
	b.merchant_armory_pts = maxi(0, b.merchant_armory_pts - m_armory_spend)
	b.pirate_armory_pts = maxi(0, b.pirate_armory_pts - p_armory_spend)

	for s_v in all_alive:
		(s_v as CombatShipState).melee_first_round_defender = false

	var dead_by_id: Dictionary = {}
	for s_v in all_alive:
		var s: CombatShipState = s_v as CombatShipState
		if escaped_ids.has(s.ship_id):
			_clear_melee_link(s, alive_by_id)
			s.status = SHIP_ESCAPED
			continue
		s.hull_raw = maxi(0, s.hull_raw - int(hull_dmg[s.ship_id]))
		s.sail_hp = maxi(0, s.sail_hp - int(sail_dmg[s.ship_id]))
		var dead: int = mini(s.crew, int(crew_dmg[s.ship_id]))
		s.crew -= dead
		dead_by_id[s.ship_id] = dead

	var surr_crew_pct: int = int(cfg["surrender_crew_low_pct"])
	var surr_hull_pct: int = int(cfg["surrender_hull_pct"])
	var surr_disadv_bps: int = int(cfg["surrender_melee_disadvantage_bps"])
	for s_v in all_alive:
		var s: CombatShipState = s_v as CombatShipState
		if escaped_ids.has(s.ship_id):
			continue
		var dead: int = int(dead_by_id[s.ship_id])
		if s.hull_raw <= 0:
			_clear_melee_link(s, alive_by_id)
			s.status = SHIP_SUNK
			s.crew = 0
			b.logs.append("第%d刻：%s船體毀損沉沒" % [b.rounds_elapsed, s.ship_id])
			_append_round_event(b, current_tick, "sunk", s, s, "", int(hull_dmg[s.ship_id]), int(sail_dmg[s.ship_id]), dead)
		elif s.side == SIDE_PIRATE:
			var low_crew: bool = s.crew * PCT_MOD <= s.start_crew * surr_crew_pct
			var low_hull: bool = s.hull_raw * PCT_MOD <= s.max_hull_raw * surr_hull_pct
			var melee_outmatched: bool = false
			if not s.melee_partner_id.is_empty() and alive_by_id.has(s.melee_partner_id):
				var pt_o: CombatShipState = alive_by_id[s.melee_partner_id] as CombatShipState
				if pt_o.status == SHIP_ACTIVE:
					var my_p: Array = _calc_boarding_power(s, b.pirate_armory_pts)
					var pt_p: Array = _calc_boarding_power(pt_o, b.merchant_armory_pts)
					if BigFrac.sign_of(pt_p) > 0 and BigFrac.cmp(BigFrac.mul(my_p, BigFrac.from_int(BPS_SCALE)), BigFrac.mul(pt_p, BigFrac.from_int(surr_disadv_bps))) <= 0:
						melee_outmatched = true
			if s.crew <= 0 or (low_crew and (low_hull or melee_outmatched)):
				_clear_melee_link(s, alive_by_id)
				s.status = SHIP_SURRENDERED
				b.logs.append("第%d刻：%s水手潰散掛旗投降" % [b.rounds_elapsed, s.ship_id])
				_append_round_event(b, current_tick, "surrender", s, s, "", 0, 0, dead)
		elif s.side == SIDE_PLAYER and s.crew <= 0:
			_clear_melee_link(s, alive_by_id)
			s.status = SHIP_DERELICT
			s.crew = 0
			b.logs.append("第%d刻：%s全員折損轉入失控漂流" % [b.rounds_elapsed, s.ship_id])
			_append_round_event(b, current_tick, "derelict", s, s, "", int(hull_dmg[s.ship_id]), int(sail_dmg[s.ship_id]), dead)

	for s_v in all_alive:
		var s: CombatShipState = s_v as CombatShipState
		if not newly_immune_ids.has(s.ship_id) and s.reboard_immune_ticks > 0:
			s.reboard_immune_ticks -= 1
			if s.reboard_immune_ticks <= 0:
				s.reboard_immune_ticks = 0
				s.reboard_immune_enemy_id = ""

	var m_now: Array = _active_list(b.merchant_ships)
	var p_now: Array = _active_list(b.pirate_ships)
	if m_now.is_empty() or p_now.is_empty() or b.rounds_elapsed >= int(cfg["max_battle_ticks"]):
		return _finalize_battle(b, world, fleet, current_tick)
	return null


func _deduct_cargo_share(fleet: Fleet.FleetInstance, share: Array, world: Object) -> Dictionary:
	var lost_by_good: Dictionary = {}
	var lost_ex_tax_cost_raw: int = 0
	if BigFrac.sign_of(share) <= 0:
		return {"lost_by_good": lost_by_good, "lost_cost_raw": 0}
	var active_goods: PackedStringArray = fleet.cargo_hold.list_active_goods()
	for gid in active_goods:
		var cur_raw: int = fleet.cargo_hold.quantity_of(gid)
		if cur_raw <= 0:
			continue
		var take_raw: int = mini(cur_raw, _bf_floor_pos(BigFrac.mul(BigFrac.from_int(cur_raw), share)))
		if take_raw <= 0:
			continue
		var wd: Array = fleet.cargo_hold.withdraw_with_ex_tax(gid, take_raw)
		if wd.is_empty():
			continue
		var ex_cost_raw: int = int(wd[1])
		lost_by_good[gid] = int(lost_by_good.get(gid, 0)) + take_raw
		lost_ex_tax_cost_raw += ex_cost_raw
		_pending_combat_lost_goods_raw[gid] = int(_pending_combat_lost_goods_raw.get(gid, 0)) + take_raw
		_total_cargo_lost_raw_by_good[gid] = int(_total_cargo_lost_raw_by_good.get(gid, 0)) + take_raw
	var acc: Object = world.call("accounting_engine")
	if lost_ex_tax_cost_raw > 0 and acc != null:
		acc.call("record_combat_cargo_loss", fleet.owner_account_ref, fleet.fleet_id, lost_ex_tax_cost_raw)
	return {"lost_by_good": lost_by_good, "lost_cost_raw": lost_ex_tax_cost_raw}


func _resolve_ransom(b: BattleState, world: Object, fleet: Fleet.FleetInstance, current_tick: int) -> Dictionary:
	var cfg: Dictionary = _config
	var m_sunk: Array = []
	var m_derelict: Array = []
	var m_lost: Array = []
	var total_cap: Array = BigFrac.zero()
	var lost_cap: Array = BigFrac.zero()
	var active_cap: Array = BigFrac.zero()
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		total_cap = BigFrac.add(total_cap, s.cargo_capacity)
		if s.status == SHIP_SUNK:
			m_sunk.append(s)
			m_lost.append(s)
			lost_cap = BigFrac.add(lost_cap, s.cargo_capacity)
		elif s.status == SHIP_DERELICT:
			m_derelict.append(s)
			m_lost.append(s)
			lost_cap = BigFrac.add(lost_cap, s.cargo_capacity)
		elif s.status == SHIP_ACTIVE:
			active_cap = BigFrac.add(active_cap, s.cargo_capacity)
	var ransom_share: Array = cfg["ransom_cargo_share"] as Array
	var cargo_share: Array = ransom_share
	if BigFrac.sign_of(total_cap) > 0:
		cargo_share = BigFrac.min_val(
			BigFrac.one(),
			BigFrac.div(BigFrac.add(lost_cap, BigFrac.mul(ransom_share, active_cap)), total_cap)
		)
	var lost_res: Dictionary = _deduct_cargo_share(fleet, cargo_share, world)
	var lost_by_good: Dictionary = lost_res["lost_by_good"] as Dictionary
	var lost_cost_raw: int = int(lost_res["lost_cost_raw"])

	var raw_est: int = _bf_floor_pos(BigFrac.mul(BigFrac.from_int(lost_cost_raw), cfg["ransom_cash_ratio_of_cargo_value"] as Array))
	var min_r: int = _money_raw_floor(cfg["ransom_cash_min_taels"] as Array)
	var max_r: int = _money_raw_floor(cfg["ransom_cash_max_taels"] as Array)
	var want_cash: int = maxi(min_r, mini(max_r, raw_est))
	var ledger: Ledger = world.call("ledger")
	var avail_cash: int = maxi(0, ledger.balance_of(fleet.owner_account_idx))
	var paid_cash: int = mini(avail_cash, want_cash)
	if paid_cash > 0:
		var day_index: int = int(world.call("current_day")) + 1
		var mars_idx: int = ledger.find_account(Ledger.AccountType.MARS_POOL, Ledger.MARS_POOL_ENTITY_ID)
		ledger.transfer(day_index, Ledger.make_spec(
			Ledger.MoneyFlowCategory.PIRATE_RANSOM,
			fleet.owner_account_idx,
			mars_idx,
			paid_cash,
			Ledger.ExpenseNature.ACTIVE,
			MEMO_RANSOM_PREFIX + b.battle_id
		))
		var acc: Object = world.call("accounting_engine")
		if acc != null:
			acc.call("record_pirate_ransom", fleet.owner_account_ref, fleet.fleet_id, paid_cash)

	var m_crew_lost: int = 0
	var p_crew_lost: int = 0
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		m_crew_lost += maxi(0, s.start_crew - s.crew)
	for s_v in b.pirate_ships:
		var s: CombatShipState = s_v as CombatShipState
		p_crew_lost += maxi(0, s.start_crew - s.crew)
	var armory_spent: int = maxi(0, fleet.armory_pts - b.merchant_armory_pts)
	fleet.set_armory_pts(b.merchant_armory_pts)
	var sunk_ids: Array = []
	for s_v in m_sunk:
		sunk_ids.append((s_v as CombatShipState).ship_id)
	var derelict_lost_ids: Array = []
	for s_v in m_derelict:
		derelict_lost_ids.append((s_v as CombatShipState).ship_id)
	var lost_ids: Array = []
	for s_v in m_lost:
		lost_ids.append((s_v as CombatShipState).ship_id)
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	fl_reg.release_ship_ids(lost_ids)
	var updated_ships: Array = []
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		if s.status != SHIP_SUNK and s.status != SHIP_DERELICT:
			var mk_r: Dictionary = Fleet.make_ship(s.ship_id, s.ship_type, maxi(0, s.crew), s.hull_scale, maxi(1, s.hull_raw))
			if bool(mk_r.get("ok", false)):
				updated_ships.append(mk_r["ship"])
	var imm_ticks: int = int(cfg["post_battle_immunity_ticks"])
	if not updated_ships.is_empty():
		fleet.replace_ships(updated_ships)
		fleet.set_active_battle_id("")
		var imm_end: int = current_tick + imm_ticks
		fleet.set_pirate_immunity_until_tick(imm_end)
		fleet.set_pirate_intercept_cooldown_until_tick(maxi(fleet.pirate_intercept_cooldown_until_tick, imm_end))
	else:
		var mn: Object = world.call("maritime_network")
		if mn != null:
			mn.call("register_fleet_bucket", fleet.fleet_id, 0)
		var acc2: Object = world.call("accounting_engine")
		if acc2 != null:
			acc2.call("retire_fleet_bucket", fleet.owner_account_ref, fleet.fleet_id)
		fl_reg.remove_fleet(fleet.fleet_id)

	var pd: Object = world.call("pirate_director")
	if pd != null:
		pd.call("on_battle_finished", b.pirate_band_id, false, current_tick)

	b.resolved = true
	b.outcome = "ransomed"
	_active_battles.erase(b.battle_id)
	_total_battles_resolved += 1
	_total_crew_combat_lost += m_crew_lost
	_total_merchant_ships_sunk += m_sunk.size()
	_total_ransom_cash_raw += paid_cash
	_total_battles_by_outcome["ransomed"] = int(_total_battles_by_outcome.get("ransomed", 0)) + 1

	var lines: Array = ["於%s向%s破財議和，獲 %d 時免再劫護航。" % [b.location_label, b.pirate_name_zh, imm_ticks]]
	var start_l: int = maxi(0, b.logs.size() - LOG_TAIL_RANSOM)
	for li in range(start_l, b.logs.size()):
		lines.append(String(b.logs[li]))
	var rep: Dictionary = {
		"battle_id": b.battle_id,
		"started_tick": b.started_tick,
		"ended_tick": current_tick,
		"rounds_elapsed": b.rounds_elapsed,
		"location_label": b.location_label,
		"merchant_fleet_id": b.merchant_fleet_id,
		"merchant_owner_type": b.merchant_owner_type,
		"merchant_owner_id": b.merchant_owner_id,
		"pirate_band_id": b.pirate_band_id,
		"pirate_name_zh": b.pirate_name_zh,
		"circle_gov_id": b.circle_gov_id,
		"outcome": "ransomed",
		"merchant_ships_sunk": sunk_ids,
		"merchant_ships_rescued": [],
		"merchant_ships_lost_derelict": derelict_lost_ids,
		"pirate_ships_sunk": [],
		"pirate_ships_captured": [],
		"pirate_ships_scuttled": [],
		"merchant_crew_lost": m_crew_lost,
		"pirate_crew_lost": p_crew_lost,
		"captured_crew_joined": 0,
		"bounty_paid_raw": 0,
		"ransom_cash_raw": paid_cash,
		"cargo_lost_raw_by_good": lost_by_good,
		"cargo_lost_cost_raw": lost_cost_raw,
		"armory_spent_pts": armory_spent,
		"standing_points_awarded": 0,
		"summary_lines": lines,
	}
	_append_report(rep)
	return rep


func _pay_gov_bounty(world: Object, fleet: Fleet.FleetInstance, circle_gov_id: String, want_raw: int, battle_id: String) -> int:
	if want_raw <= 0:
		return 0
	var ledger: Ledger = world.call("ledger")
	var gov_idx: int = ledger.find_account(Ledger.AccountType.GOV, circle_gov_id)
	if gov_idx < 0:
		return 0
	var avail_raw: int = ledger.balance_of(gov_idx)
	var pay_raw: int = mini(maxi(0, avail_raw), want_raw)
	if pay_raw <= 0:
		return 0
	var day_index: int = int(world.call("current_day")) + 1
	ledger.transfer(day_index, Ledger.make_spec(
		Ledger.MoneyFlowCategory.NAVAL_BOUNTY,
		gov_idx,
		fleet.owner_account_idx,
		pay_raw,
		Ledger.ExpenseNature.ACTIVE,
		MEMO_BOUNTY_PREFIX + battle_id
	))
	var acc: Object = world.call("accounting_engine")
	if acc != null:
		var gov_ref: Array = [Ledger.ACCOUNT_TYPE_VALUES[Ledger.AccountType.GOV], circle_gov_id]
		acc.call("record_naval_bounty", gov_ref, fleet.owner_account_ref, fleet.fleet_id, pay_raw)
	return pay_raw


func _finalize_battle(b: BattleState, world: Object, fleet: Fleet.FleetInstance, current_tick: int) -> Dictionary:
	var cfg: Dictionary = _config
	var m_sunk: Array = []
	var m_derelict: Array = []
	var m_normal_surv: Array = []
	var p_sunk: Array = []
	var p_surr: Array = []
	var p_alive: Array = []
	var m_crew_lost: int = 0
	var p_crew_lost: int = 0
	var total_cap: Array = BigFrac.zero()
	for s_v in b.merchant_ships:
		var s: CombatShipState = s_v as CombatShipState
		m_crew_lost += maxi(0, s.start_crew - s.crew)
		total_cap = BigFrac.add(total_cap, s.cargo_capacity)
		if s.status == SHIP_SUNK:
			m_sunk.append(s)
		elif s.status == SHIP_DERELICT:
			m_derelict.append(s)
		else:
			m_normal_surv.append(s)
	for s_v in b.pirate_ships:
		var s: CombatShipState = s_v as CombatShipState
		p_crew_lost += maxi(0, s.start_crew - s.crew)
		if s.status == SHIP_SUNK:
			p_sunk.append(s)
		elif s.status == SHIP_SURRENDERED:
			p_surr.append(s)
		elif s.status == SHIP_ACTIVE:
			p_alive.append(s)
	var pirate_defeated: bool = p_alive.is_empty()

	var armory_spent: int = maxi(0, fleet.armory_pts - b.merchant_armory_pts)
	fleet.set_armory_pts(b.merchant_armory_pts)

	var m_rescued: Array = []
	var m_lost_derelict: Array = []
	var m_surv: Array = []
	var m_lost_ships: Array = []
	if pirate_defeated and not m_normal_surv.is_empty():
		m_rescued = m_derelict
		m_surv = m_normal_surv.duplicate()
		m_surv.append_array(m_rescued)
		m_lost_ships = m_sunk
	else:
		m_lost_derelict = m_derelict
		m_surv = m_normal_surv
		m_lost_ships = m_sunk.duplicate()
		m_lost_ships.append_array(m_lost_derelict)

	var lost_cap: Array = BigFrac.zero()
	for s_v in m_lost_ships:
		lost_cap = BigFrac.add(lost_cap, (s_v as CombatShipState).cargo_capacity)
	var lost_share: Array = BigFrac.zero()
	if m_surv.is_empty():
		lost_share = BigFrac.one()
	elif BigFrac.sign_of(total_cap) > 0 and BigFrac.sign_of(lost_cap) > 0:
		lost_share = BigFrac.div(lost_cap, total_cap)
	var lost_res: Dictionary = _deduct_cargo_share(fleet, lost_share, world)
	var lost_by_good: Dictionary = lost_res["lost_by_good"] as Dictionary
	var lost_cost_raw: int = int(lost_res["lost_cost_raw"])

	var captured_ids: Array = []
	var scuttled_ids: Array = []
	var captured_crew_joined: int = 0
	var new_fleet_ships: Array = []
	for s_v in m_surv:
		var s: CombatShipState = s_v as CombatShipState
		var mk_r: Dictionary = Fleet.make_ship(s.ship_id, s.ship_type, maxi(0, s.crew), s.hull_scale, maxi(1, s.hull_raw))
		if bool(mk_r.get("ok", false)):
			new_fleet_ships.append(mk_r["ship"])

	var m_sunk_ids: Array = []
	for s_v in m_sunk:
		m_sunk_ids.append((s_v as CombatShipState).ship_id)
	var m_rescued_ids: Array = []
	for s_v in m_rescued:
		m_rescued_ids.append((s_v as CombatShipState).ship_id)
	var m_lost_derelict_ids: Array = []
	for s_v in m_lost_derelict:
		m_lost_derelict_ids.append((s_v as CombatShipState).ship_id)
	var m_lost_ids: Array = []
	for s_v in m_lost_ships:
		m_lost_ids.append((s_v as CombatShipState).ship_id)
	var fl_reg: Fleet.FleetRegistry = world.call("fleet_registry")
	fl_reg.release_ship_ids(m_lost_ids)

	var max_ships: int = int(cfg["max_ships_per_fleet"])
	var scuttle_count: int = 0
	if pirate_defeated and not new_fleet_ships.is_empty():
		for ps_v in p_surr:
			var ps: CombatShipState = ps_v as CombatShipState
			if bool(ps.ship_type.get("capturable", false)) and new_fleet_ships.size() < max_ships:
				_capture_seq += 1
				var cap_sid: String = "cap_%s_%04d" % [ps.ship_type_id, _capture_seq]
				var join_crew: int = maxi(0, ps.crew)
				var mk_c: Dictionary = Fleet.make_ship(cap_sid, ps.ship_type, join_crew, ps.hull_scale, maxi(1, ps.hull_raw))
				if bool(mk_c.get("ok", false)):
					new_fleet_ships.append(mk_c["ship"])
					captured_ids.append(cap_sid)
					captured_crew_joined += join_crew
			else:
				scuttled_ids.append(ps.ship_id)
				scuttle_count += 1
	elif pirate_defeated:
		for ps_v in p_surr:
			scuttled_ids.append((ps_v as CombatShipState).ship_id)
		scuttle_count = p_surr.size()

	var outcome: String = ""
	if new_fleet_ships.is_empty():
		outcome = "defeat"
		var mn: Object = world.call("maritime_network")
		if mn != null:
			mn.call("register_fleet_bucket", fleet.fleet_id, 0)
		var acc: Object = world.call("accounting_engine")
		if acc != null:
			acc.call("retire_fleet_bucket", fleet.owner_account_ref, fleet.fleet_id)
		fl_reg.remove_fleet(fleet.fleet_id)
	else:
		fleet.replace_ships(new_fleet_ships)
		for cid_v in captured_ids:
			fl_reg.reserve_ship_id(String(cid_v))
		fleet.set_active_battle_id("")
		var imm_end2: int = current_tick + int(cfg["post_battle_immunity_ticks"])
		fleet.set_pirate_immunity_until_tick(imm_end2)
		fleet.set_pirate_intercept_cooldown_until_tick(maxi(fleet.pirate_intercept_cooldown_until_tick, imm_end2))
		if pirate_defeated:
			outcome = "victory"
		elif not m_lost_ships.is_empty():
			outcome = "breakout"
		else:
			outcome = "disengaged"

	var bounty_paid_raw: int = 0
	var standing_pts: int = 0
	if pirate_defeated and not new_fleet_ships.is_empty():
		var defeated_cnt: int = p_sunk.size() + p_surr.size()
		var want_bounty: int = _money_raw_floor(BigFrac.add(
			BigFrac.mul(cfg["bounty_per_pirate_ship_taels"] as Array, BigFrac.from_int(defeated_cnt)),
			BigFrac.mul(cfg["scuttle_prize_per_ship_taels"] as Array, BigFrac.from_int(scuttle_count))
		))
		bounty_paid_raw = _pay_gov_bounty(world, fleet, b.circle_gov_id, want_bounty, b.battle_id)
		standing_pts = int(cfg["bounty_standing_points_per_ship"]) * defeated_cnt
		var pg: Object = world.call("polity_governance")
		if pg != null and bool(pg.call("enabled")) and standing_pts > 0:
			var cids: PackedStringArray = world.call("list_city_ids")
			for cid_c in cids:
				if String(pg.call("circle_of_city", cid_c)) == b.circle_gov_id:
					var raw_contrib: int = standing_pts * int(pg.call("divisor_raw"))
					pg.call("record_contribution", cid_c, fleet.owner_account_ref, raw_contrib, EMERGENCY_CONTRIB_KEY)
					break

	var pd: Object = world.call("pirate_director")
	if pd != null:
		pd.call("on_battle_finished", b.pirate_band_id, pirate_defeated, current_tick)

	b.resolved = true
	b.outcome = outcome
	_active_battles.erase(b.battle_id)
	_total_battles_resolved += 1
	_total_crew_combat_lost += m_crew_lost
	_total_crew_captured_joined += captured_crew_joined
	_total_merchant_ships_sunk += m_sunk.size()
	if pirate_defeated:
		_total_pirate_ships_defeated += p_sunk.size() + p_surr.size()
	_total_pirate_ships_captured += captured_ids.size()
	_total_bounty_paid_raw += bounty_paid_raw
	_total_battles_by_outcome[outcome] = int(_total_battles_by_outcome.get(outcome, 0)) + 1

	var p_sunk_ids: Array = []
	for ps_v in p_sunk:
		p_sunk_ids.append((ps_v as CombatShipState).ship_id)
	var outcome_map: Dictionary = {
		"victory": "大捷擊潰海寇",
		"breakout": "斷後突圍逃離",
		"defeat": "全隊覆沒",
		"disengaged": "脫離戰場",
	}
	var outcome_zh: String = String(outcome_map.get(outcome, outcome))
	var lines: Array = ["於%s與%s交戰 %d 刻，結果：%s。" % [b.location_label, b.pirate_name_zh, b.rounds_elapsed, outcome_zh]]
	var start_l: int = maxi(0, b.logs.size() - LOG_TAIL_FINAL)
	for li in range(start_l, b.logs.size()):
		lines.append(String(b.logs[li]))

	var rep: Dictionary = {
		"battle_id": b.battle_id,
		"started_tick": b.started_tick,
		"ended_tick": current_tick,
		"rounds_elapsed": b.rounds_elapsed,
		"location_label": b.location_label,
		"merchant_fleet_id": b.merchant_fleet_id,
		"merchant_owner_type": b.merchant_owner_type,
		"merchant_owner_id": b.merchant_owner_id,
		"pirate_band_id": b.pirate_band_id,
		"pirate_name_zh": b.pirate_name_zh,
		"circle_gov_id": b.circle_gov_id,
		"outcome": outcome,
		"merchant_ships_sunk": m_sunk_ids,
		"merchant_ships_rescued": m_rescued_ids,
		"merchant_ships_lost_derelict": m_lost_derelict_ids,
		"pirate_ships_sunk": p_sunk_ids,
		"pirate_ships_captured": captured_ids,
		"pirate_ships_scuttled": scuttled_ids,
		"merchant_crew_lost": m_crew_lost,
		"pirate_crew_lost": p_crew_lost,
		"captured_crew_joined": captured_crew_joined,
		"bounty_paid_raw": bounty_paid_raw,
		"ransom_cash_raw": 0,
		"cargo_lost_raw_by_good": lost_by_good,
		"cargo_lost_cost_raw": lost_cost_raw,
		"armory_spent_pts": armory_spent,
		"standing_points_awarded": standing_pts,
		"summary_lines": lines,
	}
	_append_report(rep)
	return rep


func _append_report(rep: Dictionary) -> void:
	_battle_reports.append(rep)
	var max_kept: int = int(_config.get("max_battle_reports_kept", DEFAULT_MAX_REPORTS_KEPT))
	while _battle_reports.size() > max_kept:
		_battle_reports.pop_front()


func telemetry() -> Dictionary:
	return {
		"active_battles_count": _active_battles.size(),
		"total_battles_started": _total_battles_started,
		"total_battles_resolved": _total_battles_resolved,
		"total_battles_by_outcome": _total_battles_by_outcome.duplicate(),
		"total_crew_combat_lost": _total_crew_combat_lost,
		"total_crew_captured_joined": _total_crew_captured_joined,
		"total_merchant_ships_sunk": _total_merchant_ships_sunk,
		"total_pirate_ships_defeated": _total_pirate_ships_defeated,
		"total_pirate_ships_captured": _total_pirate_ships_captured,
		"total_bounty_paid_raw": _total_bounty_paid_raw,
		"total_ransom_cash_raw": _total_ransom_cash_raw,
		"total_cargo_lost_raw_by_good": _total_cargo_lost_raw_by_good.duplicate(),
		"reports_stored": _battle_reports.size(),
	}


func _ser_ship_state(s: CombatShipState) -> Dictionary:
	var x_pair: Array = BigFrac.to_text_pair(s.x)
	var cap_pair: Array = BigFrac.to_text_pair(s.cargo_capacity)
	var pinned_sorted: Array = s.pinned_by_ids.keys()
	pinned_sorted.sort()
	return {
		"ship_id": s.ship_id,
		"ship_type_id": s.ship_type_id,
		"side": s.side,
		"x_num": String(x_pair[0]),
		"x_den": String(x_pair[1]),
		"hull_raw": s.hull_raw,
		"max_hull_raw": s.max_hull_raw,
		"hull_scale": s.hull_scale,
		"sail_hp": s.sail_hp,
		"crew": s.crew,
		"start_crew": s.start_crew,
		"status": s.status,
		"order": s.order,
		"ammo": s.ammo,
		"pinned_target_id": s.pinned_target_id,
		"pinned_by_ids": pinned_sorted,
		"cap_num": String(cap_pair[0]),
		"cap_den": String(cap_pair[1]),
		"is_heavy_cannon": s.is_heavy_cannon,
		"manual_target_id": s.manual_target_id,
		"targetable": s.targetable,
		"captain_combat_stat": s.captain_combat_stat,
		"melee_partner_id": s.melee_partner_id,
		"melee_first_round_defender": s.melee_first_round_defender,
		"disengage_fail_streak": s.disengage_fail_streak,
		"reboard_immune_ticks": s.reboard_immune_ticks,
		"reboard_immune_enemy_id": s.reboard_immune_enemy_id,
		"crew_skill_disengage_bonus_bps": s.crew_skill_disengage_bonus_bps,
	}


func _deser_ship_state(d: Dictionary) -> CombatShipState:
	var tid: String = String(d["ship_type_id"])
	var spec: Dictionary = _ship_types[tid] as Dictionary
	var cs: CombatShipState = CombatShipState.new()
	cs.ship_id = String(d["ship_id"])
	cs.ship_type_id = tid
	cs.ship_type = spec
	cs.side = String(d["side"])
	cs.x = BigFrac.from_text_pair([String(d["x_num"]), String(d["x_den"])])
	cs.hull_raw = int(d["hull_raw"])
	cs.max_hull_raw = int(d["max_hull_raw"])
	cs.hull_scale = int(d["hull_scale"])
	cs.sail_hp = int(d["sail_hp"])
	cs.crew = int(d["crew"])
	cs.start_crew = int(d["start_crew"])
	cs.status = String(d["status"])
	cs.order = String(d["order"])
	cs.ammo = String(d["ammo"])
	var pt_v: Variant = d.get("pinned_target_id", "")
	cs.pinned_target_id = String(pt_v) if pt_v != null else ""
	cs.pinned_by_ids = {}
	for pid_v in (d.get("pinned_by_ids", []) as Array):
		cs.pinned_by_ids[String(pid_v)] = true
	cs.cargo_capacity = BigFrac.from_text_pair([String(d["cap_num"]), String(d["cap_den"])])
	cs.is_heavy_cannon = bool(d.get("is_heavy_cannon", _is_heavy_ship_type(spec)))
	cs.manual_target_id = String(d.get("manual_target_id", ""))
	cs.targetable = bool(d.get("targetable", true))
	cs.captain_combat_stat = int(d.get("captain_combat_stat", 0))
	cs.melee_partner_id = String(d.get("melee_partner_id", ""))
	cs.melee_first_round_defender = bool(d.get("melee_first_round_defender", false))
	cs.disengage_fail_streak = int(d.get("disengage_fail_streak", 0))
	cs.reboard_immune_ticks = int(d.get("reboard_immune_ticks", 0))
	cs.reboard_immune_enemy_id = String(d.get("reboard_immune_enemy_id", ""))
	cs.crew_skill_disengage_bonus_bps = int(d.get("crew_skill_disengage_bonus_bps", 0))
	return cs


func export_save_state() -> Dictionary:
	var battles_out: Dictionary = {}
	var keys: Array = _active_battles.keys()
	keys.sort()
	for bid_v in keys:
		var bid: String = String(bid_v)
		var b: BattleState = _active_battles[bid] as BattleState
		var ser_m: Array = []
		var ser_p: Array = []
		for s_v in b.merchant_ships:
			ser_m.append(_ser_ship_state(s_v as CombatShipState))
		for s_v in b.pirate_ships:
			ser_p.append(_ser_ship_state(s_v as CombatShipState))
		battles_out[bid] = {
			"battle_id": b.battle_id,
			"started_tick": b.started_tick,
			"location_label": b.location_label,
			"bucket_id": b.bucket_id,
			"circle_gov_id": b.circle_gov_id,
			"merchant_fleet_id": b.merchant_fleet_id,
			"pirate_band_id": b.pirate_band_id,
			"pirate_name_zh": b.pirate_name_zh,
			"merchant_owner_type": b.merchant_owner_type,
			"merchant_owner_id": b.merchant_owner_id,
			"merchant_armory_pts": b.merchant_armory_pts,
			"pirate_armory_pts": b.pirate_armory_pts,
			"merchant_ships": ser_m,
			"pirate_ships": ser_p,
			"rounds_elapsed": b.rounds_elapsed,
			"auto_delegate": b.auto_delegate,
			"pending_ransom": b.pending_ransom,
			"resolved": b.resolved,
			"outcome": b.outcome,
			"logs": b.logs.duplicate(),
			"round_events": b.round_events.duplicate(true),
			"open_dist": b.open_dist,
			"axis_limit": b.axis_limit,
			"attacker_motive": b.attacker_motive,
			"defender_motive": b.defender_motive,
		}
	return {
		"enabled": enabled(),
		"rng_state": _rng_state,
		"battle_seq": _battle_seq,
		"capture_seq": _capture_seq,
		"active_battles": battles_out,
		"battle_reports": _battle_reports.duplicate(true),
		"pending_combat_lost_goods_raw": _pending_combat_lost_goods_raw.duplicate(),
		"total_battles_started": _total_battles_started,
		"total_battles_resolved": _total_battles_resolved,
		"total_crew_combat_lost": _total_crew_combat_lost,
		"total_crew_captured_joined": _total_crew_captured_joined,
		"total_merchant_ships_sunk": _total_merchant_ships_sunk,
		"total_pirate_ships_defeated": _total_pirate_ships_defeated,
		"total_pirate_ships_captured": _total_pirate_ships_captured,
		"total_bounty_paid_raw": _total_bounty_paid_raw,
		"total_ransom_cash_raw": _total_ransom_cash_raw,
		"total_cargo_lost_raw_by_good": _total_cargo_lost_raw_by_good.duplicate(),
		"total_battles_by_outcome": _total_battles_by_outcome.duplicate(),
	}


func restore_save_state(st: Variant) -> Dictionary:
	if st == null or not (st is Dictionary):
		return {"ok": true}
	var state: Dictionary = st as Dictionary
	if state.has("enabled"):
		_config["enabled"] = bool(state["enabled"])
	_rng_state = int(state.get("rng_state", _rng_state)) & LCG_MASK
	_battle_seq = int(state.get("battle_seq", 0))
	_capture_seq = int(state.get("capture_seq", 0))
	_active_battles.clear()
	var legacy_axis_limit: int = maxi(absi(int(_config.get("axis_min", DEFAULT_AXIS_MIN))), absi(int(_config.get("axis_max", DEFAULT_AXIS_MAX))))
	var legacy_open_dist: int = maxi(0, int(_config.get("attacker_start_x", DEFAULT_ATTACKER_START_X)) - int(_config.get("defender_start_x", DEFAULT_DEFENDER_START_X)))
	var ab_in: Variant = state.get("active_battles", {})
	if ab_in is Dictionary:
		for bid_v in (ab_in as Dictionary):
			var bd: Dictionary = (ab_in as Dictionary)[bid_v] as Dictionary
			var b: BattleState = BattleState.new()
			b.battle_id = String(bd["battle_id"])
			b.started_tick = int(bd["started_tick"])
			b.location_label = String(bd["location_label"])
			b.bucket_id = int(bd["bucket_id"])
			b.circle_gov_id = String(bd["circle_gov_id"])
			b.merchant_fleet_id = String(bd["merchant_fleet_id"])
			b.pirate_band_id = String(bd["pirate_band_id"])
			b.pirate_name_zh = String(bd["pirate_name_zh"])
			b.merchant_owner_type = String(bd["merchant_owner_type"])
			b.merchant_owner_id = String(bd["merchant_owner_id"])
			b.merchant_armory_pts = int(bd["merchant_armory_pts"])
			b.pirate_armory_pts = int(bd["pirate_armory_pts"])
			for ms_v in (bd.get("merchant_ships", []) as Array):
				b.merchant_ships.append(_deser_ship_state(ms_v as Dictionary))
			for ps_v in (bd.get("pirate_ships", []) as Array):
				b.pirate_ships.append(_deser_ship_state(ps_v as Dictionary))
			b.rounds_elapsed = int(bd.get("rounds_elapsed", 0))
			b.auto_delegate = bool(bd.get("auto_delegate", false))
			b.pending_ransom = bool(bd.get("pending_ransom", false))
			b.resolved = bool(bd.get("resolved", false))
			b.outcome = String(bd.get("outcome", ""))
			b.logs = []
			for lv in (bd.get("logs", []) as Array):
				b.logs.append(String(lv))
			b.round_events = []
			for ev_v in (bd.get("round_events", []) as Array):
				if ev_v is Dictionary:
					b.round_events.append((ev_v as Dictionary).duplicate(true))
			b.open_dist = int(bd.get("open_dist", legacy_open_dist))
			b.axis_limit = int(bd.get("axis_limit", legacy_axis_limit))
			b.attacker_motive = String(bd.get("attacker_motive", MOTIVE_RAIDER))
			b.defender_motive = String(bd.get("defender_motive", MOTIVE_CONVOY))
			_active_battles[String(bid_v)] = b
	_battle_reports = []
	for rep_v in (state.get("battle_reports", []) as Array):
		_battle_reports.append((rep_v as Dictionary).duplicate(true))
	_pending_combat_lost_goods_raw = {}
	var pc_in: Variant = state.get("pending_combat_lost_goods_raw", {})
	if pc_in is Dictionary:
		for k_v in (pc_in as Dictionary):
			_pending_combat_lost_goods_raw[String(k_v)] = int((pc_in as Dictionary)[k_v])
	_total_battles_started = int(state.get("total_battles_started", 0))
	_total_battles_resolved = int(state.get("total_battles_resolved", 0))
	_total_crew_combat_lost = int(state.get("total_crew_combat_lost", 0))
	_total_crew_captured_joined = int(state.get("total_crew_captured_joined", 0))
	_total_merchant_ships_sunk = int(state.get("total_merchant_ships_sunk", 0))
	_total_pirate_ships_defeated = int(state.get("total_pirate_ships_defeated", 0))
	_total_pirate_ships_captured = int(state.get("total_pirate_ships_captured", 0))
	_total_bounty_paid_raw = int(state.get("total_bounty_paid_raw", 0))
	_total_ransom_cash_raw = int(state.get("total_ransom_cash_raw", 0))
	_total_cargo_lost_raw_by_good = {}
	var tcl_in: Variant = state.get("total_cargo_lost_raw_by_good", {})
	if tcl_in is Dictionary:
		for k_v in (tcl_in as Dictionary):
			_total_cargo_lost_raw_by_good[String(k_v)] = int((tcl_in as Dictionary)[k_v])
	_total_battles_by_outcome = {}
	var tbo_in: Variant = state.get("total_battles_by_outcome", {})
	if tbo_in is Dictionary:
		for k_v in (tbo_in as Dictionary):
			_total_battles_by_outcome[String(k_v)] = int((tbo_in as Dictionary)[k_v])
	return {"ok": true}

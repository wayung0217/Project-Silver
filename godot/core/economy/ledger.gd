extends RefCounted
## 分類帳 Ledger：八大錢包＋火星池、11 類金錢流、ACTIVE/PASSIVE 餘額門檻、原子批次轉帳、
## 方案 A2 滾動封存與單調序號游標、金錢守恆檢核。與 Python src/silver_sim/ledger.py 一一對應。
##
## 零物件分錄：每筆分錄以多個「平行 PackedInt64Array」保存（回合、類別、付款帳戶、收款帳戶、
## 金額、性質；備註另存 PackedStringArray），帳戶以整數索引引用。
## 全域序號（seq）只增不減：第 seq 筆分錄 entry_id = seq + 1；未封存分錄在陣列中的位置為
## seq - archived_entry_count（O(1) 換算）。
##
## 錯誤處理：與 M1 相同，失敗時以 Int128Math 設定 last_error（字串為 Python 例外類別名），
## 並回傳 -1 / 空字典；呼叫端以 Int128Math.take_error() 檢查。
## 帳戶比對差異（已知且刻意）：Python 以 AccountId 物件傳遞，GDScript 以註冊時取得的整數索引傳遞；
## 因此「未註冊帳戶」以索引越界表示（KeyError），且先於流向規則檢查。
## 金額一律為 raw 整數（與 Python Money.raw 同義），故無「幣制精度不符」錯誤分支。

const Int128Math = preload("res://core/num/int128_math.gd")

enum AccountType {
	CITY,
	CITY_LORD,
	CITY_TREASURY,
	GOV,
	PLAYER,
	TRADER,
	DOCKYARD,
	LIGHTERAGE,
	MARS_POOL,
}

## 與 Python AccountType.value 逐項對應（排序依此字串，與 Python str-Enum 排序一致）。
const ACCOUNT_TYPE_VALUES: PackedStringArray = [
	"city", "city_lord", "city_treasury", "gov", "player", "trader", "dockyard", "lighterage", "mars_pool",
]

enum MoneyFlowCategory {
	RESIDENT_PAYMENT,
	WAGE,
	RENT,
	LAND_RENT,
	MARKET_TRADE,
	TRADE_TAX,
	CREW_WAGE,
	CONSTRUCTION_COST,
	SHIP_PURCHASE,
	SHIP_REPAIR,
	HARBOR_LIGHTERAGE,
	TREASURY_TRIBUTE,
	SAILOR_RECRUITMENT,
	PIRATE_RANSOM,
	NAVAL_BOUNTY,
	PROPERTY_ACQUISITION,
	GOVERNOR_DIVIDEND,
}

const CATEGORY_VALUES: PackedStringArray = [
	"resident_payment", "wage", "rent", "land_rent", "market_trade", "trade_tax", "crew_wage",
	"construction_cost", "ship_purchase", "ship_repair", "harbor_lighterage", "treasury_tribute",
	"sailor_recruitment", "pirate_ransom", "naval_bounty", "property_acquisition",
	"governor_dividend",
]

## M7-3 Godot 擴充金流分類（索引 17+，保留 CATEGORY_VALUES 與 Python 17 項同步）。
const EXT_CATEGORY_MUNICIPAL_DONATION: int = 17
const EXT_CATEGORY_REGIME_TRIBUTE: int = 18
const EXT_CATEGORY_VALUES: PackedStringArray = [
	"municipal_donation", "regime_tribute",
]

static func category_name(cat: int) -> String:
	if cat >= 0 and cat < CATEGORY_VALUES.size():
		return CATEGORY_VALUES[cat]
	var ext_idx: int = cat - CATEGORY_VALUES.size()
	if ext_idx >= 0 and ext_idx < EXT_CATEGORY_VALUES.size():
		return EXT_CATEGORY_VALUES[ext_idx]
	return ""

enum ExpenseNature { PASSIVE, ACTIVE }

const NATURE_VALUES: PackedStringArray = ["passive", "active"]

const ERR_INVALID_FLOW: String = "InvalidMoneyFlowError"
const ERR_INSUFFICIENT: String = "InsufficientFundsError"
const ERR_CONSERVATION: String = "ConservationViolationError"
const ERR_STALE: String = "StaleLedgerCursorError"
const ERR_VALUE: String = "ValueError"
const ERR_KEY: String = "KeyError"

const MARS_POOL_ENTITY_ID: String = "MARS_POOL"
## 全世界唯一火星池帳戶在註冊表中的固定索引（建構時第一個註冊）。
const MARS_POOL_INDEX: int = 0
## 「未指定」哨兵（對應 Python None）：用於 up_to_seq / prune_rounds_up_to / round_index。
const NO_VALUE: int = -1
const FIRST_ENTRY_ID: int = 1
const KEY_SEP: String = ":"

## 轉帳規格陣列欄位位置。
const SPEC_CATEGORY: int = 0
const SPEC_FROM: int = 1
const SPEC_TO: int = 2
const SPEC_AMOUNT: int = 3
const SPEC_NATURE: int = 4
const SPEC_MEMO: int = 5

const _T_CITY: int = 1 << AccountType.CITY
const _T_LORD: int = 1 << AccountType.CITY_LORD
const _T_TREASURY: int = 1 << AccountType.CITY_TREASURY
const _T_GOV: int = 1 << AccountType.GOV
const _T_PLAYER: int = 1 << AccountType.PLAYER
const _T_TRADER: int = 1 << AccountType.TRADER
const _T_DOCKYARD: int = 1 << AccountType.DOCKYARD
const _T_LIGHTERAGE: int = 1 << AccountType.LIGHTERAGE
const _T_MARS: int = 1 << AccountType.MARS_POOL

## 各類別允許的付款方／收款方帳戶類型位元遮罩（索引 = MoneyFlowCategory）。規格來源：economy_v15.md §4 + Stage 2 G9B + G27BA + G28A。
const FLOW_FROM_MASK: Array[int] = [
	_T_MARS,
	_T_CITY | _T_LORD | _T_PLAYER | _T_TRADER,
	_T_MARS,
	_T_LORD | _T_PLAYER | _T_TRADER,
	_T_CITY | _T_LORD | _T_TREASURY | _T_GOV | _T_PLAYER | _T_TRADER | _T_DOCKYARD,
	_T_PLAYER | _T_TRADER,
	_T_PLAYER | _T_TRADER,
	_T_CITY | _T_LORD | _T_TREASURY | _T_PLAYER | _T_TRADER,
	_T_PLAYER | _T_TRADER | _T_DOCKYARD,
	_T_PLAYER | _T_TRADER,
	_T_PLAYER | _T_TRADER,
	_T_TREASURY | _T_CITY,
	_T_PLAYER | _T_TRADER,
	_T_PLAYER | _T_TRADER,
	_T_GOV,
	_T_PLAYER | _T_TRADER,
	_T_TREASURY | _T_CITY,
]
const FLOW_TO_MASK: Array[int] = [
	_T_CITY,
	_T_MARS,
	_T_CITY | _T_LORD | _T_TREASURY | _T_PLAYER | _T_TRADER,
	_T_TREASURY | _T_CITY,
	_T_CITY | _T_LORD | _T_PLAYER | _T_TRADER,
	_T_GOV | _T_CITY | _T_TREASURY,
	_T_MARS,
	_T_MARS,
	_T_MARS | _T_DOCKYARD | _T_CITY | _T_TREASURY | _T_GOV | _T_PLAYER,
	_T_DOCKYARD | _T_CITY | _T_TREASURY | _T_GOV | _T_PLAYER | _T_MARS,
	_T_LIGHTERAGE | _T_CITY | _T_TREASURY | _T_GOV | _T_MARS,
	_T_GOV,
	_T_MARS,
	_T_MARS,
	_T_PLAYER | _T_TRADER,
	_T_TREASURY | _T_CITY | _T_LORD | _T_TRADER,
	_T_PLAYER | _T_TRADER,
]
## SHIP_PURCHASE 特例：玩家／散商付款時，收款方只能是火星池或船塢。
const SHIP_PURCHASE_PAYER_MASK: int = _T_PLAYER | _T_TRADER
const SHIP_PURCHASE_PAYER_TO_MASK: int = _T_MARS | _T_DOCKYARD
## SHIP_PURCHASE 特例：船塢付款時，收款方只能是下列類型。
const SHIP_PURCHASE_DOCKYARD_TO_MASK: int = _T_MARS | _T_CITY | _T_TREASURY | _T_GOV | _T_PLAYER

var money_scale: int = 0
var trader_allow_negative_buy: bool = false
var _checked_active_mask: int = 0

# 帳戶註冊表（索引 = 註冊順序）。
var _acct_type: PackedInt64Array = PackedInt64Array()
var _acct_entity: PackedStringArray = PackedStringArray()
var _acct_lookup: Dictionary = {}
var _balance: PackedInt64Array = PackedInt64Array()
var _initial: PackedInt64Array = PackedInt64Array()
var _min_balance: PackedInt64Array = PackedInt64Array()
var _cum_delta: PackedInt64Array = PackedInt64Array()
var _archived_delta: PackedInt64Array = PackedInt64Array()
## 依 (類型字串, entity_id) 排序後的帳戶索引。
var _sorted: PackedInt64Array = PackedInt64Array()

# 未封存分錄（平行陣列）。
var _e_round: PackedInt64Array = PackedInt64Array()
var _e_cat: PackedInt64Array = PackedInt64Array()
var _e_from: PackedInt64Array = PackedInt64Array()
var _e_to: PackedInt64Array = PackedInt64Array()
var _e_amount: PackedInt64Array = PackedInt64Array()
var _e_nature: PackedInt64Array = PackedInt64Array()
var _e_memo: PackedStringArray = PackedStringArray()

var _archived_entry_count: int = 0
var _wallet_net: int = 0
var _mars_net: int = 0
var _round_deltas: Dictionary = {}
var _round_entry_counts: Dictionary = {}
var _round_wallet_net: Dictionary = {}
var _round_mars_net: Dictionary = {}
var _archived_rounds: Dictionary = {}
var _pruned_rounds: Dictionary = {}


func _init(p_money_scale: int, p_trader_allow_negative_buy: bool = false) -> void:
	if p_money_scale < 1:
		Int128Math._fail(ERR_VALUE)
		return
	money_scale = p_money_scale
	trader_allow_negative_buy = p_trader_allow_negative_buy
	_checked_active_mask = _T_PLAYER if p_trader_allow_negative_buy else (_T_PLAYER | _T_TRADER)
	register_account(AccountType.MARS_POOL, MARS_POOL_ENTITY_ID, 0)


# ---------------------------------------------------------------- 唯讀屬性

func archived_entry_count() -> int:
	return _archived_entry_count


func total_entry_count() -> int:
	return _archived_entry_count + _e_round.size()


func local_entry_count() -> int:
	return _e_round.size()


func account_count() -> int:
	return _acct_type.size()


func archived_replay_net_delta_of(idx: int) -> int:
	return _archived_delta[idx]


# ---------------------------------------------------------------- 帳戶

func _less(i: int, j: int) -> bool:
	var ti: String = ACCOUNT_TYPE_VALUES[_acct_type[i]]
	var tj: String = ACCOUNT_TYPE_VALUES[_acct_type[j]]
	if ti != tj:
		return ti < tj
	return _acct_entity[i] < _acct_entity[j]


func find_account(account_type: int, entity_id: String) -> int:
	return _acct_lookup.get(_key_of(account_type, entity_id), -1)


static func _key_of(account_type: int, entity_id: String) -> String:
	return "%d%s%s" % [account_type, KEY_SEP, entity_id]


## 註冊帳戶並回傳索引；失敗回傳 -1（ValueError：空 entity_id、重複註冊、非唯一火星池）。
func register_account(account_type: int, entity_id: String, initial_raw: int = 0) -> int:
	if entity_id.is_empty() or account_type < 0 or account_type >= ACCOUNT_TYPE_VALUES.size():
		Int128Math._fail(ERR_VALUE)
		return -1
	var key: String = _key_of(account_type, entity_id)
	if _acct_lookup.has(key):
		Int128Math._fail(ERR_VALUE)
		return -1
	if account_type == AccountType.MARS_POOL and entity_id != MARS_POOL_ENTITY_ID:
		Int128Math._fail(ERR_VALUE)
		return -1
	var idx: int = _acct_type.size()
	_acct_lookup[key] = idx
	_acct_type.append(account_type)
	_acct_entity.append(entity_id)
	_balance.append(initial_raw)
	_initial.append(initial_raw)
	_min_balance.append(initial_raw)
	_cum_delta.append(0)
	_archived_delta.append(0)
	var pos: int = _sorted.size()
	_sorted.append(idx)
	while pos > 0 and _less(idx, _sorted[pos - 1]):
		_sorted[pos] = _sorted[pos - 1]
		pos -= 1
	_sorted[pos] = idx
	return idx


func _valid_index(idx: int) -> bool:
	return idx >= 0 and idx < _acct_type.size()


func balance_of(idx: int) -> int:
	if not _valid_index(idx):
		return Int128Math._fail(ERR_KEY)
	return _balance[idx]


func initial_balance_of(idx: int) -> int:
	if not _valid_index(idx):
		return Int128Math._fail(ERR_KEY)
	return _initial[idx]


func min_balance_of(idx: int) -> int:
	if not _valid_index(idx):
		return Int128Math._fail(ERR_KEY)
	return _min_balance[idx]


func account_type_of(idx: int) -> int:
	return _acct_type[idx]


func account_entity_of(idx: int) -> String:
	return _acct_entity[idx]


## 依 AccountId 確定性順序回傳 [類型字串, entity_id] 清單。
func list_accounts() -> Array:
	var out: Array = []
	for idx in _sorted:
		out.append([ACCOUNT_TYPE_VALUES[_acct_type[idx]], _acct_entity[idx]])
	return out


func sorted_indices() -> PackedInt64Array:
	return _sorted


# ---------------------------------------------------------------- 轉帳

## 單筆轉帳規格：[category, from_idx, to_idx, amount_raw, nature, memo]。
static func make_spec(category: int, from_idx: int, to_idx: int, amount_raw: int, nature: int, memo: String = "") -> Array:
	return [category, from_idx, to_idx, amount_raw, nature, memo]


# 回傳 "" 代表合法，否則回傳錯誤類別名。流向規則與 Python _validate_flow_rule 完全一致（另支援 M7-3 索引 11/12 擴充流向）。
func _validate_spec(spec: Array) -> String:
	var cat: int = spec[SPEC_CATEGORY]
	var from_idx: int = spec[SPEC_FROM]
	var to_idx: int = spec[SPEC_TO]
	if not _valid_index(from_idx) or not _valid_index(to_idx):
		return ERR_KEY
	if from_idx == to_idx:
		return ERR_INVALID_FLOW
	if spec[SPEC_AMOUNT] <= 0:
		return ERR_INVALID_FLOW
	var from_bit: int = 1 << _acct_type[from_idx]
	var to_bit: int = 1 << _acct_type[to_idx]
	if cat == EXT_CATEGORY_MUNICIPAL_DONATION:
		if (from_bit & (_T_PLAYER | _T_TRADER)) == 0 or to_bit != _T_TREASURY:
			return ERR_INVALID_FLOW
		return ""
	if cat == EXT_CATEGORY_REGIME_TRIBUTE:
		if from_bit != _T_TREASURY or to_bit != _T_GOV:
			return ERR_INVALID_FLOW
		return ""
	if cat < 0 or cat >= CATEGORY_VALUES.size():
		return ERR_INVALID_FLOW
	if (FLOW_FROM_MASK[cat] & from_bit) == 0:
		return ERR_INVALID_FLOW
	if (FLOW_TO_MASK[cat] & to_bit) == 0:
		return ERR_INVALID_FLOW
	if cat == MoneyFlowCategory.PROPERTY_ACQUISITION and spec[SPEC_NATURE] != ExpenseNature.ACTIVE:
		return ERR_INVALID_FLOW
	if cat == MoneyFlowCategory.SHIP_PURCHASE:
		if (SHIP_PURCHASE_PAYER_MASK & from_bit) != 0 and (SHIP_PURCHASE_PAYER_TO_MASK & to_bit) == 0:
			return ERR_INVALID_FLOW
		if from_bit == _T_DOCKYARD and (SHIP_PURCHASE_DOCKYARD_TO_MASK & to_bit) == 0:
			return ERR_INVALID_FLOW
	return ""


func transfer(round_index: int, spec: Array) -> int:
	return transfer_atomic(round_index, [spec])


## 以原子方式驗證並提交一組轉帳。成功回傳提交筆數；失敗回傳 -1 且完全不改動狀態。
func transfer_atomic(round_index: int, specs: Array) -> int:
	if round_index < 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if _pruned_rounds.has(round_index):
		Int128Math._fail(ERR_STALE)
		return -1
	if specs.is_empty():
		return 0
	for spec in specs:
		var kind: String = _validate_spec(spec)
		if kind != "":
			Int128Math._fail(kind)
			return -1
	var outflows: Dictionary = {}
	for spec in specs:
		var from_idx: int = spec[SPEC_FROM]
		var is_checked_active: bool = spec[SPEC_NATURE] == ExpenseNature.ACTIVE and ((1 << _acct_type[from_idx]) & _checked_active_mask) != 0
		if is_checked_active or spec[SPEC_CATEGORY] == MoneyFlowCategory.PROPERTY_ACQUISITION:
			outflows[from_idx] = outflows.get(from_idx, 0) + spec[SPEC_AMOUNT]
	for idx in outflows:
		if _balance[idx] < outflows[idx]:
			Int128Math._fail(ERR_INSUFFICIENT)
			return -1
	var round_deltas: Dictionary = _round_deltas.get(round_index, {})
	var touched: Dictionary = {}
	for spec in specs:
		var cat: int = spec[SPEC_CATEGORY]
		var from_idx: int = spec[SPEC_FROM]
		var to_idx: int = spec[SPEC_TO]
		var amt: int = spec[SPEC_AMOUNT]
		_e_round.append(round_index)
		_e_cat.append(cat)
		_e_from.append(from_idx)
		_e_to.append(to_idx)
		_e_amount.append(amt)
		_e_nature.append(spec[SPEC_NATURE])
		_e_memo.append(spec[SPEC_MEMO])
		_balance[from_idx] -= amt
		_balance[to_idx] += amt
		_cum_delta[from_idx] -= amt
		_cum_delta[to_idx] += amt
		round_deltas[from_idx] = round_deltas.get(from_idx, 0) - amt
		round_deltas[to_idx] = round_deltas.get(to_idx, 0) + amt
		if _acct_type[from_idx] == AccountType.MARS_POOL:
			_mars_net -= amt
			_round_mars_net[round_index] = _round_mars_net.get(round_index, 0) - amt
		else:
			_wallet_net -= amt
			_round_wallet_net[round_index] = _round_wallet_net.get(round_index, 0) - amt
		if _acct_type[to_idx] == AccountType.MARS_POOL:
			_mars_net += amt
			_round_mars_net[round_index] = _round_mars_net.get(round_index, 0) + amt
		else:
			_wallet_net += amt
			_round_wallet_net[round_index] = _round_wallet_net.get(round_index, 0) + amt
		_round_entry_counts[round_index] = _round_entry_counts.get(round_index, 0) + 1
		touched[from_idx] = true
		touched[to_idx] = true
	_round_deltas[round_index] = round_deltas
	for idx in touched:
		if _balance[idx] < _min_balance[idx]:
			_min_balance[idx] = _balance[idx]
	return specs.size()


# ---------------------------------------------------------------- 游標與分錄讀取

## O(1) 游標：回傳自全域序號 start_seq 起的第一筆未封存分錄位置（0..local_entry_count）。
## start_seq < 0 → ValueError；< 已封存筆數 → StaleLedgerCursorError；> 總筆數 → ValueError。
func entries_since(start_seq: int) -> int:
	if start_seq < 0:
		Int128Math._fail(ERR_VALUE)
		return -1
	if start_seq < _archived_entry_count:
		Int128Math._fail(ERR_STALE)
		return -1
	if start_seq > total_entry_count():
		Int128Math._fail(ERR_VALUE)
		return -1
	return start_seq - _archived_entry_count


## 讀取第 local_idx 筆未封存分錄：[entry_id, round, category, from_idx, to_idx, amount_raw, nature, memo]。
func entry_at(local_idx: int) -> Array:
	return [
		_archived_entry_count + local_idx + FIRST_ENTRY_ID,
		_e_round[local_idx], _e_cat[local_idx], _e_from[local_idx], _e_to[local_idx],
		_e_amount[local_idx], _e_nature[local_idx], _e_memo[local_idx],
	]


## 已封存後不得以全期讀取靜默截斷：任何已封存筆數 > 0 時報 StaleLedgerCursorError。
func all_entries() -> Array:
	if _archived_entry_count > 0:
		Int128Math._fail(ERR_STALE)
		return []
	return unarchived_entries()


func unarchived_entries() -> Array:
	var out: Array = []
	for i in range(_e_round.size()):
		out.append(entry_at(i))
	return out


# ---------------------------------------------------------------- 滾動封存（方案 A2）

## 封存全域序號 [archived_entry_count, up_to_seq) 區段：先重播驗證守恆誤差 0，再以整段 slice() 一次釋放。
## up_to_seq / prune_rounds_up_to 為 NO_VALUE（-1）代表未指定。失敗回傳空字典。
func archive_entries(up_to_seq: int = NO_VALUE, prune_rounds_up_to: int = NO_VALUE) -> Dictionary:
	var total: int = total_entry_count()
	var target_seq: int = total
	if up_to_seq != NO_VALUE:
		if up_to_seq < _archived_entry_count:
			Int128Math._fail(ERR_STALE)
			return {}
		if up_to_seq > total:
			Int128Math._fail(ERR_VALUE)
			return {}
		target_seq = up_to_seq
	if prune_rounds_up_to != NO_VALUE and prune_rounds_up_to < 0:
		Int128Math._fail(ERR_VALUE)
		return {}
	var local_count: int = target_seq - _archived_entry_count
	var seg_imbalance: int = 0
	if local_count > 0:
		var seg_deltas: Dictionary = {}
		var seg_rounds: Dictionary = {}
		for i in range(local_count):
			seg_rounds[_e_round[i]] = true
			var amt: int = _e_amount[i]
			seg_deltas[_e_from[i]] = seg_deltas.get(_e_from[i], 0) - amt
			seg_deltas[_e_to[i]] = seg_deltas.get(_e_to[i], 0) + amt
		var seg_wallet: int = 0
		var seg_mars: int = 0
		for idx in seg_deltas:
			if _acct_type[idx] == AccountType.MARS_POOL:
				seg_mars += seg_deltas[idx]
			else:
				seg_wallet += seg_deltas[idx]
		seg_imbalance = seg_wallet + seg_mars
		if seg_imbalance != 0:
			Int128Math._fail(ERR_CONSERVATION)
			return {}
		for idx in seg_deltas:
			_archived_delta[idx] += seg_deltas[idx]
		_archived_entry_count += local_count
		for r in seg_rounds:
			_archived_rounds[r] = true
		# 整段 slice 一次替換（嚴禁逐筆 remove_at(0)）。
		_e_round = _e_round.slice(local_count)
		_e_cat = _e_cat.slice(local_count)
		_e_from = _e_from.slice(local_count)
		_e_to = _e_to.slice(local_count)
		_e_amount = _e_amount.slice(local_count)
		_e_nature = _e_nature.slice(local_count)
		_e_memo = _e_memo.slice(local_count)
	var pruned_delta: int = 0
	if prune_rounds_up_to != NO_VALUE:
		var remaining: Dictionary = {}
		for r in _e_round:
			remaining[r] = true
		var candidates: Dictionary = {}
		for r in _round_deltas:
			if r <= prune_rounds_up_to:
				candidates[r] = true
		for r in _round_entry_counts:
			if r <= prune_rounds_up_to:
				candidates[r] = true
		for r in candidates:
			if remaining.has(r):
				continue
			_round_deltas.erase(r)
			_round_entry_counts.erase(r)
			_round_wallet_net.erase(r)
			_round_mars_net.erase(r)
			_pruned_rounds[r] = true
			pruned_delta += 1
	return {
		"archived_entries_delta": local_count,
		"archived_entry_count_total": _archived_entry_count,
		"archived_round_count_delta": pruned_delta,
		"segment_imbalance_raw": seg_imbalance,
	}


# ---------------------------------------------------------------- 守恆檢核

## 增量守恆即時檢查；通過回傳 true，失敗回傳 false 並設錯誤。round_index = NO_VALUE 代表全期。
func assert_conservation(round_index: int = NO_VALUE) -> bool:
	if round_index == NO_VALUE:
		var imbalance: int = _wallet_net + _mars_net
		if imbalance != 0:
			Int128Math._fail(ERR_CONSERVATION)
			return false
		var total_delta: int = 0
		for idx in range(_acct_type.size()):
			total_delta += _cum_delta[idx]
			if _initial[idx] + _cum_delta[idx] != _balance[idx]:
				Int128Math._fail(ERR_CONSERVATION)
				return false
		if total_delta != 0:
			Int128Math._fail(ERR_CONSERVATION)
			return false
		return true
	if _pruned_rounds.has(round_index):
		Int128Math._fail(ERR_STALE)
		return false
	var w: int = _round_wallet_net.get(round_index, 0)
	var m: int = _round_mars_net.get(round_index, 0)
	if w + m != 0:
		Int128Math._fail(ERR_CONSERVATION)
		return false
	if _round_deltas.has(round_index):
		var rd_sum: int = 0
		var rd: Dictionary = _round_deltas[round_index]
		for idx in rd:
			rd_sum += rd[idx]
		if rd_sum != 0:
			Int128Math._fail(ERR_CONSERVATION)
			return false
	return true


## 完整守恆報告。full_replay=true 時以「已封存段落重播累計＋未封存逐筆重播」與增量帳比對。
## 回傳字典（金額皆 raw 整數）；失敗回傳空字典並設錯誤。
func verify_conservation(round_index: int = NO_VALUE, full_replay: bool = false) -> Dictionary:
	if round_index != NO_VALUE:
		if _pruned_rounds.has(round_index):
			Int128Math._fail(ERR_STALE)
			return {}
		if full_replay and _archived_rounds.has(round_index):
			Int128Math._fail(ERR_STALE)
			return {}
	var raw_deltas: Dictionary = {}
	var matched_count: int = 0
	if round_index == NO_VALUE:
		for idx in _sorted:
			raw_deltas[idx] = _cum_delta[idx]
		matched_count = total_entry_count()
	else:
		var rd: Dictionary = _round_deltas.get(round_index, {})
		for idx in _sorted:
			raw_deltas[idx] = rd.get(idx, 0)
		matched_count = _round_entry_counts.get(round_index, 0)
	if full_replay:
		var replay: Dictionary = {}
		var replay_count: int = 0
		for idx in _sorted:
			replay[idx] = _archived_delta[idx] if round_index == NO_VALUE else 0
		if round_index == NO_VALUE:
			replay_count = _archived_entry_count
		for i in range(_e_round.size()):
			if round_index != NO_VALUE and _e_round[i] != round_index:
				continue
			replay_count += 1
			replay[_e_from[i]] -= _e_amount[i]
			replay[_e_to[i]] += _e_amount[i]
		var same: bool = replay_count == matched_count
		for idx in _sorted:
			if replay[idx] != raw_deltas[idx]:
				same = false
		if not same:
			Int128Math._fail(ERR_CONSERVATION)
			return {}
	var wallet_net: int = 0
	var mars_net: int = 0
	for idx in _sorted:
		if _acct_type[idx] == AccountType.MARS_POOL:
			mars_net += raw_deltas[idx]
		else:
			wallet_net += raw_deltas[idx]
	if wallet_net + mars_net != 0:
		Int128Math._fail(ERR_CONSERVATION)
		return {}
	if round_index == NO_VALUE:
		for idx in _sorted:
			if _initial[idx] + raw_deltas[idx] != _balance[idx]:
				Int128Math._fail(ERR_CONSERVATION)
				return {}
	var per_account: Array = []
	for idx in _sorted:
		per_account.append([ACCOUNT_TYPE_VALUES[_acct_type[idx]], _acct_entity[idx], raw_deltas[idx]])
	return {
		"round_index": null if round_index == NO_VALUE else round_index,
		"wallet_net_sum_raw": wallet_net,
		"mars_pool_net_raw": mars_net,
		"imbalance_raw": 0,
		"entry_count": matched_count,
		"per_account_deltas": per_account,
	}


## 對玩家錢包執行對稱股東注資（MARS_POOL <-> PLAYER 期初與餘額等額調整，嚴守守恆與會計調節 0 誤差）。
func inject_shareholder_capital(to_idx: int, amount_raw: int) -> Dictionary:
	const MAX_I64: int = 9223372036854775807
	const MIN_I64: int = -9223372036854775807 - 1
	if amount_raw <= 0:
		return {"ok": false, "error": ERR_VALUE, "message": "注資金額必須大於 0"}
	if not _valid_index(to_idx) or to_idx == MARS_POOL_INDEX:
		return {"ok": false, "error": ERR_KEY, "message": "找不到玩家帳戶"}
	if _acct_type[to_idx] != AccountType.PLAYER:
		return {"ok": false, "error": ERR_INVALID_FLOW, "message": "僅限對玩家帳戶注資"}
	if _initial[to_idx] > MAX_I64 - amount_raw or _balance[to_idx] > MAX_I64 - amount_raw:
		return {"ok": false, "error": ERR_VALUE, "message": "玩家帳戶餘額超出 int64 上限"}
	if _initial[MARS_POOL_INDEX] < MIN_I64 + amount_raw or _balance[MARS_POOL_INDEX] < MIN_I64 + amount_raw:
		return {"ok": false, "error": ERR_VALUE, "message": "火星池對帳餘額超出 int64 下限"}

	_initial[to_idx] += amount_raw
	_balance[to_idx] += amount_raw
	_initial[MARS_POOL_INDEX] -= amount_raw
	_balance[MARS_POOL_INDEX] -= amount_raw
	if _balance[MARS_POOL_INDEX] < _min_balance[MARS_POOL_INDEX]:
		_min_balance[MARS_POOL_INDEX] = _balance[MARS_POOL_INDEX]

	return {
		"ok": true,
		"amount_raw": amount_raw,
		"new_balance_raw": _balance[to_idx],
		"new_initial_raw": _initial[to_idx],
		"mars_pool_balance_raw": _balance[MARS_POOL_INDEX],
	}


func export_save_state() -> Dictionary:
	var memo_dict: Array = []
	var memo_lookup: Dictionary = {}
	var memo_idx := PackedInt64Array()
	var n_em: int = _e_memo.size()
	memo_idx.resize(n_em)
	for i in range(n_em):
		var ms: String = _e_memo[i]
		if memo_lookup.has(ms):
			memo_idx[i] = int(memo_lookup[ms])
		else:
			var mid: int = memo_dict.size()
			memo_dict.append(ms)
			memo_lookup[ms] = mid
			memo_idx[i] = mid
	return {
		"money_scale": money_scale,
		"trader_allow_negative_buy": trader_allow_negative_buy,
		"checked_active_mask": _checked_active_mask,
		"acct_type": _acct_type.duplicate(),
		"acct_entity": _acct_entity.duplicate(),
		"balance": _balance.duplicate(),
		"initial": _initial.duplicate(),
		"min_balance": _min_balance.duplicate(),
		"cum_delta": _cum_delta.duplicate(),
		"archived_delta": _archived_delta.duplicate(),
		"sorted": _sorted.duplicate(),
		"e_round": _e_round.duplicate(),
		"e_cat": _e_cat.duplicate(),
		"e_from": _e_from.duplicate(),
		"e_to": _e_to.duplicate(),
		"e_amount": _e_amount.duplicate(),
		"e_nature": _e_nature.duplicate(),
		"e_memo_dict": memo_dict,
		"e_memo_idx": memo_idx,
		"archived_entry_count": _archived_entry_count,
		"wallet_net": _wallet_net,
		"mars_net": _mars_net,
		"round_deltas": _round_deltas.duplicate(true),
		"round_entry_counts": _round_entry_counts.duplicate(true),
		"round_wallet_net": _round_wallet_net.duplicate(true),
		"round_mars_net": _round_mars_net.duplicate(true),
		"archived_rounds": _archived_rounds.duplicate(true),
		"pruned_rounds": _pruned_rounds.duplicate(true),
	}


func restore_save_state(st: Dictionary) -> Dictionary:
	if int(st.get("money_scale", -1)) != money_scale:
		return {"ok": false, "error": "Ledger money_scale 不符"}
	var at: PackedInt64Array = st["acct_type"]
	var ae: PackedStringArray = st["acct_entity"]
	var bal: PackedInt64Array = st["balance"]
	var ini: PackedInt64Array = st["initial"]
	var minb: PackedInt64Array = st["min_balance"]
	var cd: PackedInt64Array = st["cum_delta"]
	var ad: PackedInt64Array = st["archived_delta"]
	var srt: PackedInt64Array = st["sorted"]
	var n_accts: int = at.size()
	if ae.size() != n_accts or bal.size() != n_accts or ini.size() != n_accts or minb.size() != n_accts or cd.size() != n_accts or ad.size() != n_accts or srt.size() != n_accts:
		return {"ok": false, "error": "Ledger 帳戶陣列長度不一致"}

	var er: PackedInt64Array = st["e_round"]
	var ec: PackedInt64Array = st["e_cat"]
	var ef: PackedInt64Array = st["e_from"]
	var et: PackedInt64Array = st["e_to"]
	var ea: PackedInt64Array = st["e_amount"]
	var en: PackedInt64Array = st["e_nature"]
	var n_ent: int = er.size()
	var em := PackedStringArray()
	if st.has("e_memo_dict") and st.has("e_memo_idx"):
		var md_v: Array = st["e_memo_dict"] as Array
		var mi_v: PackedInt64Array = st["e_memo_idx"] as PackedInt64Array
		if mi_v.size() != n_ent:
			return {"ok": false, "error": "Ledger e_memo_idx 長度不一致"}
		em.resize(n_ent)
		var md_sz: int = md_v.size()
		for i in range(n_ent):
			var mid: int = int(mi_v[i])
			if mid < 0 or mid >= md_sz:
				return {"ok": false, "error": "Ledger e_memo_idx 越界"}
			em[i] = String(md_v[mid])
	elif st.has("e_memo"):
		em = st["e_memo"]
	else:
		return {"ok": false, "error": "Ledger 缺少 e_memo 欄位"}
	if ec.size() != n_ent or ef.size() != n_ent or et.size() != n_ent or ea.size() != n_ent or en.size() != n_ent or em.size() != n_ent:
		return {"ok": false, "error": "Ledger 分錄陣列長度不一致"}

	trader_allow_negative_buy = bool(st["trader_allow_negative_buy"])
	_checked_active_mask = int(st["checked_active_mask"])
	_acct_type = at.duplicate()
	_acct_entity = ae.duplicate()
	_balance = bal.duplicate()
	_initial = ini.duplicate()
	_min_balance = minb.duplicate()
	_cum_delta = cd.duplicate()
	_archived_delta = ad.duplicate()
	_sorted = srt.duplicate()
	_acct_lookup.clear()
	for i in range(n_accts):
		_acct_lookup[_key_of(int(_acct_type[i]), _acct_entity[i])] = i

	_e_round = er.duplicate()
	_e_cat = ec.duplicate()
	_e_from = ef.duplicate()
	_e_to = et.duplicate()
	_e_amount = ea.duplicate()
	_e_nature = en.duplicate()
	_e_memo = em.duplicate()

	_archived_entry_count = int(st["archived_entry_count"])
	_wallet_net = int(st["wallet_net"])
	_mars_net = int(st["mars_net"])
	_round_deltas = (st["round_deltas"] as Dictionary).duplicate(true)
	_round_entry_counts = (st["round_entry_counts"] as Dictionary).duplicate(true)
	_round_wallet_net = (st["round_wallet_net"] as Dictionary).duplicate(true)
	_round_mars_net = (st["round_mars_net"] as Dictionary).duplicate(true)
	_archived_rounds = (st["archived_rounds"] as Dictionary).duplicate(true)
	_pruned_rounds = (st["pruned_rounds"] as Dictionary).duplicate(true)
	return {"ok": true}

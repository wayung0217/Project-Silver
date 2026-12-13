"""每日貨物結算、工坊分料生產、工地在建補料、工資與租金結算，以及雙重守恆檢查（金錢＋貨物）。

規格依據：
- docs/design/economy_v9.md §2（線性產能、城市／玩家倉庫分離、富人不就業）
- docs/design/economy_v9.md §3.2（結算開始快照、居民需求向上捨入、階層優先供應、
  工坊比例分料向下取整、先算瓶頸→產量向下取整→按取整產量扣料、工地自倉補料＋安全底倉、
  結算末入庫、含施工用料之貨物守恆）
- docs/design/economy_v9.md §4.2, §4.4, §4.5（居民付款、工資、租金、減產／停產成本、金錢守恆）
- docs/design/economy_v9.md §5.4（居民付款鎖定結算開始市價）
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from dataclasses import dataclass
from enum import Enum
from fractions import Fraction

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ConservationReport,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType


class ResidentClass(str, Enum):
    """居民階層。"""

    RICH = "rich"
    ELITE = "elite"
    MIDDLE = "middle"
    POOR = "poor"


# §3 規格已定：同一商品不足時，依富人 → 精英 → 中產 → 貧民順序供應
RESIDENT_SUPPLY_PRIORITY: tuple[ResidentClass, ...] = (
    ResidentClass.RICH,
    ResidentClass.ELITE,
    ResidentClass.MIDDLE,
    ResidentClass.POOR,
)

# §2 規格已定：富人不參與就業
EMPLOYABLE_CLASSES: frozenset[ResidentClass] = frozenset(
    {ResidentClass.POOR, ResidentClass.MIDDLE, ResidentClass.ELITE}
)


class InventoryConservationError(RuntimeError):
    """違反每日貨物守恆定律：期初 − 居民用量 − 工坊用料 − 施工領料 + 新產出 != 期末。"""


def compute_resident_class_demands(
    *,
    populations: dict[ResidentClass, int],
    per_capita_consumption: dict[ResidentClass, dict[str, Fraction]],
    qty_scale: int,
) -> dict[ResidentClass, dict[str, Quantity]]:
    """計算各階層居民對每種商品的應得需求量（§3：人口 × 每人消耗量，向上捨入至最小貨物單位）。

    本函式為單一事實來源：滿意度判定與每日消耗量計算必須共用此結果。
    """
    zero_qty = Quantity.zero(qty_scale)
    result: dict[ResidentClass, dict[str, Quantity]] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        pop = populations.get(cls, 0)
        if pop < 0:
            raise ValueError(f"Population for {cls.value} cannot be negative: {pop}")
        goods_cfg = per_capita_consumption.get(cls, {})
        cls_demands: dict[str, Quantity] = {}
        for good_id in sorted(goods_cfg.keys()):
            per_capita = goods_cfg[good_id]
            if per_capita < 0:
                raise ValueError(
                    f"per_capita_consumption for ({cls.value}, {good_id!r}) cannot be negative"
                )
            pn = per_capita.numerator
            if pop == 0 or pn == 0:
                cls_demands[good_id] = zero_qty
            else:
                pd = per_capita.denominator
                raw = (pop * pn * qty_scale + pd - 1) // pd
                cls_demands[good_id] = Quantity._from_trusted_raw(raw, qty_scale)
        result[cls] = cls_demands
    return result


def aggregate_resident_entitled_demands(
    class_demands: dict[ResidentClass, dict[str, Quantity]],
    *,
    qty_scale: int,
) -> dict[str, Quantity]:
    """將各階層已向上捨入的居民應得需求彙總為各商品總需求（供每日消耗量計算共用）。"""
    totals_raw: dict[str, int] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        goods_map = class_demands.get(cls, {})
        for good_id, qty in goods_map.items():
            if qty.scale != qty_scale:
                raise ValueError(f"Quantity scale mismatch: {qty.scale} != {qty_scale}")
            totals_raw[good_id] = totals_raw.get(good_id, 0) + qty.raw
    if totals_raw and qty_scale <= 0:
        raise ValueError(f"qty_scale must be positive, got {qty_scale}")
    return {
        gid: Quantity._from_trusted_raw(totals_raw[gid], qty_scale)
        for gid in sorted(totals_raw.keys())
    }


@dataclass(frozen=True, slots=True)
class WorkshopSettlementSpec:
    """結算開始時鎖定的單一工坊快照。"""

    workshop_id: str
    owner_account: AccountId
    warehouse_id: WarehouseId
    worker_class: ResidentClass
    locked_workers: int
    max_workers: int
    is_mothballed: bool
    output_good_id: str
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...] = ()
    recipe_id: str | None = None

    def __post_init__(self) -> None:
        if not self.workshop_id:
            raise ValueError("workshop_id must be non-empty")
        if self.owner_account.account_type not in (AccountType.CITY, AccountType.PLAYER):
            raise ValueError("Workshop owner must be CITY or PLAYER")
        if self.worker_class not in EMPLOYABLE_CLASSES:
            raise ValueError(
                f"Worker class {self.worker_class.value} is not employable (RICH do not work)"
            )
        if self.max_workers < 1:
            raise ValueError(f"max_workers must be >= 1, got {self.max_workers}")
        if self.locked_workers < 0 or self.locked_workers > self.max_workers:
            raise ValueError(
                f"locked_workers must be in [0, {self.max_workers}], got {self.locked_workers}"
            )
        if self.full_output_qty.raw <= 0:
            raise ValueError("full_output_qty must be > 0")
        if self.recipe_id is None:
            object.__setattr__(self, "recipe_id", self.output_good_id)


@dataclass(frozen=True, slots=True)
class HousingOccupancySpec:
    """結算開始時鎖定的單一住宅業主入住人口快照（供租金結算使用）。"""

    owner_account: AccountId
    residents_by_class: tuple[tuple[ResidentClass, int], ...]

    def __post_init__(self) -> None:
        if self.owner_account.account_type not in (AccountType.CITY, AccountType.PLAYER):
            raise ValueError("Housing owner must be CITY or PLAYER")
        for cls, count in self.residents_by_class:
            if count < 0:
                raise ValueError(f"Resident count for {cls.value} cannot be negative")


@dataclass(frozen=True, slots=True)
class ResidentConsumptionRecord:
    """單一階層對單一商品的結算供應與滿意度滿足判定紀錄。"""

    resident_class: ResidentClass
    good_id: str
    demanded: Quantity
    supplied: Quantity
    satisfied: bool
    payment: Money
    accounting_cogs_raw: int = 0


@dataclass(frozen=True, slots=True)
class WorkshopProductionRecord:
    """單一工坊的結算生產與成本紀錄。"""

    workshop_id: str
    output_good_id: str
    output_quantity: Quantity
    inputs_consumed: tuple[tuple[str, Quantity], ...]
    material_cost: Money
    wages_paid: Money
    locked_workers: int = 0
    recipe_id: str = ""
    owner_account: AccountId | None = None
    max_workers: int = 0
    is_mothballed: bool = False

    def __post_init__(self) -> None:
        if not self.recipe_id:
            object.__setattr__(self, "recipe_id", self.output_good_id)


@dataclass(frozen=True, slots=True)
class InventoryConservationRecord:
    """單一倉庫單一貨物的貨物守恆驗算紀錄。"""

    warehouse_id: WarehouseId
    good_id: str
    start_stock: Quantity
    resident_used: Quantity
    workshop_inputs: Quantity
    construction_used: Quantity
    new_output: Quantity
    end_stock: Quantity


@dataclass(frozen=True, slots=True)
class WorkshopGroupSettlementSummary:
    """單日單一（業主, 配方, 產出物）工坊群組彙總小計（供會計與 D1 擴建引擎 O(|群組|) 直通讀取）。"""

    owner_account: AccountId
    recipe_id: str
    output_good_id: str
    workshop_days: int
    producing_days: int
    output_qty_raw: int
    material_cost_raw: int
    wages_paid_raw: int
    locked_worker_days: int
    max_worker_days: int
    inputs_consumed_raw: tuple[tuple[str, int], ...]


@dataclass(frozen=True, slots=True)
class SettlementReport:
    """每日貨物與金錢結算完整回報。"""

    round_index: int
    resident_records: tuple[ResidentConsumptionRecord, ...]
    workshop_records: tuple[WorkshopProductionRecord, ...]
    rent_payments: tuple[tuple[AccountId, Money], ...]
    money_conservation: ConservationReport
    inventory_conservation: tuple[InventoryConservationRecord, ...]
    total_resident_payment_raw: int = 0
    total_resident_accounting_cogs_raw: int = 0
    workshop_group_summaries: tuple[WorkshopGroupSettlementSummary, ...] = ()


def run_daily_settlement(
    *,
    round_index: int,
    city_account: AccountId,
    city_warehouse: Warehouse,
    warehouses: dict[WarehouseId, Warehouse],
    ledger: Ledger,
    locked_market_prices: dict[str, Fraction],
    locked_populations: dict[ResidentClass, int],
    per_capita_consumption: dict[ResidentClass, dict[str, Fraction]],
    workshops: tuple[WorkshopSettlementSpec, ...],
    housing_occupancies: tuple[HousingOccupancySpec, ...],
    wages_by_class: dict[ResidentClass, Fraction],
    rents_by_class: dict[ResidentClass, Fraction],
    construction_pull_callback: (
        Callable[
            [dict[WarehouseId, Warehouse]],
            Mapping[WarehouseId, Mapping[str, Quantity]],
        ]
        | None
    ) = None,
    precomputed_class_demands: dict[ResidentClass, dict[str, Quantity]] | None = None,
) -> SettlementReport:
    """執行嚴格依照 economy_v9.md §3.2 與 §4 順序的單輪每日結算，並自動驗算金錢與貨物雙重守恆。

    結算順序：
    0. 結算開始快照（鎖定各倉庫期初庫存、在職名單、人口與市價）
    1. 居民用貨（富 → 精 → 中 → 貧）與居民付款（火星池 → 城市，向上捨入）
    2. 工坊分料與生產（城市工坊用剩餘城市庫存，玩家工坊用玩家庫存；
       短缺按比例向下取整分料；先算瓶頸 → 產量向下取整 → 按取整產量扣料；新產出暫存不入庫）
    3. 既有在建工地當日自倉補料（僅領取超過安全底倉之剩餘現貨；新產出尚未入庫故不可用）
    4. 工資（按鎖定在職名單，缺料停產照付）與租金（按鎖定入住人數）
    5. 結算末入庫（新產出以原料成本＋全額工資入業主倉庫；停產產出為 0 則工資作沉沒費用）
    6. 自動驗算金錢守恆與全倉庫全貨物之貨物守恆（含施工領料 construction_used）
    """
    if city_account.account_type is not AccountType.CITY:
        raise ValueError("city_account must be AccountType.CITY")
    if city_warehouse.warehouse_id.owner_type is not WarehouseOwnerType.CITY:
        raise ValueError("city_warehouse must be WarehouseOwnerType.CITY")
    if city_warehouse.warehouse_id not in warehouses:
        raise ValueError("city_warehouse must be present in warehouses mapping")

    qty_scale = city_warehouse.qty_scale
    money_scale = ledger.money_scale
    zero_qty = Quantity.zero(qty_scale)
    zero_money = Money.zero(money_scale)
    zero_frac = Fraction(0)
    one_frac = Fraction(1, 1)

    # === 0. 結算開始快照 ===
    sorted_wh_ids = tuple(sorted(warehouses.keys()))
    start_stocks: dict[WarehouseId, dict[str, Quantity]] = {}
    resident_used_raw: dict[WarehouseId, dict[str, int]] = {}
    workshop_inputs_raw: dict[WarehouseId, dict[str, int]] = {}
    construction_used_raw: dict[WarehouseId, dict[str, int]] = {}
    new_outputs_raw: dict[WarehouseId, dict[str, int]] = {}

    for wid in sorted_wh_ids:
        wh = warehouses[wid]
        start_stocks[wid] = {
            gid: wh.quantity_of(gid) for gid in wh.list_goods()
        }
        resident_used_raw[wid] = {}
        workshop_inputs_raw[wid] = {}
        construction_used_raw[wid] = {}
        new_outputs_raw[wid] = {}

    # === 1. 居民用貨與付款（富 → 精 → 中 → 貧） ===
    class_demands = (
        precomputed_class_demands
        if precomputed_class_demands is not None
        else compute_resident_class_demands(
            populations=locked_populations,
            per_capita_consumption=per_capita_consumption,
            qty_scale=qty_scale,
        )
    )
    resident_records: list[ResidentConsumptionRecord] = []
    city_wid = city_warehouse.warehouse_id
    city_res_used_raw = resident_used_raw[city_wid]
    total_resident_payment_raw = 0
    total_resident_accounting_cogs_raw = 0

    for cls in RESIDENT_SUPPLY_PRIORITY:
        demands_for_cls = class_demands.get(cls, {})
        for good_id in sorted(demands_for_cls.keys()):
            demanded = demands_for_cls[good_id]
            if demanded.raw == 0:
                continue
            available = city_warehouse.quantity_of(good_id)
            supplied = demanded if available.raw >= demanded.raw else available
            satisfied = supplied.raw == demanded.raw

            payment = zero_money
            if supplied.raw > 0:
                if good_id not in locked_market_prices:
                    raise KeyError(
                        f"Missing locked market price for good {good_id!r}"
                    )
                _, res_acct_cogs_raw = city_warehouse.withdraw_with_accounting(
                    good_id, supplied
                )
                city_res_used_raw[good_id] = (
                    city_res_used_raw.get(good_id, 0) + supplied.raw
                )

                # §4.3 & §5.4：城市收款向上捨入，採用結算開始鎖定市價
                payment = Money.from_fraction(
                    supplied.to_fraction() * locked_market_prices[good_id],
                    money_scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                )
                if payment.raw > 0:
                    ledger.transfer(
                        round_index,
                        TransferSpec(
                            category=MoneyFlowCategory.RESIDENT_PAYMENT,
                            from_account=MARS_POOL_ACCOUNT,
                            to_account=city_account,
                            amount=payment,
                            nature=ExpenseNature.PASSIVE,
                            memo=f"resident:{cls.value}:{good_id}",
                        ),
                    )
                total_resident_payment_raw += payment.raw
                total_resident_accounting_cogs_raw += res_acct_cogs_raw
            else:
                res_acct_cogs_raw = 0

            resident_records.append(
                ResidentConsumptionRecord(
                    resident_class=cls,
                    good_id=good_id,
                    demanded=demanded,
                    supplied=supplied,
                    satisfied=satisfied,
                    payment=payment,
                    accounting_cogs_raw=res_acct_cogs_raw,
                )
            )

    # === 2. 工坊用料與生產（新產出暫存於 buffer，結算末才入庫） ===
    is_ws_sorted = True
    prev_ws_id = ""
    for ws in workshops:
        if ws.workshop_id < prev_ws_id:
            is_ws_sorted = False
            break
        prev_ws_id = ws.workshop_id
    sorted_workshops = (
        workshops
        if is_ws_sorted
        else tuple(sorted(workshops, key=lambda w: w.workshop_id))
    )

    active_by_wh: dict[WarehouseId, list[WorkshopSettlementSpec]] = {}
    for ws in sorted_workshops:
        if ws.warehouse_id not in warehouses:
            raise KeyError(f"Unknown warehouse_id {ws.warehouse_id} for {ws.workshop_id}")
        if not ws.is_mothballed and ws.locked_workers > 0:
            active_by_wh.setdefault(ws.warehouse_id, []).append(ws)

    # 暫存工坊本輪結果：workshop_id -> (ws, actual_output, consumed_list, material_cost, acct_mat_cost_raw)
    production_buffer: dict[
        str,
        tuple[
            WorkshopSettlementSpec,
            Quantity,
            tuple[tuple[str, Quantity], ...],
            Money,
            int,
        ],
    ] = {}

    for wid in sorted(active_by_wh.keys()):
        wh = warehouses[wid]
        ws_list = active_by_wh[wid]
        wh_in_raw = workshop_inputs_raw[wid]

        # 2a. 按 (locked_workers, max_workers, full_output_raw, normalized_inputs) 群組共算產能與原料需求
        ws_sigs: list[tuple[int, int, int, tuple[tuple[str, int], ...]]] = []
        unique_sigs: list[tuple[int, int, int, tuple[tuple[str, int], ...]]] = []
        group_counts: dict[tuple[int, int, int, tuple[tuple[str, int], ...]], int] = {}

        for ws in ws_list:
            demands = ws.full_input_demands
            n_dem = len(demands)
            if n_dem == 0:
                in_key: tuple[tuple[str, int], ...] = ()
            elif n_dem == 1:
                g0, q0 = demands[0]
                in_key = ((g0, q0.raw),) if q0.raw > 0 else ()
            else:
                in_key = tuple(
                    (g, q.raw)
                    for g, q in sorted(demands, key=lambda x: x[0])
                    if q.raw > 0
                )
            sig = (ws.locked_workers, ws.max_workers, ws.full_output_qty.raw, in_key)
            ws_sigs.append(sig)
            prev_cnt = group_counts.get(sig, 0)
            if prev_cnt == 0:
                unique_sigs.append(sig)
            group_counts[sig] = prev_cnt + 1

        sig_max_out: dict[
            tuple[int, int, int, tuple[tuple[str, int], ...]], Fraction
        ] = {}
        sig_demands: dict[
            tuple[int, int, int, tuple[tuple[str, int], ...]], dict[str, Fraction]
        ] = {}
        total_demand_by_good: dict[str, Fraction] = {}

        for sig in unique_sigs:
            locked_w, max_w, full_out_raw, in_key = sig
            cnt = group_counts[sig]
            util = Fraction(locked_w, max_w)
            sig_max_out[sig] = Fraction(full_out_raw, qty_scale) * util
            demands_map: dict[str, Fraction] = {}
            for gid, full_in_raw in in_key:
                d_frac = Fraction(full_in_raw, qty_scale) * util
                demands_map[gid] = d_frac
                total_demand_by_good[gid] = (
                    total_demand_by_good.get(gid, zero_frac) + d_frac * cnt
                )
            sig_demands[sig] = demands_map

        # 2b. 同一倉庫內對每種短缺原料按需求比例分配（向下取整到最小單位；餘料留庫不重分）
        sig_alloc_frac: dict[
            tuple[int, int, int, tuple[tuple[str, int], ...]], dict[str, Fraction]
        ] = {sig: {} for sig in unique_sigs}
        sig_alloc_cap_raw: dict[
            tuple[int, int, int, tuple[tuple[str, int], ...]], dict[str, int]
        ] = {sig: {} for sig in unique_sigs}

        for gid in sorted(total_demand_by_good.keys()):
            total_d = total_demand_by_good[gid]
            avail_qty = wh.quantity_of(gid)
            avail_raw = avail_qty.raw
            avail_frac = avail_qty.to_fraction()

            if avail_frac >= total_d:
                for sig in unique_sigs:
                    d_i = sig_demands[sig].get(gid)
                    if d_i is not None:
                        sig_alloc_frac[sig][gid] = d_i
                        sig_alloc_cap_raw[sig][gid] = avail_raw
            else:
                for sig in unique_sigs:
                    d_i = sig_demands[sig].get(gid)
                    if d_i is not None:
                        share_frac = avail_frac * (d_i / total_d)
                        share_qty = Quantity.from_fraction_floor(share_frac, qty_scale)
                        sig_alloc_frac[sig][gid] = share_qty.to_fraction()
                        sig_alloc_cap_raw[sig][gid] = share_qty.raw

        # 2c-1. 每組簽章共算瓶頸產能比例、取整產出與目標原料扣領量
        sig_plan: dict[
            tuple[int, int, int, tuple[tuple[str, int], ...]],
            tuple[
                Quantity,
                tuple[tuple[str, int], ...],
                tuple[tuple[str, Quantity], ...],
            ],
        ] = {}
        for sig in unique_sigs:
            _, _, full_out_raw, in_key = sig
            demands_map = sig_demands[sig]
            alloc_map = sig_alloc_frac[sig]
            ratio = one_frac
            for gid, d_i in demands_map.items():
                if d_i > 0:
                    cand = alloc_map[gid] / d_i
                    if cand < ratio:
                        ratio = cand

            actual_output = Quantity.from_fraction_floor(
                sig_max_out[sig] * ratio, qty_scale
            )
            if actual_output.raw > 0 and in_key:
                cap_map = sig_alloc_cap_raw[sig]
                want_list: list[tuple[str, int]] = []
                default_qty_list: list[tuple[str, Quantity]] = []
                act_raw = actual_output.raw
                for gid, full_in_raw in in_key:
                    needed_raw = (full_in_raw * act_raw + full_out_raw - 1) // full_out_raw
                    cap_raw = cap_map[gid]
                    want_raw = needed_raw if needed_raw <= cap_raw else cap_raw
                    if want_raw > 0:
                        want_list.append((gid, want_raw))
                        default_qty_list.append(
                            (gid, Quantity._from_trusted_raw(want_raw, qty_scale))  # noqa: SLF001
                        )
                sig_plan[sig] = (
                    actual_output,
                    tuple(want_list),
                    tuple(default_qty_list),
                )
            else:
                sig_plan[sig] = (actual_output, (), ())

        # 2c-2. 嚴防 1 分錢漂移：緊湊純整數迴圈嚴格依 workshop_id 順序逐座扣帳後一次寫回倉庫
        live_slots: dict[str, list[int]] = {}
        for ws, sig in zip(ws_list, ws_sigs):
            actual_output, want_inputs, default_consumed = sig_plan[sig]
            if actual_output.raw == 0 or not want_inputs:
                production_buffer[ws.workshop_id] = (
                    ws,
                    actual_output,
                    (),
                    zero_money,
                    0,
                )
                continue

            mat_cost_raw = 0
            acct_mat_cost_raw = 0
            all_unclipped = True
            consumed_raw_list: list[tuple[str, int]] = []

            for gid, want_raw in want_inputs:
                st = live_slots.get(gid)
                if st is None:
                    sq0, sc0, sa0 = wh.export_slot_raw_state(gid)
                    st = [sq0, sc0, sa0, 0]
                    live_slots[gid] = st
                cur_qty = st[0]
                if cur_qty <= 0:
                    all_unclipped = False
                    continue
                if want_raw <= cur_qty:
                    actual_in_raw = want_raw
                else:
                    actual_in_raw = cur_qty
                    all_unclipped = False
                st[3] = 1
                if cur_qty == actual_in_raw:
                    w_cost_raw = st[1]
                    w_acct_raw = st[2]
                    st[0] = 0
                    st[1] = 0
                    st[2] = 0
                else:
                    w_cost_raw = (st[1] * actual_in_raw) // cur_qty
                    w_acct_raw = (st[2] * actual_in_raw) // cur_qty
                    st[0] = cur_qty - actual_in_raw
                    st[1] -= w_cost_raw
                    st[2] -= w_acct_raw
                mat_cost_raw += w_cost_raw
                acct_mat_cost_raw += w_acct_raw
                wh_in_raw[gid] = wh_in_raw.get(gid, 0) + actual_in_raw
                consumed_raw_list.append((gid, actual_in_raw))

            consumed_tuple = (
                default_consumed
                if all_unclipped
                else tuple(
                    (g, Quantity._from_trusted_raw(r, qty_scale))  # noqa: SLF001
                    for g, r in consumed_raw_list
                )
            )
            mat_cost_m = (
                zero_money
                if mat_cost_raw == 0
                else Money._from_trusted_raw(mat_cost_raw, money_scale)  # noqa: SLF001
            )
            production_buffer[ws.workshop_id] = (
                ws,
                actual_output,
                consumed_tuple,
                mat_cost_m,
                acct_mat_cost_raw,
            )

        for gid, st in live_slots.items():
            if st[3]:
                wh.commit_slot_raw_state(
                    gid,
                    qty_raw=st[0],
                    total_cost_raw=st[1],
                    accounting_cost_raw=st[2],
                )

    # === 3. 既有在建工地當日自倉補料（僅領取超過安全底倉之多餘現貨；新產出尚未入庫故不供本輪領取） ===
    if construction_pull_callback is not None:
        pulled_by_wh = construction_pull_callback(warehouses)
        for wid, goods_pulled in pulled_by_wh.items():
            if wid not in warehouses:
                raise KeyError(
                    f"construction_pull_callback returned unknown warehouse {wid}"
                )
            c_raw_map = construction_used_raw[wid]
            for gid, qty in goods_pulled.items():
                if qty.scale != qty_scale:
                    raise ValueError(
                        f"Construction pull qty scale {qty.scale} != {qty_scale}"
                    )
                if qty.raw < 0:
                    raise ValueError(
                        f"Construction pull qty cannot be negative for ({wid}, {gid!r})"
                    )
                if qty.raw > 0:
                    c_raw_map[gid] = c_raw_map.get(gid, 0) + qty.raw

    # === 4. 工資與租金結算 ===
    wage_cache: dict[tuple[ResidentClass, int], Money] = {}
    wages_paid_by_ws: dict[str, Money] = {}
    for ws in sorted_workshops:
        if ws.is_mothballed or ws.locked_workers == 0:
            wages_paid_by_ws[ws.workshop_id] = zero_money
            continue
        w_key = (ws.worker_class, ws.locked_workers)
        wage_money = wage_cache.get(w_key)
        if wage_money is None:
            if ws.worker_class not in wages_by_class:
                raise KeyError(f"Missing wage rate for class {ws.worker_class.value}")
            wage_frac = Fraction(ws.locked_workers, 1) * wages_by_class[ws.worker_class]
            # 城市／玩家採同套規則：付款向下捨入至最小貨幣單位
            wage_money = Money.from_fraction(
                wage_frac, money_scale, rounding=MoneyRounding.CITY_PAYS
            )
            wage_cache[w_key] = wage_money
        wages_paid_by_ws[ws.workshop_id] = wage_money
        if wage_money.raw > 0:
            ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.WAGE,
                    from_account=ws.owner_account,
                    to_account=MARS_POOL_ACCOUNT,
                    amount=wage_money,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"wage:{ws.workshop_id}",
                ),
            )

    rent_payments: list[tuple[AccountId, Money]] = []
    for occ in sorted(housing_occupancies, key=lambda h: h.owner_account):
        total_rent_frac = zero_frac
        for cls, count in occ.residents_by_class:
            if count == 0:
                continue
            if cls not in rents_by_class:
                raise KeyError(f"Missing rent rate for class {cls.value}")
            total_rent_frac += Fraction(count, 1) * rents_by_class[cls]
        rent_money = Money.from_fraction(
            total_rent_frac, money_scale, rounding=MoneyRounding.CITY_RECEIVES
        )
        if rent_money.raw > 0:
            ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.RENT,
                    from_account=MARS_POOL_ACCOUNT,
                    to_account=occ.owner_account,
                    amount=rent_money,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"rent:{occ.owner_account.entity_id}",
                ),
            )
        rent_payments.append((occ.owner_account, rent_money))

    # === 5. 結算末新產出合併入庫 ＋ 同步彙總工坊群組小計 ===
    workshop_records: list[WorkshopProductionRecord] = []
    # (wid, output_good_id) -> [total_out_raw, total_trad_cost_raw, total_acct_mat_raw]
    batched_deposits: dict[tuple[WarehouseId, str], list[int]] = {}
    # (owner_account, recipe_id, output_good_id) -> [ws_days, prod_days, out_raw, mat_raw, wage_raw, locked_days, max_days, inputs_raw_dict]
    group_accum: dict[
        tuple[AccountId, str, str],
        tuple[int, int, int, int, int, int, int, dict[str, int]],
    ] = {}

    for ws in sorted_workshops:
        wages_paid = wages_paid_by_ws[ws.workshop_id]
        w_paid_raw = wages_paid.raw
        resolved_recipe_id = ws.recipe_id or ws.output_good_id
        buf_entry = production_buffer.get(ws.workshop_id)
        if buf_entry is not None:
            (
                _,
                actual_output,
                consumed_tuple,
                mat_cost,
                acct_mat_cost_raw,
            ) = buf_entry
            act_raw = actual_output.raw
            m_cost_raw = mat_cost.raw
            locked_w = 0 if ws.is_mothballed else ws.locked_workers
            if act_raw > 0:
                dep_key = (ws.warehouse_id, ws.output_good_id)
                dep_acc = batched_deposits.get(dep_key)
                trad_raw = m_cost_raw + w_paid_raw
                if dep_acc is None:
                    batched_deposits[dep_key] = [act_raw, trad_raw, acct_mat_cost_raw]
                else:
                    dep_acc[0] += act_raw
                    dep_acc[1] += trad_raw
                    dep_acc[2] += acct_mat_cost_raw
                out_map = new_outputs_raw[ws.warehouse_id]
                out_map[ws.output_good_id] = out_map.get(ws.output_good_id, 0) + act_raw
        else:
            actual_output = zero_qty
            consumed_tuple = ()
            mat_cost = zero_money
            act_raw = 0
            m_cost_raw = 0
            locked_w = 0 if ws.is_mothballed else ws.locked_workers

        workshop_records.append(
            WorkshopProductionRecord(
                workshop_id=ws.workshop_id,
                output_good_id=ws.output_good_id,
                output_quantity=actual_output,
                inputs_consumed=consumed_tuple,
                material_cost=mat_cost,
                wages_paid=wages_paid,
                locked_workers=locked_w,
                recipe_id=resolved_recipe_id,
                owner_account=ws.owner_account,
                max_workers=ws.max_workers,
                is_mothballed=ws.is_mothballed,
            )
        )

        g_key = (ws.owner_account, resolved_recipe_id, ws.output_good_id)
        prev_grp = group_accum.get(g_key)
        prod_inc = 1 if act_raw > 0 else 0
        if prev_grp is None:
            inp_raw_map: dict[str, int] = {}
            for inp_gid, inp_qty in consumed_tuple:
                if inp_qty.raw > 0:
                    inp_raw_map[inp_gid] = inp_raw_map.get(inp_gid, 0) + inp_qty.raw
            group_accum[g_key] = (
                1,
                prod_inc,
                act_raw,
                m_cost_raw,
                w_paid_raw,
                locked_w,
                ws.max_workers,
                inp_raw_map,
            )
        else:
            ws_d, p_d, o_r, mc_r, wp_r, lw_d, mw_d, inp_raw_map = prev_grp
            for inp_gid, inp_qty in consumed_tuple:
                if inp_qty.raw > 0:
                    inp_raw_map[inp_gid] = inp_raw_map.get(inp_gid, 0) + inp_qty.raw
            group_accum[g_key] = (
                ws_d + 1,
                p_d + prod_inc,
                o_r + act_raw,
                mc_r + m_cost_raw,
                wp_r + w_paid_raw,
                lw_d + locked_w,
                mw_d + ws.max_workers,
                inp_raw_map,
            )

    for (wid, out_gid), (tot_out_raw, tot_trad_raw, tot_acct_raw) in sorted(
        batched_deposits.items(), key=lambda kv: kv[0]
    ):
        warehouses[wid].deposit_with_total_cost(
            out_gid,
            Quantity._from_trusted_raw(tot_out_raw, qty_scale),  # noqa: SLF001
            Money._from_trusted_raw(tot_trad_raw, money_scale),  # noqa: SLF001
            accounting_cost_raw=tot_acct_raw,
        )

    group_summaries = tuple(
        WorkshopGroupSettlementSummary(
            owner_account=g_key[0],
            recipe_id=g_key[1],
            output_good_id=g_key[2],
            workshop_days=ws_d,
            producing_days=p_d,
            output_qty_raw=o_r,
            material_cost_raw=mc_r,
            wages_paid_raw=wp_r,
            locked_worker_days=lw_d,
            max_worker_days=mw_d,
            inputs_consumed_raw=tuple(sorted(inp_map.items())),
        )
        for g_key, (ws_d, p_d, o_r, mc_r, wp_r, lw_d, mw_d, inp_map) in sorted(
            group_accum.items(), key=lambda kv: kv[0]
        )
    )

    # === 6. 雙重守恆自動驗算（金錢守恆 + 全倉庫貨物守恆） ===
    money_report = ledger.verify_conservation(round_index=round_index)
    ledger.assert_conservation()

    inv_records: list[InventoryConservationRecord] = []
    for wid in sorted_wh_ids:
        wh = warehouses[wid]
        r_raw_map = resident_used_raw[wid]
        w_raw_map = workshop_inputs_raw[wid]
        c_raw_map = construction_used_raw[wid]
        n_raw_map = new_outputs_raw[wid]
        all_goods: set[str] = set(wh.list_goods())
        all_goods.update(start_stocks[wid].keys())
        all_goods.update(r_raw_map.keys())
        all_goods.update(w_raw_map.keys())
        all_goods.update(c_raw_map.keys())
        all_goods.update(n_raw_map.keys())

        for gid in sorted(all_goods):
            s_start = start_stocks[wid].get(gid, zero_qty)
            r_val = r_raw_map.get(gid, 0)
            w_val = w_raw_map.get(gid, 0)
            c_val = c_raw_map.get(gid, 0)
            n_val = n_raw_map.get(gid, 0)
            r_used = zero_qty if r_val == 0 else Quantity._from_trusted_raw(r_val, qty_scale)  # noqa: SLF001
            w_in = zero_qty if w_val == 0 else Quantity._from_trusted_raw(w_val, qty_scale)  # noqa: SLF001
            c_used = zero_qty if c_val == 0 else Quantity._from_trusted_raw(c_val, qty_scale)  # noqa: SLF001
            n_out = zero_qty if n_val == 0 else Quantity._from_trusted_raw(n_val, qty_scale)  # noqa: SLF001
            s_end = wh.quantity_of(gid)

            if s_start.raw - r_val - w_val - c_val + n_val != s_end.raw:
                raise InventoryConservationError(
                    f"Inventory conservation violated for ({wid}, {gid!r}): "
                    f"start({s_start.raw}) - resident({r_used.raw}) - "
                    f"workshop_in({w_in.raw}) - construction({c_used.raw}) + "
                    f"new_out({n_out.raw}) = {s_start.raw - r_val - w_val - c_val + n_val} != end({s_end.raw})"
                )
            inv_records.append(
                InventoryConservationRecord(
                    warehouse_id=wid,
                    good_id=gid,
                    start_stock=s_start,
                    resident_used=r_used,
                    workshop_inputs=w_in,
                    construction_used=c_used,
                    new_output=n_out,
                    end_stock=s_end,
                )
            )

    return SettlementReport(
        round_index=round_index,
        resident_records=tuple(resident_records),
        workshop_records=tuple(workshop_records),
        rent_payments=tuple(rent_payments),
        money_conservation=money_report,
        inventory_conservation=tuple(inv_records),
        total_resident_payment_raw=total_resident_payment_raw,
        total_resident_accounting_cogs_raw=total_resident_accounting_cogs_raw,
        workshop_group_summaries=group_summaries,
    )

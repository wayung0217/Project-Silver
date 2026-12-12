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
            exact = Fraction(pop, 1) * per_capita
            cls_demands[good_id] = Quantity.from_fraction_ceil(exact, qty_scale)
        result[cls] = cls_demands
    return result


def aggregate_resident_entitled_demands(
    class_demands: dict[ResidentClass, dict[str, Quantity]],
    *,
    qty_scale: int,
) -> dict[str, Quantity]:
    """將各階層已向上捨入的居民應得需求彙總為各商品總需求（供每日消耗量計算共用）。"""
    totals: dict[str, Quantity] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        goods_map = class_demands.get(cls, {})
        for good_id in sorted(goods_map.keys()):
            prev = totals.get(good_id, Quantity.zero(qty_scale))
            totals[good_id] = prev + goods_map[good_id]
    return {gid: totals[gid] for gid in sorted(totals.keys())}


@dataclass(frozen=True)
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


@dataclass(frozen=True)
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


@dataclass(frozen=True)
class ResidentConsumptionRecord:
    """單一階層對單一商品的結算供應與滿意度滿足判定紀錄。"""

    resident_class: ResidentClass
    good_id: str
    demanded: Quantity
    supplied: Quantity
    satisfied: bool
    payment: Money
    accounting_cogs_raw: int = 0


@dataclass(frozen=True)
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


@dataclass(frozen=True)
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


@dataclass(frozen=True)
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

    # === 0. 結算開始快照 ===
    sorted_wh_ids = tuple(sorted(warehouses.keys()))
    start_stocks: dict[WarehouseId, dict[str, Quantity]] = {}
    resident_used: dict[WarehouseId, dict[str, Quantity]] = {}
    workshop_inputs: dict[WarehouseId, dict[str, Quantity]] = {}
    construction_used: dict[WarehouseId, dict[str, Quantity]] = {}
    new_outputs: dict[WarehouseId, dict[str, Quantity]] = {}

    for wid in sorted_wh_ids:
        wh = warehouses[wid]
        start_stocks[wid] = {
            gid: wh.quantity_of(gid) for gid in wh.list_goods()
        }
        resident_used[wid] = {}
        workshop_inputs[wid] = {}
        construction_used[wid] = {}
        new_outputs[wid] = {}

    # === 1. 居民用貨與付款（富 → 精 → 中 → 貧） ===
    class_demands = compute_resident_class_demands(
        populations=locked_populations,
        per_capita_consumption=per_capita_consumption,
        qty_scale=qty_scale,
    )
    resident_records: list[ResidentConsumptionRecord] = []
    city_wid = city_warehouse.warehouse_id
    total_resident_payment_raw = 0
    total_resident_accounting_cogs_raw = 0

    for cls in RESIDENT_SUPPLY_PRIORITY:
        demands_for_cls = class_demands.get(cls, {})
        for good_id in sorted(demands_for_cls.keys()):
            demanded = demands_for_cls[good_id]
            if demanded.raw == 0:
                continue
            available = city_warehouse.quantity_of(good_id)
            supplied = demanded if available >= demanded else available
            satisfied = supplied == demanded

            payment = zero_money
            if supplied.raw > 0:
                if good_id not in locked_market_prices:
                    raise KeyError(
                        f"Missing locked market price for good {good_id!r}"
                    )
                _, res_acct_cogs_raw = city_warehouse.withdraw_with_accounting(
                    good_id, supplied
                )
                prev_used = resident_used[city_wid].get(good_id, zero_qty)
                resident_used[city_wid][good_id] = prev_used + supplied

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
    sorted_workshops = tuple(sorted(workshops, key=lambda w: w.workshop_id))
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

        # 2a. 計算該倉庫每間運作工坊的在職比例、最大產出與各原料需求
        ws_max_output: dict[str, Fraction] = {}
        ws_input_demands: dict[str, dict[str, Fraction]] = {}
        total_demand_by_good: dict[str, Fraction] = {}

        for ws in ws_list:
            util = Fraction(ws.locked_workers, ws.max_workers)
            ws_max_output[ws.workshop_id] = ws.full_output_qty.to_fraction() * util
            demands_map: dict[str, Fraction] = {}
            for good_id, full_qty in sorted(ws.full_input_demands, key=lambda x: x[0]):
                if full_qty.raw == 0:
                    continue
                d_frac = full_qty.to_fraction() * util
                demands_map[good_id] = d_frac
                total_demand_by_good[good_id] = (
                    total_demand_by_good.get(good_id, Fraction(0)) + d_frac
                )
            ws_input_demands[ws.workshop_id] = demands_map

        # 2b. 同一倉庫內對每種短缺原料按需求比例分配（向下取整到最小單位；餘料留庫不重分）
        # allocated_frac[ws_id][good_id] 用於計算瓶頸產能比例
        # allocated_cap[ws_id][good_id] 為該工坊實際最多可扣領之 Quantity 上限
        allocated_frac: dict[str, dict[str, Fraction]] = {
            ws.workshop_id: {} for ws in ws_list
        }
        allocated_cap: dict[str, dict[str, Quantity]] = {
            ws.workshop_id: {} for ws in ws_list
        }

        for good_id in sorted(total_demand_by_good.keys()):
            total_d = total_demand_by_good[good_id]
            avail_qty = wh.quantity_of(good_id)
            avail_frac = avail_qty.to_fraction()

            if avail_frac >= total_d:
                # 原料充裕：各工坊獲得其足額需求，不因分配產生人為短缺
                for ws in ws_list:
                    d_i = ws_input_demands[ws.workshop_id].get(good_id)
                    if d_i is not None:
                        allocated_frac[ws.workshop_id][good_id] = d_i
                        allocated_cap[ws.workshop_id][good_id] = avail_qty
            else:
                # 原料短缺：按需求比例分配並向下取整至最小貨物單位，餘料留庫不重分
                for ws in ws_list:
                    d_i = ws_input_demands[ws.workshop_id].get(good_id)
                    if d_i is not None:
                        share_frac = avail_frac * (d_i / total_d)
                        share_qty = Quantity.from_fraction_floor(share_frac, qty_scale)
                        allocated_frac[ws.workshop_id][good_id] = share_qty.to_fraction()
                        allocated_cap[ws.workshop_id][good_id] = share_qty

        # 2c. 嚴格生產次序：先按最短缺原料算產能比例 -> 產量向下取整 -> 按取整後產量算實際用料並扣除
        for ws in ws_list:
            demands_map = ws_input_demands[ws.workshop_id]
            ratio = Fraction(1, 1)
            for good_id in sorted(demands_map.keys()):
                d_i = demands_map[good_id]
                if d_i > 0:
                    alloc_i = allocated_frac[ws.workshop_id][good_id]
                    cand = alloc_i / d_i
                    if cand < ratio:
                        ratio = cand

            actual_output = Quantity.from_fraction_floor(
                ws_max_output[ws.workshop_id] * ratio, qty_scale
            )

            consumed_pairs: list[tuple[str, Quantity]] = []
            mat_cost = zero_money
            acct_mat_cost_raw = 0

            if actual_output.raw > 0:
                output_scale_ratio = (
                    actual_output.to_fraction() / ws.full_output_qty.to_fraction()
                )
                for good_id, full_in_qty in sorted(
                    ws.full_input_demands, key=lambda x: x[0]
                ):
                    if full_in_qty.raw == 0:
                        continue
                    exact_in = full_in_qty.to_fraction() * output_scale_ratio
                    needed_qty = Quantity.from_fraction_ceil(exact_in, qty_scale)
                    cap_qty = allocated_cap[ws.workshop_id][good_id]
                    avail_now = wh.quantity_of(good_id)
                    actual_in = min(needed_qty, cap_qty, avail_now)
                    if actual_in.raw > 0:
                        cost_m, acct_in_raw = wh.withdraw_with_accounting(
                            good_id, actual_in
                        )
                        mat_cost = mat_cost + cost_m
                        acct_mat_cost_raw += acct_in_raw
                        prev_in = workshop_inputs[wid].get(good_id, zero_qty)
                        workshop_inputs[wid][good_id] = prev_in + actual_in
                        consumed_pairs.append((good_id, actual_in))

            production_buffer[ws.workshop_id] = (
                ws,
                actual_output,
                tuple(consumed_pairs),
                mat_cost,
                acct_mat_cost_raw,
            )

    # === 3. 既有在建工地當日自倉補料（僅領取超過安全底倉之多餘現貨；新產出尚未入庫故不供本輪領取） ===
    if construction_pull_callback is not None:
        pulled_by_wh = construction_pull_callback(warehouses)
        for wid, goods_pulled in pulled_by_wh.items():
            if wid not in warehouses:
                raise KeyError(
                    f"construction_pull_callback returned unknown warehouse {wid}"
                )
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
                    prev_c = construction_used[wid].get(gid, zero_qty)
                    construction_used[wid][gid] = prev_c + qty

    # === 4. 工資與租金結算 ===
    wages_paid_by_ws: dict[str, Money] = {}
    for ws in sorted_workshops:
        if ws.is_mothballed or ws.locked_workers == 0:
            wages_paid_by_ws[ws.workshop_id] = zero_money
            continue
        if ws.worker_class not in wages_by_class:
            raise KeyError(f"Missing wage rate for class {ws.worker_class.value}")
        wage_frac = Fraction(ws.locked_workers, 1) * wages_by_class[ws.worker_class]
        # 城市／玩家採同套規則：付款向下捨入至最小貨幣單位
        wage_money = Money.from_fraction(
            wage_frac, money_scale, rounding=MoneyRounding.CITY_PAYS
        )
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
        total_rent_frac = Fraction(0)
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

    # === 5. 結算末新產出入庫 ===
    workshop_records: list[WorkshopProductionRecord] = []
    for ws in sorted_workshops:
        wages_paid = wages_paid_by_ws[ws.workshop_id]
        resolved_recipe_id = ws.recipe_id or ws.output_good_id
        if ws.workshop_id in production_buffer:
            (
                _,
                actual_output,
                consumed_tuple,
                mat_cost,
                acct_mat_cost_raw,
            ) = production_buffer[ws.workshop_id]
            wh = warehouses[ws.warehouse_id]
            wh.deposit_production(
                ws.output_good_id,
                actual_output,
                material_cost=mat_cost,
                wages_paid=wages_paid,
                accounting_material_cost_raw=acct_mat_cost_raw,
            )
            if actual_output.raw > 0:
                prev_out = new_outputs[ws.warehouse_id].get(
                    ws.output_good_id, zero_qty
                )
                new_outputs[ws.warehouse_id][ws.output_good_id] = (
                    prev_out + actual_output
                )
            workshop_records.append(
                WorkshopProductionRecord(
                    workshop_id=ws.workshop_id,
                    output_good_id=ws.output_good_id,
                    output_quantity=actual_output,
                    inputs_consumed=consumed_tuple,
                    material_cost=mat_cost,
                    wages_paid=wages_paid,
                    locked_workers=(0 if ws.is_mothballed else ws.locked_workers),
                    recipe_id=resolved_recipe_id,
                    owner_account=ws.owner_account,
                    max_workers=ws.max_workers,
                    is_mothballed=ws.is_mothballed,
                )
            )
        else:
            workshop_records.append(
                WorkshopProductionRecord(
                    workshop_id=ws.workshop_id,
                    output_good_id=ws.output_good_id,
                    output_quantity=zero_qty,
                    inputs_consumed=(),
                    material_cost=zero_money,
                    wages_paid=wages_paid,
                    locked_workers=(0 if ws.is_mothballed else ws.locked_workers),
                    recipe_id=resolved_recipe_id,
                    owner_account=ws.owner_account,
                    max_workers=ws.max_workers,
                    is_mothballed=ws.is_mothballed,
                )
            )

    # === 6. 雙重守恆自動驗算（金錢守恆 + 全倉庫貨物守恆） ===
    money_report = ledger.verify_conservation(round_index=round_index)
    ledger.verify_conservation()

    inv_records: list[InventoryConservationRecord] = []
    for wid in sorted_wh_ids:
        wh = warehouses[wid]
        all_goods: set[str] = set(wh.list_goods())
        all_goods.update(start_stocks[wid].keys())
        all_goods.update(resident_used[wid].keys())
        all_goods.update(workshop_inputs[wid].keys())
        all_goods.update(construction_used[wid].keys())
        all_goods.update(new_outputs[wid].keys())

        for gid in sorted(all_goods):
            s_start = start_stocks[wid].get(gid, zero_qty)
            r_used = resident_used[wid].get(gid, zero_qty)
            w_in = workshop_inputs[wid].get(gid, zero_qty)
            c_used = construction_used[wid].get(gid, zero_qty)
            n_out = new_outputs[wid].get(gid, zero_qty)
            s_end = wh.quantity_of(gid)

            expected_end = s_start - r_used - w_in - c_used + n_out
            if expected_end != s_end:
                raise InventoryConservationError(
                    f"Inventory conservation violated for ({wid}, {gid!r}): "
                    f"start({s_start.raw}) - resident({r_used.raw}) - "
                    f"workshop_in({w_in.raw}) - construction({c_used.raw}) + "
                    f"new_out({n_out.raw}) = {expected_end.raw} != end({s_end.raw})"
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
    )

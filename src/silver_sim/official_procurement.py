"""通用官府採辦與應急徵購引擎（Stage 1 / G9A）。

設計原則：
1. 嚴禁憑空印鈔：每季（90 天）由各港 `CITY_TREASURY` 將超出保留底金之盈餘按比例（預設 22%）
   以 `TREASURY_TRIBUTE` 上貢至所屬通商圈 `GOV` 錢包；各圈 `GOV` 僅在實際未凍結可用餘額內
   並受單圈單季總額硬上限與單品單筆上限約束下進行採辦。
2. 品項硬隔離：常態進貢採辦（`routine_tribute`）永久排除所有工業建材與基礎口糧
   （`tools, timber, bricks, tung_oil, ore, hemp, rice, salt`），僅限高階奢侈消費品白名單與軍械。
3. 兩路籌料與富戶保護：
   - Path 1（產地／本地過剩直購）：優先向保留安全庫存天數（奢侈品 15 天且達 BAND_3/4、軍械 5 天且達 BAND_2/3/4）
     以上之港口市場免稅五段積分直購過剩現貨，並每 15 天對在途常態外部單掃描本地過剩現貨核銷，避免暴漲暴跌。
   - Path 2（外部 PortBuyOrder）：剩餘額度方掛出優先序 3（排於城建與造船之後）、溫和溢價 1.12x、動態封頂 1.35x 之收購單；
     若非軍械奢侈品在目標港處於 BAND_0/1 缺貨，則改選圈內正常／充裕港，全圈皆缺時跳過外部掛單以保護城內富戶。
4. 保留資金防超買：掛單當下按最高可能單價 `max(max_unit_price, max_dynamic_unit_price)` 凍結資金，
   交貨或本地掃描核銷時釋放對應額度，逾期（90 天）自動撤單並完整解凍未填額度。
5. 貨物守恆閉環：直購與交貨貨物皆歸入該港 `official_procurement_consumed` 守恆追蹤桶，
   確保全球 20 種商品守恆精確為 0 誤差。
6. 預留未來事件接口：原生支援 `routine_tribute` 以及 `disaster_relief` / `defense_mobilization`（4.0x 貢獻權重）。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrder
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import FiveBandPriceModel, PriceBand

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

PROCUREMENT_ROUTINE_TRIBUTE = "routine_tribute"
PROCUREMENT_DISASTER_RELIEF = "disaster_relief"
PROCUREMENT_DEFENSE_MOBILIZATION = "defense_mobilization"

FORBIDDEN_ROUTINE_GOODS: frozenset[str] = frozenset(
    {
        "tools",
        "timber",
        "bricks",
        "tung_oil",
        "ore",
        "hemp",
        "rice",
        "salt",
    }
)


@dataclass(frozen=True)
class OfficialProcurementConfig:
    """官府採辦引擎設定（全部源自 `data/economy_rules.json`）。"""

    enabled: bool = True
    interval_days: int = 90
    treasury_reserve_floor: Fraction = Fraction(50000, 1)
    surplus_tribute_ratio: Fraction = Fraction(11, 50)
    spend_ratio: Fraction = Fraction(8, 25)
    max_quarterly_budget_per_circle: Fraction = Fraction(80000, 1)
    max_single_good_budget_per_order: Fraction = Fraction(25000, 1)
    ordnance_share: Fraction = Fraction(2, 5)
    weapons_share_of_ordnance: Fraction = Fraction(1, 2)
    cannons_share_of_ordnance: Fraction = Fraction(1, 2)
    routine_luxury_whitelist: tuple[str, ...] = (
        "silk",
        "porcelain",
        "lacquerware",
        "spices",
        "tea",
        "liquor",
    )
    routine_ordnance_goods: tuple[str, ...] = ("weapons", "cannons")
    local_direct_buy_safety_days: Fraction = Fraction(15, 1)
    ordnance_local_direct_buy_safety_days: Fraction = Fraction(5, 1)
    local_sweep_interval_days: int = 15
    order_duration_days: int = 90
    buy_order_priority_rank: int = 3
    buy_order_price_multiplier: Fraction = Fraction(28, 25)
    buy_order_market_premium_multiplier: Fraction = Fraction(26, 25)
    buy_order_max_price_multiplier: Fraction = Fraction(27, 20)

    def __post_init__(self) -> None:
        if not self.routine_luxury_whitelist:
            raise ValueError("routine_luxury_whitelist must be non-empty")
        forbidden_hit = sorted(
            (set(self.routine_luxury_whitelist) | set(self.routine_ordnance_goods))
            & FORBIDDEN_ROUTINE_GOODS
        )
        if forbidden_hit:
            raise ValueError(
                f"official_procurement routine whitelist contains forbidden industrial/staple goods: {forbidden_hit}"
            )
        if self.max_quarterly_budget_per_circle < 0 or self.max_single_good_budget_per_order < 0:
            raise ValueError("official_procurement budget caps must be >= 0")
        if self.local_direct_buy_safety_days < 0 or self.ordnance_local_direct_buy_safety_days < 0:
            raise ValueError("official_procurement direct buy safety days must be >= 0")
        if self.local_sweep_interval_days < 0:
            raise ValueError("official_procurement local_sweep_interval_days must be >= 0")


@dataclass(frozen=True)
class TributeTransferRecord:
    day_index: int
    city_id: str
    circle_id: str
    amount_raw: int


@dataclass(frozen=True)
class ProcurementOrderRecord:
    order_id: str
    circle_id: str
    city_id: str
    procurement_kind: str
    good_id: str
    initial_qty_raw: int
    reserved_raw: int
    created_day: int
    expires_day: int


class OfficialProcurementEngine:
    """管理五大通商圈 `GOV` 錢包、季末盈餘上貢與官府兩路採辦生命週期。"""

    def __init__(
        self,
        *,
        config: OfficialProcurementConfig,
        money_scale: int,
        qty_scale: int,
        city_to_circle: Mapping[str, str],
        good_tiers: Mapping[str, int] | None = None,
    ) -> None:
        self._config = config
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._city_to_circle: dict[str, str] = dict(city_to_circle)
        self._circle_ids: tuple[str, ...] = tuple(sorted(set(self._city_to_circle.values())))
        self._circle_to_cities: dict[str, list[str]] = {c: [] for c in self._circle_ids}
        for cid, cir in sorted(self._city_to_circle.items()):
            self._circle_to_cities[cir].append(cid)
        self._good_tiers: dict[str, int] = dict(good_tiers or {})

        # 單張採辦單凍結資金：order_id -> (gov_account, reserved_raw, unit_cap_raw)
        self._order_reservations: dict[str, tuple[AccountId, int, int]] = {}
        self._gov_reserved_raw: dict[AccountId, int] = {
            AccountId(AccountType.GOV, cir): 0 for cir in self._circle_ids
        }
        self._order_seq: int = 0
        self._tribute_history: list[TributeTransferRecord] = []
        self._issued_orders: list[ProcurementOrderRecord] = []
        self._total_delivered_qty_raw: dict[str, int] = {}
        self._total_delivered_cash_raw: int = 0
        self._total_local_direct_buy_qty_raw: dict[str, int] = {}
        self._total_local_direct_buy_cash_raw: int = 0
        self._total_expired_orders: int = 0

    @property
    def config(self) -> OfficialProcurementConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def tribute_history(self) -> tuple[TributeTransferRecord, ...]:
        return tuple(self._tribute_history)

    @property
    def issued_orders(self) -> tuple[ProcurementOrderRecord, ...]:
        return tuple(self._issued_orders)

    @property
    def total_delivered_cash_raw(self) -> int:
        return self._total_delivered_cash_raw

    @property
    def total_delivered_qty_raw(self) -> Mapping[str, int]:
        return dict(self._total_delivered_qty_raw)

    @property
    def total_local_direct_buy_cash_raw(self) -> int:
        return self._total_local_direct_buy_cash_raw

    @property
    def total_local_direct_buy_qty_raw(self) -> Mapping[str, int]:
        return dict(self._total_local_direct_buy_qty_raw)

    @property
    def total_expired_orders(self) -> int:
        return self._total_expired_orders

    def gov_account(self, circle_id: str) -> AccountId:
        return AccountId(AccountType.GOV, circle_id)

    def reserved_raw_of(self, gov_account: AccountId) -> int:
        return self._gov_reserved_raw.get(gov_account, 0)

    def available_cash_raw(self, world: MultiCityWorld, circle_id: str) -> int:
        acct = self.gov_account(circle_id)
        bal = world.ledger.balance_of(acct).raw
        res = self._gov_reserved_raw.get(acct, 0)
        return max(0, bal - res)

    def release_order_reservation(self, order_id: str) -> int:
        entry = self._order_reservations.pop(order_id, None)
        if entry is None:
            return 0
        acct, amt_raw, _unit_cap = entry
        cur = self._gov_reserved_raw.get(acct, 0)
        self._gov_reserved_raw[acct] = max(0, cur - amt_raw)
        return amt_raw

    def _consume_reservation_amount(self, order_id: str, amount_raw: int) -> None:
        entry = self._order_reservations.get(order_id)
        if entry is None or amount_raw <= 0:
            return
        acct, rem_res, unit_cap = entry
        release_amt = min(rem_res, amount_raw)
        new_res = rem_res - release_amt
        self._order_reservations[order_id] = (acct, new_res, unit_cap)
        self._gov_reserved_raw[acct] = max(0, self._gov_reserved_raw.get(acct, 0) - release_amt)

    def on_delivery(
        self,
        order_id: str,
        procurement_kind: str,
        good_id: str,
        quantity: Quantity,
        gross_amount_raw: int,
    ) -> None:
        """交貨回調：扣減該單凍結額度並更新累計採辦統計。"""
        self._consume_reservation_amount(order_id, gross_amount_raw)
        self._total_delivered_qty_raw[good_id] = (
            self._total_delivered_qty_raw.get(good_id, 0) + quantity.raw
        )
        self._total_delivered_cash_raw += gross_amount_raw

    def on_order_closed(self, order_id: str) -> None:
        self.release_order_reservation(order_id)

    def expire_due_orders(self, world: MultiCityWorld, day_index: int) -> int:
        """撤銷已到期之官府採辦單並完整解凍未填資金。"""
        expired_count = 0
        for cid in world.list_city_ids():
            book = world.get_city(cid).buy_order_book
            removed = book.expire_orders_if_due(day_index)
            for order in removed:
                if order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT:
                    self.release_order_reservation(order.order_id)
                    expired_count += 1
                    self._total_expired_orders += 1
        return expired_count

    def _eligible_local_surplus_whole_units(self, city: Any, good_id: str) -> int:
        """依貨物類別（軍械 vs 奢侈品）檢查城市安全底倉與燈號，回傳可直購之最大整數件數。"""
        if good_id not in city.tracked_goods:
            return 0
        band = city.market.current_band(good_id)
        is_ordnance = good_id in self._config.routine_ordnance_goods
        if is_ordnance:
            if band not in (
                PriceBand.BAND_2_EQUILIBRIUM,
                PriceBand.BAND_3_SURPLUS,
                PriceBand.BAND_4_GLUT,
            ):
                return 0
            safety_days = self._config.ordnance_local_direct_buy_safety_days
            daily_ref = city.market.pricing_reference_rate.consumption_of(good_id)
        else:
            if band not in (PriceBand.BAND_3_SURPLUS, PriceBand.BAND_4_GLUT):
                return 0
            safety_days = self._config.local_direct_buy_safety_days
            daily_cons = city.market.daily_consumption.consumption_of(good_id)
            daily_ref = city.market.pricing_reference_rate.consumption_of(good_id)
            if daily_cons > daily_ref:
                daily_ref = daily_cons

        stock_raw: int = city.city_warehouse.quantity_of(good_id).raw
        reserve_qty = (
            Quantity.from_fraction_ceil(daily_ref * safety_days, self._qty_scale)
            if (safety_days > 0 and daily_ref > 0)
            else Quantity.zero(self._qty_scale)
        )
        surplus_raw = max(0, stock_raw - reserve_qty.raw)
        return surplus_raw // self._qty_scale

    def _max_affordable_whole_units(
        self,
        city: Any,
        good_id: str,
        max_units: int,
        budget_raw: int,
    ) -> int:
        """在 [0, max_units] 內二分搜尋符合五段積分成交價 <= budget_raw 的最大整數件數。"""
        if max_units <= 0 or budget_raw <= 0:
            return 0
        stock_before = city.city_warehouse.quantity_of(good_id)
        ref_rate = city.market.pricing_reference_rate.consumption_of(good_id)
        specialty = city.market.is_specialty(good_id)
        pm = city.market.price_model

        def cost_for(units: int) -> int:
            qty = Quantity(raw=units * self._qty_scale, scale=self._qty_scale)
            stock_after = stock_before - qty
            raw_area = pm.trade_value(
                good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
            )
            return Money.from_fraction(
                raw_area, self._money_scale, rounding=MoneyRounding.CITY_RECEIVES
            ).raw

        lo = 0
        hi = max_units
        best = 0
        while lo <= hi:
            mid = (lo + hi) // 2
            if mid == 0:
                lo = 1
                continue
            if cost_for(mid) <= budget_raw:
                best = mid
                lo = mid + 1
            else:
                hi = mid - 1
        return best

    def _try_local_surplus_direct_buy(
        self,
        world: MultiCityWorld,
        city: Any,
        circle_id: str,
        good_id: str,
        budget_raw: int,
        *,
        day_index: int,
        max_qty_units: int | None = None,
        use_available_cash_check: bool = True,
    ) -> tuple[int, int]:
        """Path 1：優先免稅積分直購本地安全底倉以上之過剩現貨，回傳 (spent_raw, bought_qty_raw)。"""
        if budget_raw <= 0:
            return 0, 0
        effective_budget = budget_raw
        if use_available_cash_check:
            avail_raw = self.available_cash_raw(world, circle_id)
            effective_budget = min(effective_budget, avail_raw)
        if effective_budget <= 0:
            return 0, 0

        surplus_units = self._eligible_local_surplus_whole_units(city, good_id)
        if max_qty_units is not None:
            surplus_units = min(surplus_units, max(0, max_qty_units))
        if surplus_units <= 0:
            return 0, 0

        buy_units = self._max_affordable_whole_units(city, good_id, surplus_units, effective_budget)
        if buy_units <= 0:
            return 0, 0

        qty = Quantity(raw=buy_units * self._qty_scale, scale=self._qty_scale)
        gov_acct = self.gov_account(circle_id)
        rcpt = city.market.execute_official_procurement_direct_buy(
            round_index=day_index,
            gov_account=gov_acct,
            good_id=good_id,
            quantity=qty,
            memo=f"official_procurement_local:{circle_id}:{city.city_id}:{good_id}:d{day_index}",
        )
        spent_raw = rcpt.quote.trade_amount.raw
        city.record_official_procurement_consumed(good_id, qty.raw)
        self._total_delivered_qty_raw[good_id] = (
            self._total_delivered_qty_raw.get(good_id, 0) + qty.raw
        )
        self._total_delivered_cash_raw += spent_raw
        self._total_local_direct_buy_qty_raw[good_id] = (
            self._total_local_direct_buy_qty_raw.get(good_id, 0) + qty.raw
        )
        self._total_local_direct_buy_cash_raw += spent_raw
        return spent_raw, qty.raw

    def sweep_open_routine_orders_locally(self, world: MultiCityWorld, day_index: int) -> int:
        """每 local_sweep_interval_days 檢查在途常態官府採辦單，若當地已有過剩現貨則直接核銷。"""
        total_swept_raw = 0
        for cid in world.list_city_ids():
            city = world.get_city(cid)
            book = city.buy_order_book
            orders = [
                o
                for o in book.list_active_orders()
                if o.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT
                and o.procurement_kind == PROCUREMENT_ROUTINE_TRIBUTE
            ]
            for order in orders:
                entry = self._order_reservations.get(order.order_id)
                if entry is None:
                    continue
                acct, rem_res, _unit_cap = entry
                if rem_res <= 0 or order.remaining_qty.raw <= 0:
                    continue
                circle_id = acct.entity_id
                rem_units = order.remaining_qty.raw // self._qty_scale
                if rem_units <= 0:
                    continue
                # 以該單既有凍結餘額與 GOV 實際現金取小上限執行本地核銷
                gov_bal_raw = world.ledger.balance_of(acct).raw
                sweep_budget_raw = min(rem_res, gov_bal_raw)
                spent_raw, bought_raw = self._try_local_surplus_direct_buy(
                    world,
                    city,
                    circle_id,
                    order.good_id,
                    sweep_budget_raw,
                    day_index=day_index,
                    max_qty_units=rem_units,
                    use_available_cash_check=False,
                )
                if bought_raw <= 0:
                    continue
                total_swept_raw += bought_raw
                self._consume_reservation_amount(order.order_id, spent_raw)
                updated = book.reduce_order(
                    order.order_id, Quantity(raw=bought_raw, scale=self._qty_scale)
                )
                if updated is None:
                    self.release_order_reservation(order.order_id)
        return total_swept_raw

    def issue_official_procurement(
        self,
        world: MultiCityWorld,
        city_id: str,
        procurement_kind: str,
        *,
        day_index: int,
        goods_budget_raw: Mapping[str, int],
        duration_days: int | None = None,
        priority_rank: int | None = None,
    ) -> tuple[ProcurementOrderRecord, ...]:
        """統一官府採辦發單入口（支援常態進貢與預留賑災／軍需）。嚴格依 `GOV` 實際未凍結現金出資。"""
        if not self._config.enabled:
            return ()
        circle_id = self._city_to_circle.get(city_id)
        if circle_id is None:
            return ()
        gov_acct = self.gov_account(circle_id)
        city = world.get_city(city_id)
        dur = self._config.order_duration_days if duration_days is None else max(1, duration_days)
        rank = self._config.buy_order_priority_rank if priority_rank is None else priority_rank
        expires_day = day_index + dur

        avail_raw = self.available_cash_raw(world, circle_id)
        created: list[ProcurementOrderRecord] = []
        for gid, budget_raw in sorted(goods_budget_raw.items()):
            if budget_raw <= 0 or avail_raw <= 0:
                continue
            if gid not in city.tracked_goods:
                continue
            capped_budget = min(budget_raw, avail_raw)
            base_price = city.market.price_model.profile_of(gid).base_price  # type: ignore[attr-defined]  # PriceModel Protocol 未宣告；實作類別 FiveBandPriceModel 具備
            max_price = base_price * self._config.buy_order_price_multiplier
            max_dynamic_px = base_price * self._config.buy_order_max_price_multiplier
            if isinstance(city.market.price_model, FiveBandPriceModel):
                ceil_price = city.market.price_model.profile_of(gid).price_ceiling
                if max_dynamic_px > ceil_price:
                    max_dynamic_px = ceil_price
            if max_dynamic_px < max_price:
                max_dynamic_px = max_price
            if max_price <= 0:
                continue
            # 以最高可能成交單價凍結資金，確保動態跟價上浮絕不超買透支
            unit_cap_raw = Money.from_fraction(
                max_dynamic_px, self._money_scale, rounding=MoneyRounding.CITY_RECEIVES
            ).raw
            if unit_cap_raw <= 0:
                continue
            whole_units = capped_budget // unit_cap_raw
            if whole_units <= 0:
                continue
            qty = Quantity(raw=whole_units * self._qty_scale, scale=self._qty_scale)
            reserve_raw = whole_units * unit_cap_raw
            if reserve_raw > avail_raw:
                continue

            self._order_seq += 1
            order_id = f"gov_{procurement_kind}_{circle_id}_{city_id}_{gid}_{self._order_seq}"
            city.buy_order_book.add_order(
                PortBuyOrder(
                    order_id=order_id,
                    city_id=city_id,
                    owner_account=gov_acct,
                    purpose=BuyOrderPurpose.OFFICIAL_PROCUREMENT,
                    target_id=f"{procurement_kind}:{circle_id}:{day_index}",
                    good_id=gid,
                    remaining_qty=qty,
                    max_unit_price=max_price,
                    priority_rank=rank,
                    created_day=day_index,
                    market_premium_multiplier=self._config.buy_order_market_premium_multiplier,
                    procurement_kind=procurement_kind,
                    expires_day=expires_day,
                    max_dynamic_unit_price=max_dynamic_px,
                )
            )
            self._order_reservations[order_id] = (gov_acct, reserve_raw, unit_cap_raw)
            self._gov_reserved_raw[gov_acct] = self._gov_reserved_raw.get(gov_acct, 0) + reserve_raw
            avail_raw -= reserve_raw

            rec = ProcurementOrderRecord(
                order_id=order_id,
                circle_id=circle_id,
                city_id=city_id,
                procurement_kind=procurement_kind,
                good_id=gid,
                initial_qty_raw=qty.raw,
                reserved_raw=reserve_raw,
                created_day=day_index,
                expires_day=expires_day,
            )
            created.append(rec)
            self._issued_orders.append(rec)
        return tuple(created)

    def _pick_safe_external_port(
        self,
        world: MultiCityWorld,
        cities: list[str],
        primary_city_id: str,
        good_id: str,
    ) -> str | None:
        """挑選適合掛出常態外部採辦單之港口；非軍械奢侈品嚴格避開缺貨港（BAND_0/1）以保護富戶。"""
        ordered = [primary_city_id] + [c for c in cities if c != primary_city_id]
        is_ordnance = good_id in self._config.routine_ordnance_goods
        if is_ordnance:
            for cid in ordered:
                if good_id in world.get_city(cid).tracked_goods:
                    return cid
            return None
        for cid in ordered:
            city = world.get_city(cid)
            if good_id not in city.tracked_goods:
                continue
            if city.market.current_band(good_id) not in (
                PriceBand.BAND_0_CRITICAL,
                PriceBand.BAND_1_SHORTAGE,
            ):
                return cid
        return None

    def run_quarterly_cycle(
        self,
        world: MultiCityWorld,
        day_index: int,
    ) -> tuple[tuple[TributeTransferRecord, ...], tuple[ProcurementOrderRecord, ...]]:
        """每日解凍逾期單、每 15 天本地過剩掃描核銷、每 90 天盈餘上貢並兩路常態採辦。"""
        if not self._config.enabled:
            return (), ()
        # 每日檢查過期單以準時解凍資金
        self.expire_due_orders(world, day_index)

        # 每 local_sweep_interval_days 對在途常態單做本地過剩現貨核銷
        sweep_iv = self._config.local_sweep_interval_days
        if sweep_iv > 0 and day_index > 0 and day_index % sweep_iv == 0:
            self.sweep_open_routine_orders_locally(world, day_index)

        interval = self._config.interval_days
        if interval <= 0 or day_index <= 0 or day_index % interval != 0:
            return (), ()

        floor_raw = Money.from_fraction(
            self._config.treasury_reserve_floor,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
        tribute_ratio = self._config.surplus_tribute_ratio

        # 1. 各港市政金庫盈餘上貢至所屬通商圈 GOV
        tributes: list[TributeTransferRecord] = []
        world_city_ids = set(world.list_city_ids())
        for cid in world.list_city_ids():
            circle_id = self._city_to_circle.get(cid)
            if circle_id is None:
                continue
            city = world.get_city(cid)
            treasury = city.municipal_treasury_account
            bal_raw = world.ledger.balance_of(treasury).raw
            if bal_raw <= floor_raw:
                continue
            surplus_raw = bal_raw - floor_raw
            tribute_raw = (surplus_raw * tribute_ratio.numerator) // tribute_ratio.denominator
            if tribute_raw <= 0:
                continue
            gov_acct = self.gov_account(circle_id)
            world.ledger.transfer(
                day_index,
                TransferSpec(
                    category=MoneyFlowCategory.TREASURY_TRIBUTE,
                    from_account=treasury,
                    to_account=gov_acct,
                    amount=Money(raw=tribute_raw, scale=self._money_scale),
                    nature=ExpenseNature.PASSIVE,
                    memo=f"quarterly_tribute:{cid}:{circle_id}:d{day_index}",
                ),
            )
            if world.accounting_engine is not None:
                world.accounting_engine.record_treasury_tribute(
                    treasury_account=treasury,
                    gov_account=gov_acct,
                    amount_raw=tribute_raw,
                )
            tr = TributeTransferRecord(
                day_index=day_index,
                city_id=cid,
                circle_id=circle_id,
                amount_raw=tribute_raw,
            )
            tributes.append(tr)
            self._tribute_history.append(tr)

        # 2. 五大通商圈依實際未凍結餘額量力兩路採辦（受單圈單季硬上限與單品上限約束）
        orders: list[ProcurementOrderRecord] = []
        spend_ratio = self._config.spend_ratio
        ord_share = self._config.ordnance_share
        wp_share = self._config.weapons_share_of_ordnance
        cn_share = self._config.cannons_share_of_ordnance
        circle_cap_raw = Money.from_fraction(
            self._config.max_quarterly_budget_per_circle,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
        single_good_cap_raw = Money.from_fraction(
            self._config.max_single_good_budget_per_order,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
        lux_whitelist = set(self._config.routine_luxury_whitelist)
        ord_whitelist = tuple(self._config.routine_ordnance_goods)

        for circle_id in self._circle_ids:
            avail_raw = self.available_cash_raw(world, circle_id)
            if avail_raw <= 0:
                continue
            total_budget = (avail_raw * spend_ratio.numerator) // spend_ratio.denominator
            if circle_cap_raw > 0 and total_budget > circle_cap_raw:
                total_budget = circle_cap_raw
            if total_budget <= 0:
                continue
            cities = [c for c in self._circle_to_cities.get(circle_id, ()) if c in world_city_ids]
            if not cities:
                continue
            rot_idx = ((day_index // interval) - 1) % len(cities)
            primary_city_id = cities[rot_idx]

            ord_budget = (total_budget * ord_share.numerator) // ord_share.denominator
            spec_budget = total_budget - ord_budget

            per_good: dict[str, int] = {}
            if "weapons" in ord_whitelist:
                wp_amt = (ord_budget * wp_share.numerator) // wp_share.denominator
                if wp_amt > 0:
                    per_good["weapons"] = wp_amt
            if "cannons" in ord_whitelist:
                cn_amt = (ord_budget * cn_share.numerator) // cn_share.denominator
                if cn_amt > 0:
                    per_good["cannons"] = cn_amt

            # 奢侈品僅限白名單（嚴禁任何工業建材與基礎口糧）
            circle_lux: list[str] = []
            for c_id in cities:
                for gid in sorted(world.get_city(c_id).market.specialty_goods):
                    if gid in lux_whitelist and gid not in FORBIDDEN_ROUTINE_GOODS and gid not in circle_lux:
                        circle_lux.append(gid)
            chosen_specs = sorted(circle_lux) if circle_lux else sorted(
                g for g in lux_whitelist if g not in FORBIDDEN_ROUTINE_GOODS
            )
            if chosen_specs and spec_budget > 0:
                start_i = ((day_index // interval) - 1) % len(chosen_specs)
                picked: list[str] = []
                for off in range(min(3, len(chosen_specs))):
                    picked.append(chosen_specs[(start_i + off) % len(chosen_specs)])
                share_each = spec_budget // len(picked)
                for gid in picked:
                    per_good[gid] = per_good.get(gid, 0) + share_each

            # 單品封頂並走兩路籌料：Path 1 先掃圈內過剩現貨，Path 2 剩餘掛外部低優先收購單
            scan_order = [primary_city_id] + [c for c in cities if c != primary_city_id]
            for gid in sorted(per_good.keys()):
                if gid in FORBIDDEN_ROUTINE_GOODS:
                    continue
                good_budget = per_good[gid]
                if single_good_cap_raw > 0 and good_budget > single_good_cap_raw:
                    good_budget = single_good_cap_raw
                if good_budget <= 0:
                    continue

                # Path 1: 依序掃描圈內各港安全底倉以上之過剩現貨
                rem_budget = good_budget
                for cid in scan_order:
                    if rem_budget <= 0:
                        break
                    spent_raw, _bought = self._try_local_surplus_direct_buy(
                        world,
                        world.get_city(cid),
                        circle_id,
                        gid,
                        rem_budget,
                        day_index=day_index,
                    )
                    rem_budget -= spent_raw

                if rem_budget <= 0:
                    continue

                # Path 2: 剩餘預算掛出外部低優先採辦單（奢侈品嚴格避開 BAND_0/1 缺貨港）
                target_cid = self._pick_safe_external_port(world, cities, primary_city_id, gid)
                if target_cid is None:
                    continue
                issued = self.issue_official_procurement(
                    world,
                    target_cid,
                    PROCUREMENT_ROUTINE_TRIBUTE,
                    day_index=day_index,
                    goods_budget_raw={gid: rem_budget},
                )
                orders.extend(issued)

        return tuple(tributes), tuple(orders)

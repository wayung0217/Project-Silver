"""城內酒館（Tavern）水手池、軍械「配發即核銷」補給與海寇傳聞子系統（Stage 2 / G9B）。

核心守恆設計：
1. 每港維護獨立 `PortSailorPool` 待募水手池（隨總人口比例放大與每日自然回補，嚴格不扣減工坊 `poor` 居民）。
2. 水手安家銀一律自船隊業主錢包經 `SAILOR_RECRUITMENT` 轉入 `MARS_POOL`，並記入會計 `OpEx.sailor_recruitment_raw`。
3. 武器 `weapons` 補充至船隊 `armory_pts` 時採「配發即核銷（只進不出）」：
   ① 優先免稅自本港自家商棧撥用（計入 `armory_equipped_consumed` 與 `OpEx.armory_supply_raw`）；
   ② 差額於單價上限內向本港市場購買（含貿易稅與商引貢獻，買入瞬間即核銷至 `armory_equipped_consumed`）。
"""

from __future__ import annotations

from collections import deque
from collections.abc import Mapping
from dataclasses import dataclass
from fractions import Fraction
from typing import Any

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import Fleet, FleetStatus
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)


@dataclass(frozen=True, slots=True)
class TavernConfig:
    """酒館與軍械補給設定（源自 `data/economy_rules.json`）。"""

    enabled: bool = True
    recruit_fee_per_sailor: Fraction = Fraction(15, 1)
    pool_cap_min: int = 20
    pool_cap_per_pop_ratio: Fraction = Fraction(18, 100)
    daily_regen_min: int = 2
    daily_regen_per_pop_ratio: Fraction = Fraction(25, 1000)
    undercrew_speed_floor_ratio: Fraction = Fraction(1, 2)
    armory_pts_per_sailor_cap: int = 100
    armory_pts_per_weapon_unit: int = 300
    default_auto_armory_max_unit_price: Fraction = Fraction(120, 1)
    ai_auto_recruit_enabled: bool = True
    rumor_max_hops: int = 2


@dataclass(slots=True)
class PortSailorPool:
    """單港酒館待募水手池（與城市工坊勞動人口完全分離）。"""

    city_id: str
    available: int
    cap: int
    daily_regen: int


def _floor_frac_int(val: Fraction) -> int:
    return val.numerator // val.denominator


def _ceil_div(num: int, den: int) -> int:
    if num <= 0:
        return 0
    return (num + den - 1) // den


def _money_raw_city_receives(amount_frac: Fraction, money_scale: int) -> int:
    scaled = amount_frac * money_scale
    return _ceil_div(scaled.numerator, scaled.denominator) if scaled.numerator > 0 else 0


class TavernManager:
    """管理全海圖 18 港酒館水手池、招募、軍械補給與海寇傳聞。"""

    def __init__(self, *, config: TavernConfig, money_scale: int, qty_scale: int) -> None:
        self._config = config
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._pools: dict[str, PortSailorPool] = {}
        self._total_crew_recruited: int = 0
        self._total_recruit_cash_raw: int = 0
        self._total_armory_weapons_raw: int = 0
        self._total_armory_cost_raw: int = 0
        self._pending_armory_consumed_raw: dict[str, int] = {}

    @property
    def config(self) -> TavernConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def total_crew_recruited(self) -> int:
        return self._total_crew_recruited

    @property
    def total_recruit_cash_raw(self) -> int:
        return self._total_recruit_cash_raw

    @property
    def total_armory_weapons_raw(self) -> int:
        return self._total_armory_weapons_raw

    @property
    def total_armory_cost_raw(self) -> int:
        return self._total_armory_cost_raw

    def _compute_pool_params(self, total_pop: int) -> tuple[int, int]:
        pop = max(0, int(total_pop))
        cap = max(
            self._config.pool_cap_min,
            _floor_frac_int(self._config.pool_cap_per_pop_ratio * pop),
        )
        regen = max(
            self._config.daily_regen_min,
            _floor_frac_int(self._config.daily_regen_per_pop_ratio * pop),
        )
        return cap, regen

    def ensure_pools(self, cities: Mapping[str, Any]) -> None:
        for cid in sorted(cities.keys()):
            if cid not in self._pools:
                sim = cities[cid]
                cap, regen = self._compute_pool_params(sim.total_population)
                self._pools[cid] = PortSailorPool(
                    city_id=cid,
                    available=cap,
                    cap=cap,
                    daily_regen=regen,
                )

    def get_pool(self, city_id: str) -> PortSailorPool | None:
        return self._pools.get(city_id)

    def regen_daily_pools(self, cities: Mapping[str, Any]) -> None:
        """日終更新各港水手池上限並自然回補（嚴禁扣減城市居民人口）。"""
        if not self._config.enabled:
            return
        self.ensure_pools(cities)
        for cid in sorted(cities.keys()):
            sim = cities[cid]
            cap, regen = self._compute_pool_params(sim.total_population)
            pool = self._pools[cid]
            pool.cap = cap
            pool.daily_regen = regen
            pool.available = min(cap, pool.available + regen)

    def consume_pending_armory_consumed(self) -> dict[str, int]:
        snap = dict(self._pending_armory_consumed_raw)
        self._pending_armory_consumed_raw.clear()
        return snap

    def recruit_fee_raw_for(self, count: int) -> int:
        if count <= 0:
            return 0
        unit_raw = _money_raw_city_receives(
            self._config.recruit_fee_per_sailor, self._money_scale
        )
        return unit_raw * count

    def recruit_sailors(
        self,
        world: Any,
        fleet_id: str,
        requested_count: int,
        *,
        ship_id: str | None = None,
        round_index: int = 0,
        cash_reserve_floor_raw: int = 0,
    ) -> dict[str, Any]:
        """在停泊港酒館招募水手登船；付一次性安家銀入 MARS_POOL 並記 OpEx.sailor_recruitment_raw。"""
        if not self._config.enabled:
            return {"ok": False, "error": "tavern_disabled", "message": "酒館系統未啟用"}
        if requested_count <= 0:
            return {"ok": False, "error": "invalid_count", "message": "招募人數須大於 0"}
        fleet: Fleet = world.fleet_registry.get_fleet(fleet_id)
        if fleet.in_combat:
            return {"ok": False, "error": "in_combat", "message": "交戰中無法招募水手"}
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            return {"ok": False, "error": "not_docked", "message": "船隊未停泊於港口"}
        city_id = fleet.current_port_id
        self.ensure_pools(world._cities)
        pool = self._pools.get(city_id)
        if pool is None:
            return {"ok": False, "error": "unknown_port", "message": "找不到本港酒館"}

        target_ships = [
            s for s in fleet.ships if (ship_id is None or s.ship_id == ship_id)
        ]
        if not target_ships:
            return {"ok": False, "error": "ship_not_found", "message": "找不到指定船隻"}
        total_space = sum(
            max(
                0,
                (s.ship_type.max_crew if s.ship_type.max_crew > 0 else s.ship_type.standard_crew)
                - s.effective_crew_count,
            )
            for s in target_ships
        )
        if total_space <= 0:
            return {"ok": False, "error": "crew_full", "message": "水手編制已滿"}
        if pool.available <= 0:
            return {"ok": False, "error": "pool_empty", "message": "本港酒館暫無待募水手"}

        unit_raw = _money_raw_city_receives(
            self._config.recruit_fee_per_sailor, self._money_scale
        )
        bal_raw = world.ledger.balance_of(fleet.owner_account).raw
        usable_raw = max(0, bal_raw - max(0, cash_reserve_floor_raw))
        max_afford = (
            requested_count
            if unit_raw <= 0
            else (usable_raw // unit_raw if usable_raw > 0 else 0)
        )
        if max_afford <= 0:
            return {"ok": False, "error": "insufficient_funds", "message": "庫銀不足以支付招募安家銀"}

        hire_cnt = min(requested_count, total_space, pool.available, max_afford)
        if hire_cnt <= 0:
            return {"ok": False, "error": "nothing_hired", "message": "無可招募人數"}

        fee_raw = unit_raw * hire_cnt
        eff_round = round_index if round_index > 0 else (world.current_day + 1)
        if fee_raw > 0:
            world.ledger.transfer(
                round_index=eff_round,
                spec=TransferSpec(
                    category=MoneyFlowCategory.SAILOR_RECRUITMENT,
                    from_account=fleet.owner_account,
                    to_account=MARS_POOL_ACCOUNT,
                    amount=Money(raw=fee_raw, scale=self._money_scale),
                    nature=ExpenseNature.ACTIVE,
                    memo=f"tavern_recruit:{city_id}:{fleet_id}:{hire_cnt}",
                ),
            )
        pool.available -= hire_cnt

        # 先補不足 min_crew 者，再補至 max_crew（固定 ship_id 順序確保決定性）
        remaining = hire_cnt
        alloc: dict[str, int] = {}
        for s in target_ships:
            if remaining <= 0:
                break
            need_min = max(0, s.ship_type.min_crew - s.effective_crew_count)
            if need_min > 0:
                give = min(remaining, need_min)
                alloc[s.ship_id] = alloc.get(s.ship_id, 0) + give
                remaining -= give
        for s in target_ships:
            if remaining <= 0:
                break
            cap_c = s.ship_type.max_crew if s.ship_type.max_crew > 0 else s.ship_type.standard_crew
            already = alloc.get(s.ship_id, 0)
            space = max(0, cap_c - (s.effective_crew_count + already))
            if space > 0:
                give = min(remaining, space)
                alloc[s.ship_id] = already + give
                remaining -= give

        new_ships = tuple(
            s.with_crew_count(s.effective_crew_count + alloc[s.ship_id])
            if s.ship_id in alloc
            else s
            for s in fleet.ships
        )
        fleet.replace_ships(new_ships)
        self._total_crew_recruited += hire_cnt
        self._total_recruit_cash_raw += fee_raw

        if world.accounting_engine is not None:
            world.accounting_engine.record_sailor_recruitment(
                owner_account=fleet.owner_account,
                fleet_id=fleet_id,
                amount_raw=fee_raw,
            )

        return {
            "ok": True,
            "city_id": city_id,
            "fleet_id": fleet_id,
            "hired_count": hire_cnt,
            "cost_raw": fee_raw,
            "pool_remaining": pool.available,
            "allocations": dict(alloc),
        }

    def supply_fleet_armory(
        self,
        world: Any,
        fleet_id: str,
        desired_weapon_units: int,
        *,
        max_unit_price_raw: int | None = None,
        round_index: int = 0,
        cash_reserve_floor_raw: int = 0,
    ) -> dict[str, Any]:
        """為停泊船隊補充武器軍械點（配發即核銷、只進不出）。

        ① 優先免稅自本港自家商棧撥用 `weapons`
        ② 差額於單價上限內向本港市場購買並當場核銷至 `armory_equipped_consumed`
        """
        if not self._config.enabled:
            return {"ok": False, "error": "tavern_disabled", "message": "酒館與軍械系統未啟用"}
        fleet: Fleet = world.fleet_registry.get_fleet(fleet_id)
        if fleet.in_combat:
            return {"ok": False, "error": "in_combat", "message": "交戰中無法補充軍械"}
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            return {"ok": False, "error": "not_docked", "message": "船隊未停泊於港口"}
        city_id = fleet.current_port_id
        sim = world.get_city(city_id)
        pts_per_unit = self._config.armory_pts_per_weapon_unit
        gap_pts = fleet.armory_pts_cap - fleet.armory_pts
        if gap_pts <= 0:
            return {"ok": False, "error": "armory_full", "message": "本隊軍械已滿"}
        max_units_fit = _ceil_div(gap_pts, pts_per_unit)
        target_units = max_units_fit if desired_weapon_units <= 0 else min(desired_weapon_units, max_units_fit)
        if target_units <= 0:
            return {"ok": False, "error": "nothing_needed", "message": "無須補充軍械"}

        price_cap_raw = (
            max_unit_price_raw
            if max_unit_price_raw is not None and max_unit_price_raw > 0
            else (
                fleet.auto_armory_max_unit_price_raw
                if fleet.auto_armory_max_unit_price_raw > 0
                else _money_raw_city_receives(
                    self._config.default_auto_armory_max_unit_price, self._money_scale
                )
            )
        )

        # ① 優先從自家商棧免稅撥用 weapons
        from_wh_units = 0
        from_wh_cost_raw = 0
        wh = None
        if fleet.owner_account.account_type is AccountType.PLAYER:
            wh = world.get_player_warehouse(city_id, fleet.owner_account.entity_id)
        if wh is not None and target_units > 0:
            avail_wh_raw = wh.quantity_of("weapons").raw
            avail_wh_units = avail_wh_raw // self._qty_scale
            take_units = min(target_units, avail_wh_units)
            if take_units > 0:
                take_qty = Quantity(raw=take_units * self._qty_scale, scale=self._qty_scale)
                _, ex_tax_cost_raw = wh.withdraw_with_accounting("weapons", take_qty)
                from_wh_units = take_units
                from_wh_cost_raw = ex_tax_cost_raw
                self._pending_armory_consumed_raw["weapons"] = (
                    self._pending_armory_consumed_raw.get("weapons", 0) + take_qty.raw
                )
                if world.accounting_engine is not None:
                    world.accounting_engine.record_armory_warehouse_pull(
                        owner_account=fleet.owner_account,
                        fleet_id=fleet_id,
                        ex_tax_cost_raw=ex_tax_cost_raw,
                    )

        # ② 差額於單價上限內向本港市場購買
        eff_round = round_index if round_index > 0 else (world.current_day + 1)
        remain_units = target_units - from_wh_units
        from_mkt_units = 0
        from_mkt_trade_raw = 0
        from_mkt_tax_raw = 0
        mkt = sim.market
        reserve_floor = max(0, cash_reserve_floor_raw)
        if remain_units > 0 and "weapons" in sim.tracked_goods:
            for _ in range(remain_units):
                one_qty = Quantity(raw=self._qty_scale, scale=self._qty_scale)
                if mkt.city_warehouse.quantity_of("weapons").raw < one_qty.raw:
                    break
                quote = mkt.quote_buy("weapons", one_qty, counterparty=fleet.owner_account)
                unit_total_raw = quote.trade_amount.raw + quote.tax_amount.raw
                if unit_total_raw > price_cap_raw:
                    break
                if world.ledger.balance_of(fleet.owner_account).raw - reserve_floor < unit_total_raw:
                    break
                # 市場售出扣庫存與收付款，但我們直接核銷不入商棧／船艙
                rcpt = mkt.buy_from_city(
                    round_index=eff_round,
                    buyer_account=fleet.owner_account,
                    good_id="weapons",
                    quantity=one_qty,
                    buyer_warehouse=None,
                    fleet_id=fleet_id,
                )
                self._pending_armory_consumed_raw["weapons"] = (
                    self._pending_armory_consumed_raw.get("weapons", 0) + one_qty.raw
                )
                from_mkt_units += 1
                from_mkt_trade_raw += rcpt.quote.trade_amount.raw
                from_mkt_tax_raw += rcpt.quote.tax_amount.raw
                if world.accounting_engine is not None:
                    world.accounting_engine.record_armory_market_buy(
                        buyer_account=fleet.owner_account,
                        fleet_id=fleet_id,
                        trade_amount_raw=rcpt.quote.trade_amount.raw,
                    )

        total_units = from_wh_units + from_mkt_units
        if total_units <= 0:
            return {
                "ok": False,
                "error": "no_weapons_supplied",
                "message": "商棧無存貨且市場無符合單價上限或庫銀條件之武器",
            }
        added_pts = fleet.add_armory_pts(total_units * pts_per_unit)
        self._total_armory_weapons_raw += total_units * self._qty_scale
        self._total_armory_cost_raw += from_wh_cost_raw + from_mkt_trade_raw + from_mkt_tax_raw
        return {
            "ok": True,
            "city_id": city_id,
            "fleet_id": fleet_id,
            "weapons_from_warehouse": from_wh_units,
            "weapons_from_market": from_mkt_units,
            "total_weapons": total_units,
            "added_armory_pts": added_pts,
            "armory_pts_now": fleet.armory_pts,
            "armory_pts_cap": fleet.armory_pts_cap,
            "cost_raw": from_wh_cost_raw + from_mkt_trade_raw + from_mkt_tax_raw,
        }

    def auto_resupply_docked_fleet(
        self,
        world: Any,
        fleet: Fleet,
        port_id: str,
        round_index: int,
    ) -> None:
        """靠港自動補員與自動補械（供抵港後執行）。"""
        if not self._config.enabled or fleet.in_combat:
            return
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id != port_id:
            return
        mode = fleet.auto_recruit_mode
        if fleet.owner_account.account_type is AccountType.TRADER:
            if not self._config.ai_auto_recruit_enabled:
                return
            mode = "min_crew" if mode == "off" else mode
        if mode == "min_crew" and fleet.total_crew < fleet.total_min_crew:
            need = fleet.total_min_crew - fleet.total_crew
            self.recruit_sailors(world, fleet.fleet_id, need, round_index=round_index)
        elif mode == "max_crew" and fleet.total_crew < fleet.total_max_crew:
            need = fleet.total_max_crew - fleet.total_crew
            self.recruit_sailors(world, fleet.fleet_id, need, round_index=round_index)

        if fleet.auto_armory_enabled and fleet.armory_pts < fleet.armory_pts_cap:
            self.supply_fleet_armory(world, fleet.fleet_id, 0, round_index=round_index)

    def pirate_rumors_for_port(self, world: Any, port_id: str) -> list[dict[str, Any]]:
        """於酒館顯示本港鄰近要衝（`rumor_max_hops` 跳內）之活躍海寇目擊傳聞。"""
        pd = getattr(world, "pirate_director", None)
        if pd is None or not pd.enabled:
            return []
        sea_chart = world.sea_chart
        # BFS 收集鄰近節點
        dist_map: dict[str, int] = {port_id: 0}
        q: deque[str] = deque([port_id])
        max_h = self._config.rumor_max_hops
        while q:
            cur = q.popleft()
            d = dist_map[cur]
            if d >= max_h:
                continue
            for lane in sea_chart.neighbors(cur):
                nxt = lane.to_node_id
                if nxt not in dist_map:
                    dist_map[nxt] = d + 1
                    q.append(nxt)
        rumors: list[dict[str, Any]] = []
        for band in pd.list_active_bands():
            if band.chokepoint_id in dist_map:
                node_obj = sea_chart.get_node(band.chokepoint_id)
                rumors.append({
                    "band_id": band.band_id,
                    "name_zh_tw": band.name_zh_tw,
                    "chokepoint_id": band.chokepoint_id,
                    "chokepoint_name_zh": (
                        node_obj.name_zh_tw
                        if (node_obj is not None and node_obj.name_zh_tw)
                        else band.chokepoint_id
                    ),
                    "hops": dist_map[band.chokepoint_id],
                    "ship_count": len(band.ships),
                    "deterrence": int(band.total_deterrence_rating),
                })
        rumors.sort(key=lambda r: (r["hops"], r["band_id"]))
        return rumors

    def telemetry(self) -> dict[str, Any]:
        return {
            "total_crew_recruited": self._total_crew_recruited,
            "total_recruit_cash_raw": self._total_recruit_cash_raw,
            "total_armory_weapons_raw": self._total_armory_weapons_raw,
            "total_armory_cost_raw": self._total_armory_cost_raw,
            "pool_count": len(self._pools),
        }

    def export_save_state(self) -> dict[str, Any]:
        return {
            "enabled": self._config.enabled,
            "pools": {
                cid: {
                    "available": p.available,
                    "cap": p.cap,
                    "daily_regen": p.daily_regen,
                }
                for cid, p in sorted(self._pools.items())
            },
            "total_crew_recruited": self._total_crew_recruited,
            "total_recruit_cash_raw": self._total_recruit_cash_raw,
            "total_armory_weapons_raw": self._total_armory_weapons_raw,
            "total_armory_cost_raw": self._total_armory_cost_raw,
            "pending_armory_consumed_raw": dict(self._pending_armory_consumed_raw),
        }

    def restore_save_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "enabled" in state:
            object.__setattr__(self._config, "enabled", bool(state["enabled"]))
        self._pools.clear()
        for cid, pd in (state.get("pools") or {}).items():
            self._pools[str(cid)] = PortSailorPool(
                city_id=str(cid),
                available=int(pd.get("available", 0)),
                cap=int(pd.get("cap", 0)),
                daily_regen=int(pd.get("daily_regen", 0)),
            )
        self._total_crew_recruited = int(state.get("total_crew_recruited", 0))
        self._total_recruit_cash_raw = int(state.get("total_recruit_cash_raw", 0))
        self._total_armory_weapons_raw = int(state.get("total_armory_weapons_raw", 0))
        self._total_armory_cost_raw = int(state.get("total_armory_cost_raw", 0))
        self._pending_armory_consumed_raw = {
            str(k): int(v)
            for k, v in (state.get("pending_armory_consumed_raw") or {}).items()
        }

"""Godot 移植專項 M4B 批次三黃金檔產生器：散商 AI 後半決策（穩糧三工具、機動船漏斗、母港雙程、7A 斬倉、7B 空船調度與 16 城交叉檢核）。

雙層驗證架構（零浮點）：
- 第一層（0 誤差逐欄對齊 `godot/core/shipping/trader_ai.gd`）：
  產出緊湊 JSON `godot/tests/golden/m4b_trader_dispatch.json`，覆蓋以下 7 大場景：
    1. stagger_and_three_tools：方案 2R-1 開局錯開、Tool 1（0/15/30/45 天與 fallback 新鮮度折減及選線反轉）、
       Tool 2（方案 2R-1 BigFrac 權重分流與 <0.88 門檻剔除＋可注入抽籤驗證）、
       Tool 3（動態設定傳入之零寫死貧民必需品、零現地生產且預計抵港 <=15 天觸發 1.5x 預防補貨）。
    2. roamer_funnel_and_aging_eta_guard：超過短名單門檻之兩段漏斗（純 int64 快篩 -> BigFrac 精確排程）、
       顧問關閉（EXACT_SHORTLIST_SIZE=2）vs 開啟（roamer_exact_shortlist_size=3）、roamer_trade_dispatches 計數、
       以及高齡剩貨 ETA 守門擋單。
    3. home_port_loop_and_forced_2hop：母港雙程往返（雙腿獲利＋空船出港拉貨 is_empty_fetch＋母港無獲利不隨便直出外港）、
       達最大離家跳數優先直接返家、直接返家失敗轉入強制兩跳 A -> X -> H（含載貨首段與空船首段）。
    4. stop_loss_7a_and_redzone_repair：Step 1 逐跳折價＋可轉運出口保護、Step 2 過期貨就地斬倉 vs 達停泊後轉港清倉、
       到港強制清倉 _forced_liquidation_goods、Step 5 非過期剩貨擋線清倉再出發、以及紅線危船（<=20%）
       強制於本港就地斬倉後進 Step 2.2 急救修船（40% 目標）嚴禁帶傷轉港。
    5. reposition_7b_piggyback_and_compare：7B 兩段調度與本地直發比價（ratio 勝出與被 ratio 擋下）、
       allow_reposition_piggyback_cargo 首段順路帶貨、same_owner_reservation_only 同業主預留避撞、
       淺港駁船時間／費用雙扣分翻轉選線，以及傳統模式 Step 6 空船調度與連續空跑計數。
    6. end_to_end_docked_lifecycle：多 tick 停港閉環（錯開等待 -> 到港統銷含急單優先與市場溢流 ->
       常規保養 <=70% 含周轉底線 -> L4C READY_FOR_PICKUP 領船補齊 min_crew 與重置視窗 -> 出航），
       完整驗證無狀態 accounting_events、shipbuilding_consumed_delta、帳本與全球貨物雙重守恆。
    7. real_world_16city_crosscheck：實際載入 16 城世界快照與航圖（推進 3 日市場演化後擷取），
       涵蓋母港商／自由海商／深淺吃水多船型於停港總入口 handle_docked_trader_fleet 的全圖 0 誤差對齊驗證。
- 第二層（`--cross-check` 對照冷凍版 Python `silver_sim.trader_ai.TrampTraderAI`）：
  以相同初始狀態與對齊排程實跑冷凍版 Python，統計全部單元與 16 城實盤之動作、目的港與定量吻合率。
"""

from __future__ import annotations

import argparse
from collections.abc import Iterable, Mapping
from dataclasses import replace
from fractions import Fraction
import json
from pathlib import Path
import sys
from typing import Any, cast

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from scripts.godot_golden_m2 import aid
from scripts.godot_golden_m4b_liner_expansion import (
    MIN_VOYAGE_TICKS,
    MONEY_SCALE,
    PORT_MIN_STAY_TICKS,
    QTY_SCALE,
    TICKS_PER_DAY,
    BaseWorldTemplates,
    WorldRig,
    _TraderAIAccounting,
    _build_4port_world,
    _complete_sb_order_physically,
    _load_templates,
    _world_spec_json,
    frac_int_pair,
    serialize_mandate,
)
from scripts.godot_golden_m4b_planner import (
    SCREEN_DAYS_SCALE,
    SCREEN_SPACE_SCALE,
    _IntIntelCache,
    bf_pair,
    fast_screen_route_int,
    hash_seed_u62,
    make_rng,
    pick_weighted_index_bigfrac,
    rng_shuffle_inplace,
)
from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    CargoLotAge,
    Fleet,
    FleetRegistry,
    Ship,
    resolve_good_cargo_space,
    snapshot_global_goods,
    verify_global_goods_conservation,
)
from silver_sim.harbor_lighterage import (
    HarborDepth,
    HarborLighterageManager,
    PortHarborSpec,
)
from silver_sim.hull_repair import HullRepairManager, PortShipyard
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.sea_chart import RouteNotFoundError, compute_voyage_ticks
from silver_sim.shipbuilding import ShipyardTier
from silver_sim.simulation import SingleCitySimulation
from silver_sim.trader_advisor import FleetMandate
from silver_sim.trader_ai import (
    EXACT_SHORTLIST_SIZE,
    ROUND_TRIP_SHORTLIST_SIZE,
    CityMarketIntel,
    PlannedTradeRoute,
    TrampTraderAI,
    _build_projected_intel_maps,
    _clone_intel_with_stock_deltas,
    capture_live_city_intel,
    plan_trade_route,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import build_world_from_data, load_world_data

OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4b_trader_dispatch.json"
SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
HULL_SCALE = 100


# ================================================================ 共用序列化與純整數工具

def round_half_even_micro(sp_f: Fraction) -> int:
    scaled = sp_f * SCREEN_SPACE_SCALE
    q, r = divmod(scaled.numerator, scaled.denominator)
    twice_r = r * 2
    if twice_r > scaled.denominator or (twice_r == scaled.denominator and q % 2 == 1):
        q += 1
    return max(1, q)


def round_space_micro_map(world: MultiCityWorld) -> dict[str, int]:
    return {
        str(gid): round_half_even_micro(sp)
        for gid, sp in world.config.per_good_cargo_spaces.items()
    }


def _serialize_fleet_state(fl: Fleet, qty_scale: int) -> dict[str, Any]:
    cargo_out: dict[str, Any] = {}
    goods_out: dict[str, int] = {}
    for gid in sorted(fl.cargo_hold.list_active_goods()):
        q_raw = fl.cargo_hold.quantity_of(gid).raw
        goods_out[gid] = q_raw
        if q_raw > 0:
            age = fl.cargo_hold.lot_age_of(gid)
            cargo_out[gid] = {
                "qty_raw": q_raw,
                "total_cost_raw": fl.cargo_hold.total_cost_of(gid).raw,
                "ex_tax_cost_raw": fl.cargo_hold.ex_tax_cost_raw_of(gid),
                "hops_held": age.hops_held if age is not None else 0,
                "first_loaded_tick": age.first_loaded_tick if age is not None else 0,
            }
    return {
        "fleet_id": fl.fleet_id,
        "status": fl.status.value,
        "current_port_id": fl.current_port_id,
        "arrived_tick": fl.arrived_tick,
        "repair_complete_tick": fl.repair_complete_tick,
        "destination": (
            fl.voyage.route.destination_port_id if fl.voyage is not None else None
        ),
        "eta_tick": (
            (fl.voyage.departed_tick + fl.voyage.eta_ticks)
            if fl.voyage is not None
            else None
        ),
        "ships_hull_raw": [[s.ship_id, s.effective_hull_raw] for s in fl.ships],
        "cargo": cargo_out,
        "total_goods_raw": goods_out,
        "qty_scale": qty_scale,
    }


def _serialize_ai_maps(ai: TrampTraderAI) -> dict[str, Any]:
    planned_returns: dict[str, Any] = {}
    for fid in sorted(ai._planned_returns.keys()):
        home_id, src_id, qtys = ai._planned_returns[fid]
        planned_returns[fid] = [
            home_id,
            src_id,
            {g: int(q.raw if isinstance(q, Quantity) else q) for g, q in sorted(qtys.items())},
        ]
    planned_repo: dict[str, Any] = {}
    for fid in sorted(ai._planned_reposition_buys.keys()):
        sell_id, buy_id, qtys = ai._planned_reposition_buys[fid]
        planned_repo[fid] = [
            sell_id,
            buy_id,
            {g: int(q.raw if isinstance(q, Quantity) else q) for g, q in sorted(qtys.items())},
        ]
    forced_liq: dict[str, list[str]] = {
        fid: sorted(gs)
        for fid, gs in sorted(ai._forced_liquidation_goods.items())
        if gs
    }
    return {
        "planned_returns": planned_returns,
        "planned_reposition_buys": planned_repo,
        "forced_liquidation_goods": forced_liq,
        "away_hops": {k: int(v) for k, v in sorted(ai._away_hops.items())},
    }


def _serialize_telemetry(ai: TrampTraderAI, fleet_ids: Iterable[str]) -> dict[str, Any]:
    tel = ai.telemetry
    ft_snap = ai.fleet_telemetry_snapshot()
    per_fleet: dict[str, Any] = {}
    for fid in sorted(fleet_ids):
        fs = ft_snap.get(fid)
        if fs is None:
            continue
        per_fleet[fid] = {
            "trade_dispatches": fs.trade_dispatches,
            "empty_reposition_dispatches": fs.empty_reposition_dispatches,
            "stop_loss_local_liquidations": fs.stop_loss_local_liquidations,
            "stop_loss_relocation_dispatches": fs.stop_loss_relocation_dispatches,
            "home_arrivals": fs.home_arrivals,
            "total_departures": fs.total_departures,
            "reposition_piggyback_dispatches": fs.reposition_piggyback_dispatches,
            "chained_empty_repositions": fs.chained_empty_repositions,
            "buy_order_deliveries": fs.buy_order_deliveries,
            "buy_order_delivered_qty_raw": fs.buy_order_delivered_qty_raw,
            "expected_trade_profit_raw_total": fs.expected_trade_profit_raw_total,
            "stop_loss_local_sold_qty_raw": fs.stop_loss_local_sold_qty_raw,
            "stop_loss_relocation_qty_raw": fs.stop_loss_relocation_qty_raw,
            "top_k_dispersed_dispatches": fs.top_k_dispersed_dispatches,
            "preventive_restock_dispatches": fs.preventive_restock_dispatches,
            "roamer_trade_dispatches": fs.roamer_trade_dispatches,
            "roamer_stop_loss_local_liquidations": fs.roamer_stop_loss_local_liquidations,
            "roamer_stop_loss_local_sold_qty_raw": fs.roamer_stop_loss_local_sold_qty_raw,
            "goods_bought_qty_raw": fs.goods_bought_qty_raw,
            "goods_sold_qty_raw": fs.goods_sold_qty_raw,
        }
    return {
        "global": {
            "decision_evaluations": tel.decision_evaluations,
            "idle_cooldown_skips": tel.idle_cooldown_skips,
            "quick_reject_skips": tel.quick_reject_skips,
            "trade_dispatches": tel.trade_dispatches,
            "reposition_dispatches": tel.reposition_dispatches,
            "stop_loss_local_liquidations": tel.stop_loss_local_liquidations,
            "stop_loss_relocation_dispatches": tel.stop_loss_relocation_dispatches,
            "buy_order_deliveries": tel.buy_order_deliveries,
            "ships_added": tel.ships_added,
            "crew_added": tel.crew_added,
            "stop_loss_local_sold_qty_raw": tel.stop_loss_local_sold_qty_raw,
            "stop_loss_relocation_qty_raw": tel.stop_loss_relocation_qty_raw,
            "expected_trade_profit_raw_total": tel.expected_trade_profit_raw_total,
            "top_k_dispersed_dispatches": tel.top_k_dispersed_dispatches,
            "preventive_restock_dispatches": tel.preventive_restock_dispatches,
            "roamer_trade_dispatches": tel.roamer_trade_dispatches,
            "roamer_stop_loss_local_liquidations": tel.roamer_stop_loss_local_liquidations,
            "roamer_stop_loss_local_sold_qty_raw": tel.roamer_stop_loss_local_sold_qty_raw,
        },
        "fleets": per_fleet,
    }


def _ledger_conserved(world: MultiCityWorld) -> bool:
    world.ledger.assert_conservation()
    return True


def _snapshot_wh_and_fleets(
    world: MultiCityWorld,
    extra_warehouses: Iterable[Warehouse] = (),
) -> dict[str, Quantity]:
    all_whs: list[Warehouse] = [
        world.get_city(cid).city_warehouse for cid in world.list_city_ids()
    ]
    all_whs.extend(extra_warehouses)
    return snapshot_global_goods(
        warehouses=all_whs,
        fleets=world.fleet_registry.list_fleets(),
        qty_scale=world.config.qty_scale,
    )


# ================================================================ 純整數參考 AI（Layer-1 0 誤差黃金基準）

class PureIntRefTraderAI(TrampTraderAI):
    """對齊 godot/core/shipping/trader_ai.gd 的純整數參考實作（100% 零 float）。

    僅以 `fast_screen_route_int` + `Fraction` 與方案 2R-1 RNG/BigFrac 抽籤覆寫冷凍版 Python 之 float 初篩與
    PRNG 入口，其餘執行、狀態機與會計完全複用冷凍版 `silver_sim` 核心，並供 `--cross-check` 同場對比冷凍版 Python。
    """

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        self._injected_dispersion_picks: dict[str, int] = {}

    def set_dispersion_picks(self, picks: Mapping[str, int]) -> None:
        self._injected_dispersion_picks = {str(k): int(v) for k, v in picks.items()}

    def _ensure_initial_stagger_schedule(
        self, world: MultiCityWorld, current_tick: int
    ) -> None:
        if self._initial_stagger_initialized:
            return
        self._initial_stagger_initialized = True
        max_ticks = self._config.initial_stagger_max_ticks
        if max_ticks <= 1:
            return
        rng = make_rng(self._config.initial_stagger_seed)
        by_port: dict[str, list[Fleet]] = {}
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            if fl.current_port_id is None:
                continue
            by_port.setdefault(fl.current_port_id, []).append(fl)
        for pid in sorted(by_port.keys()):
            pool = list(range(max_ticks))
            rng_shuffle_inplace(rng, pool)
            for idx, fl in enumerate(by_port[pid]):
                if idx > 0 and idx % max_ticks == 0:
                    rng_shuffle_inplace(rng, pool)
                self._initial_start_tick[fl.fleet_id] = (
                    current_tick + pool[idx % max_ticks]
                )

    def _select_dispersed_candidate_index(
        self,
        *,
        fleet_id: str,
        port_id: str,
        current_tick: int,
        salt: str,
        scores: list[Fraction],
    ) -> tuple[int, bool]:
        if (
            not self._config.enable_top_k_route_dispersion
            or self._config.dispersion_top_k <= 1
            or len(scores) <= 1
        ):
            return (0, False)
        best_score = scores[0]
        if best_score <= 0:
            return (0, False)
        min_score = best_score * self._config.dispersion_score_min_ratio
        eligible = [
            idx
            for idx in range(min(len(scores), self._config.dispersion_top_k))
            if scores[idx] >= min_score
        ]
        if len(eligible) <= 1:
            return (0, False)

        pick_key = f"{salt}|{fleet_id}|{port_id}|{current_tick}"
        if pick_key in self._injected_dispersion_picks:
            inj = self._injected_dispersion_picks[pick_key]
            if 0 <= inj < len(scores) and inj in eligible:
                return (inj, inj != 0)

        seed_text = f"{self._config.initial_stagger_seed}|{pick_key}"
        seed_int = hash_seed_u62(seed_text)
        rng = make_rng(seed_int)
        chosen = pick_weighted_index_bigfrac(rng, scores, eligible)
        if chosen < 0:
            return (0, False)
        return (chosen, chosen != 0)

    def _has_profitable_export_from_port(
        self,
        *,
        world: MultiCityWorld,
        port_id: str,
        good_id: str,
        all_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        if port_id not in all_intel:
            return False
        local_intel = all_intel[port_id]
        local_buy_gross = local_intel.current_price(good_id) * local_intel._k_buy
        if local_buy_gross <= 0:
            return False
        for dest_id, dest_intel in all_intel.items():
            if dest_id == port_id:
                continue
            dest_orders = dest_intel.buy_orders_of(good_id)
            if dest_intel.consumption_of(good_id) <= 0 and not dest_orders:
                continue
            try:
                world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            dest_sell_top = dest_intel.current_price(good_id)
            if dest_orders:
                ord_px = dest_orders[0].effective_unit_price
                if ord_px > dest_sell_top:
                    dest_sell_top = ord_px
            if dest_sell_top * dest_intel._k_sell > local_buy_gross:
                return True
        return False

    def _find_best_outbound_plan_with_rank(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        origin_intel_map: Mapping[str, CityMarketIntel],
        dest_intel_map: Mapping[str, CityMarketIntel],
        apply_home_priority: bool,
    ) -> tuple[PlannedTradeRoute, Fraction, bool, bool] | None:
        if port_id not in origin_intel_map:
            return None
        origin_intel = origin_intel_map[port_id]
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        money_scale = world.config.money_scale
        proj_ratio = self._config.voyage_consumption_projection_ratio
        home_id = fleet.home_port_id
        eff_speed = world.fleet_effective_speed(fleet)

        reachable: list[tuple[str, int]] = []
        for dest_id in world.list_city_ids():
            if dest_id == port_id or dest_id not in dest_intel_map:
                continue
            try:
                sea_route = world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            travel_ticks = compute_voyage_ticks(
                sea_route.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            if self._leftover_would_expire_en_route(max_leftover_age, travel_ticks):
                continue
            reachable.append((dest_id, travel_ticks))

        if not reachable:
            return None

        shortlist_size = (
            self._advisor_config.roamer_exact_shortlist_size
            if self._advisor_config is not None and self._advisor_config.enabled
            else EXACT_SHORTLIST_SIZE
        )
        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        if len(reachable) <= shortlist_size:
            shortlisted = reachable
            count_qr_in_exact = True
        else:
            rem_micro = (remaining_space.numerator * SCREEN_SPACE_SCALE) // remaining_space.denominator
            per_good_micro = round_space_micro_map(world)
            def_sp_micro = round_half_even_micro(world.config.default_good_cargo_space)
            orig_cache = _IntIntelCache(origin_intel)
            scored: list[tuple[Fraction, int, str]] = []
            for dest_id, travel_ticks in reachable:
                lt_ext, lt_fee_raw = self._lighterage_penalty_for(world, fleet, dest_id)
                v_days_s = (
                    (travel_ticks * SCREEN_DAYS_SCALE * proj_ratio.numerator)
                    // (tpd * proj_ratio.denominator)
                    if proj_ratio > 0
                    else 0
                )
                est_net_raw, qr, est_buys, est_left_sold = fast_screen_route_int(
                    origin_cache=orig_cache,
                    dest_cache=_IntIntelCache(dest_intel_map[dest_id]),
                    remaining_space_micro=rem_micro,
                    available_cash_raw=available_cash.raw,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_micro=per_good_micro,
                    default_space_micro=def_sp_micro,
                    leftover_goods=leftovers,
                    config=self._config,
                    voyage_days_scaled=v_days_s,
                )
                self._quick_reject_skips += qr
                est_eff_raw = est_net_raw - lt_fee_raw
                if est_eff_raw > 0:
                    denom = travel_ticks + stay + lt_ext
                    conf = self._freshness_confidence_multiplier(
                        dest_intel_map[dest_id], current_tick, tpd
                    )
                    rank = (Fraction(est_eff_raw, money_scale) * conf) / Fraction(denom, 1)
                    delivered = set(est_buys.keys()) | set(est_left_sold.keys())
                    if has_burn:
                        rank *= self._route_burn_multiplier(
                            fleet, dest_id, delivered, current_tick
                        )
                    if apply_home_priority and home_id is not None and dest_id == home_id:
                        v_days = Fraction(travel_ticks, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                        mult_s, _ = self._home_port_priority_multiplier(
                            dest_intel_map[dest_id],
                            delivered,
                            urgent_voyage_days=v_days,
                            arrival_voyage_days=Fraction(travel_ticks, tpd),
                        )
                        rank *= mult_s
                    scored.append((rank, travel_ticks, dest_id))
            if not scored:
                return None
            scored.sort(key=lambda r: (-r[0], r[1], r[2]))
            shortlisted = [(dest_id, tt) for _, tt, dest_id in scored[:shortlist_size]]
            count_qr_in_exact = False

        exact_cands: list[
            tuple[tuple[Fraction, Fraction, int, int], Fraction, PlannedTradeRoute, bool]
        ] = []
        for dest_id, travel_ticks in shortlisted:
            lt_ext, lt_fee_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            plan = plan_trade_route(
                origin_intel=origin_intel,
                dest_intel=dest_intel_map[dest_id],
                travel_ticks=travel_ticks,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext,
                dest_lighterage_fee_raw=lt_fee_raw,
            )
            if count_qr_in_exact:
                self._quick_reject_skips += plan.quick_rejects
            if not plan.qualifies:
                continue
            conf_exact = self._freshness_confidence_multiplier(
                dest_intel_map[dest_id], current_tick, tpd
            )
            rank_score = plan.score_per_tick * conf_exact
            if has_burn:
                delivered_g = {g for g, _ in plan.buy_quantities} | {
                    g for g, _ in plan.dest_leftover_sold
                }
                rank_score *= self._route_burn_multiplier(
                    fleet, dest_id, delivered_g, current_tick
                )
            is_prev_restock = False
            if apply_home_priority and home_id is not None and dest_id == home_id:
                delivered_ex = {g for g, _ in plan.buy_quantities} | {
                    g for g, _ in plan.dest_leftover_sold
                }
                v_days_ex = Fraction(travel_ticks, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult_ex, is_prev_restock = self._home_port_priority_multiplier(
                    dest_intel_map[dest_id],
                    delivered_ex,
                    urgent_voyage_days=v_days_ex,
                    arrival_voyage_days=Fraction(travel_ticks, tpd),
                )
                rank_score *= mult_ex
            cand_key = (
                rank_score,
                plan.score_per_tick,
                plan.expected_net_profit.raw - lt_fee_raw,
                -plan.travel_ticks,
            )
            exact_cands.append((cand_key, rank_score, plan, is_prev_restock))

        if not exact_cands:
            return None
        exact_cands.sort(key=lambda c: c[0], reverse=True)
        chosen_idx, was_dispersed = self._select_dispersed_candidate_index(
            fleet_id=fleet.fleet_id,
            port_id=port_id,
            current_tick=current_tick,
            salt="outbound",
            scores=[c[1] for c in exact_cands],
        )
        _, chosen_rank, chosen_plan, chosen_prev_restock = exact_cands[chosen_idx]
        return (chosen_plan, chosen_rank, was_dispersed, chosen_prev_restock)

    def _find_best_reposition_candidate(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        buy_intel_map: Mapping[str, CityMarketIntel],
        sell_intel_map: Mapping[str, CityMarketIntel],
        fixed_final_dest_id: str | None = None,
        apply_home_priority: bool = False,
    ) -> tuple[str, str, PlannedTradeRoute, Fraction, bool] | None:
        total_capacity = fleet.total_cargo_capacity
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        city_ids = world.list_city_ids()
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        money_scale = world.config.money_scale
        proj_ratio = self._config.voyage_consumption_projection_ratio
        home_id = fleet.home_port_id
        eff_speed = world.fleet_effective_speed(fleet)

        repo_pairs: list[tuple[str, int, str, int]] = []
        for x_id in city_ids:
            if x_id == port_id or x_id not in buy_intel_map:
                continue
            try:
                route_hx = world.sea_chart.shortest_route(port_id, x_id)
            except RouteNotFoundError:
                continue
            t_hx = compute_voyage_ticks(
                route_hx.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            y_candidates: tuple[str, ...] = (
                (fixed_final_dest_id,) if fixed_final_dest_id is not None else city_ids
            )
            for y_id in y_candidates:
                if y_id == x_id or y_id not in sell_intel_map:
                    continue
                try:
                    route_xy = world.sea_chart.shortest_route(x_id, y_id)
                except RouteNotFoundError:
                    continue
                t_xy = compute_voyage_ticks(
                    route_xy.total_distance_cells,
                    eff_speed,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
                repo_pairs.append((x_id, t_hx, y_id, t_xy))

        if not repo_pairs:
            return None

        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        if len(repo_pairs) <= EXACT_SHORTLIST_SIZE:
            shortlisted_repo = repo_pairs
            count_qr_in_exact = True
        else:
            cap_micro = (total_capacity.numerator * SCREEN_SPACE_SCALE) // total_capacity.denominator
            per_good_micro = round_space_micro_map(world)
            def_sp_micro = round_half_even_micro(world.config.default_good_cargo_space)
            buy_caches = {x_id: _IntIntelCache(buy_intel_map[x_id]) for x_id in buy_intel_map}
            sell_caches = {y_id: _IntIntelCache(sell_intel_map[y_id]) for y_id in sell_intel_map}
            active_repo_pairs = repo_pairs
            from silver_sim.trader_ai import (
                REPO_PRUNE_TOP_PAIRS,
                _bf_floor_mul_int,
                _eval_int_knots_py,
                _intel_buy_orders_s,
                _intel_daily_sub,
                _intel_drawdown_sub,
                _intel_k_buy_s,
                _intel_k_sell_s,
                _intel_knots_s,
                _intel_spot_s,
                SCREEN_RATE_EXTRA,
            )
            if (
                bool(getattr(self._config, "perf_enabled", False))
                and bool(getattr(self._config, "perf_enable_fast_candidate_pruning", False))
                and len(repo_pairs) > REPO_PRUNE_TOP_PAIRS
            ):
                max_t_xy_by_y: dict[str, int] = {}
                for _, _, y_k, t_k in repo_pairs:
                    if y_k not in max_t_xy_by_y or t_k > max_t_xy_by_y[y_k]:
                        max_t_xy_by_y[y_k] = t_k
                qty_sc_p = world.config.qty_scale
                days_mul_p = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
                has_proj = proj_ratio.numerator > 0
                x_items_map: dict[str, list[tuple[str, int, int, int]]] = {}
                x_ka_map: dict[str, int] = {}
                y_top_map: dict[str, dict[str, int]] = {}
                y_kb_map: dict[str, int] = {}
                ub_cands: list[tuple[int, int, str, int, str, int]] = []
                for xp, t_hx_p, yp, t_xy_p in repo_pairs:
                    if xp not in x_items_map:
                        xi = buy_intel_map[xp]
                        x_list: list[tuple[str, int, int, int]] = []
                        for gx in xi.list_tradable_goods():
                            sax = xi.stock_of(gx).raw
                            if sax > 0:
                                pax = _intel_spot_s(xi, gx)
                                uspx = per_good_micro.get(gx, def_sp_micro)
                                sp_cap_x = min(cap_micro, (sax * uspx) // qty_sc_p)
                                if sp_cap_x > 0:
                                    x_list.append((gx, pax, uspx, sp_cap_x))
                        x_items_map[xp] = x_list
                        x_ka_map[xp] = _intel_k_buy_s(xi)
                    x_list_p = x_items_map[xp]
                    if not x_list_p:
                        continue
                    if yp not in y_top_map:
                        yi = sell_intel_map[yp]
                        kb_y = _intel_k_sell_s(yi)
                        y_kb_map[yp] = kb_y
                        y_dict: dict[str, int] = {}
                        if kb_y > 0:
                            max_v_s = (
                                _bf_floor_mul_int(Fraction(max_t_xy_by_y[yp] * SCREEN_DAYS_SCALE, tpd) * proj_ratio, 1)
                                if has_proj
                                else 0
                            )
                            for gy in yi.list_tradable_goods():
                                sby = yi.stock_of(gy).raw
                                sby_min = sby
                                if has_proj and max_v_s > 0:
                                    ddy = _intel_drawdown_sub(yi, gy)
                                    if ddy > 0:
                                        sby_min = max(0, sby - (ddy * max_v_s) // days_mul_p)
                                pby = _intel_spot_s(yi, gy)
                                if sby_min != sby and yi._is_five_band:  # noqa: SLF001
                                    pby = _eval_int_knots_py(_intel_knots_s(yi, gy), _intel_daily_sub(yi, gy), sby_min)
                                ord_y = _intel_buy_orders_s(yi, gy)
                                if ord_y and ord_y[0][1] > pby:
                                    pby = ord_y[0][1]
                                y_dict[gy] = pby
                        y_top_map[yp] = y_dict
                    kb_yp = y_kb_map[yp]
                    if kb_yp <= 0:
                        continue
                    ka_xp = x_ka_map[xp]
                    y_d_p = y_top_map[yp]
                    best_ub_total = 0
                    for gid_p, pa_p, usp_raw, sp_cap_p in x_list_p:
                        if gid_p not in y_d_p:
                            continue
                        pb_p = y_d_p[gid_p]
                        diff_p = pb_p * kb_yp - pa_p * ka_xp
                        if diff_p > 0:
                            usp_p = usp_raw if usp_raw > 1 else 1
                            g_ub = (diff_p * sp_cap_p) // usp_p
                            if g_ub > best_ub_total:
                                best_ub_total = g_ub
                    if best_ub_total > 0:
                        tot_tp = max(1, t_hx_p + stay + t_xy_p + stay)
                        ub_rate = best_ub_total // tot_tp
                        ub_cands.append((ub_rate, tot_tp, xp, t_hx_p, yp, t_xy_p))
                if not ub_cands:
                    return None
                ub_cands.sort(key=lambda r: (-r[0], r[1], r[2], r[4]))
                active_repo_pairs = [
                    (r[2], r[3], r[4], r[5]) for r in ub_cands[:REPO_PRUNE_TOP_PAIRS]
                ]
            scored_repo: list[tuple[Fraction, int, str, int, str, int]] = []
            for x_id, t_hx, y_id, t_xy in active_repo_pairs:
                lt_ext_hx, lt_fee_hx_raw = self._lighterage_penalty_for(world, fleet, x_id)
                lt_ext_xy, lt_fee_xy_raw = self._lighterage_penalty_for(world, fleet, y_id)
                v_xy_s = (
                    (t_xy * SCREEN_DAYS_SCALE * proj_ratio.numerator)
                    // (tpd * proj_ratio.denominator)
                    if proj_ratio > 0
                    else 0
                )
                est_net_raw, qr, est_buys, _ = fast_screen_route_int(
                    origin_cache=buy_caches[x_id],
                    dest_cache=sell_caches[y_id],
                    remaining_space_micro=cap_micro,
                    available_cash_raw=max(0, available_cash.raw - lt_fee_hx_raw),
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_micro=per_good_micro,
                    default_space_micro=def_sp_micro,
                    leftover_goods=None,
                    config=self._config,
                    voyage_days_scaled=v_xy_s,
                )
                self._quick_reject_skips += qr
                est_eff_raw = est_net_raw - lt_fee_hx_raw - lt_fee_xy_raw
                if est_eff_raw > 0:
                    tot_t = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
                    conf_repo = min(
                        self._freshness_confidence_multiplier(buy_intel_map[x_id], current_tick, tpd),
                        self._freshness_confidence_multiplier(sell_intel_map[y_id], current_tick, tpd),
                    )
                    rank = (Fraction(est_eff_raw, money_scale) * conf_repo) / Fraction(tot_t, 1)
                    if has_burn:
                        rank *= self._route_burn_multiplier(
                            fleet, y_id, sorted(est_buys.keys()), current_tick
                        )
                    if apply_home_priority and home_id is not None and y_id == home_id:
                        v_xy_days = Fraction(t_xy, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                        mult_s, _ = self._home_port_priority_multiplier(
                            sell_intel_map[y_id],
                            sorted(est_buys.keys()),
                            urgent_voyage_days=v_xy_days,
                            arrival_voyage_days=Fraction(t_hx + stay + lt_ext_hx + t_xy, tpd),
                        )
                        rank *= mult_s
                    scored_repo.append((rank, tot_t, x_id, t_hx, y_id, t_xy))
            if not scored_repo:
                return None
            scored_repo.sort(key=lambda r: (-r[0], r[1], r[2], r[3], r[4], r[5]))
            shortlisted_repo = [
                (x_id, t_hx, y_id, t_xy)
                for _, _, x_id, t_hx, y_id, t_xy in scored_repo[:EXACT_SHORTLIST_SIZE]
            ]
            count_qr_in_exact = False

        best_x: str | None = None
        best_y: str | None = None
        best_plan_xy: PlannedTradeRoute | None = None
        best_rank_score = Fraction(0)
        best_prev_restock = False
        best_key: tuple[Fraction, Fraction, int, int] | None = None
        for x_id, t_hx, y_id, t_xy in shortlisted_repo:
            lt_ext_hx, lt_fee_hx_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xy, lt_fee_xy_raw = self._lighterage_penalty_for(world, fleet, y_id)
            avail_cash_x = Money(raw=max(0, available_cash.raw - lt_fee_hx_raw), scale=money_scale)
            plan_xy = plan_trade_route(
                origin_intel=buy_intel_map[x_id],
                dest_intel=sell_intel_map[y_id],
                travel_ticks=t_xy,
                remaining_cargo_space=total_capacity,
                available_cash=avail_cash_x,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=None,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_xy,
                dest_lighterage_fee_raw=lt_fee_xy_raw,
            )
            if count_qr_in_exact:
                self._quick_reject_skips += plan_xy.quick_rejects
            if not plan_xy.qualifies:
                continue
            eff_repo_net_raw = plan_xy.expected_net_profit.raw - lt_fee_xy_raw - lt_fee_hx_raw
            if eff_repo_net_raw <= 0:
                continue
            total_ticks = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
            raw_repo_score = Fraction(eff_repo_net_raw, money_scale) / Fraction(total_ticks, 1)
            conf_repo_ex = min(
                self._freshness_confidence_multiplier(buy_intel_map[x_id], current_tick, tpd),
                self._freshness_confidence_multiplier(sell_intel_map[y_id], current_tick, tpd),
            )
            rank_score = raw_repo_score * conf_repo_ex
            if has_burn:
                rank_score *= self._route_burn_multiplier(
                    fleet, y_id, [g for g, _ in plan_xy.buy_quantities], current_tick
                )
            is_prev_restock = False
            if apply_home_priority and home_id is not None and y_id == home_id:
                v_xy_days_ex = Fraction(t_xy, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult_ex, is_prev_restock = self._home_port_priority_multiplier(
                    sell_intel_map[y_id],
                    [g for g, _ in plan_xy.buy_quantities],
                    urgent_voyage_days=v_xy_days_ex,
                    arrival_voyage_days=Fraction(t_hx + stay + lt_ext_hx + t_xy, tpd),
                )
                rank_score *= mult_ex
            cand_key = (rank_score, raw_repo_score, eff_repo_net_raw, -total_ticks)
            if best_key is None or cand_key > best_key:
                best_x = x_id
                best_y = y_id
                best_plan_xy = plan_xy
                best_rank_score = rank_score
                best_prev_restock = is_prev_restock
                best_key = cand_key
        if best_x is None or best_y is None or best_plan_xy is None:
            return None
        return (best_x, best_y, best_plan_xy, best_rank_score, best_prev_restock)

    def _try_dispatch_home_port(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        home_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        sell_intel: Mapping[str, CityMarketIntel],
        future_buy_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        fid = fleet.fleet_id
        if home_id not in raw_intel or home_id not in sell_intel:
            return False
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        is_hold_empty = not leftovers
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        total_capacity = fleet.total_cargo_capacity
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio = self._config.voyage_consumption_projection_ratio
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale

        rem_micro = (remaining_space.numerator * SCREEN_SPACE_SCALE) // remaining_space.denominator
        cap_micro = (total_capacity.numerator * SCREEN_SPACE_SCALE) // total_capacity.denominator
        per_good_micro = round_space_micro_map(world)
        def_sp_micro = round_half_even_micro(world.config.default_good_cargo_space)

        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        eff_speed = world.fleet_effective_speed(fleet)
        home_raw_cache = _IntIntelCache(raw_intel[home_id])
        home_sell_cache = _IntIntelCache(sell_intel[home_id])

        scored_b: list[tuple[Fraction, int, str, int, int | None]] = []
        for dest_id in world.list_city_ids():
            if dest_id == home_id or dest_id not in sell_intel or dest_id not in future_buy_intel:
                continue
            try:
                r_hb = world.sea_chart.shortest_route(home_id, dest_id)
            except RouteNotFoundError:
                continue
            t_hb = compute_voyage_ticks(
                r_hb.total_distance_cells, eff_speed, min_voyage_ticks=world.config.min_voyage_ticks
            )
            if self._leftover_would_expire_en_route(max_leftover_age, t_hb):
                continue
            t_bh: int | None = None
            try:
                r_bh = world.sea_chart.shortest_route(dest_id, home_id)
                t_bh = compute_voyage_ticks(
                    r_bh.total_distance_cells, eff_speed, min_voyage_ticks=world.config.min_voyage_ticks
                )
            except RouteNotFoundError:
                t_bh = None

            lt_ext_hb, lt_fee_hb_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            lt_ext_bh, lt_fee_bh_raw = (
                self._lighterage_penalty_for(world, fleet, home_id)
                if t_bh is not None
                else (0, 0)
            )
            v_hb_s = (
                (t_hb * SCREEN_DAYS_SCALE * proj_ratio.numerator) // (tpd * proj_ratio.denominator)
                if proj_ratio > 0
                else 0
            )
            est_out_raw, qr1, est_out_buys, est_out_left = fast_screen_route_int(
                origin_cache=home_raw_cache,
                dest_cache=_IntIntelCache(sell_intel[dest_id]),
                remaining_space_micro=rem_micro,
                available_cash_raw=available_cash.raw,
                unlimited_cash=unlimited_cash,
                per_good_spaces_micro=per_good_micro,
                default_space_micro=def_sp_micro,
                leftover_goods=leftovers,
                config=self._config,
                voyage_days_scaled=v_hb_s,
            )
            self._quick_reject_skips += qr1
            est_out_eff_raw = est_out_raw - lt_fee_hb_raw
            out_ok = est_out_eff_raw > 0

            est_ret_leg_eff_raw = 0
            ret_alloc: dict[str, int] = {}
            ret_proj_t = 0
            if t_bh is not None:
                ret_proj_t = t_hb + stay + lt_ext_hb + t_bh
                v_ret_s = (
                    (ret_proj_t * SCREEN_DAYS_SCALE * proj_ratio.numerator) // (tpd * proj_ratio.denominator)
                    if proj_ratio > 0
                    else 0
                )
                est_ret_raw, qr2, ret_alloc, _ = fast_screen_route_int(
                    origin_cache=_IntIntelCache(future_buy_intel[dest_id]),
                    dest_cache=home_sell_cache,
                    remaining_space_micro=cap_micro,
                    available_cash_raw=max(0, available_cash.raw + (est_out_eff_raw if out_ok else -lt_fee_hb_raw)),
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_micro=per_good_micro,
                    default_space_micro=def_sp_micro,
                    leftover_goods=None,
                    config=self._config,
                    voyage_days_scaled=v_ret_s,
                )
                self._quick_reject_skips += qr2
                est_ret_leg_eff_raw = est_ret_raw - lt_fee_bh_raw
            ret_ok = (
                t_bh is not None
                and est_ret_leg_eff_raw > 0
                and (out_ok or (is_hold_empty and (est_ret_leg_eff_raw - lt_fee_hb_raw) > 0))
            )

            conf_b = self._freshness_confidence_multiplier(sell_intel[dest_id], current_tick, tpd)
            conf_ret_b = self._freshness_confidence_multiplier(future_buy_intel[dest_id], current_tick, tpd)
            burn_out = (
                self._route_burn_multiplier(
                    fleet, dest_id, set(est_out_buys.keys()) | set(est_out_left.keys()), current_tick
                )
                if (has_burn and out_ok)
                else Fraction(1, 1)
            )
            burn_ret = (
                self._route_burn_multiplier(fleet, home_id, sorted(ret_alloc.keys()), current_tick)
                if (has_burn and ret_ok)
                else Fraction(1, 1)
            )
            if ret_ok and t_bh is not None:
                ret_v_days = Fraction(ret_proj_t, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                ret_mult, _ = self._home_port_priority_multiplier(
                    sell_intel[home_id],
                    sorted(ret_alloc.keys()),
                    urgent_voyage_days=ret_v_days,
                    arrival_voyage_days=Fraction(ret_proj_t, tpd),
                )
                denom = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
                if out_ok:
                    num_f = (
                        Fraction(est_out_eff_raw, money_scale) * conf_b * burn_out
                        + Fraction(est_ret_leg_eff_raw, money_scale) * conf_ret_b * ret_mult * burn_ret
                    )
                else:
                    num_f = (
                        Fraction(est_ret_leg_eff_raw, money_scale) * conf_ret_b * ret_mult * burn_ret
                        - Fraction(lt_fee_hb_raw, money_scale)
                    )
                rank = num_f / Fraction(denom, 1)
                if rank > 0:
                    scored_b.append((rank, t_hb, dest_id, t_hb, t_bh))
            elif out_ok:
                rank = (Fraction(est_out_eff_raw, money_scale) * conf_b * burn_out) / Fraction(
                    t_hb + stay + lt_ext_hb, 1
                )
                scored_b.append((rank, t_hb, dest_id, t_hb, t_bh))

        if not scored_b:
            return False

        scored_b.sort(key=lambda r: (-r[0], r[1], r[2]))
        shortlisted = scored_b[:ROUND_TRIP_SHORTLIST_SIZE]

        candidates: list[
            tuple[tuple[Fraction, int, int], str, PlannedTradeRoute, PlannedTradeRoute | None, bool, bool]
        ] = []
        for _, _, dest_id, t_hb, t_bh in shortlisted:
            lt_ext_hb, lt_fee_hb_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            lt_ext_bh, lt_fee_bh_raw = (
                self._lighterage_penalty_for(world, fleet, home_id)
                if t_bh is not None
                else (0, 0)
            )
            out_plan = plan_trade_route(
                origin_intel=raw_intel[home_id],
                dest_intel=sell_intel[dest_id],
                travel_ticks=t_hb,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_hb,
                dest_lighterage_fee_raw=lt_fee_hb_raw,
            )
            ret_plan: PlannedTradeRoute | None = None
            sell_h_after = sell_intel[home_id]
            ret_proj_t_exact = 0
            if t_bh is not None and (out_plan.qualifies or is_hold_empty):
                ret_proj_t_exact = t_hb + stay + lt_ext_hb + t_bh
                if out_plan.qualifies:
                    h_deltas = {g: -q.raw for g, q in out_plan.buy_quantities}
                    sell_h_after = _clone_intel_with_stock_deltas(sell_intel[home_id], h_deltas)
                    b_deltas = {g: q.raw for g, q in out_plan.buy_quantities}
                    for g, q in out_plan.dest_leftover_sold:
                        b_deltas[g] = b_deltas.get(g, 0) + q.raw
                    b_after = _clone_intel_with_stock_deltas(future_buy_intel[dest_id], b_deltas)
                    cash_at_b = Money(
                        raw=max(
                            0,
                            available_cash.raw
                            + out_plan.expected_new_profit.raw
                            + out_plan.expected_leftover_sell_net_raw
                            - lt_fee_hb_raw,
                        ),
                        scale=money_scale,
                    )
                    sold_left_map = dict(out_plan.dest_leftover_sold)
                    unsold_space = Fraction(0)
                    for gid, (q_l, _, _) in leftovers.items():
                        sold_q = sold_left_map.get(gid, Quantity.zero(qty_scale))
                        rem_raw = max(0, q_l.raw - sold_q.raw)
                        if rem_raw > 0:
                            u_sp = resolve_good_cargo_space(
                                gid,
                                per_good_spaces=world.config.per_good_cargo_spaces,
                                default_space=world.config.default_good_cargo_space,
                            )
                            unsold_space += Quantity(raw=rem_raw, scale=qty_scale).to_fraction() * u_sp
                    ret_rem_space = max(Fraction(0), total_capacity - unsold_space)
                else:
                    b_after = future_buy_intel[dest_id]
                    cash_at_b = Money(raw=max(0, available_cash.raw - lt_fee_hb_raw), scale=money_scale)
                    ret_rem_space = total_capacity

                ret_plan = plan_trade_route(
                    origin_intel=b_after,
                    dest_intel=sell_h_after,
                    travel_ticks=t_bh,
                    remaining_cargo_space=ret_rem_space,
                    available_cash=cash_at_b,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=None,
                    config=self._config,
                    port_min_stay_ticks=stay,
                    ticks_per_day=tpd,
                    projection_ticks=ret_proj_t_exact,
                    dest_lighterage_extra_ticks=lt_ext_bh,
                    dest_lighterage_fee_raw=lt_fee_bh_raw,
                )

            conf_b = self._freshness_confidence_multiplier(sell_intel[dest_id], current_tick, tpd)
            conf_ret_b = self._freshness_confidence_multiplier(future_buy_intel[dest_id], current_tick, tpd)
            burn_out_ex = (
                self._route_burn_multiplier(
                    fleet,
                    dest_id,
                    {g for g, _ in out_plan.buy_quantities} | {g for g, _ in out_plan.dest_leftover_sold},
                    current_tick,
                )
                if (has_burn and out_plan.qualifies)
                else Fraction(1, 1)
            )
            burn_ret_ex = (
                self._route_burn_multiplier(
                    fleet, home_id, [g for g, _ in ret_plan.buy_quantities], current_tick
                )
                if (has_burn and ret_plan is not None and ret_plan.qualifies)
                else Fraction(1, 1)
            )
            is_empty_fetch = False
            is_prev_restock = False
            if out_plan.qualifies and ret_plan is not None and ret_plan.qualifies and t_bh is not None:
                ret_goods = tuple(g for g, _ in ret_plan.buy_quantities)
                ret_v_days_ex = Fraction(ret_proj_t_exact, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult, is_prev_restock = self._home_port_priority_multiplier(
                    sell_h_after,
                    ret_goods,
                    urgent_voyage_days=ret_v_days_ex,
                    arrival_voyage_days=Fraction(ret_proj_t_exact, tpd),
                )
                out_eff_raw = out_plan.expected_net_profit.raw - lt_fee_hb_raw
                ret_eff_raw = ret_plan.expected_net_profit.raw - lt_fee_bh_raw
                rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
                rank_score = (
                    Fraction(out_eff_raw, money_scale) * conf_b * burn_out_ex
                    + Fraction(ret_eff_raw, money_scale) * conf_ret_b * mult * burn_ret_ex
                ) / Fraction(rt_ticks, 1)
                total_net_raw = out_eff_raw + ret_eff_raw
            elif out_plan.qualifies:
                rank_score = out_plan.score_per_tick * conf_b * burn_out_ex
                total_net_raw = out_plan.expected_net_profit.raw - lt_fee_hb_raw
                rt_ticks = t_hb + stay + lt_ext_hb
                ret_plan = None
            elif (
                not out_plan.qualifies
                and is_hold_empty
                and ret_plan is not None
                and ret_plan.qualifies
                and t_bh is not None
            ):
                ret_eff_raw = ret_plan.expected_net_profit.raw - lt_fee_bh_raw
                total_net_raw = ret_eff_raw - lt_fee_hb_raw
                if total_net_raw <= 0:
                    continue
                ret_goods = tuple(g for g, _ in ret_plan.buy_quantities)
                ret_v_days_ex = Fraction(ret_proj_t_exact, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult, is_prev_restock = self._home_port_priority_multiplier(
                    sell_h_after,
                    ret_goods,
                    urgent_voyage_days=ret_v_days_ex,
                    arrival_voyage_days=Fraction(ret_proj_t_exact, tpd),
                )
                rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
                rank_score = (
                    Fraction(ret_eff_raw, money_scale) * conf_ret_b * mult * burn_ret_ex
                    - Fraction(lt_fee_hb_raw, money_scale)
                ) / Fraction(rt_ticks, 1)
                if rank_score <= 0:
                    continue
                is_empty_fetch = True
            else:
                continue

            key = (rank_score, total_net_raw, -rt_ticks)
            candidates.append((key, dest_id, out_plan, ret_plan, is_empty_fetch, is_prev_restock))

        if not candidates:
            return False
        candidates.sort(key=lambda c: c[0], reverse=True)
        chosen_idx, was_dispersed = self._select_dispersed_candidate_index(
            fleet_id=fid,
            port_id=home_id,
            current_tick=current_tick,
            salt="home_rt",
            scores=[c[0][0] for c in candidates],
        )
        _, chosen_dest, chosen_out, chosen_ret, is_empty_fetch, chosen_prev_restock = candidates[chosen_idx]
        if chosen_ret is not None and chosen_ret.buy_quantities:
            self._planned_returns[fid] = (home_id, chosen_dest, dict(chosen_ret.buy_quantities))
        if is_empty_fetch:
            self._depart_fleet_tracked(
                world=world,
                fleet=fleet,
                destination_port_id=chosen_dest,
                current_tick=current_tick,
                dispatch_kind="reposition",
                was_top_k_dispersed=was_dispersed,
                was_preventive_restock=chosen_prev_restock,
            )
            return True
        dispatched = self._execute_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=home_id,
            current_tick=current_tick,
            plan=chosen_out,
            was_top_k_dispersed=was_dispersed,
            was_preventive_restock=chosen_prev_restock,
        )
        if not dispatched:
            self._planned_returns.pop(fid, None)
        return dispatched

    def _try_dispatch_forced_2hop_return(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        home_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        sell_intel: Mapping[str, CityMarketIntel],
        future_buy_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        fid = fleet.fleet_id
        if port_id not in raw_intel or home_id not in sell_intel:
            return False
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        is_hold_empty = not leftovers
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        total_capacity = fleet.total_cargo_capacity
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio = self._config.voyage_consumption_projection_ratio
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale

        rem_micro = (remaining_space.numerator * SCREEN_SPACE_SCALE) // remaining_space.denominator
        cap_micro = (total_capacity.numerator * SCREEN_SPACE_SCALE) // total_capacity.denominator
        per_good_micro = round_space_micro_map(world)
        def_sp_micro = round_half_even_micro(world.config.default_good_cargo_space)

        conf_h = self._freshness_confidence_multiplier(sell_intel[home_id], current_tick, tpd)
        eff_speed = world.fleet_effective_speed(fleet)
        orig_cache = _IntIntelCache(raw_intel[port_id])
        home_sell_cache = _IntIntelCache(sell_intel[home_id])

        scored_x: list[tuple[Fraction, int, str, int, int]] = []
        for x_id in world.list_city_ids():
            if x_id == port_id or x_id == home_id or x_id not in sell_intel or x_id not in future_buy_intel:
                continue
            try:
                r_ax = world.sea_chart.shortest_route(port_id, x_id)
                r_xh = world.sea_chart.shortest_route(x_id, home_id)
            except RouteNotFoundError:
                continue
            t_ax = compute_voyage_ticks(
                r_ax.total_distance_cells, eff_speed, min_voyage_ticks=world.config.min_voyage_ticks
            )
            if self._leftover_would_expire_en_route(max_leftover_age, t_ax):
                continue
            t_xh = compute_voyage_ticks(
                r_xh.total_distance_cells, eff_speed, min_voyage_ticks=world.config.min_voyage_ticks
            )
            lt_ext_ax, lt_fee_ax_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xh, lt_fee_xh_raw = self._lighterage_penalty_for(world, fleet, home_id)

            v_ax_s = (
                (t_ax * SCREEN_DAYS_SCALE * proj_ratio.numerator) // (tpd * proj_ratio.denominator)
                if proj_ratio > 0
                else 0
            )
            est_ax_raw, qr1, _, _ = fast_screen_route_int(
                origin_cache=orig_cache,
                dest_cache=_IntIntelCache(sell_intel[x_id]),
                remaining_space_micro=rem_micro,
                available_cash_raw=available_cash.raw,
                unlimited_cash=unlimited_cash,
                per_good_spaces_micro=per_good_micro,
                default_space_micro=def_sp_micro,
                leftover_goods=leftovers,
                config=self._config,
                voyage_days_scaled=v_ax_s,
            )
            self._quick_reject_skips += qr1
            est_ax_eff_raw = est_ax_raw - lt_fee_ax_raw
            ax_ok = est_ax_eff_raw > 0
            if not ax_ok and not is_hold_empty:
                continue

            proj_t_xh = t_ax + stay + lt_ext_ax + t_xh
            v_xh_s = (
                (proj_t_xh * SCREEN_DAYS_SCALE * proj_ratio.numerator) // (tpd * proj_ratio.denominator)
                if proj_ratio > 0
                else 0
            )
            est_xh_raw, qr2, _, _ = fast_screen_route_int(
                origin_cache=_IntIntelCache(future_buy_intel[x_id]),
                dest_cache=home_sell_cache,
                remaining_space_micro=cap_micro,
                available_cash_raw=max(0, available_cash.raw + (est_ax_eff_raw if ax_ok else -lt_fee_ax_raw)),
                unlimited_cash=unlimited_cash,
                per_good_spaces_micro=per_good_micro,
                default_space_micro=def_sp_micro,
                leftover_goods=None,
                config=self._config,
                voyage_days_scaled=v_xh_s,
            )
            self._quick_reject_skips += qr2
            est_xh_eff_raw = est_xh_raw - lt_fee_xh_raw
            if est_xh_eff_raw > 0:
                tot_t = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
                conf_ax = self._freshness_confidence_multiplier(sell_intel[x_id], current_tick, tpd)
                conf_xh = min(
                    conf_h,
                    self._freshness_confidence_multiplier(future_buy_intel[x_id], current_tick, tpd),
                )
                ax_part = (
                    Fraction(est_ax_eff_raw, money_scale) * conf_ax
                    if ax_ok
                    else Fraction(-lt_fee_ax_raw, money_scale)
                )
                xh_part = Fraction(est_xh_eff_raw, money_scale) * conf_xh
                net_f = ax_part + xh_part
                if net_f > 0:
                    scored_x.append((net_f / Fraction(tot_t, 1), tot_t, x_id, t_ax, t_xh))

        if not scored_x:
            return False

        scored_x.sort(key=lambda r: (-r[0], r[1], r[2]))
        best: tuple[tuple[Fraction, int, int], str, PlannedTradeRoute | None, PlannedTradeRoute] | None = None
        for _, _, x_id, t_ax, t_xh in scored_x[:ROUND_TRIP_SHORTLIST_SIZE]:
            lt_ext_ax, lt_fee_ax_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xh, lt_fee_xh_raw = self._lighterage_penalty_for(world, fleet, home_id)
            plan_ax = plan_trade_route(
                origin_intel=raw_intel[port_id],
                dest_intel=sell_intel[x_id],
                travel_ticks=t_ax,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_ax,
                dest_lighterage_fee_raw=lt_fee_ax_raw,
            )
            if not plan_ax.qualifies and not is_hold_empty:
                continue

            if plan_ax.qualifies:
                x_deltas = {g: q.raw for g, q in plan_ax.buy_quantities}
                for g, q in plan_ax.dest_leftover_sold:
                    x_deltas[g] = x_deltas.get(g, 0) + q.raw
                x_after = _clone_intel_with_stock_deltas(future_buy_intel[x_id], x_deltas)
                cash_at_x = Money(
                    raw=max(
                        0,
                        available_cash.raw
                        + plan_ax.expected_new_profit.raw
                        + plan_ax.expected_leftover_sell_net_raw
                        - lt_fee_ax_raw,
                    ),
                    scale=money_scale,
                )
                sold_left = dict(plan_ax.dest_leftover_sold)
                unsold_sp = Fraction(0)
                for gid, (q_l, _, _) in leftovers.items():
                    sold_q = sold_left.get(gid, Quantity.zero(qty_scale))
                    rem_raw = max(0, q_l.raw - sold_q.raw)
                    if rem_raw > 0:
                        u_sp = resolve_good_cargo_space(
                            gid,
                            per_good_spaces=world.config.per_good_cargo_spaces,
                            default_space=world.config.default_good_cargo_space,
                        )
                        unsold_sp += Quantity(raw=rem_raw, scale=qty_scale).to_fraction() * u_sp
                xh_space = max(Fraction(0), total_capacity - unsold_sp)
            else:
                x_after = future_buy_intel[x_id]
                cash_at_x = Money(raw=max(0, available_cash.raw - lt_fee_ax_raw), scale=money_scale)
                xh_space = total_capacity

            plan_xh = plan_trade_route(
                origin_intel=x_after,
                dest_intel=sell_intel[home_id],
                travel_ticks=t_xh,
                remaining_cargo_space=xh_space,
                available_cash=cash_at_x,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=None,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                projection_ticks=t_ax + stay + lt_ext_ax + t_xh,
                dest_lighterage_extra_ticks=lt_ext_xh,
                dest_lighterage_fee_raw=lt_fee_xh_raw,
            )
            if not plan_xh.qualifies:
                continue

            tot_ticks = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
            conf_ax = self._freshness_confidence_multiplier(sell_intel[x_id], current_tick, tpd)
            conf_xh = min(
                conf_h,
                self._freshness_confidence_multiplier(future_buy_intel[x_id], current_tick, tpd),
            )
            ax_eff_raw = (
                plan_ax.expected_net_profit.raw - lt_fee_ax_raw
                if plan_ax.qualifies
                else -lt_fee_ax_raw
            )
            xh_eff_raw = plan_xh.expected_net_profit.raw - lt_fee_xh_raw
            net_raw = ax_eff_raw + xh_eff_raw
            if net_raw <= 0:
                continue
            net_frac = (
                Fraction(ax_eff_raw, money_scale) * (conf_ax if plan_ax.qualifies else Fraction(1, 1))
                + Fraction(xh_eff_raw, money_scale) * conf_xh
            )
            if net_frac <= 0:
                continue
            key = (net_frac / Fraction(tot_ticks, 1), net_raw, -tot_ticks)
            if best is None or key > best[0]:
                best = (key, x_id, plan_ax if plan_ax.qualifies else None, plan_xh)

        if best is None:
            return False
        _, chosen_x, chosen_ax, chosen_xh = best
        if chosen_xh.buy_quantities:
            self._planned_returns[fid] = (home_id, chosen_x, dict(chosen_xh.buy_quantities))
        if chosen_ax is not None:
            dispatched = self._execute_outbound_plan(
                world=world, fleet=fleet, port_id=port_id, current_tick=current_tick, plan=chosen_ax
            )
            if not dispatched:
                self._planned_returns.pop(fid, None)
            return dispatched
        self._depart_fleet_tracked(
            world=world, fleet=fleet, destination_port_id=chosen_x, current_tick=current_tick, dispatch_kind="reposition"
        )
        return True


# ================================================================ 7 大場景黃金資料產生

def _make_base_city_specs(
    stocks_by_city: Mapping[str, dict[str, int]],
    dc_by_city: Mapping[str, dict[str, Fraction]],
    *,
    specialty_by_city: Mapping[str, tuple[str, ...]] | None = None,
    depths: Mapping[str, HarborDepth] | None = None,
) -> dict[str, dict[str, Any]]:
    specs: dict[str, dict[str, Any]] = {}
    for cid in sorted(stocks_by_city.keys()):
        specs[cid] = {
            "depth": (depths or {}).get(cid, HarborDepth.DEEP),
            "specialty_goods": (specialty_by_city or {}).get(cid, ()),
            "daily_consumption": dc_by_city[cid],
            "stocks_raw": stocks_by_city[cid],
        }
    return specs


def _build_section1_stagger_and_tools(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "salt", "tea", "silk")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(6, 1)),
        ("quanzhou", "naha", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(8, 1)),
        ("ningbo", "naha", Fraction(8, 1)),
        ("macau", "naha", Fraction(8, 1)),
    ]
    city_specs = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 240 * QTY_SCALE, "rice": 60 * QTY_SCALE, "salt": 80 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "ningbo": {"tea": 4 * QTY_SCALE, "rice": 5 * QTY_SCALE, "salt": 3 * QTY_SCALE, "silk": 200 * QTY_SCALE},
            "macau": {"tea": 5 * QTY_SCALE, "rice": 6 * QTY_SCALE, "salt": 4 * QTY_SCALE, "silk": 180 * QTY_SCALE},
            "naha": {"tea": 6 * QTY_SCALE, "rice": 200 * QTY_SCALE, "salt": 220 * QTY_SCALE, "silk": 6 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(20), "tea": Fraction(10), "salt": Fraction(20), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(24), "rice": Fraction(15), "salt": Fraction(15), "silk": Fraction(10)},
            "macau": {"tea": Fraction(22), "rice": Fraction(15), "salt": Fraction(15), "silk": Fraction(10)},
            "naha": {"tea": Fraction(20), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(20)},
        },
    )

    # 1A: 方案 2R-1 開局錯開
    rig_stag = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash={"t_stag": 10_000},
        enable_hull_repair=False,
        enable_lighterage=False,
        enable_shipbuilding=False,
    )
    w_stag = rig_stag.world
    stag_spec = _world_spec_json(rig_stag, city_specs, lanes, tracked)
    for idx in range(5):
        w_stag.fleet_registry.create_fleet(
            f"fl_s{idx}",
            owner_account=aid("trader", "t_stag"),
            port_id="quanzhou",
            ships=(Ship(f"s_s{idx}", tmpl.ship_types["niaochuan"]),),
            sea_chart=w_stag.sea_chart,
        )
    cfg_stag = replace(tmpl.trader_config, initial_stagger_max_ticks=4, initial_stagger_seed=97)
    ai_stag = PureIntRefTraderAI(config=cfg_stag)
    ai_stag._ensure_initial_stagger_schedule(w_stag, current_tick=10)
    stag_ticks = {k: int(v) for k, v in sorted(ai_stag._initial_start_tick.items())}
    min_tick = min(stag_ticks.values())
    max_tick = max(stag_ticks.values())

    # 驗證 stagger wait 行為（含對照冷凍版 Python 注入相同 ticks）
    r_wait = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"t_w": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_w = r_wait.world.fleet_registry.create_fleet(
        "fl_wait", owner_account=aid("trader", "t_w"), port_id="quanzhou",
        ships=(Ship("sw1", tmpl.ship_types["niaochuan"]),), sea_chart=r_wait.world.sea_chart,
    )
    ai_w_pure = PureIntRefTraderAI(config=cfg_stag)
    ai_w_pure._initial_start_tick = {"fl_wait": 20}
    ai_w_pure._initial_stagger_initialized = True
    ai_w_pure.handle_docked_trader_fleet(r_wait.world, fl_w, "quanzhou", 10)
    still_docked_t10 = fl_w.current_port_id == "quanzhou" and fl_w.voyage is None
    ai_w_pure.handle_docked_trader_fleet(r_wait.world, fl_w, "quanzhou", 20)
    departed_t20 = fl_w.voyage is not None
    dest_w_pure = fl_w.voyage.route.destination_port_id if fl_w.voyage else None

    r_wait_py = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"t_w": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_w_py = r_wait_py.world.fleet_registry.create_fleet(
        "fl_wait", owner_account=aid("trader", "t_w"), port_id="quanzhou",
        ships=(Ship("sw1", tmpl.ship_types["niaochuan"]),), sea_chart=r_wait_py.world.sea_chart,
    )
    ai_w_py = TrampTraderAI(config=cfg_stag)
    ai_w_py._initial_start_tick = {"fl_wait": 20}
    ai_w_py._initial_stagger_initialized = True
    ai_w_py.handle_docked_trader_fleet(r_wait_py.world, fl_w_py, "quanzhou", 10)
    py_still_docked_t10 = fl_w_py.current_port_id == "quanzhou" and fl_w_py.voyage is None
    ai_w_py.handle_docked_trader_fleet(r_wait_py.world, fl_w_py, "quanzhou", 20)
    dest_w_py = fl_w_py.voyage.route.destination_port_id if fl_w_py.voyage else None

    # 1B: Tool 1（新鮮度折減）+ 選線反轉
    cfg_t1_on = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=True,
        freshness_discount_horizon_days=30,
        freshness_min_confidence_ratio=Fraction(7, 10),
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=False,
        initial_stagger_max_ticks=0,
    )
    cfg_t1_off = replace(cfg_t1_on, enable_freshness_risk_discount=False)

    def _run_tool1(enable_disc: bool) -> dict[str, Any]:
        cfg_use = cfg_t1_on if enable_disc else cfg_t1_off
        r_py = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
            trader_cash={"t1": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
        )
        fl = r_py.world.fleet_registry.create_fleet(
            "fl_t1", owner_account=aid("trader", "t1"), port_id="quanzhou",
            ships=(Ship("s_t1", tmpl.ship_types["niaochuan"]),), sea_chart=r_py.world.sea_chart,
        )
        now_tick = 40 * TICKS_PER_DAY
        raw_intel: dict[str, CityMarketIntel] = {
            "quanzhou": capture_live_city_intel(r_py.world, "quanzhou", current_tick=now_tick),
            "ningbo": capture_live_city_intel(r_py.world, "ningbo", current_tick=10 * TICKS_PER_DAY),
            "macau": capture_live_city_intel(r_py.world, "macau", current_tick=now_tick),
        }
        ai_p = PureIntRefTraderAI(config=cfg_use)
        mults = {
            "age0": bf_pair(ai_p._freshness_confidence_multiplier(raw_intel["macau"], now_tick, TICKS_PER_DAY)),
            "age15": bf_pair(ai_p._freshness_confidence_multiplier(
                capture_live_city_intel(r_py.world, "ningbo", current_tick=25 * TICKS_PER_DAY), now_tick, TICKS_PER_DAY
            )),
            "age30": bf_pair(ai_p._freshness_confidence_multiplier(raw_intel["ningbo"], now_tick, TICKS_PER_DAY)),
            "age45": bf_pair(ai_p._freshness_confidence_multiplier(
                capture_live_city_intel(r_py.world, "ningbo", current_tick=0), now_tick, TICKS_PER_DAY
            )),
            "unknown": bf_pair(ai_p._freshness_confidence_multiplier(
                replace(raw_intel["macau"], is_unknown_fallback=True), now_tick, TICKS_PER_DAY
            )),
        }
        found = ai_p._find_best_outbound_plan_with_rank(
            world=r_py.world, fleet=fl, port_id="quanzhou", current_tick=now_tick,
            origin_intel_map=raw_intel, dest_intel_map=raw_intel, apply_home_priority=False,
        )
        ai_frz = TrampTraderAI(config=cfg_use)
        found_frz = ai_frz._find_best_outbound_plan_with_rank(
            world=r_py.world, fleet=fl, port_id="quanzhou", current_tick=now_tick,
            origin_intel_map=raw_intel, dest_intel_map=raw_intel, apply_home_priority=False,
        )
        assert found is not None and found_frz is not None
        return {
            "enabled": enable_disc,
            "mults": mults,
            "dest": found[0].destination_port_id,
            "rank_score": bf_pair(found[1]),
            "frz_dest": found_frz[0].destination_port_id,
        }

    t1_off = _run_tool1(False)
    t1_on = _run_tool1(True)

    # 1C: Tool 2（Top-K 分流：方案 2R-1 BigFrac 確定性選擇 ＋ 門檻剔除 ＋ dispatch 計數）
    cfg_t2_on = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=True,
        dispersion_top_k=3,
        dispersion_score_min_ratio=Fraction(22, 25),
        enable_home_port_preventive_restock=False,
        initial_stagger_seed=42,
        initial_stagger_max_ticks=0,
    )
    scores_list = [Fraction(100, 1), Fraction(92, 1), Fraction(80, 1)]
    ai_t2 = PureIntRefTraderAI(config=cfg_t2_on)
    pick_probes: list[dict[str, Any]] = []
    for tick_p in (24, 48, 72, 96, 120):
        idx_p, disp_p = ai_t2._select_dispersed_candidate_index(
            fleet_id="fl_d", port_id="quanzhou", current_tick=tick_p, salt="outbound", scores=scores_list
        )
        pick_probes.append({"tick": tick_p, "chosen_idx": idx_p, "was_dispersed": disp_p})
    ai_t2_off = PureIntRefTraderAI(config=replace(cfg_t2_on, enable_top_k_route_dispersion=False))
    off_idx, off_disp = ai_t2_off._select_dispersed_candidate_index(
        fleet_id="fl_d", port_id="quanzhou", current_tick=72, salt="outbound", scores=scores_list
    )

    city_t2 = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 240 * QTY_SCALE, "rice": 60 * QTY_SCALE, "salt": 60 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "ningbo": {"tea": 4 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "macau": {"tea": 5 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "naha": {"tea": 40 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(20), "tea": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(24), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "macau": {"tea": Fraction(23), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
        },
    )
    r_t2_disp = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_t2, lanes=lanes,
        trader_cash={"t2": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    ws_t2 = _world_spec_json(r_t2_disp, city_t2, lanes, tracked)
    fl_t2 = r_t2_disp.world.fleet_registry.create_fleet(
        "fl_t2", owner_account=aid("trader", "t2"), port_id="quanzhou",
        ships=(Ship("s_t2", tmpl.ship_types["niaochuan"]),), sea_chart=r_t2_disp.world.sea_chart,
    )
    ai_t2_exec = PureIntRefTraderAI(config=cfg_t2_on)
    inj_key_t2 = "outbound|fl_t2|quanzhou|24"
    ai_t2_exec.set_dispersion_picks({inj_key_t2: 1})
    ai_t2_exec.handle_docked_trader_fleet(r_t2_disp.world, fl_t2, "quanzhou", 24)
    t2_inj_dest = fl_t2.voyage.route.destination_port_id if fl_t2.voyage else None
    t2_tel = _serialize_telemetry(ai_t2_exec, ("fl_t2",))

    # 1D: Tool 3（母港貧民必需品預防補貨：零寫死 good_id，由設定動態傳入）
    city_t3 = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"rice": 40 * QTY_SCALE, "salt": 120 * QTY_SCALE, "tea": 120 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "ningbo": {"rice": 300 * QTY_SCALE, "salt": 300 * QTY_SCALE, "tea": 30 * QTY_SCALE, "silk": 30 * QTY_SCALE},
            "macau": {"rice": 10 * QTY_SCALE, "salt": 10 * QTY_SCALE, "tea": 30 * QTY_SCALE, "silk": 30 * QTY_SCALE},
            "naha": {"rice": 10 * QTY_SCALE, "salt": 10 * QTY_SCALE, "tea": 30 * QTY_SCALE, "silk": 30 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(20), "salt": Fraction(20), "tea": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"rice": Fraction(10), "salt": Fraction(10), "tea": Fraction(20), "silk": Fraction(20)},
            "macau": {"rice": Fraction(10), "salt": Fraction(10), "tea": Fraction(10), "silk": Fraction(10)},
            "naha": {"rice": Fraction(10), "salt": Fraction(10), "tea": Fraction(10), "silk": Fraction(10)},
        },
    )
    cfg_t3_on = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=True,
        preventive_restock_low_stock_days=Fraction(15, 1),
        preventive_restock_priority_multiplier=Fraction(3, 2),
        preventive_restock_good_ids=frozenset({"rice"}),
        initial_stagger_max_ticks=0,
    )
    cfg_t3_off = replace(cfg_t3_on, enable_home_port_preventive_restock=False)
    r_t3 = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_t3, lanes=lanes,
        trader_cash={"t3": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    intel_qz_zero_prod = capture_live_city_intel(r_t3.world, "quanzhou", current_tick=24)
    intel_qz_with_prod = replace(intel_qz_zero_prod, local_daily_production={"rice": Fraction(5)})
    ai_t3_on = PureIntRefTraderAI(config=cfg_t3_on)
    ai_t3_off = PureIntRefTraderAI(config=cfg_t3_off)
    m_on, prev_on = ai_t3_on._home_port_priority_multiplier(
        intel_qz_zero_prod, ("rice",), urgent_voyage_days=Fraction(0), arrival_voyage_days=Fraction(1, 2)
    )
    m_prod, prev_prod = ai_t3_on._home_port_priority_multiplier(
        intel_qz_with_prod, ("rice",), urgent_voyage_days=Fraction(0), arrival_voyage_days=Fraction(1, 2)
    )
    m_high_stk, prev_high_stk = ai_t3_on._home_port_priority_multiplier(
        intel_qz_zero_prod, ("salt",), urgent_voyage_days=Fraction(0), arrival_voyage_days=Fraction(1, 2)
    )
    m_off, prev_off = ai_t3_off._home_port_priority_multiplier(
        intel_qz_zero_prod, ("rice",), urgent_voyage_days=Fraction(0), arrival_voyage_days=Fraction(1, 2)
    )
    r_t3_exec = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_t3, lanes=lanes,
        trader_cash={"t3": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    ws_t3 = _world_spec_json(r_t3_exec, city_t3, lanes, tracked)
    fl_t3 = r_t3_exec.world.fleet_registry.create_fleet(
        "fl_t3", owner_account=aid("trader", "t3"), port_id="ningbo",
        ships=(Ship("s_t3", tmpl.ship_types["niaochuan"]),),
        sea_chart=r_t3_exec.world.sea_chart, home_port_id="quanzhou",
    )
    ai_t3_exec = PureIntRefTraderAI(config=cfg_t3_on)
    ai_t3_exec.handle_docked_trader_fleet(r_t3_exec.world, fl_t3, "ningbo", 24)
    t3_dest = fl_t3.voyage.route.destination_port_id if fl_t3.voyage else None
    t3_tel = _serialize_telemetry(ai_t3_exec, ("fl_t3",))

    r_t3_frz = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_t3, lanes=lanes,
        trader_cash={"t3": 10_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_t3_frz = r_t3_frz.world.fleet_registry.create_fleet(
        "fl_t3", owner_account=aid("trader", "t3"), port_id="ningbo",
        ships=(Ship("s_t3", tmpl.ship_types["niaochuan"]),),
        sea_chart=r_t3_frz.world.sea_chart, home_port_id="quanzhou",
    )
    ai_t3_frz = TrampTraderAI(config=cfg_t3_on)
    ai_t3_frz.handle_docked_trader_fleet(r_t3_frz.world, fl_t3_frz, "ningbo", 24)
    t3_frz_dest = fl_t3_frz.voyage.route.destination_port_id if fl_t3_frz.voyage else None

    cc = [
        ("s1_stagger_spread", min_tick >= 10 and max_tick <= 13 and len(stag_ticks) == 5),
        ("s1_wait_parity", still_docked_t10 == py_still_docked_t10 and departed_t20 and dest_w_pure == dest_w_py),
        ("s1_tool1_flip", t1_off["dest"] == "ningbo" and t1_on["dest"] == "macau"),
        ("s1_tool1_frz_parity", t1_off["dest"] == t1_off["frz_dest"] and t1_on["dest"] == t1_on["frz_dest"]),
        ("s1_tool2_cutoff_excluded", all(p["chosen_idx"] in (0, 1) for p in pick_probes)),
        ("s1_tool2_disp_counted", t2_inj_dest == "macau" and t2_tel["global"]["top_k_dispersed_dispatches"] == 1),
        ("s1_tool3_rules", prev_on and not prev_prod and not prev_high_stk and not prev_off),
        ("s1_tool3_frz_parity", t3_dest == "quanzhou" and t3_dest == t3_frz_dest and t3_tel["global"]["preventive_restock_dispatches"] == 1),
    ]
    sec = {
        "world_spec": stag_spec,
        "stagger_ticks": stag_ticks,
        "wait_dest": dest_w_pure,
        "tool1_off": t1_off,
        "tool1_on": t1_on,
        "tool2_world_spec": ws_t2,
        "tool2_scores": [bf_pair(s) for s in scores_list],
        "tool2_pick_probes": pick_probes,
        "tool2_off_pick": [off_idx, off_disp],
        "tool2_inj_key": inj_key_t2,
        "tool2_inj_dest": t2_inj_dest,
        "tool2_inj_fleet": _serialize_fleet_state(fl_t2, QTY_SCALE),
        "tool2_tel": t2_tel,
        "tool3_world_spec": ws_t3,
        "tool3_multipliers": {
            "zero_prod": [bf_pair(m_on), prev_on],
            "with_prod": [bf_pair(m_prod), prev_prod],
            "not_in_restock_set": [bf_pair(m_high_stk), prev_high_stk],
            "off": [bf_pair(m_off), prev_off],
        },
        "tool3_exec_dest": t3_dest,
        "tool3_exec_fleet": _serialize_fleet_state(fl_t3, QTY_SCALE),
        "tool3_exec_tel": t3_tel,
    }
    return sec, cc


def _build_section2_roamer_funnel_and_aging(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "salt", "tea", "silk")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(9, 1)),
        ("quanzhou", "naha", Fraction(14, 1)),
        ("quanzhou", "fuzhou", Fraction(4, 1)),
        ("quanzhou", "zhangzhou", Fraction(50, 1)),
    ]
    city_specs = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 240 * QTY_SCALE, "rice": 180 * QTY_SCALE, "salt": 180 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "fuzhou": {"tea": 12 * QTY_SCALE, "rice": 30 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "ningbo": {"tea": 2 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "macau": {"tea": 5 * QTY_SCALE, "rice": 30 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "naha": {"tea": 6 * QTY_SCALE, "rice": 30 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "zhangzhou": {"tea": 1 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 2 * QTY_SCALE, "silk": 2 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(20), "tea": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "fuzhou": {"tea": Fraction(24), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(24), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "macau": {"tea": Fraction(24), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "naha": {"tea": Fraction(24), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "zhangzhou": {"tea": Fraction(30), "rice": Fraction(20), "salt": Fraction(20), "silk": Fraction(10)},
        },
        depths={"naha": HarborDepth.SHALLOW},
    )

    def _run_funnel(adv_on: bool, hold_tick_age: int = 0, rice_cost_whole: int = 10) -> dict[str, Any]:
        adv_cfg = replace(tmpl.advisor_config, enabled=adv_on, roamer_exact_shortlist_size=3) if adv_on else None
        t_cfg = replace(
            tmpl.trader_config,
            enable_freshness_risk_discount=False,
            enable_top_k_route_dispersion=False,
            enable_home_port_preventive_restock=False,
            initial_stagger_max_ticks=0,
            max_cargo_hold_ticks=336,
        )
        r_p = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
            trader_cash={"tr": 15_000}, enable_hull_repair=False, enable_lighterage=True, enable_shipbuilding=False,
        )
        r_f = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
            trader_cash={"tr": 15_000}, enable_hull_repair=False, enable_lighterage=True, enable_shipbuilding=False,
        )
        for rig_x in (r_p, r_f):
            st = tmpl.ship_types["fuchuan"]
            fl_x = rig_x.world.fleet_registry.create_fleet(
                "fl_fun", owner_account=aid("trader", "tr"), port_id="quanzhou",
                ships=(Ship("sf1", st),), sea_chart=rig_x.world.sea_chart,
            )
            if hold_tick_age > 0:
                fl_x.cargo_hold.deposit_with_total_cost(
                    "rice",
                    Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE),
                    Money.from_whole(rice_cost_whole, MONEY_SCALE),
                    source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=10),
                )
        now_t = 10 + hold_tick_age
        ai_p = PureIntRefTraderAI(config=t_cfg, advisor_config=adv_cfg)
        ai_f = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
        fl_p = r_p.world.fleet_registry.get_fleet("fl_fun")
        fl_f = r_f.world.fleet_registry.get_fleet("fl_fun")
        ai_p.handle_docked_trader_fleet(r_p.world, fl_p, "quanzhou", now_t)
        ai_f.handle_docked_trader_fleet(r_f.world, fl_f, "quanzhou", now_t)
        return {
            "adv_on": adv_on,
            "now_tick": now_t,
            "hold_tick_age": hold_tick_age,
            "rice_cost_whole": rice_cost_whole,
            "dest": fl_p.voyage.route.destination_port_id if fl_p.voyage else None,
            "frz_dest": fl_f.voyage.route.destination_port_id if fl_f.voyage else None,
            "fleet": _serialize_fleet_state(fl_p, QTY_SCALE),
            "events": r_p.accounting.events,
            "tel": _serialize_telemetry(ai_p, ("fl_fun",)),
            "frz_roamer_dispatches": ai_f.telemetry.roamer_trade_dispatches,
        }

    case_classic_no_adv = _run_funnel(False)
    case_adv_roamer = _run_funnel(True)
    case_eta_partial = _run_funnel(True, hold_tick_age=331, rice_cost_whole=500)
    case_eta_all_blocked = _run_funnel(True, hold_tick_age=333, rice_cost_whole=500)

    r_base = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"tr": 15_000}, enable_hull_repair=False, enable_lighterage=True, enable_shipbuilding=False,
    )
    cc = [
        ("s2_no_adv_parity", case_classic_no_adv["dest"] == case_classic_no_adv["frz_dest"] and case_classic_no_adv["tel"]["global"]["roamer_trade_dispatches"] == 0),
        ("s2_adv_roamer_counted", case_adv_roamer["dest"] == case_adv_roamer["frz_dest"] and case_adv_roamer["tel"]["global"]["roamer_trade_dispatches"] == 1),
        ("s2_eta_blocks_far_picks_fuzhou", case_eta_partial["dest"] == "fuzhou" and case_eta_partial["frz_dest"] == "fuzhou"),
        ("s2_eta_all_blocked_triggers_sl", case_eta_all_blocked["tel"]["global"]["stop_loss_local_liquidations"] >= 1),
    ]
    return {
        "world_spec": _world_spec_json(r_base, city_specs, lanes, tracked),
        "case_no_adv": case_classic_no_adv,
        "case_adv_roamer": case_adv_roamer,
        "case_eta_partial": case_eta_partial,
        "case_eta_all_blocked": case_eta_all_blocked,
    }, cc


def _build_section3_home_port_and_forced_2hop(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "salt", "tea")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(8, 1)),
        ("quanzhou", "naha", Fraction(12, 1)),
        ("macau", "naha", Fraction(6, 1)),
        ("ningbo", "naha", Fraction(10, 1)),
    ]

    cs_3a = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 250 * QTY_SCALE, "rice": 5 * QTY_SCALE, "salt": 30 * QTY_SCALE},
            "ningbo": {"tea": 3 * QTY_SCALE, "rice": 250 * QTY_SCALE, "salt": 30 * QTY_SCALE},
            "macau": {"tea": 30 * QTY_SCALE, "rice": 30 * QTY_SCALE, "salt": 30 * QTY_SCALE},
            "naha": {"tea": 30 * QTY_SCALE, "rice": 30 * QTY_SCALE, "salt": 30 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(24), "tea": Fraction(8), "salt": Fraction(10)},
            "ningbo": {"tea": Fraction(24), "rice": Fraction(8), "salt": Fraction(10)},
            "macau": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
        },
    )
    cfg_hp = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=True,
        preventive_restock_good_ids=frozenset({"rice"}),
        home_port_return_priority_multiplier=Fraction(5, 4),
        home_port_max_away_hops=2,
        planned_return_reservation_ratio=Fraction(1, 2),
        initial_stagger_max_ticks=0,
    )

    def _run_home_case(
        cs_map: dict[str, dict[str, Any]],
        start_port: str,
        away_hops: int = 0,
        cash_whole: int = 12_000,
    ) -> tuple[dict[str, Any], dict[str, Any]]:
        rp = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=cs_map, lanes=lanes,
            trader_cash={"th": cash_whole}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
        )
        rf = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=cs_map, lanes=lanes,
            trader_cash={"th": cash_whole}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
        )
        out_pair: dict[str, Any] = {}
        for tag, r_x, cls_x in (("pure", rp, PureIntRefTraderAI), ("frz", rf, TrampTraderAI)):
            fl = r_x.world.fleet_registry.create_fleet(
                "fl_hp", owner_account=aid("trader", "th"), port_id=start_port,
                ships=(Ship("shp1", tmpl.ship_types["niaochuan"]),),
                sea_chart=r_x.world.sea_chart, home_port_id="quanzhou",
            )
            ai_x = cls_x(config=cfg_hp)
            if away_hops > 0:
                ai_x._away_hops["fl_hp"] = away_hops
            init_ws = _world_spec_json(r_x, cs_map, lanes, tracked) if tag == "pure" else None
            ai_x.handle_docked_trader_fleet(r_x.world, fl, start_port, 24)
            out_pair[tag] = {
                "dest": fl.voyage.route.destination_port_id if fl.voyage else None,
                "fleet": _serialize_fleet_state(fl, QTY_SCALE),
                "ai_maps": _serialize_ai_maps(ai_x),
                "events": r_x.accounting.events,
                "tel": _serialize_telemetry(ai_x, ("fl_hp",)),
                "world_spec": init_ws,
            }
        return out_pair["pure"], out_pair["frz"]

    p_3a, f_3a = _run_home_case(cs_3a, "quanzhou")

    cs_3b = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 2 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 50 * QTY_SCALE},
            "ningbo": {"tea": 50 * QTY_SCALE, "rice": 260 * QTY_SCALE, "salt": 50 * QTY_SCALE},
            "macau": {"tea": 50 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
            "naha": {"tea": 50 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(24), "tea": Fraction(10), "salt": Fraction(10)},
            "ningbo": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
            "macau": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
        },
    )
    p_3b, f_3b = _run_home_case(cs_3b, "quanzhou")

    cs_3c = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 2 * QTY_SCALE, "rice": 300 * QTY_SCALE, "salt": 300 * QTY_SCALE},
            "ningbo": {"tea": 300 * QTY_SCALE, "rice": 60 * QTY_SCALE, "salt": 2 * QTY_SCALE},
            "macau": {"tea": 2 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 300 * QTY_SCALE},
            "naha": {"tea": 50 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"tea": Fraction(26), "rice": Fraction(10), "salt": Fraction(10)},
            "ningbo": {"tea": Fraction(8), "rice": Fraction(10), "salt": Fraction(26)},
            "macau": {"tea": Fraction(26), "rice": Fraction(24), "salt": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
        },
    )
    p_3c, f_3c = _run_home_case(cs_3c, "macau", away_hops=2)

    cs_3d = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 120 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 120 * QTY_SCALE},
            "ningbo": {"tea": 120 * QTY_SCALE, "rice": 300 * QTY_SCALE, "salt": 120 * QTY_SCALE},
            "macau": {"tea": 2 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 2 * QTY_SCALE},
            "naha": {"tea": 40 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(26), "tea": Fraction(10), "salt": Fraction(10)},
            "ningbo": {"tea": Fraction(10), "rice": Fraction(8), "salt": Fraction(10)},
            "macau": {"tea": Fraction(24), "rice": Fraction(24), "salt": Fraction(24)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
        },
    )
    p_3d, f_3d = _run_home_case(cs_3d, "macau", away_hops=2)

    cc = [
        ("s3a_round_trip", p_3a["dest"] == "ningbo" and p_3a["dest"] == f_3a["dest"] and bool(p_3a["ai_maps"]["planned_returns"])),
        ("s3b_empty_fetch", p_3b["dest"] == "ningbo" and p_3b["fleet"]["cargo"] == {} and p_3b["tel"]["global"]["reposition_dispatches"] == 1 and p_3b["dest"] == f_3b["dest"]),
        ("s3c_forced_2hop_loaded", p_3c["dest"] == "ningbo" and p_3c["dest"] == f_3c["dest"] and bool(p_3c["ai_maps"]["planned_returns"])),
        ("s3d_forced_2hop_empty", p_3d["dest"] == "ningbo" and p_3d["tel"]["global"]["reposition_dispatches"] == 1 and p_3d["dest"] == f_3d["dest"]),
    ]
    return {
        "cash_whole": 12_000,
        "case_3a": p_3a,
        "case_3b": p_3b,
        "case_3c": p_3c,
        "case_3d": p_3d,
    }, cc


def _build_section4_stop_loss_and_redzone(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "tea", "silk", "cannons")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(8, 1)),
        ("quanzhou", "naha", Fraction(10, 1)),
    ]
    city_specs = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 220 * QTY_SCALE, "rice": 60 * QTY_SCALE, "silk": 50 * QTY_SCALE, "cannons": 10 * QTY_SCALE},
            "ningbo": {"tea": 3 * QTY_SCALE, "rice": 60 * QTY_SCALE, "silk": 60 * QTY_SCALE, "cannons": 2 * QTY_SCALE},
            "macau": {"tea": 40 * QTY_SCALE, "rice": 60 * QTY_SCALE, "silk": 60 * QTY_SCALE, "cannons": 1 * QTY_SCALE},
            "naha": {"tea": 40 * QTY_SCALE, "rice": 60 * QTY_SCALE, "silk": 60 * QTY_SCALE, "cannons": 2 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"rice": Fraction(20), "tea": Fraction(10), "silk": Fraction(10), "cannons": Fraction(0)},
            "ningbo": {"tea": Fraction(24), "rice": Fraction(10), "silk": Fraction(10), "cannons": Fraction(0)},
            "macau": {"tea": Fraction(10), "rice": Fraction(10), "silk": Fraction(10), "cannons": Fraction(5)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "silk": Fraction(10), "cannons": Fraction(0)},
        },
    )
    cfg_sl = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=False,
        initial_stagger_max_ticks=0,
        max_cargo_hops=3,
        max_cargo_hold_ticks=336,
    )

    # 4A: 過期無需求轉港斬倉（先未滿 port_min_stay=8 等待，滿 stay 後離港，靠泊 macau 按 _forced_liquidation_goods 就地清倉）
    r_reloc = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"tsl": 20_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    ws_s4 = _world_spec_json(r_reloc, city_specs, lanes, tracked)
    fl_r = r_reloc.world.fleet_registry.create_fleet(
        "fl_reloc", owner_account=aid("trader", "tsl"), port_id="quanzhou",
        ships=(Ship("sr1", tmpl.ship_types["niaochuan"]),),
        sea_chart=r_reloc.world.sea_chart, arrived_tick=20,
    )
    # G26B 全商品 1 件=1 格後，將過期火炮由 5 件調為 18 件（18 格 > 小量門檻 10 格，對齊原 5×3.5=17.5 格）
    fl_r.cargo_hold.deposit_with_total_cost(
        "cannons",
        Quantity(raw=18 * QTY_SCALE, scale=QTY_SCALE),
        Money.from_whole(3600, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    ai_r = PureIntRefTraderAI(config=cfg_sl)
    ai_r.handle_docked_trader_fleet(r_reloc.world, fl_r, "quanzhou", 24)
    wait_dest = fl_r.voyage.route.destination_port_id if fl_r.voyage else None
    ai_r.handle_docked_trader_fleet(r_reloc.world, fl_r, "quanzhou", 28)
    reloc_dest = fl_r.voyage.route.destination_port_id if fl_r.voyage else None
    reloc_forced = sorted(ai_r._forced_liquidation_goods.get("fl_reloc", set()))
    eta_m = (fl_r.voyage.departed_tick + fl_r.voyage.eta_ticks) if fl_r.voyage else 44
    t_adv = 28
    while fl_r.voyage is not None:
        t_adv += 1
        fl_r.advance_voyage_tick(current_tick=t_adv, min_voyage_ticks=MIN_VOYAGE_TICKS)
    ai_r.handle_docked_trader_fleet(r_reloc.world, fl_r, "macau", t_adv)
    after_arrive_cannons = fl_r.cargo_hold.quantity_of("cannons").raw

    # 4B: 紅線危船（<=20% 船體）抱過期零需求貨停靠 quanzhou -> 嚴禁轉港去 macau，必須就地按 7A 清倉並進 Step 2.2 急救修船！
    r_red = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"tred": 30_000}, enable_hull_repair=True, enable_lighterage=False, enable_shipbuilding=False,
    )
    st_red = tmpl.ship_types["niaochuan"]
    red_hull = int(st_red.max_hull * HULL_SCALE * Fraction(3, 20))
    fl_red = r_red.world.fleet_registry.create_fleet(
        "fl_red", owner_account=aid("trader", "tred"), port_id="quanzhou",
        ships=(Ship("s_red", st_red, current_hull_raw=red_hull),),
        sea_chart=r_red.world.sea_chart, arrived_tick=0,
    )
    fl_red.cargo_hold.deposit_with_total_cost(
        "cannons",
        Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        Money.from_whole(1000, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    ai_red = PureIntRefTraderAI(config=cfg_sl)
    ai_red.handle_docked_trader_fleet(r_red.world, fl_red, "quanzhou", 24)
    red_hull_after = fl_red.ships[0].effective_hull_raw
    red_cannons_after = fl_red.cargo_hold.quantity_of("cannons").raw
    red_repair_tick = fl_red.repair_complete_tick

    r_red_py = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"tred": 30_000}, enable_hull_repair=True, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_red_py = r_red_py.world.fleet_registry.create_fleet(
        "fl_red", owner_account=aid("trader", "tred"), port_id="quanzhou",
        ships=(Ship("s_red", st_red, current_hull_raw=red_hull),),
        sea_chart=r_red_py.world.sea_chart, arrived_tick=0,
    )
    fl_red_py.cargo_hold.deposit_with_total_cost(
        "cannons",
        Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        Money.from_whole(1000, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    ai_red_py = TrampTraderAI(config=cfg_sl)
    ai_red_py.handle_docked_trader_fleet(r_red_py.world, fl_red_py, "quanzhou", 24)

    # 4C: Step 1 出口保護（hops=2 不過期但有高價買主 -> _has_profitable_export_from_port=True 維持 floor_ratio=1.0）
    r_exp = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"texp": 15_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_exp = r_exp.world.fleet_registry.create_fleet(
        "fl_exp", owner_account=aid("trader", "texp"), port_id="quanzhou",
        ships=(Ship("s_ex", tmpl.ship_types["niaochuan"]),),
        sea_chart=r_exp.world.sea_chart, arrived_tick=20,
    )
    fl_exp.cargo_hold.deposit_with_total_cost(
        "tea", Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(300, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=2, first_loaded_tick=0),
    )
    ai_exp = PureIntRefTraderAI(config=cfg_sl)
    intel_exp = {cid: capture_live_city_intel(r_exp.world, cid, current_tick=30) for cid in r_exp.world.list_city_ids()}
    has_exp_tea = ai_exp._has_profitable_export_from_port(world=r_exp.world, port_id="quanzhou", good_id="tea", all_intel=intel_exp)
    has_exp_cannons = ai_exp._has_profitable_export_from_port(world=r_exp.world, port_id="quanzhou", good_id="cannons", all_intel=intel_exp)
    ai_exp.handle_docked_trader_fleet(r_exp.world, fl_exp, "quanzhou", 30)

    # 4D: Step 5 滿載非過期剩貨擋住所有路線 -> 7A 本地斬倉後立即重新尋線出航！
    st_small = replace(tmpl.ship_types["niaochuan"], cargo_capacity=Fraction(6, 1))
    r_st5 = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"ts5": 15_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_s5 = r_st5.world.fleet_registry.create_fleet(
        "fl_st5", owner_account=aid("trader", "ts5"), port_id="quanzhou",
        ships=(Ship("s5", st_small),),
        sea_chart=r_st5.world.sea_chart, arrived_tick=0,
    )
    fl_s5.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(500, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=20),
    )
    ai_s5 = PureIntRefTraderAI(config=cfg_sl)
    ai_s5.handle_docked_trader_fleet(r_st5.world, fl_s5, "quanzhou", 24)
    s5_dest = fl_s5.voyage.route.destination_port_id if fl_s5.voyage else None
    s5_tel = _serialize_telemetry(ai_s5, ("fl_st5",))

    r_s5_py = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"ts5": 15_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
    )
    fl_s5_py = r_s5_py.world.fleet_registry.create_fleet(
        "fl_st5", owner_account=aid("trader", "ts5"), port_id="quanzhou",
        ships=(Ship("s5", st_small),),
        sea_chart=r_s5_py.world.sea_chart, arrived_tick=0,
    )
    fl_s5_py.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(500, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=20),
    )
    ai_s5_py = TrampTraderAI(config=cfg_sl)
    ai_s5_py.handle_docked_trader_fleet(r_s5_py.world, fl_s5_py, "quanzhou", 24)

    cc = [
        ("s4a_wait_before_stay", wait_dest is None and reloc_dest == "macau" and reloc_forced == ["cannons"] and after_arrive_cannons == 0),
        ("s4b_redzone_never_relocates", fl_red.voyage is None and fl_red.current_port_id == "quanzhou" and red_cannons_after == 0 and red_repair_tick > 24),
        ("s4b_redzone_frz_parity", fl_red_py.voyage is None and fl_red_py.repair_complete_tick == red_repair_tick),
        ("s4c_profitable_export_flags", has_exp_tea is True),
        ("s4d_step5_liquidates_and_dispatches", s5_tel["global"]["stop_loss_local_liquidations"] == 1 and s5_dest == "macau" and s5_dest == (fl_s5_py.voyage.route.destination_port_id if fl_s5_py.voyage else None)),
    ]
    return {
        "world_spec": ws_s4,
        "case_reloc": {
            "reloc_dest": reloc_dest,
            "reloc_forced": reloc_forced,
            "eta_m": eta_m,
            "arrive_tick": t_adv,
            "after_arrive_cannons": after_arrive_cannons,
            "fleet": _serialize_fleet_state(fl_r, QTY_SCALE),
            "events": r_reloc.accounting.events,
            "tel": _serialize_telemetry(ai_r, ("fl_reloc",)),
        },
        "case_redzone": {
            "red_hull_raw": red_hull,
            "hull_after": red_hull_after,
            "repair_complete_tick": red_repair_tick,
            "cannons_after": red_cannons_after,
            "fleet": _serialize_fleet_state(fl_red, QTY_SCALE),
            "events": r_red.accounting.events,
            "tel": _serialize_telemetry(ai_red, ("fl_red",)),
        },
        "case_export_guard": {
            "has_exp_tea": has_exp_tea,
            "has_exp_cannons": has_exp_cannons,
            "fleet": _serialize_fleet_state(fl_exp, QTY_SCALE),
            "events": r_exp.accounting.events,
        },
        "case_step5": {
            "small_cargo_cap_str": "6",
            "dest": s5_dest,
            "fleet": _serialize_fleet_state(fl_s5, QTY_SCALE),
            "events": r_st5.accounting.events,
            "tel": s5_tel,
        },
    }, cc


def _build_section5_reposition_7b(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "salt", "tea", "silk")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(12, 1)),
        ("quanzhou", "naha", Fraction(6, 1)),
        ("naha", "macau", Fraction(6, 1)),
        ("ningbo", "naha", Fraction(10, 1)),
    ]
    city_specs = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 2 * QTY_SCALE, "rice": 2 * QTY_SCALE, "salt": 3 * QTY_SCALE, "silk": 2 * QTY_SCALE},
            "ningbo": {"tea": 280 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "macau": {"tea": 1 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 1 * QTY_SCALE},
            "naha": {"tea": 260 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 50 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "macau": {"tea": Fraction(30), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
        },
        depths={"naha": HarborDepth.SHALLOW},
    )

    cfg_classic = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=False,
        initial_stagger_max_ticks=0,
    )
    r_c = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes,
        trader_cash={"t_c": 20_000}, enable_hull_repair=False, enable_lighterage=True, enable_shipbuilding=False,
    )
    ws_c = _world_spec_json(r_c, city_specs, lanes, tracked)
    fl_c = r_c.world.fleet_registry.create_fleet(
        "fl_c", owner_account=aid("trader", "t_c"), port_id="quanzhou",
        ships=(Ship("sc1", tmpl.ship_types["fuchuan"]),),
        sea_chart=r_c.world.sea_chart, arrived_tick=0,
    )
    ai_c = PureIntRefTraderAI(config=cfg_classic)
    ai_c.handle_docked_trader_fleet(r_c.world, fl_c, "quanzhou", 24)
    c_dest = fl_c.voyage.route.destination_port_id if fl_c.voyage else None
    c_tel = _serialize_telemetry(ai_c, ("fl_c",))

    city_piggy = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 2 * QTY_SCALE, "rice": 180 * QTY_SCALE, "salt": 3 * QTY_SCALE, "silk": 2 * QTY_SCALE},
            "ningbo": {"tea": 280 * QTY_SCALE, "rice": 20 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "macau": {"tea": 1 * QTY_SCALE, "rice": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 50 * QTY_SCALE},
            "naha": {"tea": 280 * QTY_SCALE, "rice": 20 * QTY_SCALE, "salt": 50 * QTY_SCALE, "silk": 50 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(10), "rice": Fraction(24), "salt": Fraction(10), "silk": Fraction(10)},
            "macau": {"tea": Fraction(30), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "naha": {"tea": Fraction(10), "rice": Fraction(24), "salt": Fraction(10), "silk": Fraction(10)},
        },
        depths={"naha": HarborDepth.SHALLOW},
    )
    cfg_piggy = replace(
        cfg_classic,
        compare_empty_reposition_against_local=True,
        allow_reposition_piggyback_cargo=True,
        reposition_origin_reservation_ratio=Fraction(4, 5),
        same_owner_reservation_only=True,
        empty_reposition_vs_local_min_ratio=Fraction(1, 1),
    )

    r_p = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_piggy, lanes=lanes,
        trader_cash={"t_same": 20_000, "t_diff": 20_000}, enable_hull_repair=False, enable_lighterage=True, enable_shipbuilding=False,
    )
    ws_p = _world_spec_json(r_p, city_piggy, lanes, tracked)
    fl_p1 = r_p.world.fleet_registry.create_fleet(
        "fl_p1", owner_account=aid("trader", "t_same"), port_id="quanzhou",
        ships=(Ship("sp1", tmpl.ship_types["fuchuan"]),),
        sea_chart=r_p.world.sea_chart, arrived_tick=0,
    )
    r_p.world.fleet_registry.create_fleet(
        "fl_p2", owner_account=aid("trader", "t_same"), port_id="quanzhou",
        ships=(Ship("sp2", tmpl.ship_types["fuchuan"]),),
        sea_chart=r_p.world.sea_chart, arrived_tick=0,
    )
    r_p.world.fleet_registry.create_fleet(
        "fl_p3", owner_account=aid("trader", "t_diff"), port_id="quanzhou",
        ships=(Ship("sp3", tmpl.ship_types["fuchuan"]),),
        sea_chart=r_p.world.sea_chart, arrived_tick=0,
    )
    ai_p = PureIntRefTraderAI(config=cfg_piggy)
    raw_intel_p = {cid: capture_live_city_intel(r_p.world, cid, current_tick=24) for cid in r_p.world.list_city_ids()}
    ai_p.handle_docked_trader_fleet(r_p.world, fl_p1, "quanzhou", 24)
    maps_same = _build_projected_intel_maps(
        world=r_p.world, raw_intel=raw_intel_p, exclude_fleet_id="fl_p2",
        config=cfg_piggy, planned_returns=ai_p._planned_returns,
        planned_reposition_buys=ai_p._planned_reposition_buys, owner_account=aid("trader", "t_same"),
    )
    maps_diff = _build_projected_intel_maps(
        world=r_p.world, raw_intel=raw_intel_p, exclude_fleet_id="fl_p3",
        config=cfg_piggy, planned_returns=ai_p._planned_returns,
        planned_reposition_buys=ai_p._planned_reposition_buys, owner_account=aid("trader", "t_diff"),
    )
    same_future_nb_tea = maps_same[1]["ningbo"].stock_of("tea").raw
    diff_future_nb_tea = maps_diff[1]["ningbo"].stock_of("tea").raw

    city_cmp = _make_base_city_specs(
        stocks_by_city={
            "quanzhou": {"tea": 2 * QTY_SCALE, "rice": 110 * QTY_SCALE, "salt": 3 * QTY_SCALE, "silk": 2 * QTY_SCALE},
            "ningbo": {"tea": 3 * QTY_SCALE, "rice": 8 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "macau": {"tea": 300 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
            "naha": {"tea": 1 * QTY_SCALE, "rice": 40 * QTY_SCALE, "salt": 40 * QTY_SCALE, "silk": 40 * QTY_SCALE},
        },
        dc_by_city={
            "quanzhou": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "ningbo": {"tea": Fraction(10), "rice": Fraction(18), "salt": Fraction(10), "silk": Fraction(10)},
            "macau": {"tea": Fraction(10), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
            "naha": {"tea": Fraction(35), "rice": Fraction(10), "salt": Fraction(10), "silk": Fraction(10)},
        },
    )

    def _run_cmp(min_ratio: Fraction) -> tuple[str | None, str | None]:
        cfg_m = replace(
            cfg_classic,
            compare_empty_reposition_against_local=True,
            empty_reposition_vs_local_min_ratio=min_ratio,
        )
        rm = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=city_cmp, lanes=lanes,
            trader_cash={"t_m": 20_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
        )
        rf = _build_4port_world(
            tmpl, tracked_goods=tracked, city_specs=city_cmp, lanes=lanes,
            trader_cash={"t_m": 20_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False,
        )
        fl1 = rm.world.fleet_registry.create_fleet(
            "fl_cm", owner_account=aid("trader", "t_m"), port_id="quanzhou",
            ships=(Ship("sm1", tmpl.ship_types["niaochuan"]),),
            sea_chart=rm.world.sea_chart, arrived_tick=0,
        )
        fl2 = rf.world.fleet_registry.create_fleet(
            "fl_cm", owner_account=aid("trader", "t_m"), port_id="quanzhou",
            ships=(Ship("sm1", tmpl.ship_types["niaochuan"]),),
            sea_chart=rf.world.sea_chart, arrived_tick=0,
        )
        ai1 = PureIntRefTraderAI(config=cfg_m)
        ai2 = TrampTraderAI(config=cfg_m)
        ai1.handle_docked_trader_fleet(rm.world, fl1, "quanzhou", 24)
        ai2.handle_docked_trader_fleet(rf.world, fl2, "quanzhou", 24)
        return (
            fl1.voyage.route.destination_port_id if fl1.voyage else None,
            fl2.voyage.route.destination_port_id if fl2.voyage else None,
        )

    cmp_lo_pure, cmp_lo_frz = _run_cmp(Fraction(1, 1))
    cmp_hi_pure, cmp_hi_frz = _run_cmp(Fraction(10, 1))

    cc = [
        ("s5a_classic_reposition", c_dest in ("ningbo", "naha") and c_tel["global"]["reposition_dispatches"] == 1),
        ("s5b_piggyback_and_same_owner", bool(ai_p._planned_reposition_buys) and same_future_nb_tea < diff_future_nb_tea),
        ("s5b_fuchuan_avoids_shallow_naha", fl_p1.voyage is not None and fl_p1.voyage.route.destination_port_id == "ningbo"),
        ("s5c_compare_ratio_flip", cmp_lo_pure == "macau" and cmp_hi_pure == "ningbo" and cmp_lo_pure == cmp_lo_frz and cmp_hi_pure == cmp_hi_frz),
    ]
    return {
        "world_spec_classic": ws_c,
        "classic_dest": c_dest,
        "classic_fleet": _serialize_fleet_state(fl_c, QTY_SCALE),
        "classic_tel": c_tel,
        "world_spec_piggy": ws_p,
        "piggy_fleet1": _serialize_fleet_state(fl_p1, QTY_SCALE),
        "piggy_ai_maps": _serialize_ai_maps(ai_p),
        "piggy_events": r_p.accounting.events,
        "piggy_tel": _serialize_telemetry(ai_p, ("fl_p1",)),
        "same_future_nb_tea": same_future_nb_tea,
        "diff_future_nb_tea": diff_future_nb_tea,
        "world_spec_cmp": _world_spec_json(
            _build_4port_world(tmpl, tracked_goods=tracked, city_specs=city_cmp, lanes=lanes, trader_cash={"t_m": 20_000}, enable_hull_repair=False, enable_lighterage=False, enable_shipbuilding=False),
            city_cmp, lanes, tracked,
        ),
        "cmp_lo_dest": cmp_lo_pure,
        "cmp_hi_dest": cmp_hi_pure,
    }, cc


def _build_section6_end_to_end_lifecycle(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "tea", "silk", "salt", "timber", "cloth", "tools", "tung_oil", "hemp", "bricks")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(8, 1)),
        ("quanzhou", "naha", Fraction(10, 1)),
    ]
    plenty = {
        "timber": 600 * QTY_SCALE,
        "cloth": 400 * QTY_SCALE,
        "tools": 300 * QTY_SCALE,
        "tung_oil": 300 * QTY_SCALE,
        "hemp": 300 * QTY_SCALE,
        "bricks": 200 * QTY_SCALE,
    }
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("fujian", "ming_coastal"),
            "daily_consumption": {g: Fraction(10) for g in tracked} | {"rice": Fraction(20)},
            "stocks_raw": {"tea": 260 * QTY_SCALE, "rice": 60 * QTY_SCALE, "silk": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE, **plenty},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("ming_coastal", "jiangnan"),
            "daily_consumption": {g: Fraction(10) for g in tracked} | {"tea": Fraction(24)},
            "stocks_raw": {g: 60 * QTY_SCALE for g in tracked} | {"tea": 3 * QTY_SCALE, "rice": 200 * QTY_SCALE},
        },
        "macau": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("guangdong", "ming_coastal"),
            "daily_consumption": {g: Fraction(10) for g in tracked} | {"silk": Fraction(20)},
            "stocks_raw": {g: 60 * QTY_SCALE for g in tracked} | {"silk": 200 * QTY_SCALE},
        },
        "naha": {
            "depth": HarborDepth.SHALLOW,
            "shipyard_tier": ShipyardTier.SMALL,
            "regions": ("ryukyu",),
            "daily_consumption": {g: Fraction(10) for g in tracked},
            "stocks_raw": {g: 60 * QTY_SCALE for g in tracked},
        },
    }
    trader_cash = {"t_e2e": 40_000, "p_buyer": 10_000}
    player_cash = {"p1": 8_000}
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash=trader_cash,
        player_cash=player_cash,
        enable_hull_repair=True,
        enable_lighterage=True,
        enable_shipbuilding=True,
        sb_cfg_override=replace(tmpl.sb_config, enabled=True),
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)
    sbm = w.shipbuilding_manager
    assert sbm is not None

    st_nio = tmpl.ship_types["niaochuan"]
    warn_hull = int(st_nio.max_hull * HULL_SCALE * Fraction(3, 5))
    fl = w.fleet_registry.create_fleet(
        "fl_e2e", owner_account=aid("trader", "t_e2e"), port_id="quanzhou",
        ships=(Ship("s_e1", st_nio, current_hull_raw=warn_hull),),
        sea_chart=w.sea_chart, arrived_tick=24, home_port_id="quanzhou",
    )
    fl.cargo_hold.deposit_with_total_cost(
        "silk", Quantity(raw=15 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(150, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=12),
    )

    pwh = WarehouseId(owner_type=WarehouseOwnerType.PLAYER, owner_id="p1", city_id="quanzhou")
    rig.wh_registry.create_warehouse(pwh)
    w.get_city("quanzhou").buy_order_book.create_order(
        owner_account=aid("player", "p1"),
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="ws_e2e",
        good_id="silk",
        quantity=Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(195, 1),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=pwh,
        order_id="ord_p1_silk",
    )

    # 下單造一艘 niaochuan 並透過真實 _complete_sb_order_physically 完工成 READY_FOR_PICKUP
    sb_ord = sbm.place_order(
        world=w, port_id="quanzhou", buyer_account=aid("trader", "t_e2e"),
        ship_type_id="niaochuan", target_fleet_id="fl_e2e", approved_day=1,
    )
    assert sb_ord is not None
    _complete_sb_order_physically(sbm, w, sb_ord.order_id, start_day=1, forced_ready_day=1)

    init_totals = _snapshot_wh_and_fleets(w, (rig.wh_registry.get_warehouse(pwh),))
    cfg_e2e = replace(
        tmpl.trader_config,
        enable_freshness_risk_discount=False,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=True,
        preventive_restock_good_ids=frozenset({"rice"}),
        initial_stagger_max_ticks=4,
        initial_stagger_seed=11,
    )
    adv_e2e = replace(tmpl.advisor_config, enabled=True, enable_liner_loops=False)
    ai = PureIntRefTraderAI(config=cfg_e2e, advisor_config=adv_e2e)
    ai._initial_start_tick = {"fl_e2e": 28}
    ai._initial_stagger_initialized = True
    w._current_day = 1
    rig.accounting.events.clear()

    ai.handle_docked_trader_fleet(w, fl, "quanzhou", 24)
    snap_t24 = _serialize_fleet_state(fl, QTY_SCALE)
    ai.handle_docked_trader_fleet(w, fl, "quanzhou", 28)
    snap_t28 = _serialize_fleet_state(fl, QTY_SCALE)
    rep_done_t = fl.repair_complete_tick
    w._current_tick = rep_done_t
    w._current_day = rep_done_t // TICKS_PER_DAY
    ai.handle_docked_trader_fleet(w, fl, "quanzhou", rep_done_t)
    snap_after = _serialize_fleet_state(fl, QTY_SCALE)

    after_totals = _snapshot_wh_and_fleets(w, (rig.wh_registry.get_warehouse(pwh),))
    verify_global_goods_conservation(
        before_totals=init_totals,
        after_totals=after_totals,
        qty_scale=w.config.qty_scale,
    )
    ledger_ok = _ledger_conserved(w)
    goods_ok = True
    p1_wh_silk = rig.wh_registry.get_warehouse(pwh).quantity_of("silk").raw
    accts_after = {
        f"{a.account_type.value}:{a.entity_id}": w.ledger.balance_of(a).raw
        for a in sorted(w.ledger.list_accounts(), key=lambda x: (x.account_type.value, x.entity_id))
    }

    cc = [
        ("s6_stagger_wait_t24", snap_t24["status"] == "docked" and bool(snap_t24["cargo"])),
        ("s6_unload_and_routine_repair_t28", snap_t28["repair_complete_tick"] > 28 and not snap_t28["cargo"]),
        ("s6_claim_and_dispatch_after_repair", len(snap_after["ships_hull_raw"]) == 2 and snap_after["status"] == "sailing"),
        ("s6_p1_wh_silk_5000", p1_wh_silk == 5 * QTY_SCALE),
        ("s6_ledger_and_goods_conserved", ledger_ok and goods_ok),
    ]
    return {
        "world_spec": init_spec,
        "trader_cash": trader_cash,
        "player_cash": player_cash,
        "order_max_unit_price_str": "195",
        "warn_hull_raw": warn_hull,
        "sb_order_id": sb_ord.order_id,
        "rep_done_tick": rep_done_t,
        "snap_t24": snap_t24,
        "snap_t28": snap_t28,
        "snap_after": snap_after,
        "p1_wh_silk_raw": p1_wh_silk,
        "balances_after": accts_after,
        "events": rig.accounting.events,
        "tel": _serialize_telemetry(ai, ("fl_e2e",)),
        "ledger_conserved": ledger_ok,
        "goods_conserved": goods_ok,
    }, cc


def _build_section7_real_world_16city_crosscheck(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    for _ in range(3):
        world.advance_day()

    now_tick = world.current_tick
    city_ids = sorted(world.list_city_ids())
    tracked = sorted(tmpl.base_prices.keys())

    dockyard_acct = next(iter(built.dockyard_accounts.values()))
    lighterage_acct = next(iter(built.lighterage_accounts.values()))
    gov_cash_raw: dict[str, int] = {
        g_acct.entity_id: int(world.ledger.balance_of(g_acct).raw)
        for g_acct in sorted(built.gov_accounts.values(), key=lambda x: x.entity_id)
    }

    cities_snap: dict[str, Any] = {}
    for cid in city_ids:
        sim = world.get_city(cid)
        lt_mgr = world.harbor_lighterage_manager
        depth_s = lt_mgr.harbor_depth_of(cid).value if lt_mgr is not None else HarborDepth.DEEP.value
        ctax = sim.market.city_tax_account
        cities_snap[cid] = {
            "depth": depth_s,
            "gov_entity": sim.market.gov_account.entity_id,
            "city_tax_account_type": ctax.account_type.value,
            "city_tax_entity": ctax.entity_id,
            "city_tax_cash_raw": int(world.ledger.balance_of(ctax).raw),
            "tax_rate": frac_int_pair(sim.market.trade_tax_rate),
            "city_trade_tax_share": frac_int_pair(sim.market.city_trade_tax_share),
            "specialty_goods": sorted(sim.market.specialty_goods),
            "daily_consumption": {
                gid: bf_pair(sim.market.daily_consumption.consumption_of(gid))
                for gid in tracked
            },
            "stocks_raw": {
                gid: int(sim.city_warehouse.quantity_of(gid).raw)
                for gid in tracked
            },
            "city_cash_raw": int(world.ledger.balance_of(AccountId(AccountType.CITY, cid)).raw),
        }

    traders_bal = {
        aid_obj.entity_id: int(world.ledger.balance_of(aid_obj).raw)
        for aid_obj in sorted(built.trader_accounts.values(), key=lambda x: x.entity_id)
    }

    # 為全 16 個港口各擇一代表性真實船隊強制停靠且滿 min_stay，保留其餘約 50 支船隊在途提供真實投射
    all_tr_fleets = sorted(
        (fl for fl in world.fleet_registry.list_fleets() if fl.owner_account.account_type is AccountType.TRADER),
        key=lambda f: f.fleet_id,
    )
    selected_port_for_fleet: dict[str, str] = {}
    used_fids: set[str] = set()
    for cid in city_ids:
        picked: Fleet | None = None
        for fl in all_tr_fleets:
            if fl.fleet_id not in used_fids and fl.status.value == "docked" and fl.current_port_id == cid:
                picked = fl
                break
        if picked is None:
            for fl in all_tr_fleets:
                if fl.fleet_id not in used_fids and fl.home_port_id == cid:
                    picked = fl
                    break
        if picked is None:
            for fl in all_tr_fleets:
                if fl.fleet_id not in used_fids:
                    picked = fl
                    break
        assert picked is not None
        used_fids.add(picked.fleet_id)
        selected_port_for_fleet[picked.fleet_id] = cid

    dock_arrived_tick = max(0, now_tick - world.config.port_min_stay_ticks)
    fleets_snap: list[dict[str, Any]] = []
    docked_eval_ids: list[str] = []
    for fl in all_tr_fleets:
        cargo_ser: dict[str, Any] = {}
        for gid in sorted(fl.cargo_hold.list_active_goods()):
            q_raw = fl.cargo_hold.quantity_of(gid).raw
            if q_raw > 0:
                age = fl.cargo_hold.lot_age_of(gid)
                cargo_ser[gid] = {
                    "qty_raw": q_raw,
                    "total_cost_raw": fl.cargo_hold.total_cost_of(gid).raw,
                    "ex_tax_cost_raw": fl.cargo_hold.ex_tax_cost_raw_of(gid),
                    "hops_held": age.hops_held if age is not None else 0,
                    "first_loaded_tick": age.first_loaded_tick if age is not None else 0,
                }
        eval_port = selected_port_for_fleet.get(fl.fleet_id)
        if eval_port is not None:
            status_val = "docked"
            cur_port_val: str | None = eval_port
            arr_t = dock_arrived_tick
            rep_t = 0
            floor_t = 0
            voy_ser: dict[str, Any] | None = None
            docked_eval_ids.append(fl.fleet_id)
        else:
            status_val = fl.status.value
            cur_port_val = fl.current_port_id
            arr_t = fl.arrived_tick
            rep_t = fl.repair_complete_tick
            floor_t = fl.min_depart_tick_floor
            voy_ser = (
                {
                    "origin": fl.voyage.route.origin_port_id,
                    "destination": fl.voyage.route.destination_port_id,
                    "departed_tick": fl.voyage.departed_tick,
                    "eta_tick": fl.voyage.departed_tick + fl.voyage.eta_ticks,
                }
                if fl.voyage is not None
                else None
            )
        fleets_snap.append({
            "fleet_id": fl.fleet_id,
            "owner_entity": fl.owner_account.entity_id,
            "home_port_id": fl.home_port_id,
            "status": status_val,
            "current_port_id": cur_port_val,
            "arrived_tick": arr_t,
            "repair_complete_tick": rep_t,
            "min_depart_tick_floor": floor_t,
            "voyage": voy_ser,
            "ships": [
                {
                    "ship_id": s.ship_id,
                    "ship_type_id": s.ship_type.ship_type_id,
                    "hull_raw": s.effective_hull_raw,
                }
                for s in fl.ships
            ],
            "cargo": cargo_ser,
        })

    dockyard_bal_raw = int(world.ledger.balance_of(dockyard_acct).raw)
    lighterage_bal_raw = int(world.ledger.balance_of(lighterage_acct).raw)

    def _build_16city_rig() -> tuple[WorldRig, dict[str, FleetMandate]]:
        led = Ledger(world.config.money_scale, trader_allow_negative_buy=world.ledger.trader_allow_negative_buy)
        for g_ent, g_bal in sorted(gov_cash_raw.items()):
            led.register_account(AccountId(AccountType.GOV, g_ent), Money(raw=g_bal, scale=world.config.money_scale))
        led.register_account(dockyard_acct, Money(raw=dockyard_bal_raw, scale=world.config.money_scale))
        led.register_account(lighterage_acct, Money(raw=lighterage_bal_raw, scale=world.config.money_scale))
        for t_ent, bal in sorted(traders_bal.items()):
            led.register_account(AccountId(AccountType.TRADER, t_ent), Money(raw=bal, scale=world.config.money_scale))
        acc = _TraderAIAccounting()
        wh_reg = WarehouseRegistry(qty_scale=world.config.qty_scale, money_scale=world.config.money_scale)
        cities_d: dict[str, SingleCitySimulation] = {}
        for cid in city_ids:
            cs = cities_snap[cid]
            c_acct = AccountId(AccountType.CITY, cid)
            g_acct = AccountId(AccountType.GOV, str(cs["gov_entity"]))
            t_acct = AccountId(AccountType(str(cs["city_tax_account_type"])), str(cs["city_tax_entity"]))
            led.register_account(c_acct, Money(raw=int(cs["city_cash_raw"]), scale=world.config.money_scale))
            if t_acct != c_acct:
                led.register_account(t_acct, Money(raw=int(cs["city_tax_cash_raw"]), scale=world.config.money_scale))
            wh = wh_reg.create_warehouse(WarehouseId(owner_type=WarehouseOwnerType.CITY, owner_id=cid, city_id=cid))
            src_sim = world.get_city(cid)
            sim_cfg = replace(
                src_sim.config,
                per_capita_consumption={}, necessity_shortage_penalties={},
                consumer_good_bonuses={}, wages_by_class={}, rents_by_class={},
            )
            sim = SingleCitySimulation(
                city_id=cid, config=sim_cfg, price_model=tmpl.price_model, tracked_goods=tuple(tracked),
                specialty_goods=frozenset(cs["specialty_goods"]),
                initial_populations=src_sim.populations, initial_satisfactions=None,
                housing_buildings=(), workshops=(), ledger=led, warehouse_registry=wh_reg,
                city_account=c_acct, gov_account=g_acct, city_warehouse=wh,
                municipal_treasury_account=t_acct,
            )
            sim.market.update_daily_consumption(src_sim.market.daily_consumption)
            sim.market.set_accounting_engine(cast(Any, acc))
            for gid in tracked:
                q_raw = int(cs["stocks_raw"][gid])
                if q_raw > 0:
                    wh.deposit(gid, Quantity(raw=q_raw, scale=world.config.qty_scale), unit_cost=tmpl.base_prices[gid])
            cities_d[cid] = sim

        freg = FleetRegistry(money_scale=world.config.money_scale, qty_scale=world.config.qty_scale)
        freg.set_accounting_engine(cast(Any, acc))
        h_specs: dict[str, PortHarborSpec] = {}
        r_yards: dict[str, PortShipyard] = {}
        for cid in city_ids:
            cs = cities_snap[cid]
            g_acct = AccountId(AccountType.GOV, str(cs["gov_entity"]))
            h_specs[cid] = PortHarborSpec(
                port_id=cid, harbor_depth=HarborDepth(cs["depth"]),
                owner_account=lighterage_acct,
                city_account=AccountId(AccountType.CITY, cid), gov_account=g_acct,
                lighterage_share=Fraction(1, 1), city_share=Fraction(0, 1), gov_share=Fraction(0, 1), mars_share=Fraction(0, 1),
            )
            r_yards[cid] = PortShipyard(
                port_id=cid, owner_account=dockyard_acct,
                city_account=AccountId(AccountType.CITY, cid), gov_account=g_acct,
                price_multiplier=Fraction(1, 1), speed_multiplier=Fraction(1, 1),
                city_share=Fraction(0, 1), gov_share=Fraction(0, 1), mars_share=Fraction(0, 1), dockyard_share=Fraction(1, 1),
            )
        lt_m = HarborLighterageManager(config=replace(tmpl.lighterage_config, enabled=True), ports=h_specs, money_scale=world.config.money_scale)
        hr_m = HullRepairManager(config=replace(tmpl.hull_config, enabled=False), shipyards_by_port=r_yards, ticks_per_day=world.config.ticks_per_day, money_scale=world.config.money_scale)
        w2 = MultiCityWorld(
            config=world.config, sea_chart=world.sea_chart, ledger=led, cities=cities_d, fleet_registry=freg,
            harbor_lighterage_manager=lt_m, hull_repair_manager=hr_m, accounting_engine=cast(Any, acc),
        )
        w2._current_tick = now_tick
        w2._current_day = now_tick // world.config.ticks_per_day
        for fs in fleets_snap:
            ships = tuple(
                Ship(s["ship_id"], tmpl.ship_types[s["ship_type_id"]], current_hull_raw=int(s["hull_raw"]))
                for s in fs["ships"]
            )
            voy = fs["voyage"]
            start_port = str(fs["current_port_id"]) if fs["current_port_id"] else str(voy["origin"])
            fl = freg.create_fleet(
                fs["fleet_id"], owner_account=AccountId(AccountType.TRADER, fs["owner_entity"]),
                port_id=start_port, ships=ships, sea_chart=w2.sea_chart,
                arrived_tick=int(fs["arrived_tick"]), home_port_id=fs["home_port_id"],
            )
            fl.set_dock_timing_state(
                arrived_tick=int(fs["arrived_tick"]),
                repair_complete_tick=int(fs["repair_complete_tick"]),
                min_depart_tick_floor=int(fs["min_depart_tick_floor"]),
            )
            for gid, cd in fs["cargo"].items():
                fl.cargo_hold.deposit_with_total_cost(
                    gid, Quantity(raw=int(cd["qty_raw"]), scale=world.config.qty_scale),
                    Money(raw=int(cd["total_cost_raw"]), scale=world.config.money_scale),
                    ex_tax_cost_raw=int(cd["ex_tax_cost_raw"]),
                    source_lot_age=CargoLotAge(hops_held=int(cd["hops_held"]), first_loaded_tick=int(cd["first_loaded_tick"])),
                )
            if fs["status"] == "sailing" and voy is not None:
                freg.depart_fleet(
                    fleet_id=fl.fleet_id,
                    destination_port_id=str(voy["destination"]),
                    sea_chart=w2.sea_chart,
                    current_tick=int(voy["departed_tick"]),
                    port_min_stay_ticks=0,
                    min_voyage_ticks=1,
                    hull_config=None,
                )
        mandates_cp = dict(built.trader_ai._mandates)
        return WorldRig(world=w2, accounting=acc, wh_registry=wh_reg, tracked_goods=tuple(tracked)), mandates_cp

    rig_pure, mandates_src = _build_16city_rig()
    rig_frz, _ = _build_16city_rig()

    t_cfg_16 = replace(
        tmpl.trader_config,
        enable_top_k_route_dispersion=False,
        initial_stagger_max_ticks=0,
    )
    adv_cfg_16 = built.trader_advisor_config
    assert adv_cfg_16 is not None
    archetypes = {k: v.value for k, v in built.trader_ai._trader_archetypes.items()}
    ai_p16 = PureIntRefTraderAI(config=t_cfg_16, advisor_config=adv_cfg_16, trader_archetypes=built.trader_ai._trader_archetypes)
    ai_f16 = TrampTraderAI(config=t_cfg_16, advisor_config=adv_cfg_16, trader_archetypes=built.trader_ai._trader_archetypes)
    for ax in (ai_p16, ai_f16):
        ax._mandates = dict(mandates_src)
        ax._away_hops = dict(built.trader_ai._away_hops)

    results_16: list[dict[str, Any]] = []
    frz_match_count = 0
    for fid in sorted(docked_eval_ids):
        fl_p = rig_pure.world.fleet_registry.get_fleet(fid)
        fl_f = rig_frz.world.fleet_registry.get_fleet(fid)
        port_id = str(fl_p.current_port_id)
        ev_before = len(rig_pure.accounting.events)
        ai_p16.handle_docked_trader_fleet(rig_pure.world, fl_p, port_id, now_tick)
        ai_f16.handle_docked_trader_fleet(rig_frz.world, fl_f, port_id, now_tick)
        p_dest = fl_p.voyage.route.destination_port_id if fl_p.voyage else None
        f_dest = fl_f.voyage.route.destination_port_id if fl_f.voyage else None
        p_buy = {g: fl_p.cargo_hold.quantity_of(g).raw for g in sorted(fl_p.cargo_hold.list_active_goods())}
        f_buy = {g: fl_f.cargo_hold.quantity_of(g).raw for g in sorted(fl_f.cargo_hold.list_active_goods())}
        matched = (p_dest == f_dest) and (p_buy == f_buy)
        if matched:
            frz_match_count += 1
        results_16.append({
            "fleet_id": fid,
            "port_id": port_id,
            "pure_dest": p_dest,
            "frz_dest": f_dest,
            "pure_cargo_raw": p_buy,
            "pure_events": rig_pure.accounting.events[ev_before:],
            "matched_frozen": matched,
        })

    cc = [
        ("s7_16city_all16_evaluated", len(results_16) == len(city_ids)),
        ("s7_16city_frz_100pct_match", frz_match_count == len(results_16)),
        ("s7_16city_ledger_conserved", _ledger_conserved(rig_pure.world)),
    ]
    return {
        "now_tick": now_tick,
        "money_scale": world.config.money_scale,
        "qty_scale": world.config.qty_scale,
        "ticks_per_day": world.config.ticks_per_day,
        "port_min_stay_ticks": world.config.port_min_stay_ticks,
        "min_voyage_ticks": world.config.min_voyage_ticks,
        "trader_allow_negative": world.ledger.trader_allow_negative_buy,
        "gov_cash_raw": gov_cash_raw,
        "dockyard_entity": dockyard_acct.entity_id,
        "dockyard_cash_raw": dockyard_bal_raw,
        "lighterage_entity": lighterage_acct.entity_id,
        "lighterage_cash_raw": lighterage_bal_raw,
        "traders_cash_raw": traders_bal,
        "tracked_goods": tracked,
        "cities": cities_snap,
        "fleets": fleets_snap,
        "archetypes": archetypes,
        "mandates": {fid: serialize_mandate(m) for fid, m in sorted(mandates_src.items())},
        "away_hops": {k: int(v) for k, v in sorted(built.trader_ai._away_hops.items())},
        "eval_results": results_16,
        "frz_match_count": frz_match_count,
        "frz_total_count": len(results_16),
        "tel": _serialize_telemetry(ai_p16, [r["fleet_id"] for r in results_16]),
    }, cc


def build_with_crosscheck() -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tmpl = _load_templates()
    s1, cc1 = _build_section1_stagger_and_tools(tmpl)
    s2, cc2 = _build_section2_roamer_funnel_and_aging(tmpl)
    s3, cc3 = _build_section3_home_port_and_forced_2hop(tmpl)
    s4, cc4 = _build_section4_stop_loss_and_redzone(tmpl)
    s5, cc5 = _build_section5_reposition_7b(tmpl)
    s6, cc6 = _build_section6_end_to_end_lifecycle(tmpl)
    s7, cc7 = _build_section7_real_world_16city_crosscheck(tmpl)

    payload: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "module": "trader_ai_batch3_dispatch",
        "stagger_and_three_tools": s1,
        "roamer_funnel_and_aging_eta_guard": s2,
        "home_port_loop_and_forced_2hop": s3,
        "stop_loss_7a_and_redzone_repair": s4,
        "reposition_7b_piggyback_and_compare": s5,
        "end_to_end_docked_lifecycle": s6,
        "real_world_16city_crosscheck": s7,
    }
    return payload, cc1 + cc2 + cc3 + cc4 + cc5 + cc6 + cc7


def build() -> dict[str, Any]:
    payload, checks = build_with_crosscheck()
    failed = [name for name, ok in checks if not ok]
    if failed:
        raise AssertionError(f"M4B Batch 3 黃金檢核未通過：{failed}")
    return payload


def run_cross_check() -> int:
    payload, checks = build_with_crosscheck()
    passed = sum(1 for _, ok in checks if ok)
    total = len(checks)
    s7 = payload["real_world_16city_crosscheck"]
    print(
        f"[M4B-Batch3 cross-check] {passed}/{total} ({100.0 * passed / max(1, total):.2f}%) "
        f"matched vs frozen Python TrampTraderAI; 16-city eval={s7['frz_match_count']}/{s7['frz_total_count']}"
    )
    for name, ok in checks:
        print(f"  - {name}: {'OK' if ok else 'MISMATCH'}")
    return 0 if passed == total else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or cross-check M4B Batch 3 golden JSON.")
    parser.add_argument("--cross-check", action="store_true", help="Run layer-2 cross-check vs frozen Python TrampTraderAI.")
    parser.add_argument("--write", action="store_true", help="Write JSON output directly.")
    args = parser.parse_args()
    if args.cross_check:
        rc = run_cross_check()
        if not args.write:
            return rc
    data = build()
    if args.write or not args.cross_check:
        OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT_PATH.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
        print(f"wrote {OUTPUT_PATH}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

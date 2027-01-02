"""M4C 批次二黃金檔產生器：simulation.gd（單城 60 天四帳閉環 ＋ 舊制 10 天 ＋ 護欄防呆）。

用法：
  PYTHONPATH=src python3 scripts/godot_golden_m4c_simulation.py --summary
"""

from __future__ import annotations

import argparse
from fractions import Fraction
from pathlib import Path
import sys
from typing import Any, cast

from silver_sim.accounting import AccountingEngine, PnLBucket
from silver_sim.construction import ConstructionRulesConfig, HousingZoneQuota
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, FleetRegistry, Ship, fleet_buy_from_market, fleet_sell_to_market
from silver_sim.ledger import MARS_POOL_ACCOUNT, AccountId, AccountType, Ledger
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.settlement import RESIDENT_SUPPLY_PRIORITY, ResidentClass, SettlementReport
from silver_sim.simulation import HousingBuildingSpec, SingleCitySimulation, WorkshopState
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world_data import WorldDataBundle, build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

SCHEMA_VERSION = 1
SOURCE_TAG = "l4d-accepted"
DEFAULT_DAYS_PER_YEAR = 360
HOUSING_STD_CAPEX_RAW = 246_000
WORKSHOP_STD_CAPEX_BY_TIER_RAW = {1: 69_600, 2: 139_200, 3: 181_200}
MILESTONE_DAYS = frozenset({1, 10, 20, 25, 30, 35, 45, 60})
SIM_DAYS_FOUR_ACCT = 60
SIM_DAYS_LEGACY = 10


def _frac_pair(v: Fraction) -> list[str]:
    return [str(v.numerator), str(v.denominator)]


def _acct_row(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def _aid(t_str: str, eid: str) -> AccountId:
    return AccountId(AccountType(t_str), eid)


def _format_money_raw(raw: int, money_scale: int) -> str:
    neg = raw < 0
    val = -raw if neg else raw
    whole, frac = divmod(val, money_scale)
    sign = "-" if neg and val > 0 else ""
    return f"{sign}{whole:,}.{frac:02d}"


def _serialize_bucket_exact(b: PnLBucket) -> dict[str, Any]:
    return {
        "sales_revenue_raw": b.sales_revenue_raw,
        "repair_income_raw": b.repair_income_raw,
        "shipbuilding_income_raw": b.shipbuilding_income_raw,
        "lighterage_income_raw": b.lighterage_income_raw,
        "rent_income_raw": b.rent_income_raw,
        "city_tax_income_raw": b.city_tax_income_raw,
        "gov_tax_income_raw": b.gov_tax_income_raw,
        "land_rent_income_raw": b.land_rent_income_raw,
        "total_revenue_raw": b.total_revenue_raw,
        "cogs_raw": b.cogs_raw,
        "gross_profit_raw": b.gross_profit_raw,
        "trade_tax_raw": b.trade_tax_raw,
        "crew_wages_raw": b.crew_wages_raw,
        "ship_repair_raw": b.ship_repair_raw,
        "lighterage_fee_raw": b.lighterage_fee_raw,
        "workshop_wages_raw": b.workshop_wages_raw,
        "land_rent_raw": b.land_rent_raw,
        "total_opex_raw": b.total_opex_raw,
        "operating_net_profit_raw": b.operating_net_profit_raw,
        "capex_ship_purchase_raw": b.capex_ship_purchase_raw,
        "capex_construction_cash_raw": b.capex_construction_cash_raw,
        "capex_construction_materials_raw": b.capex_construction_materials_raw,
        "capex_housing_raw": b.capex_housing_raw,
        "capex_workshop_raw": b.capex_workshop_raw,
        "total_capex_raw": b.total_capex_raw,
        "non_operating_net_raw": b.non_operating_net_raw,
        "non_operating_expense_raw": b.non_operating_expense_raw,
    }


class _SimCityStub:
    def __init__(self, city_id: str, city_account: AccountId) -> None:
        self.city_id = city_id
        self.city_account = city_account


class _SimAccWorld:
    def __init__(
        self,
        *,
        ledger: Ledger,
        city_id: str,
        city_account: AccountId,
        warehouses: list[Warehouse],
        fleet_registry: FleetRegistry,
    ) -> None:
        self.ledger = ledger
        self._city_stub = _SimCityStub(city_id, city_account)
        self._warehouses = list(warehouses)
        self.fleet_registry = fleet_registry

    def list_city_ids(self) -> list[str]:
        return [self._city_stub.city_id]

    def get_city(self, cid: str) -> _SimCityStub:
        assert cid == self._city_stub.city_id
        return self._city_stub

    def all_warehouses(self) -> list[Warehouse]:
        return list(self._warehouses)


def _export_exact_summary_min(
    engine: AccountingEngine,
    led: Ledger,
    sim: SingleCitySimulation,
    whs: list[Warehouse],
    fleet_reg: FleetRegistry,
) -> dict[str, Any]:
    ctx = cast(Any, _SimAccWorld(
        ledger=led,
        city_id=sim.city_id,
        city_account=sim.city_account,
        warehouses=whs,
        fleet_registry=fleet_reg,
    ))
    cash_r = engine.verify_cash_reconciliation(ctx)
    lord_r = engine.verify_city_lord_division_reconciliation(ctx)
    return {
        "accounting_cash_reconcile_max_diff_raw": cash_r.max_abs_diff_raw,
        "city_lord_division_reconcile_max_diff_raw": lord_r.max_abs_diff_raw,
    }


def _total_goods_by_good(whs: list[Warehouse], fls: list[Fleet]) -> dict[str, int]:
    totals: dict[str, int] = {}
    for wh in whs:
        for gid in wh.list_goods():
            q = wh.quantity_of(gid).raw
            if q != 0:
                totals[gid] = totals.get(gid, 0) + q
    for fl in fls:
        for gid in fl.cargo_hold.list_active_goods():
            q = fl.cargo_hold.quantity_of(gid).raw
            if q != 0:
                totals[gid] = totals.get(gid, 0) + q
    return totals


def _serialize_config(sim: SingleCitySimulation) -> dict[str, Any]:
    cfg = sim.config
    return {
        "money_scale": cfg.money_scale,
        "qty_scale": cfg.qty_scale,
        "trade_tax_rate": _frac_pair(cfg.trade_tax_rate),
        "inactive_city_workshop_weight": _frac_pair(cfg.inactive_city_workshop_weight),
        "per_capita_consumption": {
            cls.value: {gid: _frac_pair(v) for gid, v in sorted(gm.items())}
            for cls, gm in cfg.per_capita_consumption.items()
        },
        "necessity_shortage_penalties": {
            cls.value: {gid: _frac_pair(v) for gid, v in sorted(gm.items())}
            for cls, gm in cfg.necessity_shortage_penalties.items()
        },
        "consumer_good_bonuses": {
            cls.value: {gid: _frac_pair(v) for gid, v in sorted(gm.items())}
            for cls, gm in cfg.consumer_good_bonuses.items()
        },
        "wages_by_class": {cls.value: _frac_pair(v) for cls, v in cfg.wages_by_class.items()},
        "rents_by_class": {cls.value: _frac_pair(v) for cls, v in cfg.rents_by_class.items()},
        "satisfaction_config": {
            "sat_max": _frac_pair(cfg.satisfaction_config.sat_max),
            "base_cap": _frac_pair(cfg.satisfaction_config.base_cap),
            "migration_threshold": _frac_pair(cfg.satisfaction_config.migration_threshold),
            "rise_step": _frac_pair(cfg.satisfaction_config.rise_step),
            "fall_step": _frac_pair(cfg.satisfaction_config.fall_step),
            "shortage_min_speed_ratio": _frac_pair(cfg.satisfaction_config.shortage_min_speed_ratio),
            "rich_inherit_elite_consumer_quorum": bool(cfg.satisfaction_config.rich_inherit_elite_consumer_quorum),
        },
        "population_flow_config": {
            "sat_max": _frac_pair(cfg.population_flow_config.sat_max),
            "migration_threshold": _frac_pair(cfg.population_flow_config.migration_threshold),
            "leave_threshold": _frac_pair(cfg.population_flow_config.leave_threshold),
            "rich_demote_threshold": _frac_pair(cfg.population_flow_config.rich_demote_threshold),
            "daily_upgrade_rate_cap": _frac_pair(cfg.population_flow_config.daily_upgrade_rate_cap),
            "daily_unemployed_demote_ratio": _frac_pair(cfg.population_flow_config.daily_unemployed_demote_ratio),
            "migration_speed_per_point": _frac_pair(cfg.population_flow_config.migration_speed_per_point),
            "unemployed_poor_migration_threshold": cfg.population_flow_config.unemployed_poor_migration_threshold,
            "leave_speed_per_point": _frac_pair(cfg.population_flow_config.leave_speed_per_point),
            "rich_demote_speed_per_point": _frac_pair(cfg.population_flow_config.rich_demote_speed_per_point),
            "poor_floor_vacancy_ratio": _frac_pair(cfg.population_flow_config.poor_floor_vacancy_ratio),
            "mothballed_poor_floor_weight": _frac_pair(cfg.population_flow_config.mothballed_poor_floor_weight),
            "rich_can_leave_city_directly": bool(cfg.population_flow_config.rich_can_leave_city_directly),
        },
        "local_production_reference_weight": _frac_pair(cfg.local_production_reference_weight),
        "inactive_city_workshop_production_weight": _frac_pair(cfg.inactive_city_workshop_production_weight),
        "active_city_workshop_min_reference_ratio": _frac_pair(cfg.active_city_workshop_min_reference_ratio),
        "city_trade_tax_share": _frac_pair(cfg.city_trade_tax_share),
        "land_rent_enabled": cfg.land_rent_enabled,
        "housing_land_rent_by_zone": {k: _frac_pair(v) for k, v in sorted(cfg.housing_land_rent_by_zone.items())},
        "workshop_land_rent_by_tier": {str(k): _frac_pair(v) for k, v in sorted(cfg.workshop_land_rent_by_tier.items())},
        "housing_zone_scores": dict(sorted(cfg.housing_zone_scores.items())),
        "housing_standard_beds": cfg.housing_standard_beds,
        "min_reference_rates_by_good": {k: _frac_pair(v) for k, v in sorted(cfg.min_reference_rates_by_good.items())},
    }


def _serialize_profiles(pm: FiveBandPriceModel, goods: tuple[str, ...]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for gid in goods:
        p: GoodPriceProfile = pm.profile_of(gid)
        out[gid] = {
            "base_price": _frac_pair(p.base_price),
            "price_floor": _frac_pair(p.price_floor),
            "price_ceiling": _frac_pair(p.price_ceiling),
            "elasticity": _frac_pair(p.elasticity),
            "band0_width_days": _frac_pair(p.band0_width_days),
            "band1_width_days": _frac_pair(p.band1_width_days),
            "band2_base_width_days": _frac_pair(p.band2_base_width_days),
            "specialty_band2_multiplier": _frac_pair(p.specialty_band2_multiplier),
            "band2_half_swing_ratio": _frac_pair(p.band2_half_swing_ratio),
            "band1_swing_ratio": _frac_pair(p.band1_swing_ratio),
        }
    return out


def _serialize_ship_type(bundle: WorldDataBundle) -> dict[str, Any]:
    st = bundle.ship_types[0]
    return {
        "ship_type_id": st.ship_type_id,
        "speed_cells_per_tick": _frac_pair(st.speed_cells_per_tick),
        "cargo_capacity": _frac_pair(st.cargo_capacity),
        "crew_wage_per_day": _frac_pair(Fraction(st.standard_crew) * bundle.rules.sailor_wage_per_day),
        "min_crew": st.min_crew,
        "standard_crew": st.standard_crew,
        "max_crew": st.max_crew,
        "sailor_wage_per_day": _frac_pair(bundle.rules.sailor_wage_per_day),
        "max_hull": _frac_pair(st.max_hull),
        "base_wear_rate_per_sailing_day": _frac_pair(st.base_wear_rate_per_sailing_day),
        "rough_sea_wear_factor": _frac_pair(st.rough_sea_wear_factor),
        "base_price": _frac_pair(st.base_price),
        "reference_price": _frac_pair(st.reference_price),
        "ship_role": st.ship_role.value,
        "buildable": st.buildable,
        "capturable": st.capturable,
        "draft_class": st.draft_class.value,
        "cannons": st.cannons,
        "deterrence_rating": _frac_pair(st.deterrence_rating),
        "boarding_mult": _frac_pair(st.boarding_mult),
        "anti_boarding": st.anti_boarding,
        "origin_region": st.origin_region,
        "repair_cost_multiplier": _frac_pair(st.repair_cost_multiplier),
        "build_days": st.build_days,
    }


def _build_four_account_60d(bundle: WorldDataBundle) -> dict[str, Any]:
    bw = build_world_from_data(bundle)
    ref_city = bw.world.get_city("yazhou")
    m_scale = ref_city.config.money_scale
    q_scale = ref_city.config.qty_scale
    cid = "yazhou"

    city_acct = AccountId(AccountType.CITY, cid)
    lord_acct = AccountId(AccountType.CITY_LORD, cid)
    treasury_acct = AccountId(AccountType.CITY_TREASURY, cid)
    gov_acct = AccountId(AccountType.GOV, "gov_ming")
    player_acct = AccountId(AccountType.PLAYER, "p_main")
    trader_acct = AccountId(AccountType.TRADER, "t_ext")

    init_bals_list: list[tuple[AccountId, int]] = [
        (city_acct, 0),
        (lord_acct, 25_000_000),
        (treasury_acct, 0),
        (gov_acct, 0),
        (player_acct, 10_000_000),
        (trader_acct, 35_000_000),
    ]
    led = Ledger(money_scale=m_scale)
    for acct, raw_bal in init_bals_list:
        led.register_account(acct, Money(raw=raw_bal, scale=m_scale))

    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wh_city = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, cid, cid))
    init_city_wh_rows: list[list[Any]] = []
    for gid in sorted(ref_city.city_warehouse.list_goods()):
        q_raw = ref_city.city_warehouse.quantity_of(gid).raw
        c_raw = ref_city.city_warehouse.total_cost_of(gid).raw
        ac_raw = ref_city.city_warehouse.accounting_cost_raw_of(gid)
        if q_raw > 0:
            wh_city.deposit_with_total_cost(gid, Quantity(q_raw, q_scale), Money(c_raw, m_scale), accounting_cost_raw=ac_raw)
            init_city_wh_rows.append([gid, q_raw, c_raw, ac_raw])

    wh_player = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, cid, "p_main"))
    goods_map = bundle.goods_by_id()
    init_player_stock_defs: list[tuple[str, int]] = [
        ("timber", 16_000),
        ("bricks", 12_000),
        ("tools", 6_000),
        ("rice", 4_000),
        ("hemp", 60_000),
    ]
    init_player_wh_rows: list[list[Any]] = []
    for gid, q_raw in sorted(init_player_stock_defs):
        unit_px = goods_map[gid].base_price
        tot_cost_raw = (q_raw * unit_px.numerator * m_scale) // (q_scale * unit_px.denominator)
        wh_player.deposit_with_total_cost(gid, Quantity(q_raw, q_scale), Money(tot_cost_raw, m_scale), accounting_cost_raw=tot_cost_raw)
        init_player_wh_rows.append([gid, q_raw, tot_cost_raw, tot_cost_raw])

    # SeaChart + External Fleet (25 niaochuan ships -> 2500 capacity units)
    chart = SeaChart(
        nodes=(SeaNode(cid, SeaNodeType.PORT), SeaNode("quanzhou", SeaNodeType.PORT)),
        lanes=(),
    )
    from silver_sim.fleet import ShipTypeSpec
    st_data = bundle.ship_types[0]
    ship_spec = ShipTypeSpec(
        ship_type_id=st_data.ship_type_id,
        speed_cells_per_tick=st_data.speed_cells_per_tick,
        cargo_capacity=st_data.cargo_capacity,
        crew_wage_per_day=Fraction(st_data.standard_crew) * bundle.rules.sailor_wage_per_day,
        min_crew=st_data.min_crew,
        standard_crew=st_data.standard_crew,
        max_crew=st_data.max_crew,
        sailor_wage_per_day=bundle.rules.sailor_wage_per_day,
        max_hull=st_data.max_hull,
        base_wear_rate_per_sailing_day=st_data.base_wear_rate_per_sailing_day,
        rough_sea_wear_factor=st_data.rough_sea_wear_factor,
        base_price=st_data.base_price,
        ship_role=st_data.ship_role,
        buildable=st_data.buildable,
        capturable=st_data.capturable,
        draft_class=st_data.draft_class,
        origin_region=st_data.origin_region,
        repair_cost_multiplier=st_data.repair_cost_multiplier,
        reference_price=st_data.reference_price,
        build_days=st_data.build_days,
    )
    fleet_reg = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    ships = tuple(Ship(f"s_ext_{idx}", ship_spec) for idx in range(25))
    fl_ext = fleet_reg.create_fleet(
        "fl_ext_1",
        owner_account=trader_acct,
        port_id=cid,
        ships=ships,
        sea_chart=chart,
    )
    ext_init_goods: list[tuple[str, int]] = [
        ("rice", 750_000),
        ("salt", 300_000),
        ("meat", 150_000),
        ("sugar", 180_000),
        ("bricks", 150_000),
        ("tools", 90_000),
        ("liquor", 80_000),
        ("porcelain", 40_000),
        ("silk", 40_000),
        ("lacquerware", 40_000),
        ("spices", 40_000),
        ("timber", 30_000),
    ]
    init_fleet_cargo_rows: list[list[Any]] = []
    for gid, q_raw in sorted(ext_init_goods):
        unit_px = goods_map[gid].base_price
        tot_c = (q_raw * unit_px.numerator * m_scale) // (q_scale * unit_px.denominator)
        fl_ext.cargo_hold.deposit_with_total_cost(gid, Quantity(q_raw, q_scale), Money(tot_c, m_scale), ex_tax_cost_raw=tot_c)
        init_fleet_cargo_rows.append([gid, q_raw, tot_c, tot_c])

    # Cross-zone quota: 150 initial inner + 40 = 190 capacity; 100 initial outer + 40 = 140 capacity
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=190,
        city_outer_bed_capacity=140,
        initial_inner_used_beds=150,
        initial_outer_used_beds=100,
        initial_suburb_used_beds=0,
    )

    sim = SingleCitySimulation(
        city_id=cid,
        config=ref_city.config,
        price_model=ref_city.price_model,
        tracked_goods=ref_city.tracked_goods,
        specialty_goods=frozenset(ref_city.market.specialty_goods),
        initial_populations=dict(ref_city.populations),
        initial_satisfactions=dict(ref_city.satisfactions),
        housing_buildings=ref_city.housing_buildings,
        workshops=ref_city.workshops,
        ledger=led,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh_city,
        housing_zone_quota=quota,
        construction_rules=ref_city.construction_rules,
        governor_account=player_acct,
        municipal_treasury_account=treasury_acct,
        city_lord_account=lord_acct,
    )

    engine = AccountingEngine(
        money_scale=m_scale,
        qty_scale=q_scale,
        housing_standard_capex_raw=HOUSING_STD_CAPEX_RAW,
        housing_standard_beds=40,
        workshop_standard_capex_by_tier_raw=WORKSHOP_STD_CAPEX_BY_TIER_RAW,
        days_per_year=DEFAULT_DAYS_PER_YEAR,
    )
    sim.set_accounting_engine(engine)

    all_whs = [wh_city, wh_player]
    all_fls = [fl_ext]

    acc_world = _SimAccWorld(
        ledger=led,
        city_id=cid,
        city_account=city_acct,
        warehouses=all_whs,
        fleet_registry=fleet_reg,
    )
    engine.capture_initial_baselines(cast(Any, acc_world))

    # Cumulative goods tracker across all warehouses + fleet cargo + produced + used
    initial_global_goods = _total_goods_by_good(all_whs, all_fls)
    cum_produced: dict[str, int] = {}
    cum_res_used: dict[str, int] = {}
    cum_ws_in: dict[str, int] = {}
    cum_constr_used: dict[str, int] = {}

    ce = bundle.rules.city_expansion
    base_prices: dict[str, Fraction] = {gid: goods_map[gid].base_price for gid in ref_city.tracked_goods}
    h_req_mats = {g: Quantity(q.numerator * q_scale, q_scale) for g, q in ce.housing_build_materials.items()}
    h_mat_val = sum((h_req_mats[g].raw * base_prices[g].numerator * m_scale) // (q_scale * base_prices[g].denominator) for g in h_req_mats)
    h_cash_mult = ce.housing_construction_cash_cost_ratio_of_materials
    assert h_cash_mult is not None
    h_cash_cost_raw = (h_mat_val * h_cash_mult.numerator) // h_cash_mult.denominator

    w1_req_mats = {g: Quantity(q.numerator * q_scale, q_scale) for g, q in ce.workshop_build_materials_by_tier[1].items()}
    w1_mat_val = sum((w1_req_mats[g].raw * base_prices[g].numerator * m_scale) // (q_scale * base_prices[g].denominator) for g in w1_req_mats)
    w1_cash_raw = (w1_mat_val * ce.construction_cash_cost_ratio_of_materials.numerator) // ce.construction_cash_cost_ratio_of_materials.denominator

    w2_req_mats = {g: Quantity(q.numerator * q_scale, q_scale) for g, q in ce.workshop_build_materials_by_tier[2].items()}
    w2_mat_val = sum((w2_req_mats[g].raw * base_prices[g].numerator * m_scale) // (q_scale * base_prices[g].denominator) for g in w2_req_mats)
    w2_cash_raw = (w2_mat_val * ce.construction_cash_cost_ratio_of_materials.numerator) // ce.construction_cash_cost_ratio_of_materials.denominator

    w3_req_mats = {g: Quantity(q.numerator * q_scale, q_scale) for g, q in ce.workshop_build_materials_by_tier[3].items()}
    w3_mat_val = sum((w3_req_mats[g].raw * base_prices[g].numerator * m_scale) // (q_scale * base_prices[g].denominator) for g in w3_req_mats)
    w3_cash_raw = (w3_mat_val * ce.construction_cash_cost_ratio_of_materials.numerator) // ce.construction_cash_cost_ratio_of_materials.denominator

    def _accumulate_settlement_goods(rep: SettlementReport) -> None:
        for inv in rep.inventory_conservation:
            gid = inv.good_id
            if inv.new_output.raw > 0:
                cum_produced[gid] = cum_produced.get(gid, 0) + inv.new_output.raw
            if inv.resident_used.raw > 0:
                cum_res_used[gid] = cum_res_used.get(gid, 0) + inv.resident_used.raw
            if inv.workshop_inputs.raw > 0:
                cum_ws_in[gid] = cum_ws_in.get(gid, 0) + inv.workshop_inputs.raw
            if inv.construction_used.raw > 0:
                cum_constr_used[gid] = cum_constr_used.get(gid, 0) + inv.construction_used.raw

    def _drain_pending_constr() -> None:
        for gid, q_raw in sim.consume_pending_construction_consumed().items():
            if q_raw > 0:
                cum_constr_used[gid] = cum_constr_used.get(gid, 0) + q_raw

    daily_scripts: list[dict[str, Any]] = []
    milestones: list[dict[str, Any]] = []
    day30_recomputed: bool | None = None
    day35_recomputed: bool | None = None

    for day in range(1, SIM_DAYS_FOUR_ACCT + 1):
        pre_ops: list[dict[str, Any]] = []
        between_ops: list[dict[str, Any]] = []
        two_stage = day in (30, 35)

        # Periodic fleet supply & specialty purchases
        if day % 2 == 1:
            for gid, qty_raw in (
                ("rice", 24_000),
                ("salt", 9_000),
                ("meat", 4_000),
                ("sugar", 5_500),
                ("bricks", 3_500),
                ("tools", 2_000),
                ("liquor", 2_000),
                ("porcelain", 1_000),
                ("silk", 1_000),
                ("lacquerware", 1_000),
                ("spices", 1_000),
            ):
                if fl_ext.cargo_hold.quantity_of(gid).raw >= qty_raw:
                    fleet_sell_to_market(fleet=fl_ext, market=sim.market, round_index=day, good_id=gid, quantity=Quantity(qty_raw, q_scale))
                    pre_ops.append({"op": "market_sell", "good_id": gid, "qty_raw": qty_raw})

        if day == 3:
            # Draw bricks surplus down to create shortfall for Day 5 h_lord_1 buy order
            qty_b = 8_000
            fleet_buy_from_market(fleet=fl_ext, market=sim.market, round_index=day, current_tick=day * 24, good_id="bricks", quantity=Quantity(qty_b, q_scale), default_good_cargo_space=Fraction(1, 1))
            pre_ops.append({"op": "market_buy", "good_id": "bricks", "qty_raw": qty_b})

        if day in (4, 10, 16, 24, 34, 42, 52):
            for gid, qty_raw in (("tea", 4_000), ("hemp", 5_000), ("timber", 5_000), ("cloth", 2_000), ("tung_oil", 2_000)):
                if sim.market.max_buyable_quantity(gid).raw >= qty_raw + 5_000:
                    fleet_buy_from_market(fleet=fl_ext, market=sim.market, round_index=day, current_tick=day * 24, good_id=gid, quantity=Quantity(qty_raw, q_scale), default_good_cargo_space=Fraction(1, 1))
                    pre_ops.append({"op": "market_buy", "good_id": gid, "qty_raw": qty_raw})

        if day == 5:
            # CITY_LORD starts housing h_lord_1 (40 beds -> inner_core score 100)
            sim.start_housing_construction(
                owner_account=lord_acct,
                owner_warehouse=wh_city,
                beds=40,
                required_materials=h_req_mats,
                base_prices=base_prices,
                total_build_days=ce.housing_build_days,
                cash_cost=Money(h_cash_cost_raw, m_scale),
                round_index=day,
                project_id="proj_h_lord_1",
                building_id="h_lord_1",
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_housing",
                "owner_account": _acct_row(lord_acct),
                "warehouse_owner_type": "city",
                "warehouse_owner_id": cid,
                "beds": 40,
                "required_materials": {g: q.raw for g, q in sorted(h_req_mats.items())},
                "total_build_days": ce.housing_build_days,
                "cash_cost_raw": h_cash_cost_raw,
                "project_id": "proj_h_lord_1",
                "building_id": "h_lord_1",
            })

        if day == 6:
            # Fleet partially delivers bricks to buy order (with 100% trade tax to CITY_TREASURY)
            deliv_q = 2_000
            sim.deliver_fleet_to_buy_orders(fleet=fl_ext, good_id="bricks", max_quantity=Quantity(deliv_q, q_scale), round_index=day)
            _drain_pending_constr()
            pre_ops.append({"op": "deliver_buy_orders", "good_id": "bricks", "max_qty_raw": deliv_q})
            # Sell 10,000 bricks into market so Step 4 on Day 7/8 fills remaining shortfall tax-free at locked price!
            sell_b = 10_000
            fleet_sell_to_market(fleet=fl_ext, market=sim.market, round_index=day, good_id="bricks", quantity=Quantity(sell_b, q_scale))
            pre_ops.append({"op": "market_sell", "good_id": "bricks", "qty_raw": sell_b})

        if day == 12:
            # CITY_LORD starts workshop ws_lord_new_1 (tea T1, poor, 30 max)
            sim.start_workshop_construction(
                owner_account=lord_acct,
                owner_warehouse=wh_city,
                worker_class=ResidentClass.POOR,
                max_workers=30,
                output_good_id="tea",
                full_output_qty=Quantity(7_500, q_scale),
                full_input_demands=(),
                required_materials=w1_req_mats,
                base_prices=base_prices,
                total_build_days=ce.workshop_build_days,
                cash_cost=Money(w1_cash_raw, m_scale),
                round_index=day,
                project_id="proj_ws_lord_1",
                workshop_id="ws_lord_new_1",
                recipe_id="ws_tea",
                tier=1,
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_workshop",
                "owner_account": _acct_row(lord_acct),
                "warehouse_owner_type": "city",
                "warehouse_owner_id": cid,
                "worker_class": "poor",
                "max_workers": 30,
                "output_good_id": "tea",
                "full_output_qty_raw": 7_500,
                "full_input_demands": [],
                "required_materials": {g: q.raw for g, q in sorted(w1_req_mats.items())},
                "total_build_days": ce.workshop_build_days,
                "cash_cost_raw": w1_cash_raw,
                "project_id": "proj_ws_lord_1",
                "workshop_id": "ws_lord_new_1",
                "recipe_id": "ws_tea",
                "tier": 1,
            })

        if day == 18:
            # PLAYER starts housing h_player_1 (40 beds -> city_outer score 60) AND workshop ws_player_1 (cloth T2 -> player_wh)
            sim.start_housing_construction(
                owner_account=player_acct,
                owner_warehouse=wh_player,
                beds=40,
                required_materials=h_req_mats,
                base_prices=base_prices,
                total_build_days=ce.housing_build_days,
                cash_cost=Money(h_cash_cost_raw, m_scale),
                round_index=day,
                project_id="proj_h_player_1",
                building_id="h_player_1",
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_housing",
                "owner_account": _acct_row(player_acct),
                "warehouse_owner_type": "player",
                "warehouse_owner_id": "p_main",
                "beds": 40,
                "required_materials": {g: q.raw for g, q in sorted(h_req_mats.items())},
                "total_build_days": ce.housing_build_days,
                "cash_cost_raw": h_cash_cost_raw,
                "project_id": "proj_h_player_1",
                "building_id": "h_player_1",
            })
            # Deposit hemp into player_wh for future ws_player_1 cloth production + sell extra bricks/timber via fl_ext buy orders
            # Player already has 8k timber (8k left) + 6k bricks (6k left) + 6k tools -> needs 14k timber, 10k bricks, 4k tools.
            # Shortfall (6k timber, 4k bricks) will post PortBuyOrders which fl_ext can fill or fl_ext delivers!
            sim.start_workshop_construction(
                owner_account=player_acct,
                owner_warehouse=wh_player,
                worker_class=ResidentClass.MIDDLE,
                max_workers=30,
                output_good_id="cloth",
                full_output_qty=Quantity(6_000, q_scale),
                full_input_demands=(("hemp", Quantity(12_000, q_scale)),),
                required_materials=w2_req_mats,
                base_prices=base_prices,
                total_build_days=ce.workshop_build_days,
                cash_cost=Money(w2_cash_raw, m_scale),
                round_index=day,
                project_id="proj_ws_player_1",
                workshop_id="ws_player_1",
                recipe_id="ws_cloth",
                tier=2,
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_workshop",
                "owner_account": _acct_row(player_acct),
                "warehouse_owner_type": "player",
                "warehouse_owner_id": "p_main",
                "worker_class": "middle",
                "max_workers": 30,
                "output_good_id": "cloth",
                "full_output_qty_raw": 6_000,
                "full_input_demands": [["hemp", 12_000]],
                "required_materials": {g: q.raw for g, q in sorted(w2_req_mats.items())},
                "total_build_days": ce.workshop_build_days,
                "cash_cost_raw": w2_cash_raw,
                "project_id": "proj_ws_player_1",
                "workshop_id": "ws_player_1",
                "recipe_id": "ws_cloth",
                "tier": 2,
            })

        if day in (19, 23, 33):
            # fl_ext delivers timber, bricks, and tools buy orders for active construction
            for gid_d in ("timber", "bricks", "tools"):
                avail_f = fl_ext.cargo_hold.quantity_of(gid_d).raw
                if avail_f > 0 and sim.buy_order_book.has_orders_for_good(gid_d):
                    rcpts_d = sim.deliver_fleet_to_buy_orders(fleet=fl_ext, good_id=gid_d, max_quantity=Quantity(avail_f, q_scale), round_index=day)
                    _drain_pending_constr()
                    if rcpts_d:
                        pre_ops.append({"op": "deliver_buy_orders", "good_id": gid_d, "max_qty_raw": avail_f})

        if day == 22:
            # CITY_LORD starts housing h_lord_2 (40 beds -> spills into suburb score 40!)
            sim.start_housing_construction(
                owner_account=lord_acct,
                owner_warehouse=wh_city,
                beds=40,
                required_materials=h_req_mats,
                base_prices=base_prices,
                total_build_days=ce.housing_build_days,
                cash_cost=Money(h_cash_cost_raw, m_scale),
                round_index=day,
                project_id="proj_h_lord_2",
                building_id="h_lord_2",
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_housing",
                "owner_account": _acct_row(lord_acct),
                "warehouse_owner_type": "city",
                "warehouse_owner_id": cid,
                "beds": 40,
                "required_materials": {g: q.raw for g, q in sorted(h_req_mats.items())},
                "total_build_days": ce.housing_build_days,
                "cash_cost_raw": h_cash_cost_raw,
                "project_id": "proj_h_lord_2",
                "building_id": "h_lord_2",
            })

        if day == 25:
            # Throttle CITY_LORD hemp workshops to 1/2 + mothball ws_fuzhou_timber_2
            sim.set_owner_good_capacity_ratio(owner_account=lord_acct, good_id="timber", capacity_ratio=Fraction(1, 2), day=day)
            sim.mothball_workshop("ws_yazhou_timber_2", day=day)
            pre_ops.append({"op": "set_cap_ratio", "owner_account": _acct_row(lord_acct), "good_id": "timber", "capacity_ratio": _frac_pair(Fraction(1, 2)), "day": day})
            pre_ops.append({"op": "mothball", "workshop_id": "ws_yazhou_timber_2", "day": day})

        if day == 32:
            # CITY_LORD starts elite workshop ws_lord_elite_1 (porcelain T3, elite, 30 max)
            sim.start_workshop_construction(
                owner_account=lord_acct,
                owner_warehouse=wh_city,
                worker_class=ResidentClass.ELITE,
                max_workers=30,
                output_good_id="porcelain",
                full_output_qty=Quantity(4_200, q_scale),
                full_input_demands=(("timber", Quantity(8_400, q_scale)), ("tools", Quantity(4_200, q_scale))),
                required_materials=w3_req_mats,
                base_prices=base_prices,
                total_build_days=ce.workshop_build_days,
                cash_cost=Money(w3_cash_raw, m_scale),
                round_index=day,
                project_id="proj_ws_lord_elite_1",
                workshop_id="ws_lord_elite_1",
                recipe_id="ws_porcelain",
                tier=3,
            )
            _drain_pending_constr()
            pre_ops.append({
                "op": "start_workshop",
                "owner_account": _acct_row(lord_acct),
                "warehouse_owner_type": "city",
                "warehouse_owner_id": cid,
                "worker_class": "elite",
                "max_workers": 30,
                "output_good_id": "porcelain",
                "full_output_qty_raw": 4_200,
                "full_input_demands": [["timber", 8_400], ["tools", 4_200]],
                "required_materials": {g: q.raw for g, q in sorted(w3_req_mats.items())},
                "total_build_days": ce.workshop_build_days,
                "cash_cost_raw": w3_cash_raw,
                "project_id": "proj_ws_lord_elite_1",
                "workshop_id": "ws_lord_elite_1",
                "recipe_id": "ws_porcelain",
                "tier": 3,
            })

        if two_stage:
            pre_snap = sim.advance_day_steps_1_to_8()
            if day == 35:
                sim.reopen_workshop("ws_yazhou_timber_2", day=35)
                sim.set_owner_good_capacity_ratio(owner_account=lord_acct, good_id="timber", capacity_ratio=Fraction(1, 1), day=35)
                between_ops.append({"op": "reopen", "workshop_id": "ws_yazhou_timber_2", "day": 35})
                between_ops.append({"op": "set_cap_ratio", "owner_account": _acct_row(lord_acct), "good_id": "timber", "capacity_ratio": _frac_pair(Fraction(1, 1)), "day": 35})
            dirty_before_step10 = sim._consumption_and_ref_dirty  # noqa: SLF001
            day_rep = sim.finalize_day_step_10(pre_snap)
            if day == 30:
                assert not dirty_before_step10
                day30_recomputed = dirty_before_step10
            else:
                assert dirty_before_step10
                day35_recomputed = dirty_before_step10
        else:
            day_rep = sim.advance_day()

        engine.record_city_daily_settlement(
            city_id=cid,
            city_account=city_acct,
            settlement=day_rep.settlement,
            locked_market_prices=day_rep.locked_prices,
        )
        _accumulate_settlement_goods(day_rep.settlement)
        _drain_pending_constr()

        daily_scripts.append({
            "day": day,
            "pre_ops": pre_ops,
            "two_stage": two_stage,
            "between_ops": between_ops,
        })

        if day in MILESTONE_DAYS:
            milestones.append({
                "day": day,
                "populations": {cls.value: sim.populations[cls] for cls in RESIDENT_SUPPLY_PRIORITY},
                "total_beds": sim.total_beds,
                "empty_beds": sim.total_beds - sim.total_population,
                "locked_prices": {g: _frac_pair(v) for g, v in sorted(day_rep.locked_prices.items())},
                "post_settlement_prices": {g: _frac_pair(v) for g, v in sorted(day_rep.post_settlement_prices.items())},
                "post_settlement_bands": {g: int(v.value) for g, v in sorted(day_rep.post_settlement_bands.items())},
                "satisfactions": {cls.value: _frac_pair(sim.satisfactions[cls]) for cls in RESIDENT_SUPPLY_PRIORITY},
                "workshops_summary": [
                    {
                        "workshop_id": ws.workshop_id,
                        "active_workers": ws.active_workers,
                        "is_mothballed": ws.is_mothballed,
                        "capacity_ratio": _frac_pair(ws.effective_capacity_ratio),
                    }
                    for ws in sim.workshops
                ],
                "city_wh_stocks": {g: sim.city_warehouse.quantity_of(g).raw for g in sorted(sim.city_warehouse.list_goods())},
                "city_treasury_balance_raw": led.balance_of(treasury_acct).raw,
                "city_lord_balance_raw": led.balance_of(lord_acct).raw,
                "active_buy_orders_count": len(sim.buy_order_book.list_active_orders()),
                "active_projects_count": len(sim.construction_manager.active_projects()) if sim.construction_manager else 0,
                "completed_project_ids": list(day_rep.completed_project_ids),
            })

    # Verify cumulative goods conservation across all 60 days
    final_global_goods = _total_goods_by_good(all_whs, all_fls)
    all_goods = sorted(set(initial_global_goods.keys()) | set(final_global_goods.keys()) | set(cum_produced.keys()) | set(cum_res_used.keys()) | set(cum_ws_in.keys()) | set(cum_constr_used.keys()))
    goods_max_diff = 0
    for gid in all_goods:
        s0 = initial_global_goods.get(gid, 0)
        p_q = cum_produced.get(gid, 0)
        r_q = cum_res_used.get(gid, 0)
        w_q = cum_ws_in.get(gid, 0)
        c_q = cum_constr_used.get(gid, 0)
        s1 = final_global_goods.get(gid, 0)
        diff = abs((s0 + p_q - r_q - w_q - c_q) - s1)
        if diff > goods_max_diff:
            goods_max_diff = diff
    assert goods_max_diff == 0

    money_rep = led.verify_conservation()
    exact_min = _export_exact_summary_min(engine, led, sim, all_whs, fleet_reg)
    assert exact_min["accounting_cash_reconcile_max_diff_raw"] == 0
    assert exact_min["city_lord_division_reconcile_max_diff_raw"] == 0
    assert money_rep.imbalance.raw == 0
    assert isinstance(ref_city.price_model, FiveBandPriceModel)

    lord_ws_bucket = engine._city_lord_workshop_buckets.get(lord_acct, PnLBucket())  # noqa: SLF001
    lord_h_bucket = engine._city_lord_housing_buckets.get(lord_acct, PnLBucket())  # noqa: SLF001
    lord_comb_bucket = engine.account_bucket_of(lord_acct)
    treas_bucket = engine.account_bucket_of(treasury_acct)

    return {
        "city_id": cid,
        "money_scale": m_scale,
        "qty_scale": q_scale,
        "days_per_year": DEFAULT_DAYS_PER_YEAR,
        "housing_standard_capex_raw": HOUSING_STD_CAPEX_RAW,
        "housing_standard_beds": 40,
        "workshop_standard_capex_by_tier_raw": {str(k): v for k, v in WORKSHOP_STD_CAPEX_BY_TIER_RAW.items()},
        "accounts": {
            "city": _acct_row(city_acct),
            "city_lord": _acct_row(lord_acct),
            "city_treasury": _acct_row(treasury_acct),
            "gov": _acct_row(gov_acct),
            "governor": _acct_row(player_acct),
            "player": _acct_row(player_acct),
            "trader": _acct_row(trader_acct),
        },
        "initial_balances": [[_acct_row(a), raw] for a, raw in init_bals_list],
        "config": _serialize_config(sim),
        "tracked_goods": list(ref_city.tracked_goods),
        "specialty_goods": sorted(ref_city.market.specialty_goods),
        "price_profiles": _serialize_profiles(ref_city.price_model, ref_city.tracked_goods),
        "base_prices": {g: _frac_pair(v) for g, v in sorted(base_prices.items())},
        "initial_city_warehouse": init_city_wh_rows,
        "initial_player_warehouse": init_player_wh_rows,
        "initial_populations": {cls.value: ref_city.populations[cls] for cls in RESIDENT_SUPPLY_PRIORITY},
        "initial_satisfactions": {cls.value: _frac_pair(ref_city.satisfactions[cls]) for cls in RESIDENT_SUPPLY_PRIORITY},
        "initial_housing_buildings": [
            {
                "building_id": hb.building_id,
                "owner_account": _acct_row(hb.owner_account),
                "beds": hb.beds,
                "location_score": hb.location_score,
                "zone_ring": hb.zone_ring,
            }
            for hb in ref_city.housing_buildings
        ],
        "initial_workshops": [
            {
                "workshop_id": ws.workshop_id,
                "owner_account": _acct_row(ws.owner_account),
                "warehouse_id": [ws.warehouse_id.owner_type.value, ws.warehouse_id.city_id, ws.warehouse_id.owner_id],
                "worker_class": ws.worker_class.value,
                "active_workers": ws.active_workers,
                "max_workers": ws.max_workers,
                "is_mothballed": ws.is_mothballed,
                "output_good_id": ws.output_good_id,
                "full_output_qty_raw": ws.full_output_qty.raw,
                "full_input_demands": [[g, q.raw] for g, q in ws.full_input_demands],
                "completed_day": ws.completed_day,
                "capacity_ratio": _frac_pair(ws.effective_capacity_ratio),
                "recipe_id": ws.recipe_id,
                "tier": ws.tier,
            }
            for ws in ref_city.workshops
        ],
        "housing_zone_quota": {
            "inner_core_score": 100,
            "city_outer_score": 60,
            "suburb_score": 40,
            "inner_core_bed_capacity": 190,
            "city_outer_bed_capacity": 140,
            "initial_inner_used_beds": 150,
            "initial_outer_used_beds": 100,
            "initial_suburb_used_beds": 0,
        },
        "construction_rules": {
            "city_safety_reserve_days": _frac_pair(ref_city.construction_rules.city_safety_reserve_days) if ref_city.construction_rules else ["5", "1"],
            "buy_order_price_multiplier": _frac_pair(ref_city.construction_rules.buy_order_price_multiplier) if ref_city.construction_rules else ["23", "20"],
            "player_safety_reserve_days": _frac_pair(ref_city.construction_rules.player_safety_reserve_days) if ref_city.construction_rules else ["0", "1"],
            "city_wallet_gate_enabled": ref_city.construction_rules.city_wallet_gate_enabled if ref_city.construction_rules else True,
            "housing_buy_order_priority_rank": ref_city.construction_rules.housing_buy_order_priority_rank if ref_city.construction_rules else 0,
            "workshop_buy_order_priority_rank": ref_city.construction_rules.workshop_buy_order_priority_rank if ref_city.construction_rules else 1,
            "buy_order_market_premium_multiplier": _frac_pair(ref_city.construction_rules.buy_order_market_premium_multiplier) if ref_city.construction_rules else ["21", "20"],
            "city_wallet_safety_reserve": _frac_pair(ref_city.construction_rules.city_wallet_safety_reserve) if ref_city.construction_rules else ["20000", "1"],
        },
        "external_ship_type": _serialize_ship_type(bundle),
        "external_fleet": {
            "fleet_id": "fl_ext_1",
            "ship_count": 25,
            "initial_cargo": init_fleet_cargo_rows,
        },
        "daily_scripts": daily_scripts,
        "day30_recomputed": bool(day30_recomputed),
        "day35_recomputed": bool(day35_recomputed),
        "milestones": milestones,
        "final_day_summary": {
            "populations": {cls.value: sim.populations[cls] for cls in RESIDENT_SUPPLY_PRIORITY},
            "total_population": sim.total_population,
            "total_beds": sim.total_beds,
            "empty_beds": sim.total_beds - sim.total_population,
            "final_balances": {
                "city": led.balance_of(city_acct).raw,
                "city_lord": led.balance_of(lord_acct).raw,
                "city_treasury": led.balance_of(treasury_acct).raw,
                "gov": led.balance_of(gov_acct).raw,
                "player": led.balance_of(player_acct).raw,
                "trader": led.balance_of(trader_acct).raw,
                "mars_pool": led.balance_of(MARS_POOL_ACCOUNT).raw,
            },
            "city_lord_workshop_division": _serialize_bucket_exact(lord_ws_bucket),
            "city_lord_housing_division": _serialize_bucket_exact(lord_h_bucket),
            "city_lord_combined": _serialize_bucket_exact(lord_comb_bucket),
            "city_treasury_bucket": _serialize_bucket_exact(treas_bucket),
            "city_bucket": _serialize_bucket_exact(engine.account_bucket_of(city_acct)),
            "player_bucket": _serialize_bucket_exact(engine.account_bucket_of(player_acct)),
            "trader_bucket": _serialize_bucket_exact(engine.account_bucket_of(trader_acct)),
            "expected_cash_max_diff_raw": exact_min["accounting_cash_reconcile_max_diff_raw"],
            "expected_lord_div_max_diff_raw": exact_min["city_lord_division_reconcile_max_diff_raw"],
            "expected_money_conservation_diff_raw": money_rep.imbalance.raw,
            "expected_goods_conservation_max_diff_raw": goods_max_diff,
            "cumulative_construction_consumed_raw": dict(sorted(cum_constr_used.items())),
        },
    }


def _build_legacy_no_split_10d(bundle: WorldDataBundle) -> dict[str, Any]:
    bw = build_world_from_data(bundle)
    ref_city = bw.world.get_city("yazhou")
    m_scale = ref_city.config.money_scale
    q_scale = ref_city.config.qty_scale
    cid = "yazhou"

    from dataclasses import replace
    legacy_cfg = replace(
        ref_city.config,
        city_trade_tax_share=Fraction(0),
        land_rent_enabled=False,
        housing_land_rent_by_zone={},
        workshop_land_rent_by_tier={},
    )
    city_acct = AccountId(AccountType.CITY, cid)
    gov_acct = AccountId(AccountType.GOV, "gov_ming")
    player_acct = AccountId(AccountType.PLAYER, "p_legacy")

    led = Ledger(money_scale=m_scale)
    led.register_account(city_acct, Money(5_000_000, m_scale))
    led.register_account(gov_acct, Money(0, m_scale))
    led.register_account(player_acct, Money(3_000_000, m_scale))

    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wh_city = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, cid, cid))
    wh_player = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, cid, "p_legacy"))
    init_wh_rows: list[list[Any]] = []
    for gid in sorted(ref_city.city_warehouse.list_goods()):
        q_raw = ref_city.city_warehouse.quantity_of(gid).raw
        c_raw = ref_city.city_warehouse.total_cost_of(gid).raw
        ac_raw = ref_city.city_warehouse.accounting_cost_raw_of(gid)
        if q_raw > 0:
            wh_city.deposit_with_total_cost(gid, Quantity(q_raw, q_scale), Money(c_raw, m_scale), accounting_cost_raw=ac_raw)
            init_wh_rows.append([gid, q_raw, c_raw, ac_raw])

    legacy_houses = tuple(
        HousingBuildingSpec(
            building_id=hb.building_id,
            owner_account=city_acct,
            beds=hb.beds,
            location_score=hb.location_score,
            zone_ring=hb.zone_ring,
        )
        for hb in ref_city.housing_buildings
    )
    legacy_workshops = tuple(
        WorkshopState(
            workshop_id=ws.workshop_id,
            owner_account=city_acct,
            warehouse_id=ws.warehouse_id,
            worker_class=ws.worker_class,
            active_workers=ws.active_workers,
            max_workers=ws.max_workers,
            is_mothballed=ws.is_mothballed,
            output_good_id=ws.output_good_id,
            full_output_qty=ws.full_output_qty,
            full_input_demands=ws.full_input_demands,
            completed_day=ws.completed_day,
            tier=ws.tier,
            recipe_id=ws.recipe_id,
        )
        for ws in ref_city.workshops
    )
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=200,
        city_outer_bed_capacity=150,
        initial_inner_used_beds=150,
        initial_outer_used_beds=100,
        initial_suburb_used_beds=0,
    )
    crules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(5),
        buy_order_price_multiplier=Fraction(23, 20),
        player_safety_reserve_days=Fraction(0),
        city_wallet_gate_enabled=True,
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
        buy_order_market_premium_multiplier=Fraction(0),
        city_wallet_safety_reserve=Fraction(20_000),
    )
    sim = SingleCitySimulation(
        city_id=cid,
        config=legacy_cfg,
        price_model=ref_city.price_model,
        tracked_goods=ref_city.tracked_goods,
        specialty_goods=frozenset(ref_city.market.specialty_goods),
        initial_populations=dict(ref_city.populations),
        initial_satisfactions=dict(ref_city.satisfactions),
        housing_buildings=legacy_houses,
        workshops=legacy_workshops,
        ledger=led,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh_city,
        housing_zone_quota=quota,
        construction_rules=crules,
        governor_account=None,
        municipal_treasury_account=None,
        city_lord_account=None,
    )
    engine = AccountingEngine(money_scale=m_scale, qty_scale=q_scale)
    sim.set_accounting_engine(engine)

    leg_fleet_reg = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    leg_acc_world = _SimAccWorld(
        ledger=led,
        city_id=cid,
        city_account=city_acct,
        warehouses=[wh_city, wh_player],
        fleet_registry=leg_fleet_reg,
    )
    engine.capture_initial_baselines(cast(Any, leg_acc_world))
    init_goods = _total_goods_by_good([wh_city, wh_player], [])
    cum_p: dict[str, int] = {}
    cum_r: dict[str, int] = {}
    cum_w: dict[str, int] = {}
    cum_c: dict[str, int] = {}

    goods_map = bundle.goods_by_id()
    base_prices = {g: goods_map[g].base_price for g in ref_city.tracked_goods}

    for day in range(1, SIM_DAYS_LEGACY + 1):
        if day == 2:
            sim.start_housing_construction(
                owner_account=city_acct,
                owner_warehouse=wh_city,
                beds=40,
                required_materials={"timber": Quantity(8_000, q_scale), "bricks": Quantity(6_000, q_scale)},
                base_prices=base_prices,
                total_build_days=5,
                cash_cost=Money(100_000, m_scale),
                round_index=day,
                project_id="proj_leg_h1",
                building_id="h_leg_1",
            )
            for g, qr in sim.consume_pending_construction_consumed().items():
                cum_c[g] = cum_c.get(g, 0) + qr
        if day == 4:
            sim.market.buy_from_city(
                round_index=day,
                buyer_account=player_acct,
                good_id="tea",
                quantity=Quantity(2_000, q_scale),
                buyer_warehouse=wh_player,
            )
        rep = sim.advance_day()
        engine.record_city_daily_settlement(city_id=cid, city_account=city_acct, settlement=rep.settlement, locked_market_prices=rep.locked_prices)
        for inv in rep.settlement.inventory_conservation:
            g = inv.good_id
            cum_p[g] = cum_p.get(g, 0) + inv.new_output.raw
            cum_r[g] = cum_r.get(g, 0) + inv.resident_used.raw
            cum_w[g] = cum_w.get(g, 0) + inv.workshop_inputs.raw
            cum_c[g] = cum_c.get(g, 0) + inv.construction_used.raw
        for g, qr in sim.consume_pending_construction_consumed().items():
            cum_c[g] = cum_c.get(g, 0) + qr

    end_goods = _total_goods_by_good([wh_city, wh_player], [])
    g_diff = 0
    for g in sorted(set(init_goods) | set(end_goods) | set(cum_p) | set(cum_r) | set(cum_w) | set(cum_c)):
        d = abs((init_goods.get(g, 0) + cum_p.get(g, 0) - cum_r.get(g, 0) - cum_w.get(g, 0) - cum_c.get(g, 0)) - end_goods.get(g, 0))
        g_diff = max(g_diff, d)
    assert g_diff == 0
    exact_min = _export_exact_summary_min(engine, led, sim, [wh_city, wh_player], leg_fleet_reg)
    assert exact_min["accounting_cash_reconcile_max_diff_raw"] == 0
    assert led.verify_conservation().imbalance.raw == 0
    assert isinstance(ref_city.price_model, FiveBandPriceModel)

    return {
        "city_id": cid,
        "money_scale": m_scale,
        "qty_scale": q_scale,
        "initial_balances": [
            [_acct_row(city_acct), 5_000_000],
            [_acct_row(gov_acct), 0],
            [_acct_row(player_acct), 3_000_000],
        ],
        "config": _serialize_config(sim),
        "tracked_goods": list(ref_city.tracked_goods),
        "specialty_goods": sorted(ref_city.market.specialty_goods),
        "price_profiles": _serialize_profiles(ref_city.price_model, ref_city.tracked_goods),
        "base_prices": {g: _frac_pair(v) for g, v in sorted(base_prices.items())},
        "initial_city_warehouse": init_wh_rows,
        "initial_populations": {cls.value: ref_city.populations[cls] for cls in RESIDENT_SUPPLY_PRIORITY},
        "initial_satisfactions": {cls.value: _frac_pair(ref_city.satisfactions[cls]) for cls in RESIDENT_SUPPLY_PRIORITY},
        "initial_housing_buildings": [
            {
                "building_id": hb.building_id,
                "owner_account": _acct_row(hb.owner_account),
                "beds": hb.beds,
                "location_score": hb.location_score,
                "zone_ring": hb.zone_ring,
            }
            for hb in legacy_houses
        ],
        "initial_workshops": [
            {
                "workshop_id": ws.workshop_id,
                "owner_account": _acct_row(ws.owner_account),
                "warehouse_id": [ws.warehouse_id.owner_type.value, ws.warehouse_id.city_id, ws.warehouse_id.owner_id],
                "worker_class": ws.worker_class.value,
                "active_workers": ws.active_workers,
                "max_workers": ws.max_workers,
                "is_mothballed": ws.is_mothballed,
                "output_good_id": ws.output_good_id,
                "full_output_qty_raw": ws.full_output_qty.raw,
                "full_input_demands": [[g, q.raw] for g, q in ws.full_input_demands],
                "completed_day": ws.completed_day,
                "capacity_ratio": _frac_pair(ws.effective_capacity_ratio),
                "recipe_id": ws.recipe_id,
                "tier": ws.tier,
            }
            for ws in legacy_workshops
        ],
        "housing_zone_quota": {
            "inner_core_score": 100,
            "city_outer_score": 60,
            "suburb_score": 40,
            "inner_core_bed_capacity": 200,
            "city_outer_bed_capacity": 150,
            "initial_inner_used_beds": 150,
            "initial_outer_used_beds": 100,
            "initial_suburb_used_beds": 0,
        },
        "construction_rules": {
            "city_safety_reserve_days": ["5", "1"],
            "buy_order_price_multiplier": ["23", "20"],
            "player_safety_reserve_days": ["0", "1"],
            "city_wallet_gate_enabled": True,
            "housing_buy_order_priority_rank": 0,
            "workshop_buy_order_priority_rank": 1,
            "buy_order_market_premium_multiplier": ["0", "1"],
            "city_wallet_safety_reserve": ["20000", "1"],
        },
        "expected": {
            "separate_city_treasury_enabled": False,
            "city_lord_account": _acct_row(sim.city_lord_account),
            "municipal_treasury_account": _acct_row(sim.municipal_treasury_account),
            "populations": {cls.value: sim.populations[cls] for cls in RESIDENT_SUPPLY_PRIORITY},
            "total_beds": sim.total_beds,
            "final_balances": {
                "city": led.balance_of(city_acct).raw,
                "gov": led.balance_of(gov_acct).raw,
                "player": led.balance_of(player_acct).raw,
                "mars_pool": led.balance_of(MARS_POOL_ACCOUNT).raw,
            },
            "city_bucket": _serialize_bucket_exact(engine.account_bucket_of(city_acct)),
            "expected_cash_max_diff_raw": exact_min["accounting_cash_reconcile_max_diff_raw"],
            "expected_money_conservation_diff_raw": led.verify_conservation().imbalance.raw,
            "expected_goods_conservation_max_diff_raw": g_diff,
        },
    }


def _build_guardrail_rejections() -> dict[str, Any]:
    return {
        "accepted_governors": [
            None,
            ["player", "p_main"],
            ["trader", "t_gov"],
        ],
        "rejected_governors": [
            ["city", "yazhou"],
            ["city_lord", "yazhou"],
            ["city_treasury", "yazhou"],
            ["gov", "gov_ming"],
            ["dockyard", "yazhou"],
            ["lighterage", "yazhou"],
            ["mars_pool", "mars_pool"],
        ],
        "rejected_treasuries": [
            ["city_lord", "yazhou"],
            ["player", "p_main"],
            ["gov", "gov_ming"],
        ],
        "rejected_lords": [
            ["city_treasury", "yazhou"],
            ["player", "p_main"],
            ["gov", "gov_ming"],
        ],
        "expected_all_rejected_ok": False,
        "expected_all_accepted_ok": True,
    }


def build_golden() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR)
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "four_account_60d": _build_four_account_60d(bundle),
        "legacy_no_split_10d": _build_legacy_no_split_10d(bundle),
        "guardrail_rejections": _build_guardrail_rejections(),
    }


def format_producer_summary_markdown(g: dict[str, Any]) -> str:
    s60 = g["four_account_60d"]
    fin = s60["final_day_summary"]
    ms = int(s60["money_scale"])
    pops = fin["populations"]
    tot_p = int(fin["total_population"])
    tot_b = int(fin["total_beds"])
    empty_b = int(fin["empty_beds"])
    bals = fin["final_balances"]
    lw = fin["city_lord_workshop_division"]
    lh = fin["city_lord_housing_division"]
    lc = fin["city_lord_combined"]
    tr = fin["city_treasury_bucket"]

    lines: list[str] = [
        "### Python 黃金基準：單城 60 天四帳閉環財務與人口對帳明細（fuzhou）",
        "",
        "#### 1. 人口與床位",
        "| 項目 | Python 期末數 |",
        "|---|---:|",
        f"| 貧民 (poor) | {pops['poor']} |",
        f"| 中產 (middle) | {pops['middle']} |",
        f"| 精英 (elite) | {pops['elite']} |",
        f"| 富人 (rich) | {pops['rich']} |",
        f"| 總人口 | {tot_p} |",
        f"| 總床位 | {tot_b} |",
        f"| 空床數 | {empty_b} |",
        "",
        "#### 2. 錢包期末餘額（元，0.01 精度）",
        "| 錢包帳戶 | 期末餘額（元） |",
        "|---|---:|",
    ]
    for label, key in (
        ("CITY (city:fuzhou)", "city"),
        ("CITY_LORD (city_lord:fuzhou)", "city_lord"),
        ("CITY_TREASURY (city_treasury:fuzhou)", "city_treasury"),
        ("GOV (gov:gov_ming)", "gov"),
        ("PLAYER (player:p_main)", "player"),
        ("TRADER (trader:t_ext)", "trader"),
        ("MARS_POOL", "mars_pool"),
    ):
        lines.append(f"| {label} | {_format_money_raw(int(bals[key]), ms)} |")

    lines.extend([
        "",
        "#### 3. CITY_LORD 雙分部損益明細（元）",
        "| 科目 | 工坊實業分部 | 住宅收租分部 | 城主合併總帳 |",
        "|---|---:|---:|---:|",
        f"| 銷貨／房租營收 | {_format_money_raw(lw['sales_revenue_raw'], ms)} | {_format_money_raw(lh['rent_income_raw'], ms)} | {_format_money_raw(lc['total_revenue_raw'], ms)} |",
        f"| 買料 COGS | {_format_money_raw(lw['cogs_raw'], ms)} | {_format_money_raw(lh['cogs_raw'], ms)} | {_format_money_raw(lc['cogs_raw'], ms)} |",
        f"| 毛利 | {_format_money_raw(lw['gross_profit_raw'], ms)} | {_format_money_raw(lh['gross_profit_raw'], ms)} | {_format_money_raw(lc['gross_profit_raw'], ms)} |",
        f"| 工資支出 | {_format_money_raw(lw['workshop_wages_raw'], ms)} | {_format_money_raw(lh['workshop_wages_raw'], ms)} | {_format_money_raw(lc['workshop_wages_raw'], ms)} |",
        f"| 方案 A 定額地租 | {_format_money_raw(lw['land_rent_raw'], ms)} | {_format_money_raw(lh['land_rent_raw'], ms)} | {_format_money_raw(lc['land_rent_raw'], ms)} |",
        f"| 營業純利 / 淨收益 NOI | {_format_money_raw(lw['operating_net_profit_raw'], ms)} | {_format_money_raw(lh['operating_net_profit_raw'], ms)} | {_format_money_raw(lc['operating_net_profit_raw'], ms)} |",
        f"| 資本支出 CapEx | {_format_money_raw(lw['capex_workshop_raw'], ms)} | {_format_money_raw(lh['capex_housing_raw'], ms)} | {_format_money_raw(lc['total_capex_raw'], ms)} |",
        "",
        "#### 4. CITY_TREASURY 公庫累積明細（元）",
        "| 公庫項目 | 累積金額（元） |",
        "|---|---:|",
        f"| 方案 A 定額地租總收入 | {_format_money_raw(tr['land_rent_income_raw'], ms)} |",
        f"| 貿易稅總收入 (100% 進公庫) | {_format_money_raw(tr['city_tax_income_raw'], ms)} |",
        f"| 期末公帑合計 | {_format_money_raw(bals['city_treasury'], ms)} |",
        "",
        "#### 5. 硬紅線總檢（raw）",
        "| 檢核項目 | 最大誤差 (raw) |",
        "|---|---:|",
        f"| 會計現金調節誤差 | {fin['expected_cash_max_diff_raw']} |",
        f"| 第 20 條城主雙分部對總帳誤差 | {fin['expected_lord_div_max_diff_raw']} |",
        f"| 金錢守恆誤差 | {fin['expected_money_conservation_diff_raw']} |",
        f"| 60 天累計貨物守恆誤差 | {fin['expected_goods_conservation_max_diff_raw']} |",
    ])
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", action="store_true", help="列印製作人可讀 60 天財務與人口對帳摘要表")
    args = parser.parse_args()
    g = build_golden()
    if args.summary:
        print(format_producer_summary_markdown(g))
    else:
        print("OK sections=", list(g.keys()))
    return 0


if __name__ == "__main__":
    sys.exit(main())

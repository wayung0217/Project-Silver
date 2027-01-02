"""G28A 商首轄港底層基建專項測試：
1. Ledger GOVERNOR_DIVIDEND 科目白名單與 AccountingEngine 0 raw 對帳（不污染營業純利／營收）。
2. Shipbuilding 商首排程插隊（絕不踢下 BUILDING 訂單）與現金工料費 85 折＋開工前精確退單。
3. Market 動態關稅調節（0%～20% 護欄）與 0% 免稅防刷商引積分硬鎖。
4. SingleCitySimulation 商首差別地租（自繳 0.50x 宅＋坊、外商工坊 3.00x、外商民宅與公產 1.00x）
   連跑 30 天對公庫收入、外商工坊 30 日滾動 EBITDA／M&A 估值壓制與納稅貢獻之閉環驗證。
"""

from __future__ import annotations

from fractions import Fraction
from typing import Any

import pytest

from silver_sim.accounting import AccountingEngine, PnLBucket
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import DraftClass, FleetRegistry, ShipRole, ShipTypeSpec
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    InvalidMoneyFlowError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.property_acquisition import (
    PropertyAcquisitionConfig,
    quote_workshop_acquisition,
)
from silver_sim.settlement import ResidentClass
from silver_sim.shipbuilding import (
    PortShipyardFacility,
    ShipbuildingConfig,
    ShipbuildingManager,
    ShipbuildingStatus,
    ShipyardTier,
    ShipyardTierSpec,
)
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import (
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)


MONEY_SCALE = 100
QTY_SCALE = 100
HULL_SCALE = 100
CITY_ID = "suzhou"


def _m(text: str) -> Money:
    return Money.from_fraction(
        Fraction(text), MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )


def _q(whole: int) -> Quantity:
    return Quantity.from_whole(whole, QTY_SCALE)


def _make_profile(base: str) -> GoodPriceProfile:
    return GoodPriceProfile.from_base_ratios(
        base_price=Fraction(base),
        floor_ratio_of_base=Fraction("0.50"),
        ceiling_ratio_of_base=Fraction("2.00"),
        elasticity=Fraction("1.00"),
        band0_width_days=Fraction("5"),
        band1_width_days=Fraction("10"),
        band2_base_width_days=Fraction("20"),
        specialty_band2_multiplier=Fraction("1.00"),
        band2_half_swing_ratio=Fraction("0.10"),
        band1_swing_ratio=Fraction("0.10"),
    )


def _make_price_model() -> FiveBandPriceModel:
    return FiveBandPriceModel(
        profiles={
            "raw_ore": _make_profile("1.00"),
            "silk": _make_profile("10.00"),
            "timber": _make_profile("2.00"),
        }
    )


def _make_city_config() -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        trade_tax_rate=Fraction("0.02"),
        inactive_city_workshop_weight=Fraction("0.20"),
        per_capita_consumption={cls: {} for cls in ResidentClass},
        necessity_shortage_penalties={},
        consumer_good_bonuses={},
        wages_by_class={
            ResidentClass.POOR: Fraction("1.00"),
            ResidentClass.MIDDLE: Fraction("2.00"),
            ResidentClass.ELITE: Fraction("3.00"),
            ResidentClass.RICH: Fraction("4.00"),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction("0.50"),
            ResidentClass.MIDDLE: Fraction("1.00"),
            ResidentClass.ELITE: Fraction("2.00"),
            ResidentClass.RICH: Fraction("4.00"),
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction("100"),
            base_cap=Fraction("80"),
            migration_threshold=Fraction("50"),
            rise_step=Fraction("1"),
            fall_step=Fraction("1"),
            shortage_min_speed_ratio=Fraction("0.50"),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction("100"),
            migration_threshold=Fraction("50"),
            leave_threshold=Fraction("20"),
            rich_demote_threshold=Fraction("30"),
            daily_upgrade_rate_cap=Fraction("0"),
            daily_unemployed_demote_ratio=Fraction("0"),
            migration_speed_per_point=Fraction("0"),
            unemployed_poor_migration_threshold=0,
            leave_speed_per_point=Fraction("0"),
            rich_demote_speed_per_point=Fraction("0"),
            poor_floor_vacancy_ratio=Fraction("0"),
            mothballed_poor_floor_weight=Fraction("0"),
        ),
        city_trade_tax_share=Fraction("1.00"),
        land_rent_enabled=True,
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 30},
        housing_standard_beds=100,
        housing_land_rent_by_zone={
            "inner_core": Fraction("10.00"),
            "city_outer": Fraction("5.00"),
            "suburb": Fraction("2.50"),
        },
        workshop_land_rent_by_tier={
            1: Fraction("5.00"),
            2: Fraction("30.00"),
            3: Fraction("45.00"),
        },
    )


class _PolityStub:
    """最小治理替身，專測免稅防刷分與地租納稅貢獻入帳。"""

    def __init__(self, governor: AccountId | None = None) -> None:
        self.enabled = True
        self._governor = governor
        self.contributions: list[tuple[str, AccountId, int, str]] = []

    def tax_multiplier(self, city_id: str, account_id: AccountId) -> Fraction:
        _ = city_id
        if self._governor is not None and account_id == self._governor:
            return Fraction(0, 1)
        return Fraction(1, 1)

    def land_rent_multiplier(self, city_id: str, account_id: AccountId) -> Fraction:
        _ = (city_id, account_id)
        return Fraction(1, 1)

    def record_contribution(
        self, city_id: str, account_id: AccountId, amount_raw: int, source: str
    ) -> None:
        self.contributions.append((city_id, account_id, amount_raw, source))

    def can_commission_warship(
        self, port_id: str, account_id: AccountId
    ) -> tuple[bool, str]:
        _ = (port_id, account_id)
        return True, ""

    def total_by_account_and_source(self, account_id: AccountId, source: str) -> int:
        return sum(
            amt
            for _cid, acct, amt, src in self.contributions
            if acct == account_id and src == source
        )


class _MiniWorld:
    """提供會計三對帳與造船廠所需的最小世界界面。"""

    def __init__(
        self,
        *,
        ledger: Ledger,
        city: SingleCitySimulation,
        accounting_engine: AccountingEngine | None,
        fleet_registry: FleetRegistry,
        polity_governance: _PolityStub | None = None,
    ) -> None:
        self.ledger = ledger
        self.cities = {city.city_id: city}
        self.warehouse_registry = city.warehouse_registry
        self.accounting_engine = accounting_engine
        self.fleet_registry = fleet_registry
        self.harbor_lighterage_manager = None
        self.polity_governance = polity_governance
        self.active_round_index = 0
        self.current_tick = 0

    def get_city(self, city_id: str) -> SingleCitySimulation:
        return self.cities[city_id]

    def list_city_ids(self) -> list[str]:
        return sorted(self.cities.keys())

    def list_cities(self) -> list[SingleCitySimulation]:
        return list(self.cities.values())

    def all_warehouses(self):
        return list(self.cities[CITY_ID]._all_warehouses_map().values())


def _build_city_sandbox(
    *,
    governor_account: AccountId | None = None,
    governor_self_mult: Fraction = Fraction(1, 1),
    non_gov_ws_mult: Fraction = Fraction(1, 1),
    polity_stub: _PolityStub | None = None,
) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, CITY_ID)
    lord_acct = AccountId(AccountType.CITY_LORD, CITY_ID)
    treas_acct = AccountId(AccountType.CITY_TREASURY, CITY_ID)
    gov_acct = AccountId(AccountType.GOV, "ming")
    dock_acct = AccountId(AccountType.DOCKYARD, CITY_ID)
    player_acct = AccountId(AccountType.PLAYER, "player")
    rival_acct = AccountId(AccountType.TRADER, "rival_a")

    ledger.register_account(city_acct, _m("100000.00"))
    ledger.register_account(lord_acct, _m("100000.00"))
    ledger.register_account(treas_acct, _m("100000.00"))
    ledger.register_account(gov_acct, _m("100000.00"))
    ledger.register_account(dock_acct, _m("100000.00"))
    ledger.register_account(player_acct, _m("500000.00"))
    ledger.register_account(rival_acct, _m("500000.00"))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    city_wh_id = WarehouseId(WarehouseOwnerType.CITY, CITY_ID, CITY_ID)
    city_wh = wh_reg.create_warehouse(city_wh_id)
    city_wh.deposit_with_total_cost("raw_ore", _q(2000), _m("2000.00"))
    city_wh.deposit_with_total_cost("timber", _q(500), _m("1000.00"))
    city_wh.deposit_with_total_cost("silk", _q(200), _m("2000.00"))

    p_wh_id = WarehouseId(WarehouseOwnerType.PLAYER, CITY_ID, "player")
    p_wh = wh_reg.create_warehouse(p_wh_id)
    p_wh.deposit_with_total_cost("raw_ore", _q(500), _m("500.00"))

    r_wh_id = WarehouseId(WarehouseOwnerType.TRADER, CITY_ID, "rival_a")
    r_wh = wh_reg.create_warehouse(r_wh_id)
    r_wh.deposit_with_total_cost("raw_ore", _q(500), _m("500.00"))

    city = SingleCitySimulation(
        city_id=CITY_ID,
        config=_make_city_config(),
        price_model=_make_price_model(),
        tracked_goods=("raw_ore", "silk", "timber"),
        specialty_goods=frozenset(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_buildings=(
            HousingBuildingSpec(
                building_id="h_pub",
                owner_account=lord_acct,
                beds=100,
                location_score=100,
                zone_ring="inner_core",
                completed_day=0,
            ),
            HousingBuildingSpec(
                building_id="h_gov",
                owner_account=player_acct,
                beds=100,
                location_score=90,
                zone_ring="inner_core",
                completed_day=0,
            ),
            HousingBuildingSpec(
                building_id="h_rival",
                owner_account=rival_acct,
                beds=100,
                location_score=80,
                zone_ring="inner_core",
                completed_day=0,
            ),
        ),
        workshops=(
            WorkshopState(
                workshop_id="ws_pub",
                owner_account=lord_acct,
                warehouse_id=city_wh_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=10,
                is_mothballed=False,
                output_good_id="silk",
                full_output_qty=_q(5),
                full_input_demands=(("raw_ore", _q(5)),),
                completed_day=0,
                tier=1,
                recipe_id="silk",
            ),
            WorkshopState(
                workshop_id="ws_gov",
                owner_account=player_acct,
                warehouse_id=p_wh_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=10,
                is_mothballed=False,
                output_good_id="silk",
                full_output_qty=_q(5),
                full_input_demands=(("raw_ore", _q(5)),),
                completed_day=0,
                tier=1,
                recipe_id="silk",
            ),
            WorkshopState(
                workshop_id="ws_rival",
                owner_account=rival_acct,
                warehouse_id=r_wh_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=10,
                is_mothballed=False,
                output_good_id="silk",
                full_output_qty=_q(5),
                full_input_demands=(("raw_ore", _q(5)),),
                completed_day=0,
                tier=1,
                recipe_id="silk",
            ),
        ),
        initial_populations={
            ResidentClass.RICH: 50,
            ResidentClass.ELITE: 50,
            ResidentClass.MIDDLE: 0,
            ResidentClass.POOR: 30,
        },
        initial_satisfactions=None,
        city_lord_account=lord_acct,
        municipal_treasury_account=treas_acct,
    )
    if polity_stub is not None:
        city.set_polity_governance(polity_stub)
    if governor_account is not None:
        city.set_governor_land_rent_policy(
            governor_account, governor_self_mult, non_gov_ws_mult
        )

    fleet_reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    world = _MiniWorld(
        ledger=ledger,
        city=city,
        accounting_engine=None,
        fleet_registry=fleet_reg,
        polity_governance=polity_stub,
    )
    acct_engine = AccountingEngine(
        money_scale=MONEY_SCALE, qty_scale=QTY_SCALE
    )
    acct_engine.capture_initial_baselines(world)  # type: ignore[arg-type]
    world.accounting_engine = acct_engine
    city.set_accounting_engine(acct_engine)

    return {
        "ledger": ledger,
        "city": city,
        "world": world,
        "acct": acct_engine,
        "wh_reg": wh_reg,
        "city_wh": city_wh,
        "p_wh": p_wh,
        "r_wh": r_wh,
        "city_acct": city_acct,
        "lord_acct": lord_acct,
        "treas_acct": treas_acct,
        "gov_acct": gov_acct,
        "dock_acct": dock_acct,
        "player_acct": player_acct,
        "rival_acct": rival_acct,
    }


def _make_small_shipyard_manager(sb: dict[str, Any]) -> ShipbuildingManager:
    cfg = ShipbuildingConfig(
        enabled=True,
        enforce_warship_origin_region=False,
        enforce_trade_ship_origin_region=False,
        unactivated_material_cost_multiplier=Fraction("1.00"),
        city_safety_reserve_days=Fraction("0"),
        buy_order_price_multiplier=Fraction("1.10"),
        buy_order_market_premium_multiplier=Fraction("1.05"),
        buy_order_escalation_grace_days=3,
        buy_order_escalation_step_days=3,
        buy_order_escalation_step_increment=Fraction("0.10"),
        buy_order_max_price_multiplier=Fraction("2.00"),
        buy_order_priority_rank=1,
        max_concurrent_orders_per_trader=5,
        max_concurrent_orders_per_fleet=5,
        order_seek_redirect_days=30,
        pickup_overdue_redirect_days=30,
        long_gather_warning_days=30,
        default_shallow_shipyard_tier=ShipyardTier.SMALL,
        default_deep_shipyard_tier=ShipyardTier.SMALL,
        shipyard_tiers={
            ShipyardTier.SMALL: ShipyardTierSpec(
                tier=ShipyardTier.SMALL,
                max_active_orders=5,
                slipways=1,
            ),
            ShipyardTier.MEDIUM: ShipyardTierSpec(
                tier=ShipyardTier.MEDIUM,
                max_active_orders=6,
                slipways=2,
            ),
            ShipyardTier.LARGE: ShipyardTierSpec(
                tier=ShipyardTier.LARGE,
                max_active_orders=8,
                slipways=3,
            ),
        },
    )
    fac = PortShipyardFacility(
        port_id=CITY_ID,
        tier=ShipyardTier.SMALL,
        shipyard_regions=frozenset({"ming"}),
        owner_account=sb["dock_acct"],
        city_treasury_account=sb["treas_acct"],
        gov_account=sb["gov_acct"],
        price_multiplier=Fraction("1.00"),
        speed_multiplier=Fraction("1.00"),
        city_share=Fraction("0"),
        gov_share=Fraction("0"),
        mars_share=Fraction("0"),
        dockyard_share=Fraction("1.00"),
    )
    ship_spec = ShipTypeSpec(
        ship_type_id="sloop_test",
        speed_cells_per_tick=Fraction("1.00"),
        cargo_capacity=Fraction("100.00"),
        crew_wage_per_day=Fraction("1.00"),
        base_price=Fraction("1000.00"),
        ship_role=ShipRole.TRADE,
        buildable=True,
        draft_class=DraftClass.SHALLOW,
        build_days=2,
    )
    return ShipbuildingManager(
        config=cfg,
        facilities={CITY_ID: fac},
        ship_types={"sloop_test": ship_spec},
        build_materials_by_ship_type={"sloop_test": {"timber": Fraction("10.00")}},
        active_goods=frozenset({"raw_ore", "silk", "timber"}),
        base_prices={"raw_ore": Fraction("1.00"), "silk": Fraction("10.00"), "timber": Fraction("2.00")},
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )


def test_governor_dividend_ledger_and_accounting_zero_raw() -> None:
    sb = _build_city_sandbox()
    led: Ledger = sb["ledger"]
    acct: AccountingEngine = sb["acct"]
    world: _MiniWorld = sb["world"]

    assert MoneyFlowCategory.GOVERNOR_DIVIDEND.value == "governor_dividend"

    led.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.GOVERNOR_DIVIDEND,
            from_account=sb["treas_acct"],
            to_account=sb["player_acct"],
            amount=_m("1250.50"),
            nature=ExpenseNature.PASSIVE,
            memo="gov_div_player",
        ),
    )
    acct.record_governor_dividend(
        treasury_account=sb["treas_acct"],
        governor_account=sb["player_acct"],
        amount_raw=125050,
    )
    led.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.GOVERNOR_DIVIDEND,
            from_account=sb["city_acct"],
            to_account=sb["rival_acct"],
            amount=_m("300.00"),
            nature=ExpenseNature.ACTIVE,
            memo="gov_div_trader",
        ),
    )
    acct.record_governor_dividend(
        treasury_account=sb["city_acct"],
        governor_account=sb["rival_acct"],
        amount_raw=30000,
    )
    led.assert_conservation()

    for bad_from, bad_to in (
        (sb["player_acct"], sb["rival_acct"]),
        (sb["lord_acct"], sb["player_acct"]),
        (sb["gov_acct"], sb["player_acct"]),
        (sb["treas_acct"], sb["lord_acct"]),
        (sb["treas_acct"], sb["treas_acct"]),
    ):
        with pytest.raises(InvalidMoneyFlowError):
            led.transfer(
                0,
                TransferSpec(
                    category=MoneyFlowCategory.GOVERNOR_DIVIDEND,
                    from_account=bad_from,
                    to_account=bad_to,
                    amount=_m("10.00"),
                    nature=ExpenseNature.PASSIVE,
                ),
            )

    p_b = acct.account_bucket_of(sb["player_acct"])
    r_b = acct.account_bucket_of(sb["rival_acct"])
    t_b = acct.account_bucket_of(sb["treas_acct"])
    c_b = acct.account_bucket_of(sb["city_acct"])

    assert p_b.governor_dividend_income_raw == 125050
    assert p_b.non_operating_net_raw == 125050
    assert p_b.operating_net_profit_raw == 0
    assert p_b.total_revenue_raw == 0
    assert r_b.governor_dividend_income_raw == 30000
    assert t_b.non_operating_expense_raw == 125050
    assert t_b.operating_net_profit_raw == 0
    assert c_b.non_operating_expense_raw == 30000

    zero_d = PnLBucket().to_dict(MONEY_SCALE, include_extended=False)
    assert "governor_dividend_income_raw" not in zero_d
    ext_d = PnLBucket().to_dict(MONEY_SCALE, include_extended=True)
    assert ext_d["governor_dividend_income_raw"] == 0
    assert p_b.to_dict(MONEY_SCALE)["governor_dividend_income_raw"] == 125050

    assert acct.verify_cash_reconciliation(world).max_abs_diff_raw == 0  # type: ignore[arg-type]
    assert acct.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0  # type: ignore[arg-type]
    assert acct.verify_city_lord_division_reconciliation(world).max_abs_diff_raw == 0  # type: ignore[arg-type]


def test_shipyard_governor_priority_jump_discount_and_cancel() -> None:
    sb = _build_city_sandbox()
    led: Ledger = sb["ledger"]
    acct: AccountingEngine = sb["acct"]
    world: _MiniWorld = sb["world"]
    sbm = _make_small_shipyard_manager(sb)

    with pytest.raises(ValueError):
        sbm.quote_order(
            CITY_ID,
            "sloop_test",
            harbor_depth=HarborDepth.DEEP,
            cash_fee_multiplier=Fraction("-0.10"),
        )

    q_norm = sbm.quote_order(CITY_ID, "sloop_test", harbor_depth=HarborDepth.DEEP)
    q_gov = sbm.quote_order(
        CITY_ID,
        "sloop_test",
        harbor_depth=HarborDepth.DEEP,
        is_governor_priority=True,
        cash_fee_multiplier=Fraction("0.85"),
    )
    assert q_norm.prepaid_price.raw == 100000
    assert q_gov.prepaid_price.raw == 85000
    assert q_gov.physical_materials == q_norm.physical_materials

    ord_a = sbm.place_order(
        world=world,  # type: ignore[arg-type]
        port_id=CITY_ID,
        buyer_account=sb["rival_acct"],
        ship_type_id="sloop_test",
    )
    ord_b = sbm.place_order(
        world=world,  # type: ignore[arg-type]
        port_id=CITY_ID,
        buyer_account=sb["rival_acct"],
        ship_type_id="sloop_test",
    )
    ord_c = sbm.place_order(
        world=world,  # type: ignore[arg-type]
        port_id=CITY_ID,
        buyer_account=sb["player_acct"],
        ship_type_id="sloop_test",
        is_governor_priority=True,
        cash_fee_multiplier=Fraction("0.85"),
    )
    assert ord_c.is_governor_priority is True
    assert ord_c.prepaid_price_raw == 85000

    sbm._enter_building(ord_a, world, current_day=0)  # type: ignore[arg-type]
    sbm._complete_material_gathering(ord_b, current_day=0)
    sbm._complete_material_gathering(ord_c, current_day=0)
    assert ord_a.status is ShipbuildingStatus.BUILDING
    assert ord_b.status is ShipbuildingStatus.WAITING_SLIPWAY
    assert ord_c.status is ShipbuildingStatus.WAITING_SLIPWAY
    assert ord_b.ready_for_slipway_seq < ord_c.ready_for_slipway_seq  # type: ignore[operator]

    sbm._promote_waiting_slipways(CITY_ID, world, current_day=0)  # type: ignore[arg-type]
    assert ord_a.status is ShipbuildingStatus.BUILDING
    assert ord_c.status is ShipbuildingStatus.WAITING_SLIPWAY

    sbm._finish_building_order(ord_a, world, day_index=2)  # type: ignore[arg-type]
    sbm._promote_waiting_slipways(CITY_ID, world, current_day=2)  # type: ignore[arg-type]
    assert ord_a.status is ShipbuildingStatus.READY_FOR_PICKUP
    assert ord_c.status is ShipbuildingStatus.BUILDING
    assert ord_b.status is ShipbuildingStatus.WAITING_SLIPWAY

    p_cash_before = led.balance_of(sb["player_acct"]).raw
    ord_d = sbm.place_order(
        world=world,  # type: ignore[arg-type]
        port_id=CITY_ID,
        buyer_account=sb["player_acct"],
        ship_type_id="sloop_test",
        is_governor_priority=True,
        cash_fee_multiplier=Fraction("0.85"),
    )
    assert led.balance_of(sb["player_acct"]).raw == p_cash_before - 85000
    receipt = sbm.cancel_player_order(
        world=world,  # type: ignore[arg-type]
        order_id=ord_d.order_id,
        player_account=sb["player_acct"],
        round_index=2,
    )
    assert receipt.refund_amount.raw == 85000
    assert receipt.sunk_loss_amount.raw == 0
    assert led.balance_of(sb["player_acct"]).raw == p_cash_before
    assert acct.verify_cash_reconciliation(world).max_abs_diff_raw == 0  # type: ignore[arg-type]


def test_market_tax_rate_adjustment_and_zero_tax_anti_wash_trading() -> None:
    polity = _PolityStub()
    sb = _build_city_sandbox(polity_stub=polity)
    city: SingleCitySimulation = sb["city"]
    polity._governor = sb["player_acct"]
    mkt: CityMarket = city.market

    with pytest.raises(ValueError):
        mkt.set_trade_tax_rate(Fraction("-0.01"))
    with pytest.raises(ValueError):
        mkt.set_trade_tax_rate(Fraction("0.21"))

    mkt.set_trade_tax_rate(Fraction("0.04"))
    assert mkt.trade_tax_rate == Fraction("0.04")
    assert mkt.effective_trade_tax_rate(sb["player_acct"]) == Fraction(0)
    assert mkt.effective_trade_tax_rate(sb["rival_acct"]) == Fraction("0.04")

    r_p_buy = mkt.buy_from_city(
        round_index=0,
        buyer_account=sb["player_acct"],
        good_id="raw_ore",
        quantity=_q(50),
        buyer_warehouse=sb["p_wh"],
    )
    r_p_sell = mkt.sell_to_city(
        round_index=0,
        seller_account=sb["player_acct"],
        good_id="raw_ore",
        quantity=_q(50),
        seller_warehouse=sb["p_wh"],
    )
    assert r_p_buy.quote.tax_amount.raw == 0
    assert r_p_sell.quote.tax_amount.raw == 0
    assert polity.total_by_account_and_source(sb["player_acct"], "market_trade") == 0

    r_r_buy = mkt.buy_from_city(
        round_index=0,
        buyer_account=sb["rival_acct"],
        good_id="raw_ore",
        quantity=_q(50),
        buyer_warehouse=sb["r_wh"],
    )
    r_r_sell = mkt.sell_to_city(
        round_index=0,
        seller_account=sb["rival_acct"],
        good_id="raw_ore",
        quantity=_q(50),
        seller_warehouse=sb["r_wh"],
    )
    assert r_r_buy.quote.tax_amount.raw > 0
    assert r_r_sell.quote.tax_amount.raw > 0
    expected_contrib = (
        Money.from_fraction(
            r_r_buy.quote.trade_amount.to_fraction() * Fraction("0.04"),
            MONEY_SCALE,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
        + Money.from_fraction(
            r_r_sell.quote.trade_amount.to_fraction() * Fraction("0.04"),
            MONEY_SCALE,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
    )
    assert (
        polity.total_by_account_and_source(sb["rival_acct"], "market_trade")
        == expected_contrib
    )
    assert sb["acct"].verify_cash_reconciliation(sb["world"]).max_abs_diff_raw == 0
    print(
        f"MKT_GOLDEN: rival_buy_tax={r_r_buy.quote.tax_amount.raw} "
        f"rival_sell_tax={r_r_sell.quote.tax_amount.raw} "
        f"rival_contrib={expected_contrib}"
    )


def test_differential_land_rent_30_day_ebitda_suppression_and_reconciliation() -> None:
    base_sb = _build_city_sandbox()
    pol_base = _PolityStub()
    base_sb["city"].set_polity_governance(pol_base)
    for _ in range(30):
        base_sb["city"].advance_day()

    pol_gov = _PolityStub()
    gov_sb = _build_city_sandbox(
        governor_account=AccountId(AccountType.PLAYER, "player"),
        governor_self_mult=Fraction("0.50"),
        non_gov_ws_mult=Fraction("3.00"),
        polity_stub=pol_gov,
    )
    for _ in range(30):
        step = gov_sb["city"].advance_day()
        gov_sb["acct"].record_city_daily_settlement(
            city_id=CITY_ID,
            city_account=gov_sb["city_acct"],
            settlement=step.settlement,
            locked_market_prices=step.locked_prices,
        )

    with pytest.raises(ValueError):
        gov_sb["city"].set_governor_land_rent_policy(
            gov_sb["player_acct"], Fraction("-0.50"), Fraction("1.00")
        )

    # 每日基礎：gov 宅 10 + 坊 5 = 15；rival 宅 10 + 坊 5 = 15；pub 宅 10 + 坊 5 = 15 -> 合計 45.00/日
    # 政令後：gov 宅 5 + 坊 2.5 = 7.5；rival 宅 10（不重課）+ 坊 15（3倍）= 25；pub 宅 10 + 坊 5 = 15 -> 合計 47.50/日
    base_treas = base_sb["ledger"].balance_of(base_sb["treas_acct"]).raw
    gov_treas = gov_sb["ledger"].balance_of(gov_sb["treas_acct"]).raw
    assert gov_treas - base_treas == 30 * (4750 - 4500)

    # 外商工坊 30 日滾動 EBITDA 顯著下降（每日多付 10.00 地租，30 天少 300.00）
    base_rival_ebitda = base_sb["city"].get_workshop_rolling_ebitda("ws_rival")[1]
    gov_rival_ebitda = gov_sb["city"].get_workshop_rolling_ebitda("ws_rival")[1]
    assert base_rival_ebitda - gov_rival_ebitda == 30 * 1000

    # 商首自家工坊享 0.50x 地租（每日少付 2.50，30 天多 75.00）
    base_gov_ebitda = base_sb["city"].get_workshop_rolling_ebitda("ws_gov")[1]
    gov_gov_ebitda = gov_sb["city"].get_workshop_rolling_ebitda("ws_gov")[1]
    assert gov_gov_ebitda - base_gov_ebitda == 30 * 250

    base_h_gov = base_sb["city"].get_housing_rolling_noi("h_gov")[1]
    gov_h_gov = gov_sb["city"].get_housing_rolling_noi("h_gov")[1]
    assert gov_h_gov - base_h_gov == 30 * 500
    assert (
        gov_sb["city"].get_housing_rolling_noi("h_rival")[1]
        == base_sb["city"].get_housing_rolling_noi("h_rival")[1]
    )
    assert (
        gov_sb["city"].get_housing_rolling_noi("h_pub")[1]
        == base_sb["city"].get_housing_rolling_noi("h_pub")[1]
    )

    assert pol_gov.total_by_account_and_source(gov_sb["rival_acct"], "land_rent") == 30 * 2500
    assert pol_gov.total_by_account_and_source(gov_sb["player_acct"], "land_rent") == 30 * 750

    ws_mats = {"timber": _q(10)}
    base_px = {"raw_ore": Fraction("1.00"), "silk": Fraction("10.00"), "timber": Fraction("2.00")}
    ma_cfg = PropertyAcquisitionConfig()
    q_base = quote_workshop_acquisition(
        city=base_sb["city"],
        workshop_id="ws_rival",
        buyer_account=base_sb["player_acct"],
        materials=ws_mats,
        base_prices=base_px,
        cash_cost_ratio=Fraction("0.50"),
        current_day=30,
        config=ma_cfg,
    )
    q_gov = quote_workshop_acquisition(
        city=gov_sb["city"],
        workshop_id="ws_rival",
        buyer_account=gov_sb["player_acct"],
        materials=ws_mats,
        base_prices=base_px,
        cash_cost_ratio=Fraction("0.50"),
        current_day=30,
        config=ma_cfg,
    )
    assert q_base.valuation_basis == "earnings_multiple"
    assert q_gov.valuation_basis == "nav_floor"
    assert q_gov.earnings_value_raw < q_base.earnings_value_raw
    assert q_gov.final_price_raw < q_base.final_price_raw

    gov_sb["ledger"].assert_conservation()
    assert gov_sb["acct"].verify_cash_reconciliation(gov_sb["world"]).max_abs_diff_raw == 0
    assert (
        gov_sb["acct"].verify_fleet_to_owner_reconciliation(gov_sb["world"]).max_abs_diff_raw
        == 0
    )
    assert (
        gov_sb["acct"]
        .verify_city_lord_division_reconciliation(gov_sb["world"])
        .max_abs_diff_raw
        == 0
    )
    print(
        f"RENT_GOLDEN: base_treas={base_treas} gov_treas={gov_treas} "
        f"gov_player={gov_sb['ledger'].balance_of(gov_sb['player_acct']).raw} "
        f"gov_rival={gov_sb['ledger'].balance_of(gov_sb['rival_acct']).raw} "
        f"gov_lord={gov_sb['ledger'].balance_of(gov_sb['lord_acct']).raw} "
        f"base_rival_ebitda={base_rival_ebitda} gov_rival_ebitda={gov_rival_ebitda} "
        f"gov_gov_ebitda={gov_gov_ebitda} gov_h_gov={gov_h_gov} "
        f"gov_h_rival={gov_sb['city'].get_housing_rolling_noi('h_rival')[1]} "
        f"gov_h_pub={gov_sb['city'].get_housing_rolling_noi('h_pub')[1]} "
        f"q_base_final={q_base.final_price_raw} q_gov_final={q_gov.final_price_raw}"
    )

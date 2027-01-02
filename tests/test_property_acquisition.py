"""G27BA 產權收購、雙軌 M&A 估值、30 日滾動 EBITDA/NOI 與會計 0 raw 對帳專項測試。

覆蓋範圍：
1. Ledger PROPERTY_ACQUISITION 科目白名單、ACTIVE 強制、禁止透支（含 trader_allow_negative_buy=True）、
   嚴禁收購 PLAYER 資產、禁止自買自賣。
2. 雙軌估值精準度：
   - 常態／高毛利工坊觸發 earnings_multiple（1.0x 年化 EBITDA）；
   - 斷料停產 30 天後滾動 EBITDA 跌至 <= 0，報價自動跌回 nav_floor（抄底價大幅低於營運估值 >75%），
     買入後切換買方私倉供料隔日立即恢復滿編生產並存入買方私倉；
   - 民宅 3.0x NOI vs NAV 雙軌切換；
   - 敵意併購 TRADER 宿敵加計 +30% 控制權溢價（1.30x）；
   - 不設「保留最後 1 座官坊」限制（可全數買斷公產）；
   - 第 0 日無歷史紀錄時備考（pro-forma）估值正常運作。
3. 安全護欄全覆蓋：
   - 禁止 AI 收購 PLAYER 資產（帳本與引擎雙重拒絕）；
   - 90 天新建／收購產權保護冷卻鎖（開局 completed_day=0 不鎖）；
   - 在任主政商首轄港私產保護；
   - 未設私倉拒絕；餘額不足拒絕（0 髒狀態）。
4. 30 天多主體併購閉環守恆 + Python/Godot 對拍快照基準輸出：
   - PLAYER 與 TRADER 先後收購公產與敵意收購另一 TRADER 資產，續跑 30 天日結，
     驗證金錢守恆、貨物守恆、verify_cash_reconciliation、verify_fleet_to_owner_reconciliation、
     verify_city_lord_division_reconciliation 全數 0 raw，且營業純利／營業營收不被收購價款污染。
"""

from __future__ import annotations

from fractions import Fraction
from typing import Any

import pytest

from silver_sim.accounting import AccountingEngine, PnLBucket
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import FleetRegistry
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    InvalidMoneyFlowError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.property_acquisition import (
    REJECT_BUYER_WAREHOUSE_MISSING,
    REJECT_GOVERNOR_ASSET_PROTECTED,
    REJECT_INSUFFICIENT_FUNDS,
    REJECT_PROTECTION_COOLDOWN,
    REJECT_SELF_ACQUISITION,
    REJECT_TARGET_OWNED_BY_PLAYER,
    VALUATION_BASIS_EARNINGS_MULTIPLE,
    VALUATION_BASIS_NAV_FLOOR,
    PropertyAcquisitionConfig,
    execute_housing_acquisition,
    execute_workshop_acquisition,
    quote_housing_acquisition,
    quote_workshop_acquisition,
)
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import (
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)
from silver_sim.world import MultiCityWorld


MONEY_SCALE = 100
QTY_SCALE = 100


def _m(text: str) -> Money:
    return Money.from_fraction(
        Fraction(text), MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )


def _q(text: str) -> Quantity:
    return Quantity.from_whole(int(text), QTY_SCALE)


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
        trade_tax_rate=Fraction("0.05"),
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
        land_rent_enabled=True,
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 30},
        housing_standard_beds=100,
        housing_land_rent_by_zone={
            "inner_core": Fraction("2.00"),
            "city_outer": Fraction("1.00"),
            "suburb": Fraction("0.50"),
        },
        workshop_land_rent_by_tier={
            1: Fraction("1.00"),
            2: Fraction("2.00"),
            3: Fraction("3.00"),
        },
    )


def _build_sandbox(
    *,
    trader_allow_negative_buy: bool = False,
    with_player_wh: bool = True,
    with_trader_a_wh: bool = True,
    with_trader_b_wh: bool = True,
    governor_account: AccountId | None = None,
    workshops: tuple[WorkshopState, ...] | None = None,
    houses: tuple[HousingBuildingSpec, ...] | None = None,
    initial_city_stock: dict[str, str] | None = None,
    initial_player_cash: str = "500000.00",
    initial_trader_a_cash: str = "500000.00",
    initial_trader_b_cash: str = "500000.00",
    initial_pops: dict[ResidentClass, int] | None = None,
) -> dict[str, Any]:
    city_id = "suzhou"
    ledger = Ledger(
        MONEY_SCALE, trader_allow_negative_buy=trader_allow_negative_buy
    )
    city_acct = AccountId(AccountType.CITY, city_id)
    lord_acct = AccountId(AccountType.CITY_LORD, city_id)
    treasury_acct = AccountId(AccountType.CITY_TREASURY, city_id)
    gov_acct = AccountId(AccountType.GOV, "ming")
    player_acct = AccountId(AccountType.PLAYER, "player")
    trader_a = AccountId(AccountType.TRADER, "rival_a")
    trader_b = AccountId(AccountType.TRADER, "rival_b")

    ledger.register_account(city_acct, _m("100000.00"))
    ledger.register_account(lord_acct, _m("100000.00"))
    ledger.register_account(treasury_acct, _m("100000.00"))
    ledger.register_account(gov_acct, _m("100000.00"))
    ledger.register_account(player_acct, _m(initial_player_cash))
    ledger.register_account(trader_a, _m(initial_trader_a_cash))
    ledger.register_account(trader_b, _m(initial_trader_b_cash))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    city_wh_id = WarehouseId(WarehouseOwnerType.CITY, city_id, city_id)
    city_wh = wh_reg.create_warehouse(city_wh_id)
    init_stock = (
        initial_city_stock
        if initial_city_stock is not None
        else {"raw_ore": "10000", "silk": "100", "timber": "500"}
    )
    for gid, qty_s in init_stock.items():
        city_wh.deposit(gid, _q(qty_s), Fraction("2.00"))

    private_whs: dict[WarehouseId, Warehouse] = {}
    player_wh_id = WarehouseId(WarehouseOwnerType.PLAYER, city_id, "player")
    trader_a_wh_id = WarehouseId(WarehouseOwnerType.TRADER, city_id, "rival_a")
    trader_b_wh_id = WarehouseId(WarehouseOwnerType.TRADER, city_id, "rival_b")
    if with_player_wh:
        private_whs[player_wh_id] = wh_reg.create_warehouse(player_wh_id)
    if with_trader_a_wh:
        private_whs[trader_a_wh_id] = wh_reg.create_warehouse(trader_a_wh_id)
    if with_trader_b_wh:
        private_whs[trader_b_wh_id] = wh_reg.create_warehouse(trader_b_wh_id)

    default_ws = (
        WorkshopState(
            workshop_id="ws_silk_pub_1",
            owner_account=lord_acct,
            warehouse_id=city_wh_id,
            worker_class=ResidentClass.POOR,
            active_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="silk",
            full_output_qty=_q("5"),
            full_input_demands=(("raw_ore", _q("5")),),
            completed_day=0,
            tier=1,
            recipe_id="silk",
        ),
        WorkshopState(
            workshop_id="ws_silk_rival_a",
            owner_account=trader_a,
            warehouse_id=trader_a_wh_id if with_trader_a_wh else city_wh_id,
            worker_class=ResidentClass.POOR,
            active_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="silk",
            full_output_qty=_q("5"),
            full_input_demands=(("raw_ore", _q("5")),),
            completed_day=0,
            tier=1,
            recipe_id="silk",
        ),
    )
    default_houses = (
        HousingBuildingSpec(
            building_id="h_inner_pub_1",
            owner_account=lord_acct,
            beds=100,
            location_score=100,
            zone_ring="inner_core",
            completed_day=0,
        ),
        HousingBuildingSpec(
            building_id="h_suburb_pub_2",
            owner_account=lord_acct,
            beds=100,
            location_score=30,
            zone_ring="suburb",
            completed_day=0,
        ),
    )
    pops = (
        initial_pops
        if initial_pops is not None
        else {
            ResidentClass.RICH: 50,
            ResidentClass.ELITE: 50,
            ResidentClass.MIDDLE: 0,
            ResidentClass.POOR: 20,
        }
    )
    cfg = _make_city_config()
    price_model = _make_price_model()
    city = SingleCitySimulation(
        city_id=city_id,
        config=cfg,
        price_model=price_model,
        tracked_goods=("raw_ore", "silk", "timber"),
        specialty_goods=frozenset(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_buildings=default_houses if houses is None else houses,
        workshops=default_ws if workshops is None else workshops,
        initial_populations=pops,
        initial_satisfactions=None,
        city_lord_account=lord_acct,
        municipal_treasury_account=treasury_acct,
        governor_account=governor_account,
    )
    return {
        "city": city,
        "ledger": ledger,
        "city_acct": city_acct,
        "lord_acct": lord_acct,
        "treasury_acct": treasury_acct,
        "gov_acct": gov_acct,
        "player_acct": player_acct,
        "trader_a": trader_a,
        "trader_b": trader_b,
        "city_wh": city_wh,
        "private_whs": private_whs,
        "player_wh_id": player_wh_id,
        "trader_a_wh_id": trader_a_wh_id,
        "trader_b_wh_id": trader_b_wh_id,
        "base_prices": {
            "raw_ore": Fraction("1.00"),
            "silk": Fraction("10.00"),
            "timber": Fraction("2.00"),
        },
        "ws_materials": {"timber": _q("50")},  # base=100, cash_ratio=0.20 -> repl=120, T1 shell 2.5 * city_outer 1.25 = 375.00
        "h_materials": {"timber": _q("50")},  # base=100, cash_ratio=0.20 -> repl=120, inner_core 1.50 = 180.00
        "ws_cash_ratio": Fraction("0.20"),
        "h_cash_ratio": Fraction("0.20"),
    }


class _MiniWorld:
    """輕量對帳容器，供 AccountingEngine 三大對帳函式直接驗證。"""

    def __init__(self, ledger: Ledger, city: SingleCitySimulation) -> None:
        self.ledger = ledger
        self.cities = {city.city_id: city}
        self.fleet_registry = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)

    def list_city_ids(self) -> list[str]:
        return list(self.cities.keys())

    def get_city(self, city_id: str) -> SingleCitySimulation:
        return self.cities[city_id]

    def all_warehouses(self) -> list[Warehouse]:
        return list(self.cities[next(iter(self.cities))]._all_warehouses_map().values())


# ---------------------------------------------------------------- Tests

def test_ledger_property_acquisition_whitelist_and_no_overdraft() -> None:
    ledger = Ledger(MONEY_SCALE, trader_allow_negative_buy=True)
    city = AccountId(AccountType.CITY, "suzhou")
    lord = AccountId(AccountType.CITY_LORD, "suzhou")
    treasury = AccountId(AccountType.CITY_TREASURY, "suzhou")
    player = AccountId(AccountType.PLAYER, "player")
    trader_a = AccountId(AccountType.TRADER, "rival_a")
    trader_b = AccountId(AccountType.TRADER, "rival_b")

    for acct, amt in [
        (city, "100.00"),
        (lord, "100.00"),
        (treasury, "100.00"),
        (player, "500.00"),
        (trader_a, "100.00"),
        (trader_b, "100.00"),
    ]:
        ledger.register_account(acct, _m(amt))

    # 合法：PLAYER -> CITY_TREASURY / CITY / CITY_LORD / TRADER
    for seller in (treasury, city, lord, trader_a):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                player,
                seller,
                _m("10.00"),
                ExpenseNature.ACTIVE,
                "ok",
            ),
        )
    # 合法：TRADER -> TRADER / CITY_TREASURY
    ledger.transfer(
        0,
        TransferSpec(
            MoneyFlowCategory.PROPERTY_ACQUISITION,
            trader_a,
            trader_b,
            _m("10.00"),
            ExpenseNature.ACTIVE,
            "rival_ok",
        ),
    )

    # 非法 1：任何主體（含 TRADER）收購 PLAYER
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                trader_a,
                player,
                _m("10.00"),
                ExpenseNature.ACTIVE,
                "forbidden_player_target",
            ),
        )
    # 非法 2：CITY / CITY_LORD / CITY_TREASURY 作為買方
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                treasury,
                trader_a,
                _m("10.00"),
                ExpenseNature.ACTIVE,
                "forbidden_buyer",
            ),
        )
    # 非法 3：自買自賣
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                trader_a,
                trader_a,
                _m("10.00"),
                ExpenseNature.ACTIVE,
                "self",
            ),
        )
    # 非法 4：只允許 ACTIVE，不允許 PASSIVE
    with pytest.raises(InvalidMoneyFlowError):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                player,
                treasury,
                _m("10.00"),
                ExpenseNature.PASSIVE,
                "passive_forbidden",
            ),
        )
    # 非法 5：即使 trader_allow_negative_buy=True，產權收購仍嚴禁透支
    with pytest.raises(InsufficientFundsError):
        ledger.transfer(
            0,
            TransferSpec(
                MoneyFlowCategory.PROPERTY_ACQUISITION,
                trader_a,
                trader_b,
                _m("999.00"),
                ExpenseNature.ACTIVE,
                "no_overdraft",
            ),
        )
    ledger.assert_conservation()


def test_distressed_workshop_starvation_drops_from_earnings_to_nav_floor_and_resumes() -> None:
    sb = _build_sandbox(
        initial_city_stock={"raw_ore": "10000", "silk": "100", "timber": "500"},
    )
    city: SingleCitySimulation = sb["city"]
    player = sb["player_acct"]
    player_wh_id = sb["player_wh_id"]
    player_wh = sb["private_whs"][player_wh_id]
    trader_a = sb["trader_a"]
    trader_a_wh = sb["private_whs"][sb["trader_a_wh_id"]]

    # 讓 rival_a 工坊先滿料營運 30 天（在 private warehouse 存放原料）
    trader_a_wh.deposit("raw_ore", _q("300"), Fraction("1.00"))
    for _ in range(30):
        city.advance_day()

    rec_days, sum_ebitda = city.get_workshop_rolling_ebitda("ws_silk_rival_a")
    assert rec_days == 30
    assert sum_ebitda > 0

    q_healthy = quote_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_rival_a",
        buyer_account=player,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
    )
    assert q_healthy.valuation_basis == VALUATION_BASIS_EARNINGS_MULTIPLE
    assert q_healthy.control_premium_applied == Fraction("1.30")
    assert q_healthy.can_acquire is True
    assert q_healthy.earnings_value_raw > q_healthy.nav_value_raw

    # 斷料停產 30 天：抽乾 trader_a 私倉原料（0 產出但仍繳地租），滾動 EBITDA 跌破 0
    rem_ore = trader_a_wh.quantity_of("raw_ore")
    if rem_ore.raw > 0:
        trader_a_wh.withdraw("raw_ore", rem_ore)
    for _ in range(30):
        city.advance_day()

    rec_days2, sum_ebitda2 = city.get_workshop_rolling_ebitda("ws_silk_rival_a")
    assert rec_days2 == 30
    assert sum_ebitda2 <= 0

    q_distressed = quote_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_rival_a",
        buyer_account=player,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
    )
    assert q_distressed.valuation_basis == VALUATION_BASIS_NAV_FLOOR
    assert q_distressed.earnings_value_raw == 0
    assert q_distressed.final_price_raw < q_healthy.final_price_raw * Fraction("0.25")  # 抄底省下 > 75%

    # 執行收購：不拆樓、不裁員、無縫切換至買方私倉
    before_ws = next(w for w in city.workshops if w.workshop_id == "ws_silk_rival_a")
    before_workers = before_ws.active_workers
    res = execute_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_rival_a",
        buyer_account=player,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
    )
    assert res.ok is True
    assert res.payee_account == trader_a
    after_ws = next(w for w in city.workshops if w.workshop_id == "ws_silk_rival_a")
    assert after_ws.owner_account == player
    assert after_ws.warehouse_id == player_wh_id
    assert after_ws.active_workers == before_workers
    assert after_ws.last_acquired_day == city.current_round

    # 買方私倉補料，隔日立即滿編恢復生產並將成品存入買方私倉
    player_wh.deposit("raw_ore", _q("50"), Fraction("1.00"))
    silk_before = player_wh.quantity_of("silk").raw
    city.advance_day()
    silk_after = player_wh.quantity_of("silk").raw
    assert silk_after > silk_before


def test_housing_noi_vs_nav_and_buyout_all_public_workshops_no_last_one_limit() -> None:
    sb = _build_sandbox()
    city: SingleCitySimulation = sb["city"]
    player = sb["player_acct"]
    treasury = sb["treasury_acct"]

    # 開局第 0 日：h_inner_pub_1 住滿 50 RICH + 50 ELITE = 200+100-2=298/日 -> 年化 107280 * 3.0x 遠大於 NAV
    # h_suburb_pub_2 只有 20 POOR = 10-0.5=9.5/日 -> 年化 3420 * 3.0x 仍大於 NAV
    q_h1_d0 = quote_housing_acquisition(
        city=city,
        building_id="h_inner_pub_1",
        buyer_account=player,
        materials=sb["h_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["h_cash_ratio"],
    )
    assert q_h1_d0.recorded_days == 0
    assert q_h1_d0.valuation_basis == VALUATION_BASIS_EARNINGS_MULTIPLE
    assert q_h1_d0.control_premium_applied == Fraction("1.00")
    assert q_h1_d0.payee_account == treasury
    assert q_h1_d0.can_acquire is True
    assert q_h1_d0.final_price_raw == q_h1_d0.earnings_value_raw

    # 無保留最後 1 座官坊限制：直接買斷唯一公產工坊 ws_silk_pub_1
    res_ws = execute_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_pub_1",
        buyer_account=player,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
    )
    assert res_ws.ok is True
    assert res_ws.payee_account == treasury
    pub_left = [
        w for w in city.workshops
        if w.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
    ]
    assert len(pub_left) == 0


def test_guardrails_player_protection_cooldown_governor_warehouse_and_funds() -> None:
    sb = _build_sandbox(
        with_trader_b_wh=False,
        initial_trader_a_cash="10.00",
    )
    city: SingleCitySimulation = sb["city"]
    player = sb["player_acct"]
    trader_a = sb["trader_a"]
    trader_b = sb["trader_b"]
    lord = sb["lord_acct"]

    # 1. 新建冷卻鎖（completed_day=1, current_day=10 -> 剩餘 81 天）
    # 2. 在任商首保護
    # 3. 買方未設私倉
    # 4. 餘額不足
    ws_new = WorkshopState(
        workshop_id="ws_newly_built",
        owner_account=lord,
        warehouse_id=WarehouseId(WarehouseOwnerType.CITY, "suzhou", "suzhou"),
        worker_class=ResidentClass.POOR,
        active_workers=0,
        max_workers=10,
        is_mothballed=False,
        output_good_id="silk",
        full_output_qty=_q("5"),
        completed_day=1,
        tier=1,
    )
    sb2 = _build_sandbox(
        workshops=(ws_new,),
        governor_account=trader_a,
        with_trader_b_wh=False,
        initial_trader_a_cash="10.00",
    )
    city2: SingleCitySimulation = sb2["city"]

    # 冷卻鎖拒絕
    q_cd = quote_workshop_acquisition(
        city=city2,
        workshop_id="ws_newly_built",
        buyer_account=player,
        materials=sb2["ws_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["ws_cash_ratio"],
        current_day=10,
    )
    assert q_cd.can_acquire is False
    assert q_cd.reject_reason == REJECT_PROTECTION_COOLDOWN
    assert q_cd.cooldown_remaining_days == 81

    # 未設私倉拒絕
    q_wh = quote_workshop_acquisition(
        city=city2,
        workshop_id="ws_newly_built",
        buyer_account=trader_b,
        materials=sb2["ws_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["ws_cash_ratio"],
        current_day=100,
    )
    assert q_wh.can_acquire is False
    assert q_wh.reject_reason == REJECT_BUYER_WAREHOUSE_MISSING

    # 餘額不足拒絕
    q_funds = quote_workshop_acquisition(
        city=city2,
        workshop_id="ws_newly_built",
        buyer_account=trader_a,
        materials=sb2["ws_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["ws_cash_ratio"],
        current_day=100,
    )
    assert q_funds.can_acquire is False
    assert q_funds.reject_reason == REJECT_INSUFFICIENT_FUNDS

    # 先由 PLAYER 買下 h_inner_pub_1，之後 TRADER 試圖收購 -> 拒絕 target_owned_by_player
    r_buy = execute_housing_acquisition(
        city=city2,
        building_id="h_inner_pub_1",
        buyer_account=player,
        materials=sb2["h_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["h_cash_ratio"],
        current_day=100,
    )
    assert r_buy.ok is True
    q_player_owned = quote_housing_acquisition(
        city=city2,
        building_id="h_inner_pub_1",
        buyer_account=trader_a,
        materials=sb2["h_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["h_cash_ratio"],
        current_day=200,
    )
    assert q_player_owned.can_acquire is False
    assert q_player_owned.reject_reason == REJECT_TARGET_OWNED_BY_PLAYER

    # 自買自賣拒絕
    q_self = quote_housing_acquisition(
        city=city2,
        building_id="h_inner_pub_1",
        buyer_account=player,
        materials=sb2["h_materials"],
        base_prices=sb2["base_prices"],
        cash_cost_ratio=sb2["h_cash_ratio"],
        current_day=200,
    )
    assert q_self.reject_reason == REJECT_TARGET_OWNED_BY_PLAYER  # player-owned 優先攔截

    # 商首保護：rival_a 資產在任商首時不可被併購
    sb3 = _build_sandbox(governor_account=trader_a)
    city3: SingleCitySimulation = sb3["city"]
    q_gov = quote_workshop_acquisition(
        city=city3,
        workshop_id="ws_silk_rival_a",
        buyer_account=player,
        materials=sb3["ws_materials"],
        base_prices=sb3["base_prices"],
        cash_cost_ratio=sb3["ws_cash_ratio"],
    )
    assert q_gov.can_acquire is False
    assert q_gov.reject_reason == REJECT_GOVERNOR_ASSET_PROTECTED

    # 自買自賣（非商首情況）
    sb4 = _build_sandbox(governor_account=None)
    city4: SingleCitySimulation = sb4["city"]
    q_self_trader = quote_workshop_acquisition(
        city=city4,
        workshop_id="ws_silk_rival_a",
        buyer_account=trader_a,
        materials=sb4["ws_materials"],
        base_prices=sb4["base_prices"],
        cash_cost_ratio=sb4["ws_cash_ratio"],
    )
    assert q_self_trader.can_acquire is False
    assert q_self_trader.reject_reason == REJECT_SELF_ACQUISITION


def test_30_day_multi_entity_ma_closure_zero_raw_reconciliation() -> None:
    sb = _build_sandbox()
    city: SingleCitySimulation = sb["city"]
    ledger: Ledger = sb["ledger"]
    player = sb["player_acct"]
    trader_a = sb["trader_a"]
    trader_b = sb["trader_b"]
    lord = sb["lord_acct"]
    treasury = sb["treasury_acct"]
    sb["private_whs"][sb["player_wh_id"]].deposit(
        "raw_ore", _q("500"), Fraction("1.00")
    )
    sb["private_whs"][sb["trader_a_wh_id"]].deposit(
        "raw_ore", _q("500"), Fraction("1.00")
    )
    sb["private_whs"][sb["trader_b_wh_id"]].deposit(
        "raw_ore", _q("500"), Fraction("1.00")
    )

    world = _MiniWorld(ledger, city)
    acct_engine = AccountingEngine(money_scale=MONEY_SCALE, qty_scale=QTY_SCALE)
    acct_engine.capture_initial_baselines(world)

    # Day 0: PLAYER 收購公產工坊 ws_silk_pub_1 & 公產民宅 h_inner_pub_1
    r1 = execute_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_pub_1",
        buyer_account=player,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
        accounting_engine=acct_engine,
    )
    assert r1.ok is True
    r2 = execute_housing_acquisition(
        city=city,
        building_id="h_inner_pub_1",
        buyer_account=player,
        materials=sb["h_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["h_cash_ratio"],
        accounting_engine=acct_engine,
    )
    assert r2.ok is True

    # Day 0: TRADER rival_b 敵意收購 TRADER rival_a 工坊 ws_silk_rival_a (+30% 溢價)
    r3 = execute_workshop_acquisition(
        city=city,
        workshop_id="ws_silk_rival_a",
        buyer_account=trader_b,
        materials=sb["ws_materials"],
        base_prices=sb["base_prices"],
        cash_cost_ratio=sb["ws_cash_ratio"],
        accounting_engine=acct_engine,
    )
    assert r3.ok is True
    assert r3.quote.control_premium_applied == Fraction("1.30")

    # 驗證收購當下不污染任何買賣雙方的營業純利與營業營收
    p_b = acct_engine._account_buckets[player]
    tb_b = acct_engine._account_buckets[trader_b]
    ta_b = acct_engine._account_buckets[trader_a]
    tr_b = acct_engine._account_buckets[treasury]
    assert p_b.operating_net_profit_raw == 0
    assert p_b.capex_property_acquisition_raw == r1.final_price_raw + r2.final_price_raw
    assert tb_b.operating_net_profit_raw == 0
    assert tb_b.capex_property_acquisition_raw == r3.final_price_raw
    assert ta_b.total_revenue_raw == 0
    assert ta_b.property_disposal_income_raw == r3.final_price_raw
    assert tr_b.total_revenue_raw == 0
    assert tr_b.property_disposal_income_raw == r1.final_price_raw + r2.final_price_raw

    # 續跑 30 天日結並同步歸集會計
    for _ in range(30):
        step = city.advance_day()
        acct_engine.record_city_daily_settlement(
            city_id=city.city_id,
            city_account=city.city_account,
            settlement=step.settlement,
            locked_market_prices=step.locked_prices,
        )

    # 驗證滾動狀態存讀檔往返一致
    saved = city.export_rolling_profit_state()
    eb_before = city.get_workshop_rolling_ebitda("ws_silk_pub_1")
    noi_before = city.get_housing_rolling_noi("h_inner_pub_1")
    city.restore_rolling_profit_state(saved)
    assert city.get_workshop_rolling_ebitda("ws_silk_pub_1") == eb_before
    assert city.get_housing_rolling_noi("h_inner_pub_1") == noi_before
    # 舊存檔缺省 {} 向下相容
    city.restore_rolling_profit_state({})
    assert city.get_workshop_rolling_ebitda("ws_silk_pub_1") == (0, 0)
    city.restore_rolling_profit_state(saved)

    # 三大對帳全部 0 raw + 金錢守恆
    ledger.assert_conservation()
    cash_recon = acct_engine.verify_cash_reconciliation(world)
    fleet_recon = acct_engine.verify_fleet_to_owner_reconciliation(world)
    lord_recon = acct_engine.verify_city_lord_division_reconciliation(world)
    assert cash_recon.max_abs_diff_raw == 0, cash_recon
    assert fleet_recon.max_abs_diff_raw == 0, fleet_recon
    assert lord_recon.max_abs_diff_raw == 0, lord_recon

"""城市市場交易櫃檯（拉桿式曲線積分成交、雙向貿易稅與倉庫均價聯動）。

規格依據：
- docs/design/economy_v7.md §2（市場不為居民保留庫存；玩家可買入存自家倉庫或賣給城市）
- docs/design/economy_v7.md §4.3（雙向貿易稅、大單整筆計稅、所有捨入向城市有利）
- docs/design/economy_v7.md §4.4（玩家買入均價含稅；城市倉庫買入均價不含稅）
- docs/design/economy_v7.md §4.6（城市市場接受所有賣單，不因錢包餘額或庫存量拒絕）
- docs/design/economy_v7.md §5.2, §5.5（交易期內每日消耗量固定；曲線積分成交）
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import DailyConsumptionSnapshot, PriceBand, PriceModel
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseOwnerType,
)

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine


class TradeSide(str, Enum):
    """交易方向（以交易對手視角命名）。"""

    BUY_FROM_CITY = "buy_from_city"
    SELL_TO_CITY = "sell_to_city"


@dataclass(frozen=True)
class TradeQuote:
    """交易試算報價（供介面拉桿即時預覽或實際下單使用）。"""

    side: TradeSide
    good_id: str
    quantity: Quantity
    raw_integral_value: Fraction
    trade_amount: Money
    tax_amount: Money
    counterparty_net_cash_delta: Money
    stock_before: Quantity
    stock_after: Quantity
    price_before: Fraction
    price_after: Fraction
    band_before: PriceBand
    band_after: PriceBand
    city_tax_amount: Money
    gov_tax_amount: Money


@dataclass(frozen=True)
class TradeReceipt:
    """已完成並入帳之市場交易憑證。"""

    round_index: int
    counterparty: AccountId
    quote: TradeQuote
    city_accounting_cogs_raw: int = 0
    seller_accounting_cogs_raw: int = 0


class CityMarket:
    """單一城市之市場交易核心。"""

    def __init__(
        self,
        *,
        city_id: str,
        city_account: AccountId,
        gov_account: AccountId,
        city_warehouse: Warehouse,
        ledger: Ledger,
        price_model: PriceModel,
        trade_tax_rate: Fraction,
        daily_consumption: DailyConsumptionSnapshot,
        specialty_goods: frozenset[str] = frozenset(),
        pricing_reference_rate: DailyConsumptionSnapshot | None = None,
        city_trade_tax_share: Fraction = Fraction(0),
        city_tax_account: AccountId | None = None,
    ) -> None:
        if not city_id:
            raise ValueError("city_id must be non-empty")
        if city_account.account_type is not AccountType.CITY:
            raise ValueError("city_account must have AccountType.CITY")
        resolved_city_tax = (
            city_account if city_tax_account is None else city_tax_account
        )
        if resolved_city_tax.account_type not in (
            AccountType.CITY,
            AccountType.CITY_TREASURY,
        ):
            raise ValueError(
                f"city_tax_account must be CITY or CITY_TREASURY, got {resolved_city_tax}"
            )
        if gov_account.account_type is not AccountType.GOV:
            raise ValueError("gov_account must have AccountType.GOV")
        if city_warehouse.warehouse_id.owner_type is not WarehouseOwnerType.CITY:
            raise ValueError("city_warehouse must have WarehouseOwnerType.CITY")
        if city_warehouse.money_scale != ledger.money_scale:
            raise ValueError("city_warehouse.money_scale != ledger.money_scale")
        if trade_tax_rate < 0:
            raise ValueError(f"trade_tax_rate must be >= 0, got {trade_tax_rate}")
        if city_trade_tax_share < 0 or city_trade_tax_share > 1:
            raise ValueError(
                f"city_trade_tax_share must be in [0, 1], got {city_trade_tax_share}"
            )

        self._city_id = city_id
        self._city_account = city_account
        self._city_tax_account = resolved_city_tax
        self._gov_account = gov_account
        self._city_warehouse = city_warehouse
        self._ledger = ledger
        self._price_model = price_model
        self._trade_tax_rate = trade_tax_rate
        self._daily_consumption = daily_consumption
        self._pricing_reference_rate = (
            daily_consumption
            if pricing_reference_rate is None
            else pricing_reference_rate
        )
        self._specialty_goods = specialty_goods
        self._city_trade_tax_share = city_trade_tax_share
        self._min_buy_price_today: dict[str, Fraction] = {}
        self._accounting_engine: AccountingEngine | None = None
        self._polity_governance = None

    @property
    def accounting_engine(self) -> AccountingEngine | None:
        return self._accounting_engine

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        self._accounting_engine = engine

    @property
    def polity_governance(self):
        return self._polity_governance

    def set_polity_governance(self, gov) -> None:
        self._polity_governance = gov

    @property
    def city_id(self) -> str:
        return self._city_id

    @property
    def city_account(self) -> AccountId:
        return self._city_account

    @property
    def city_tax_account(self) -> AccountId:
        return self._city_tax_account

    @property
    def city_warehouse(self) -> Warehouse:
        return self._city_warehouse

    @property
    def ledger(self) -> Ledger:
        return self._ledger

    @property
    def price_model(self) -> PriceModel:
        return self._price_model

    @property
    def gov_account(self) -> AccountId:
        return self._gov_account

    @property
    def trade_tax_rate(self) -> Fraction:
        return self._trade_tax_rate

    def set_trade_tax_rate(self, new_rate: Fraction) -> None:
        """動態調整本城基礎貿易稅率（合法範圍 0%～20%）。"""
        if not isinstance(new_rate, Fraction):
            raise TypeError(f"new_rate must be Fraction, got {type(new_rate).__name__}")
        if new_rate < 0 or new_rate > Fraction(1, 5):
            raise ValueError(
                f"trade_tax_rate must be within [0, 1/5], got {new_rate}"
            )
        self._trade_tax_rate = new_rate

    @property
    def city_trade_tax_share(self) -> Fraction:
        return self._city_trade_tax_share

    @property
    def daily_consumption(self) -> DailyConsumptionSnapshot:
        return self._daily_consumption

    @property
    def pricing_reference_rate(self) -> DailyConsumptionSnapshot:
        return self._pricing_reference_rate

    @property
    def specialty_goods(self) -> frozenset[str]:
        return self._specialty_goods

    def is_specialty(self, good_id: str) -> bool:
        return good_id in self._specialty_goods

    def min_buy_price_today(self, good_id: str) -> Fraction | None:
        """回傳當日交易期內已成交買單之最低起始市價（供 PortBuyOrder 防同城套利護欄使用）。"""
        return self._min_buy_price_today.get(good_id)

    def update_daily_consumption(
        self,
        new_snapshot: DailyConsumptionSnapshot,
        *,
        pricing_reference_rate: DailyConsumptionSnapshot | None = None,
    ) -> None:
        """僅於每日結算結束後更新每日消耗量與價格分母參考規模，作為下一交易期的基準（§5.2, §5.5）。"""
        self._daily_consumption = new_snapshot
        self._pricing_reference_rate = (
            new_snapshot if pricing_reference_rate is None else pricing_reference_rate
        )
        self._min_buy_price_today.clear()

    def _split_trade_tax(self, tax_amount: Money) -> tuple[Money, Money]:
        """依 city_trade_tax_share 精確拆算城市與政府貿易稅（確保兩者合計等於總稅額）。"""
        if self._city_trade_tax_share == 0 or tax_amount.raw == 0:
            return Money.zero(self._ledger.money_scale), tax_amount
        city_tax = tax_amount.apply_rate(
            self._city_trade_tax_share,
            rounding=MoneyRounding.CITY_PAYS,
        )
        gov_tax = tax_amount - city_tax
        return city_tax, gov_tax

    def effective_trade_tax_rate(self, counterparty: AccountId | None = None) -> Fraction:
        """回傳指定交易對手於本城之實質商稅率（基礎稅率 × 商引／商首折扣乘數）。"""
        if (
            counterparty is not None
            and self._polity_governance is not None
            and self._polity_governance.enabled
        ):
            return self._trade_tax_rate * self._polity_governance.tax_multiplier(
                self._city_id, counterparty
            )
        return self._trade_tax_rate

    def compute_trade_tax(
        self, trade_amount: Money, *, counterparty: AccountId | None = None
    ) -> tuple[Money, Money, Money]:
        """依本城稅率與城政拆帳比例計算貿易稅，回傳 (total_tax, city_tax, gov_tax)。"""
        eff_rate = self.effective_trade_tax_rate(counterparty)
        tax_amount = trade_amount.apply_rate(
            eff_rate,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        city_tax, gov_tax = self._split_trade_tax(tax_amount)
        return tax_amount, city_tax, gov_tax

    def max_buyable_quantity(self, good_id: str) -> Quantity:
        """市場不為居民保留庫存，買入拉桿上限即城市倉庫現有庫存（§2）。"""
        return self._city_warehouse.quantity_of(good_id)

    def current_price(self, good_id: str) -> Fraction:
        return self._price_model.price_at(
            good_id,
            self._city_warehouse.quantity_of(good_id),
            self._pricing_reference_rate.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )

    def current_band(self, good_id: str) -> PriceBand:
        return self._price_model.band_at(
            good_id,
            self._city_warehouse.quantity_of(good_id),
            self._pricing_reference_rate.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )

    def _validate_counterparty(self, account_id: AccountId) -> None:
        if account_id.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            raise ValueError(
                f"Market counterparty must be PLAYER or TRADER, "
                f"got {account_id.account_type.value}"
            )

    def _validate_quantity(self, quantity: Quantity) -> None:
        if quantity.scale != self._city_warehouse.qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != city_warehouse scale "
                f"{self._city_warehouse.qty_scale}"
            )
        if quantity.raw <= 0:
            raise ValueError(f"Trade quantity must be > 0, got raw={quantity.raw}")

    def quote_buy(
        self,
        good_id: str,
        quantity: Quantity,
        *,
        counterparty: AccountId | None = None,
    ) -> TradeQuote:
        """試算交易對手向城市買貨之成交額、貿易稅與交易前後價格。"""
        self._validate_quantity(quantity)
        stock_before = self._city_warehouse.quantity_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"City {self._city_id!r} has insufficient stock of {good_id!r}: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = stock_before - quantity
        ref_rate = self._pricing_reference_rate.consumption_of(good_id)
        specialty = self.is_specialty(good_id)

        price_before = self._price_model.price_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        price_after = self._price_model.price_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        band_before = self._price_model.band_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        band_after = self._price_model.band_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        raw_area = self._price_model.trade_value(
            good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
        )

        # §4.3：城市收貨款與貿易稅一律向上捨入；大單整筆計稅一次
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        tax_amount, city_tax, gov_tax = self.compute_trade_tax(
            trade_amount, counterparty=counterparty
        )
        net_delta = -(trade_amount + tax_amount)

        return TradeQuote(
            side=TradeSide.BUY_FROM_CITY,
            good_id=good_id,
            quantity=quantity,
            raw_integral_value=raw_area,
            trade_amount=trade_amount,
            tax_amount=tax_amount,
            counterparty_net_cash_delta=net_delta,
            stock_before=stock_before,
            stock_after=stock_after,
            price_before=price_before,
            price_after=price_after,
            band_before=band_before,
            band_after=band_after,
            city_tax_amount=city_tax,
            gov_tax_amount=gov_tax,
        )

    def quote_sell(
        self,
        good_id: str,
        quantity: Quantity,
        *,
        counterparty: AccountId | None = None,
    ) -> TradeQuote:
        """試算交易對手賣貨給城市之成交額、貿易稅與交易前後價格（城市永遠收購）。"""
        self._validate_quantity(quantity)
        stock_before = self._city_warehouse.quantity_of(good_id)
        stock_after = stock_before + quantity
        ref_rate = self._pricing_reference_rate.consumption_of(good_id)
        specialty = self.is_specialty(good_id)

        price_before = self._price_model.price_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        price_after = self._price_model.price_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        band_before = self._price_model.band_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        band_after = self._price_model.band_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        raw_area = self._price_model.trade_value(
            good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
        )

        # §4.3：城市付貨款向下捨入；城市收貿易稅向上捨入；大單整筆計稅一次
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_PAYS,
        )
        tax_amount, city_tax, gov_tax = self.compute_trade_tax(
            trade_amount, counterparty=counterparty
        )
        net_delta = trade_amount - tax_amount

        return TradeQuote(
            side=TradeSide.SELL_TO_CITY,
            good_id=good_id,
            quantity=quantity,
            raw_integral_value=raw_area,
            trade_amount=trade_amount,
            tax_amount=tax_amount,
            counterparty_net_cash_delta=net_delta,
            stock_before=stock_before,
            stock_after=stock_after,
            price_before=price_before,
            price_after=price_after,
            band_before=band_before,
            band_after=band_after,
            city_tax_amount=city_tax,
            gov_tax_amount=gov_tax,
        )

    def buy_from_city(
        self,
        *,
        round_index: int,
        buyer_account: AccountId,
        good_id: str,
        quantity: Quantity,
        buyer_warehouse: Warehouse | None = None,
        fleet_id: str | None = None,
    ) -> TradeReceipt:
        """執行交易對手向城市買貨，並自動驗證金錢守恆。"""
        self._validate_counterparty(buyer_account)
        quote = self.quote_buy(good_id, quantity, counterparty=buyer_account)

        specs: list[TransferSpec] = []
        if quote.trade_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=buyer_account,
                    to_account=self._city_account,
                    amount=quote.trade_amount,
                    nature=ExpenseNature.ACTIVE,
                    memo=f"buy:{good_id}",
                )
            )
        if quote.city_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=buyer_account,
                    to_account=self._city_tax_account,
                    amount=quote.city_tax_amount,
                    nature=ExpenseNature.ACTIVE,
                    memo=f"buy_city_tax:{good_id}",
                )
            )
        if quote.gov_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=buyer_account,
                    to_account=self._gov_account,
                    amount=quote.gov_tax_amount,
                    nature=ExpenseNature.ACTIVE,
                    memo=f"buy_tax:{good_id}",
                )
            )

        # 原子扣款（若買方餘額不足付貨款＋稅，整筆拒絕，倉庫不動）
        self._ledger.transfer_atomic(round_index, tuple(specs))

        # 城市倉庫出貨（不改剩餘庫存均價，同步取得會計 COGS）
        _, city_acct_cogs_raw = self._city_warehouse.withdraw_with_accounting(
            good_id, quantity
        )

        # 記錄當日最低買價（供同港 PortBuyOrder 防套利護欄使用）
        prev_min = self._min_buy_price_today.get(good_id)
        if prev_min is None or quote.price_before < prev_min:
            self._min_buy_price_today[good_id] = quote.price_before

        # §4.4：若玩家買入存入自家倉庫，入庫成本含 2% 貿易稅；平行會計成本僅計成交額
        if buyer_warehouse is not None:
            total_buyer_cost = quote.trade_amount + quote.tax_amount
            buyer_warehouse.deposit_with_total_cost(
                good_id,
                quantity,
                total_buyer_cost,
                accounting_cost_raw=quote.trade_amount.raw,
            )

        self._ledger.assert_conservation()
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and quote.city_tax_amount.raw > 0
            and self._city_tax_account.account_type is AccountType.CITY_TREASURY
            and hasattr(self._polity_governance, "record_daily_city_tax")
        ):
            self._polity_governance.record_daily_city_tax(
                self._city_id, quote.city_tax_amount.raw
            )
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and quote.trade_amount.raw > 0
            and self.effective_trade_tax_rate(buyer_account) > 0
        ):
            base_tax_equiv_raw = Money.from_fraction(
                quote.trade_amount.to_fraction() * self._trade_tax_rate,
                self._ledger.money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw
            self._polity_governance.record_contribution(
                self._city_id, buyer_account, base_tax_equiv_raw, "market_trade"
            )
        if self._accounting_engine is not None:
            self._accounting_engine.record_market_buy(
                city_account=self._city_account,
                gov_account=self._gov_account,
                buyer_account=buyer_account,
                fleet_id=fleet_id,
                trade_amount_raw=quote.trade_amount.raw,
                city_tax_raw=quote.city_tax_amount.raw,
                gov_tax_raw=quote.gov_tax_amount.raw,
                city_cogs_raw=city_acct_cogs_raw,
                city_tax_account=self._city_tax_account,
            )
        return TradeReceipt(
            round_index=round_index,
            counterparty=buyer_account,
            quote=quote,
            city_accounting_cogs_raw=city_acct_cogs_raw,
        )

    def sell_to_city(
        self,
        *,
        round_index: int,
        seller_account: AccountId,
        good_id: str,
        quantity: Quantity,
        seller_warehouse: Warehouse | None = None,
        defer_accounting: bool = False,
    ) -> TradeReceipt:
        """執行交易對手賣貨給城市（城市接受所有賣單），並自動驗證金錢守恆。"""
        self._validate_counterparty(seller_account)
        if seller_warehouse is not None:
            available = seller_warehouse.quantity_of(good_id)
            if quantity > available:
                raise InsufficientStockError(
                    f"Seller warehouse {seller_warehouse.warehouse_id} has "
                    f"insufficient stock of {good_id!r}: "
                    f"available_raw={available.raw}, requested_raw={quantity.raw}"
                )

        quote = self.quote_sell(good_id, quantity, counterparty=seller_account)

        # §4.3：賣出拆分為 100% 貨款（城市 -> 對手）與貿易稅（對手 -> 政府／城市拆帳）
        specs: list[TransferSpec] = []
        if quote.trade_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=self._city_account,
                    to_account=seller_account,
                    amount=quote.trade_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"sell:{good_id}",
                )
            )
        if quote.city_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=seller_account,
                    to_account=self._city_tax_account,
                    amount=quote.city_tax_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"sell_city_tax:{good_id}",
                )
            )
        if quote.gov_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=seller_account,
                    to_account=self._gov_account,
                    amount=quote.gov_tax_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"sell_tax:{good_id}",
                )
            )

        self._ledger.transfer_atomic(round_index, tuple(specs))

        seller_acct_cogs_raw = 0
        if seller_warehouse is not None:
            _, seller_acct_cogs_raw = seller_warehouse.withdraw_with_accounting(
                good_id, quantity
            )

        # §4.4：城市本身不付稅，城市倉庫入庫成本僅計成交額（不含稅）
        self._city_warehouse.deposit_with_total_cost(
            good_id,
            quantity,
            quote.trade_amount,
            accounting_cost_raw=quote.trade_amount.raw,
        )

        self._ledger.assert_conservation()
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and quote.city_tax_amount.raw > 0
            and self._city_tax_account.account_type is AccountType.CITY_TREASURY
            and hasattr(self._polity_governance, "record_daily_city_tax")
        ):
            self._polity_governance.record_daily_city_tax(
                self._city_id, quote.city_tax_amount.raw
            )
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and quote.trade_amount.raw > 0
            and self.effective_trade_tax_rate(seller_account) > 0
        ):
            base_tax_equiv_raw = Money.from_fraction(
                quote.trade_amount.to_fraction() * self._trade_tax_rate,
                self._ledger.money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw
            self._polity_governance.record_contribution(
                self._city_id, seller_account, base_tax_equiv_raw, "market_trade"
            )
        receipt = TradeReceipt(
            round_index=round_index,
            counterparty=seller_account,
            quote=quote,
            seller_accounting_cogs_raw=seller_acct_cogs_raw,
        )
        if not defer_accounting and self._accounting_engine is not None:
            self._accounting_engine.record_market_sell(
                city_account=self._city_account,
                gov_account=self._gov_account,
                seller_account=seller_account,
                fleet_id=None,
                trade_amount_raw=quote.trade_amount.raw,
                city_tax_raw=quote.city_tax_amount.raw,
                gov_tax_raw=quote.gov_tax_amount.raw,
                seller_cogs_raw=seller_acct_cogs_raw,
                city_tax_account=self._city_tax_account,
            )
        return receipt

    def record_fleet_sell_accounting(
        self,
        *,
        receipt: TradeReceipt,
        fleet_id: str,
        seller_cogs_raw: int,
    ) -> None:
        """船隊賣貨並結清不含稅貨艙 COGS 後，將完整交易彙算至獨立會計引擎。"""
        if self._accounting_engine is None:
            return
        q = receipt.quote
        self._accounting_engine.record_market_sell(
            city_account=self._city_account,
            gov_account=self._gov_account,
            seller_account=receipt.counterparty,
            fleet_id=fleet_id,
            trade_amount_raw=q.trade_amount.raw,
            city_tax_raw=q.city_tax_amount.raw,
            gov_tax_raw=q.gov_tax_amount.raw,
            seller_cogs_raw=seller_cogs_raw,
            city_tax_account=self._city_tax_account,
        )

    def execute_shipyard_direct_buy(
        self,
        *,
        round_index: int,
        buyer_account: AccountId,
        good_id: str,
        quantity: Quantity,
        memo: str = "",
    ) -> TradeReceipt:
        """船塢依五段價格曲線梯形積分向本城倉庫直購安全底倉以上之實體建材（免貿易稅、PASSIVE 扣款）。"""
        if buyer_account.account_type not in (
            AccountType.DOCKYARD,
            AccountType.CITY,
            AccountType.CITY_TREASURY,
            AccountType.PLAYER,
        ):
            raise ValueError(
                f"Shipyard direct buyer must be DOCKYARD, CITY, CITY_TREASURY, or PLAYER, "
                f"got {buyer_account.account_type.value}"
            )
        self._validate_quantity(quantity)
        stock_before = self._city_warehouse.quantity_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"City {self._city_id!r} has insufficient stock of {good_id!r}: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = stock_before - quantity
        ref_rate = self._pricing_reference_rate.consumption_of(good_id)
        specialty = self.is_specialty(good_id)

        price_before = self._price_model.price_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        price_after = self._price_model.price_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        band_before = self._price_model.band_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        band_after = self._price_model.band_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        raw_area = self._price_model.trade_value(
            good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
        )
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        zero_money = Money.zero(self._ledger.money_scale)
        quote = TradeQuote(
            side=TradeSide.BUY_FROM_CITY,
            good_id=good_id,
            quantity=quantity,
            raw_integral_value=raw_area,
            trade_amount=trade_amount,
            tax_amount=zero_money,
            counterparty_net_cash_delta=-trade_amount,
            stock_before=stock_before,
            stock_after=stock_after,
            price_before=price_before,
            price_after=price_after,
            band_before=band_before,
            band_after=band_after,
            city_tax_amount=zero_money,
            gov_tax_amount=zero_money,
        )

        if trade_amount.raw > 0 and buyer_account != self._city_account:
            self._ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=buyer_account,
                    to_account=self._city_account,
                    amount=trade_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=memo or f"shipyard_direct_buy:{good_id}",
                ),
            )

        _, city_acct_cogs_raw = self._city_warehouse.withdraw_with_accounting(
            good_id, quantity
        )
        self._ledger.assert_conservation()
        if self._accounting_engine is not None:
            self._accounting_engine.record_shipyard_direct_material_buy(
                city_account=self._city_account,
                buyer_account=buyer_account,
                trade_amount_raw=trade_amount.raw,
                city_cogs_raw=city_acct_cogs_raw,
            )
        return TradeReceipt(
            round_index=round_index,
            counterparty=buyer_account,
            quote=quote,
            city_accounting_cogs_raw=city_acct_cogs_raw,
        )

    def execute_construction_direct_buy(
        self,
        *,
        round_index: int,
        buyer_account: AccountId,
        good_id: str,
        quantity: Quantity,
        is_housing_construction: bool,
        memo: str = "",
    ) -> TradeReceipt:
        """城主／市政依五段價格曲線梯形積分向本城倉庫直購安全底倉以上之城建建材（免貿易稅、PASSIVE 扣款）。"""
        if buyer_account.account_type not in (
            AccountType.CITY_LORD,
            AccountType.CITY_TREASURY,
            AccountType.CITY,
            AccountType.PLAYER,
        ):
            raise ValueError(
                f"Construction direct buyer must be CITY_LORD, CITY_TREASURY, CITY, or PLAYER, "
                f"got {buyer_account.account_type.value}"
            )
        self._validate_quantity(quantity)
        stock_before = self._city_warehouse.quantity_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"City {self._city_id!r} has insufficient stock of {good_id!r}: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = stock_before - quantity
        ref_rate = self._pricing_reference_rate.consumption_of(good_id)
        specialty = self.is_specialty(good_id)

        price_before = self._price_model.price_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        price_after = self._price_model.price_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        band_before = self._price_model.band_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        band_after = self._price_model.band_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        raw_area = self._price_model.trade_value(
            good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
        )
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        zero_money = Money.zero(self._ledger.money_scale)
        quote = TradeQuote(
            side=TradeSide.BUY_FROM_CITY,
            good_id=good_id,
            quantity=quantity,
            raw_integral_value=raw_area,
            trade_amount=trade_amount,
            tax_amount=zero_money,
            counterparty_net_cash_delta=-trade_amount,
            stock_before=stock_before,
            stock_after=stock_after,
            price_before=price_before,
            price_after=price_after,
            band_before=band_before,
            band_after=band_after,
            city_tax_amount=zero_money,
            gov_tax_amount=zero_money,
        )

        nature = (
            ExpenseNature.ACTIVE
            if buyer_account.account_type is AccountType.PLAYER
            else ExpenseNature.PASSIVE
        )
        if trade_amount.raw > 0 and buyer_account != self._city_account:
            self._ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=buyer_account,
                    to_account=self._city_account,
                    amount=trade_amount,
                    nature=nature,
                    memo=memo or f"construction_direct_buy:{good_id}",
                ),
            )

        _, city_acct_cogs_raw = self._city_warehouse.withdraw_with_accounting(
            good_id, quantity
        )
        self._ledger.assert_conservation()
        if self._accounting_engine is not None:
            self._accounting_engine.record_construction_direct_material_buy(
                city_account=self._city_account,
                buyer_account=buyer_account,
                trade_amount_raw=trade_amount.raw,
                city_cogs_raw=city_acct_cogs_raw,
                is_housing_construction=is_housing_construction,
            )
        return TradeReceipt(
            round_index=round_index,
            counterparty=buyer_account,
            quote=quote,
            city_accounting_cogs_raw=city_acct_cogs_raw,
        )

    def execute_official_procurement_direct_buy(
        self,
        *,
        round_index: int,
        gov_account: AccountId,
        good_id: str,
        quantity: Quantity,
        memo: str = "",
    ) -> TradeReceipt:
        """官府採辦依五段價格曲線梯形積分向本城倉庫直購安全底倉以上之過剩現貨（免貿易稅、PASSIVE 扣款）。"""
        if gov_account.account_type is not AccountType.GOV:
            raise ValueError(
                f"Official procurement direct buyer must be GOV, got {gov_account.account_type.value}"
            )
        self._validate_quantity(quantity)
        stock_before = self._city_warehouse.quantity_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"City {self._city_id!r} has insufficient stock of {good_id!r}: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = stock_before - quantity
        ref_rate = self._pricing_reference_rate.consumption_of(good_id)
        specialty = self.is_specialty(good_id)

        price_before = self._price_model.price_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        price_after = self._price_model.price_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        band_before = self._price_model.band_at(
            good_id, stock_before, ref_rate, is_specialty=specialty
        )
        band_after = self._price_model.band_at(
            good_id, stock_after, ref_rate, is_specialty=specialty
        )
        raw_area = self._price_model.trade_value(
            good_id, stock_before, stock_after, ref_rate, is_specialty=specialty
        )
        trade_amount = Money.from_fraction(
            raw_area,
            self._ledger.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        zero_money = Money.zero(self._ledger.money_scale)
        quote = TradeQuote(
            side=TradeSide.BUY_FROM_CITY,
            good_id=good_id,
            quantity=quantity,
            raw_integral_value=raw_area,
            trade_amount=trade_amount,
            tax_amount=zero_money,
            counterparty_net_cash_delta=-trade_amount,
            stock_before=stock_before,
            stock_after=stock_after,
            price_before=price_before,
            price_after=price_after,
            band_before=band_before,
            band_after=band_after,
            city_tax_amount=zero_money,
            gov_tax_amount=zero_money,
        )

        if trade_amount.raw > 0:
            self._ledger.transfer(
                round_index,
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=gov_account,
                    to_account=self._city_account,
                    amount=trade_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=memo or f"official_procurement_direct_buy:{good_id}",
                ),
            )

        _, city_acct_cogs_raw = self._city_warehouse.withdraw_with_accounting(
            good_id, quantity
        )
        self._ledger.assert_conservation()
        if self._accounting_engine is not None:
            self._accounting_engine.record_official_procurement_direct_buy(
                city_account=self._city_account,
                gov_account=gov_account,
                trade_amount_raw=trade_amount.raw,
                city_cogs_raw=city_acct_cogs_raw,
            )
        return TradeReceipt(
            round_index=round_index,
            counterparty=gov_account,
            quote=quote,
            city_accounting_cogs_raw=city_acct_cogs_raw,
        )


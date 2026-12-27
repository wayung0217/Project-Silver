"""泛用港口臨時收購單（PortBuyOrder）與港口收購簿管理。

規格依據：
- docs/design/economy_v9.md §3.1（靠港船隊向本港有效 PortBuyOrder 交貨與施工消耗歸集）
- docs/design/economy_v9.md §4.2, §4.3（MARKET_TRADE + TRADE_TAX 帳務、城政拆帳與向城市有利捨入）
- docs/design/economy_v9.md §8.1（泛用結構、防同城套利護欄、集中優先填滿、自動撤單）
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from dataclasses import dataclass, replace
from enum import Enum
from fractions import Fraction

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetNotDockedAtPortError,
    FleetNotDockedError,
    FleetStatus,
)
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket, TradeReceipt
from silver_sim.pricing import FiveBandPriceModel
from silver_sim.warehouse import InsufficientStockError, Warehouse, WarehouseId


class BuyOrderPurpose(str, Enum):
    """泛用港口臨時收購單用途分類（economy_v9.md §8.1）。"""

    CONSTRUCTION = "construction"
    SHIPBUILDING = "shipbuilding"
    DEFENSE = "defense"
    RELIEF = "relief"
    PLAYER_ORDER = "player_order"
    OFFICIAL_PROCUREMENT = "official_procurement"


@dataclass(frozen=True)
class PortBuyOrder:
    """單張港口臨時收購單（不改變市場 daily_consumption，收滿即撤單）。"""

    order_id: str
    city_id: str
    owner_account: AccountId
    purpose: BuyOrderPurpose
    target_id: str
    good_id: str
    remaining_qty: Quantity
    max_unit_price: Fraction
    priority_rank: int
    created_day: int
    destination_warehouse_id: WarehouseId | None = None
    market_premium_multiplier: Fraction | None = None
    construction_kind: str | None = None
    procurement_kind: str | None = None
    expires_day: int | None = None
    max_dynamic_unit_price: Fraction | None = None

    def __post_init__(self) -> None:
        if not self.order_id:
            raise ValueError("PortBuyOrder.order_id must be non-empty")
        if not self.city_id:
            raise ValueError("PortBuyOrder.city_id must be non-empty")
        if self.owner_account.account_type not in (
            AccountType.CITY,
            AccountType.CITY_LORD,
            AccountType.CITY_TREASURY,
            AccountType.GOV,
            AccountType.PLAYER,
            AccountType.TRADER,
            AccountType.DOCKYARD,
        ):
            raise ValueError(
                "PortBuyOrder.owner_account must be CITY, CITY_LORD, CITY_TREASURY, GOV, PLAYER, TRADER, or DOCKYARD, "
                f"got {self.owner_account.account_type.value}"
            )
        if self.construction_kind is not None and self.construction_kind not in (
            "housing",
            "workshop",
        ):
            raise ValueError(
                f"PortBuyOrder.construction_kind must be 'housing', 'workshop', or None, "
                f"got {self.construction_kind!r}"
            )
        if not isinstance(self.purpose, BuyOrderPurpose):
            raise TypeError(f"Expected BuyOrderPurpose, got {self.purpose!r}")
        if not self.target_id:
            raise ValueError("PortBuyOrder.target_id must be non-empty")
        if not self.good_id:
            raise ValueError("PortBuyOrder.good_id must be non-empty")
        if self.remaining_qty.raw <= 0:
            raise ValueError(
                f"PortBuyOrder.remaining_qty must be > 0, got raw={self.remaining_qty.raw}"
            )
        if self.max_unit_price <= 0:
            raise ValueError(
                f"PortBuyOrder.max_unit_price must be > 0, got {self.max_unit_price}"
            )
        if (
            self.market_premium_multiplier is not None
            and self.market_premium_multiplier <= 0
        ):
            raise ValueError(
                "PortBuyOrder.market_premium_multiplier must be > 0 when set, "
                f"got {self.market_premium_multiplier}"
            )
        if (
            self.max_dynamic_unit_price is not None
            and self.max_dynamic_unit_price <= 0
        ):
            raise ValueError(
                "PortBuyOrder.max_dynamic_unit_price must be > 0 when set, "
                f"got {self.max_dynamic_unit_price}"
            )
        if isinstance(self.priority_rank, bool) or not isinstance(
            self.priority_rank, int
        ):
            raise TypeError("priority_rank must be int")
        if self.priority_rank < 0:
            raise ValueError(
                f"priority_rank must be >= 0, got {self.priority_rank}"
            )
        if isinstance(self.created_day, bool) or not isinstance(self.created_day, int):
            raise TypeError("created_day must be int")
        if self.created_day < 0:
            raise ValueError(f"created_day must be >= 0, got {self.created_day}")

        if self.purpose in (
            BuyOrderPurpose.CONSTRUCTION,
            BuyOrderPurpose.SHIPBUILDING,
            BuyOrderPurpose.OFFICIAL_PROCUREMENT,
        ):
            if self.destination_warehouse_id is not None:
                raise ValueError(
                    f"{self.purpose.value.upper()} PortBuyOrder must have destination_warehouse_id=None"
                )
        else:
            if self.destination_warehouse_id is None:
                raise ValueError(
                    f"{self.purpose.value} PortBuyOrder requires destination_warehouse_id"
                )
            if self.destination_warehouse_id.city_id != self.city_id:
                raise ValueError(
                    f"destination_warehouse_id city {self.destination_warehouse_id.city_id!r} "
                    f"!= order city {self.city_id!r}"
                )

    def with_remaining_qty(self, new_qty: Quantity) -> PortBuyOrder:
        """回傳更新剩餘收購量之複本（new_qty 須 > 0）。"""
        return replace(self, remaining_qty=new_qty)

    def with_max_unit_price(self, new_max_unit_price: Fraction) -> PortBuyOrder:
        """回傳更新限價之複本（new_max_unit_price 須為正 Fraction）。"""
        if not isinstance(new_max_unit_price, Fraction):
            raise TypeError(
                f"new_max_unit_price must be Fraction, got {type(new_max_unit_price).__name__}"
            )
        return replace(self, max_unit_price=new_max_unit_price)


@dataclass(frozen=True)
class BuyOrderQuote:
    """向港口臨時收購單交貨之試算報價。"""

    order_id: str
    city_id: str
    owner_account: AccountId
    purpose: BuyOrderPurpose
    target_id: str
    good_id: str
    quantity: Quantity
    effective_unit_price: Fraction
    gross_amount: Money
    tax_amount: Money
    city_tax_amount: Money
    gov_tax_amount: Money
    seller_net_cash_delta: Money


@dataclass(frozen=True)
class BuyOrderDeliveryReceipt:
    """已完成並入帳之港口臨時收購單交貨憑證。"""

    round_index: int
    fleet_id: str
    seller_account: AccountId
    quote: BuyOrderQuote
    order_closed: bool


@dataclass(frozen=True)
class MarketSellDisplaySnapshot:
    """港口市場介面單一貨物雙價檢視快照（急單動態價＋剩餘需求量 vs 普通市場價）。"""

    city_id: str
    good_id: str
    normal_market_price: Fraction
    urgent_remaining_qty: Quantity
    urgent_top_unit_price: Fraction | None


@dataclass(frozen=True)
class UnifiedMarketSellReport:
    """統一市場賣貨回執（高價優先自動吃滿急單，剩餘無縫轉賣普通市場）。"""

    city_id: str
    fleet_id: str
    good_id: str
    buy_order_receipts: tuple[BuyOrderDeliveryReceipt, ...]
    market_receipts: tuple[TradeReceipt, ...]
    total_sold_qty: Quantity
    total_net_cash_delta: Money


def effective_buy_order_unit_price(order: PortBuyOrder, market: CityMarket) -> Fraction:
    """計算防同城套利夾制後之當前有效收購單價（economy_v9.md §8.1）。

    - 若單據啟用動態跟市價倍率（market_premium_multiplier，如城市施工急單 1.05）：
      上限先取 max(max_unit_price, 當前市價 × market_premium_multiplier)，並受天花板價封頂；
      固定限價單（market_premium_multiplier is None，如玩家限價單）維持 max_unit_price。
    - 若市場當前仍有現貨（stock > 0）：受當前市價夾制（買進立刻賣回絕不獲利，即使 0% 免稅亦然）；
      同價時統一賣貨介面仍優先填滿急單且急單全程平價不滑點。
    - 若當日交易期已有買單從本城市場買入（min_buy_price_today）：亦受該最低買價夾制，
      杜絕同日掃空市場拉抬市價後再轉交本港收購單的同城套利漏洞。
    - 若市場無現貨且當日無低價買入紀錄：外來商船可領取完整急單掛牌價。
    """
    if order.city_id != market.city_id:
        raise ValueError(
            f"Order city {order.city_id!r} != market city {market.city_id!r}"
        )
    price = order.max_unit_price
    cur_price = market.current_price(order.good_id)
    if order.market_premium_multiplier is not None:
        dynamic_price = cur_price * order.market_premium_multiplier
        if isinstance(market.price_model, FiveBandPriceModel):
            ceil_price = market.price_model.profile_of(order.good_id).price_ceiling
            if dynamic_price > ceil_price:
                dynamic_price = ceil_price
        if (
            order.max_dynamic_unit_price is not None
            and dynamic_price > order.max_dynamic_unit_price
        ):
            dynamic_price = order.max_dynamic_unit_price
        if dynamic_price > price:
            price = dynamic_price

    if market.max_buyable_quantity(order.good_id).raw > 0:
        if cur_price < price:
            price = cur_price
    min_buy_today = market.min_buy_price_today(order.good_id)
    if min_buy_today is not None and min_buy_today < price:
        price = min_buy_today
    return price


class PortBuyOrderBook:
    """單一港口之泛用臨時收購單簿（支援確定性排序、集中優先填滿與守恆交貨）。"""

    def __init__(self, *, city_id: str, qty_scale: int) -> None:
        if not city_id:
            raise ValueError("city_id must be non-empty")
        if isinstance(qty_scale, bool) or not isinstance(qty_scale, int):
            raise TypeError("qty_scale must be int")
        if qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {qty_scale}")
        self._city_id = city_id
        self._qty_scale = qty_scale
        self._orders: dict[str, PortBuyOrder] = {}
        self._next_seq = 1
        self._version = 0
        self._active_good_ids_sorted_cache: tuple[str, ...] | None = None
        self._active_good_ids_set_cache: frozenset[str] | None = None

    @property
    def city_id(self) -> str:
        return self._city_id

    @property
    def qty_scale(self) -> int:
        return self._qty_scale

    @property
    def version(self) -> int:
        """單調遞增版本號：凡增單、減量、撤單或階梯調價皆必遞增，供牙行情報快取精確失效。"""
        return self._version

    def _bump_version(self) -> None:
        self._version += 1
        self._active_good_ids_sorted_cache = None
        self._active_good_ids_set_cache = None

    def create_order(
        self,
        *,
        owner_account: AccountId,
        purpose: BuyOrderPurpose,
        target_id: str,
        good_id: str,
        quantity: Quantity,
        max_unit_price: Fraction,
        priority_rank: int,
        created_day: int,
        destination_warehouse_id: WarehouseId | None = None,
        order_id: str | None = None,
        market_premium_multiplier: Fraction | None = None,
        construction_kind: str | None = None,
        max_dynamic_unit_price: Fraction | None = None,
    ) -> PortBuyOrder:
        """建立並掛入一張新港口臨時收購單。"""
        if order_id is None:
            candidate = f"pbo_{self._city_id}_{self._next_seq:06d}"
            while candidate in self._orders:
                self._next_seq += 1
                candidate = f"pbo_{self._city_id}_{self._next_seq:06d}"
            resolved_id = candidate
        else:
            resolved_id = order_id

        order = PortBuyOrder(
            order_id=resolved_id,
            city_id=self._city_id,
            owner_account=owner_account,
            purpose=purpose,
            target_id=target_id,
            good_id=good_id,
            remaining_qty=quantity,
            max_unit_price=max_unit_price,
            priority_rank=priority_rank,
            created_day=created_day,
            destination_warehouse_id=destination_warehouse_id,
            market_premium_multiplier=market_premium_multiplier,
            construction_kind=construction_kind,
            max_dynamic_unit_price=max_dynamic_unit_price,
        )
        added = self.add_order(order)
        if order_id is None:
            self._next_seq += 1
        return added

    def add_order(self, order: PortBuyOrder) -> PortBuyOrder:
        if order.city_id != self._city_id:
            raise ValueError(
                f"Order city {order.city_id!r} != buy order book city {self._city_id!r}"
            )
        if order.remaining_qty.scale != self._qty_scale:
            raise ValueError(
                f"Order qty scale {order.remaining_qty.scale} != book qty_scale {self._qty_scale}"
            )
        if order.order_id in self._orders:
            raise ValueError(f"Duplicate order_id in {self._city_id!r}: {order.order_id!r}")
        self._orders[order.order_id] = order
        self._bump_version()
        return order

    def has_order(self, order_id: str) -> bool:
        return order_id in self._orders

    def get_order(self, order_id: str) -> PortBuyOrder:
        if order_id not in self._orders:
            raise KeyError(f"PortBuyOrder not found in {self._city_id!r}: {order_id!r}")
        return self._orders[order_id]

    def is_empty(self) -> bool:
        """快速檢查本港目前是否無任何有效收購單（O(1)）。"""
        return not self._orders

    def sorted_active_good_ids(self) -> tuple[str, ...]:
        """回傳已排序並快取的本港有效收購單貨種 tuple。"""
        cached = self._active_good_ids_sorted_cache
        if cached is None:
            if not self._orders:
                cached = ()
            else:
                cached = tuple(sorted({o.good_id for o in self._orders.values()}))
            self._active_good_ids_sorted_cache = cached
        return cached

    def active_good_ids(self) -> frozenset[str]:
        """回傳本港目前有有效 PortBuyOrder 掛單之貨物編號集合（含快取）。"""
        cached = self._active_good_ids_set_cache
        if cached is None:
            cached = frozenset(self.sorted_active_good_ids())
            self._active_good_ids_set_cache = cached
        return cached

    def has_orders_for_good(self, good_id: str) -> bool:
        """O(1) 檢查指定貨物於本港是否有掛單中急單。"""
        if not self._orders:
            return False
        return good_id in self.active_good_ids()

    def list_active_orders(self) -> tuple[PortBuyOrder, ...]:
        """依優先序（priority_rank → created_day → order_id）回傳本港所有有效收購單。"""
        return tuple(
            sorted(
                self._orders.values(),
                key=lambda o: (o.priority_rank, o.created_day, o.order_id),
            )
        )

    def active_orders_for_good(
        self,
        good_id: str,
        market: CityMarket,
        *,
        exclude_owner: AccountId | None = None,
    ) -> tuple[PortBuyOrder, ...]:
        """回傳本港指定貨物之有效收購單，依集中填滿順序（有效單價降冪 → priority_rank → created_day → order_id）排列。"""
        if market.city_id != self._city_id:
            raise ValueError(
                f"Market city {market.city_id!r} != book city {self._city_id!r}"
            )
        matching = [
            o
            for o in self._orders.values()
            if o.good_id == good_id
            and (exclude_owner is None or o.owner_account != exclude_owner)
        ]
        return tuple(
            sorted(
                matching,
                key=lambda o: (
                    -effective_buy_order_unit_price(o, market),
                    o.priority_rank,
                    o.created_day,
                    o.order_id,
                ),
            )
        )

    def reduce_order(self, order_id: str, quantity: Quantity) -> PortBuyOrder | None:
        """扣減收購單剩餘數量；歸零時自動撤單並回傳 None。"""
        order = self.get_order(order_id)
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != book qty_scale {self._qty_scale}"
            )
        if quantity.raw < 0:
            raise ValueError(f"Reduce quantity must be >= 0, got raw={quantity.raw}")
        if quantity.raw == 0:
            return order
        if quantity > order.remaining_qty:
            raise ValueError(
                f"Cannot reduce order {order_id!r} by raw={quantity.raw}: "
                f"remaining_raw={order.remaining_qty.raw}"
            )
        new_rem = order.remaining_qty - quantity
        if new_rem.raw == 0:
            del self._orders[order_id]
            self._bump_version()
            return None
        updated = order.with_remaining_qty(new_rem)
        self._orders[order_id] = updated
        self._bump_version()
        return updated

    def cancel_order(self, order_id: str) -> PortBuyOrder | None:
        """強制撤銷尚未收滿之收購單（供玩家退單撤回造船急單）；不存在時回傳 None。"""
        removed = self._orders.pop(order_id, None)
        if removed is not None:
            self._bump_version()
        return removed

    def expire_orders_if_due(self, day_index: int) -> tuple[PortBuyOrder, ...]:
        """撤銷所有 `expires_day <= day_index` 之過期收購單並回傳清單。"""
        due_ids = [
            oid
            for oid, order in self._orders.items()
            if order.expires_day is not None and day_index >= order.expires_day
        ]
        if not due_ids:
            return ()
        removed: list[PortBuyOrder] = []
        for oid in sorted(due_ids):
            removed.append(self._orders.pop(oid))
        self._bump_version()
        return tuple(removed)

    def update_order_max_unit_price(
        self, order_id: str, new_max_unit_price: Fraction
    ) -> PortBuyOrder:
        """更新指定收購單之最高收購單價，保留原優先序、剩餘量與單號不變。"""
        order = self.get_order(order_id)
        updated = order.with_max_unit_price(new_max_unit_price)
        self._orders[order_id] = updated
        self._bump_version()
        return updated

    def quote_delivery(
        self,
        order_id: str,
        quantity: Quantity,
        market: CityMarket,
        *,
        seller_account: AccountId | None = None,
    ) -> BuyOrderQuote:
        """試算對指定港口臨時收購單交貨之有效單價、總金額、貿易稅拆帳與賣方淨收現。"""
        order = self.get_order(order_id)
        if market.city_id != self._city_id:
            raise ValueError(
                f"Market city {market.city_id!r} != book city {self._city_id!r}"
            )
        if quantity.scale != self._qty_scale:
            raise ValueError(
                f"Quantity scale {quantity.scale} != book qty_scale {self._qty_scale}"
            )
        if quantity.raw <= 0:
            raise ValueError(
                f"Delivery quantity must be > 0, got raw={quantity.raw}"
            )
        if quantity > order.remaining_qty:
            raise ValueError(
                f"Requested delivery raw={quantity.raw} exceeds remaining_qty "
                f"raw={order.remaining_qty.raw} on {order_id!r}"
            )

        eff_price = effective_buy_order_unit_price(order, market)
        # §4.3 / §8.1：買方（城市或買家收購單）付款向下捨入；貿易稅向上捨入
        gross_amount = Money.from_fraction(
            quantity.to_fraction() * eff_price,
            market.ledger.money_scale,
            rounding=MoneyRounding.CITY_PAYS,
        )
        tax_amount, city_tax, gov_tax = market.compute_trade_tax(
            gross_amount, counterparty=seller_account
        )
        seller_net = gross_amount - tax_amount
        return BuyOrderQuote(
            order_id=order.order_id,
            city_id=order.city_id,
            owner_account=order.owner_account,
            purpose=order.purpose,
            target_id=order.target_id,
            good_id=order.good_id,
            quantity=quantity,
            effective_unit_price=eff_price,
            gross_amount=gross_amount,
            tax_amount=tax_amount,
            city_tax_amount=city_tax,
            gov_tax_amount=gov_tax,
            seller_net_cash_delta=seller_net,
        )

    def execute_fleet_delivery_to_order(
        self,
        *,
        order_id: str,
        fleet: Fleet,
        market: CityMarket,
        round_index: int,
        quantity: Quantity,
        warehouses: Mapping[WarehouseId, Warehouse] | None = None,
        on_construction_delivery: Callable[[str, str, Quantity], None] | None = None,
        on_shipbuilding_delivery: Callable[[str, str, Quantity, int], None] | None = None,
        on_official_procurement_delivery: Callable[[str, str, str, Quantity, int, bool], None] | None = None,
    ) -> BuyOrderDeliveryReceipt:
        """停港船隊向單張指定 PortBuyOrder 交貨（嚴格先檢帳與去向再原子入帳與減艙）。"""
        if fleet.status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Fleet {fleet.fleet_id!r} is sailing and cannot deliver to buy order"
            )
        if fleet.current_port_id != self._city_id:
            raise FleetNotDockedAtPortError(
                f"Fleet {fleet.fleet_id!r} is at {fleet.current_port_id!r}, "
                f"not at {self._city_id!r}"
            )
        if market.city_id != self._city_id:
            raise ValueError(
                f"Market city {market.city_id!r} != book city {self._city_id!r}"
            )

        order = self.get_order(order_id)
        if order.owner_account == fleet.owner_account:
            raise ValueError(
                f"Fleet owner {fleet.owner_account} cannot deliver to own buy order {order_id!r}"
            )
        if quantity.scale != self._qty_scale or fleet.cargo_hold.qty_scale != self._qty_scale:
            raise ValueError(
                f"Quantity/fleet scale mismatch with book qty_scale {self._qty_scale}"
            )
        if quantity.raw <= 0:
            raise ValueError(f"Delivery quantity must be > 0, got raw={quantity.raw}")
        if quantity > order.remaining_qty:
            raise ValueError(
                f"Requested delivery raw={quantity.raw} exceeds remaining_qty "
                f"raw={order.remaining_qty.raw} on {order_id!r}"
            )

        held = fleet.cargo_hold.quantity_of(order.good_id)
        if quantity > held:
            raise InsufficientStockError(
                f"Fleet {fleet.fleet_id!r} has insufficient {order.good_id!r}: "
                f"available_raw={held.raw}, requested_raw={quantity.raw}"
            )

        if order.purpose is BuyOrderPurpose.CONSTRUCTION:
            if on_construction_delivery is None:
                raise ValueError(
                    "on_construction_delivery callback is required for CONSTRUCTION buy orders"
                )
        elif order.purpose is BuyOrderPurpose.SHIPBUILDING:
            if on_shipbuilding_delivery is None:
                raise ValueError(
                    "on_shipbuilding_delivery callback is required for SHIPBUILDING buy orders"
                )
        elif order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT:
            if on_official_procurement_delivery is None:
                raise ValueError(
                    "on_official_procurement_delivery callback is required for OFFICIAL_PROCUREMENT buy orders"
                )
        else:
            if (
                warehouses is None
                or order.destination_warehouse_id is None
                or order.destination_warehouse_id not in warehouses
            ):
                raise KeyError(
                    f"Destination warehouse {order.destination_warehouse_id} not available "
                    f"for buy order {order_id!r}"
                )

        quote = self.quote_delivery(
            order_id, quantity, market, seller_account=fleet.owner_account
        )

        buyer_nature = (
            ExpenseNature.ACTIVE
            if order.owner_account.account_type
            in (AccountType.PLAYER, AccountType.TRADER, AccountType.GOV)
            else ExpenseNature.PASSIVE
        )
        specs: list[TransferSpec] = []
        if quote.gross_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.MARKET_TRADE,
                    from_account=order.owner_account,
                    to_account=fleet.owner_account,
                    amount=quote.gross_amount,
                    nature=buyer_nature,
                    memo=f"buy_order:{order.order_id}:{order.good_id}",
                )
            )
        if quote.city_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=fleet.owner_account,
                    to_account=market.city_tax_account,
                    amount=quote.city_tax_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"buy_order_city_tax:{order.order_id}:{order.good_id}",
                )
            )
        if quote.gov_tax_amount.raw > 0:
            specs.append(
                TransferSpec(
                    category=MoneyFlowCategory.TRADE_TAX,
                    from_account=fleet.owner_account,
                    to_account=market.gov_account,
                    amount=quote.gov_tax_amount,
                    nature=ExpenseNature.PASSIVE,
                    memo=f"buy_order_tax:{order.order_id}:{order.good_id}",
                )
            )

        # 先執行分類帳原子轉帳；若買方餘額不足，整筆拒絕不改動船艙與收購單
        market.ledger.transfer_atomic(round_index, tuple(specs))

        # 從船艙扣除交貨貨物（照 §4.4 規則歸零或依比例扣總成本，同步取得不含稅 COGS）
        _, seller_ex_tax_cogs_raw = fleet.cargo_hold.withdraw_with_ex_tax(
            order.good_id, quantity
        )

        # 貨物去向入帳（工地直接籌料 vs 造船廠直接吃料 vs 官府採辦消耗 vs 目標倉庫入庫）
        updated = self.reduce_order(order_id, quantity)
        order_closed = updated is None
        if order.purpose is BuyOrderPurpose.CONSTRUCTION:
            assert on_construction_delivery is not None
            on_construction_delivery(order.target_id, order.good_id, quantity)
        elif order.purpose is BuyOrderPurpose.SHIPBUILDING:
            assert on_shipbuilding_delivery is not None
            on_shipbuilding_delivery(
                order.target_id, order.good_id, quantity, quote.gross_amount.raw
            )
        elif order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT:
            assert on_official_procurement_delivery is not None
            on_official_procurement_delivery(
                order.order_id,
                order.procurement_kind or "routine_tribute",
                order.good_id,
                quantity,
                quote.gross_amount.raw,
                order_closed,
            )
        else:
            assert warehouses is not None and order.destination_warehouse_id is not None
            warehouses[order.destination_warehouse_id].deposit_with_total_cost(
                order.good_id,
                quantity,
                quote.gross_amount,
                accounting_cost_raw=quote.gross_amount.raw,
            )

        market.ledger.assert_conservation()
        gov_sys = getattr(market, "polity_governance", None)
        if gov_sys is not None and gov_sys.enabled and quote.gross_amount.raw > 0:
            base_tax_equiv_raw = Money.from_fraction(
                quote.gross_amount.to_fraction() * market.trade_tax_rate,
                market.ledger.money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw
            if order.purpose in (BuyOrderPurpose.CONSTRUCTION, BuyOrderPurpose.SHIPBUILDING):
                w_key = "buy_order_city_or_ship"
            elif order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT:
                if order.procurement_kind in ("disaster_relief", "defense_mobilization"):
                    w_key = "buy_order_official_emergency"
                else:
                    w_key = "buy_order_official_routine"
            elif order.purpose in (BuyOrderPurpose.DEFENSE, BuyOrderPurpose.RELIEF):
                w_key = "buy_order_official_emergency"
            else:
                w_key = "market_trade"
            gov_sys.record_contribution(
                self._city_id, fleet.owner_account, base_tax_equiv_raw, w_key
            )

        acct_engine = market.accounting_engine
        if acct_engine is not None:
            acct_engine.record_buy_order_delivery(
                order_purpose_is_construction=(
                    order.purpose is BuyOrderPurpose.CONSTRUCTION
                ),
                order_purpose_is_shipbuilding=(
                    order.purpose is BuyOrderPurpose.SHIPBUILDING
                ),
                order_purpose_is_official_procurement=(
                    order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT
                ),
                buyer_account=order.owner_account,
                seller_account=fleet.owner_account,
                fleet_id=fleet.fleet_id,
                city_account=market.city_tax_account,
                gov_account=market.gov_account,
                gross_amount_raw=quote.gross_amount.raw,
                city_tax_raw=quote.city_tax_amount.raw,
                gov_tax_raw=quote.gov_tax_amount.raw,
                seller_cogs_raw=seller_ex_tax_cogs_raw,
                construction_kind=order.construction_kind,
            )
        return BuyOrderDeliveryReceipt(
            round_index=round_index,
            fleet_id=fleet.fleet_id,
            seller_account=fleet.owner_account,
            quote=quote,
            order_closed=order_closed,
        )

    def execute_fleet_delivery(
        self,
        *,
        fleet: Fleet,
        market: CityMarket,
        round_index: int,
        good_id: str,
        max_quantity: Quantity,
        warehouses: Mapping[WarehouseId, Warehouse] | None = None,
        on_construction_delivery: Callable[[str, str, Quantity], None] | None = None,
        on_shipbuilding_delivery: Callable[[str, str, Quantity, int], None] | None = None,
        on_official_procurement_delivery: Callable[[str, str, str, Quantity, int, bool], None] | None = None,
    ) -> tuple[BuyOrderDeliveryReceipt, ...]:
        """依集中優先序依次對本港有效 PortBuyOrder 交貨（自動跳過餘額不足之玩家／GOV 訂單）。"""
        if fleet.status is not FleetStatus.DOCKED:
            raise FleetNotDockedError(
                f"Fleet {fleet.fleet_id!r} is sailing and cannot deliver to buy orders"
            )
        if fleet.current_port_id != self._city_id:
            raise FleetNotDockedAtPortError(
                f"Fleet {fleet.fleet_id!r} is at {fleet.current_port_id!r}, "
                f"not at {self._city_id!r}"
            )
        if max_quantity.scale != self._qty_scale or fleet.cargo_hold.qty_scale != self._qty_scale:
            raise ValueError(
                f"Quantity/fleet scale mismatch with book qty_scale {self._qty_scale}"
            )
        if max_quantity.raw < 0:
            raise ValueError(f"max_quantity must be >= 0, got raw={max_quantity.raw}")

        held = fleet.cargo_hold.quantity_of(good_id)
        if max_quantity > held:
            raise InsufficientStockError(
                f"Fleet {fleet.fleet_id!r} has insufficient {good_id!r}: "
                f"available_raw={held.raw}, requested_raw={max_quantity.raw}"
            )
        if max_quantity.raw == 0:
            return ()

        remaining_to_deliver = max_quantity
        receipts: list[BuyOrderDeliveryReceipt] = []
        ordered = self.active_orders_for_good(
            good_id, market, exclude_owner=fleet.owner_account
        )
        for order in ordered:
            if remaining_to_deliver.raw == 0:
                break
            deliver_qty = (
                remaining_to_deliver
                if remaining_to_deliver <= order.remaining_qty
                else order.remaining_qty
            )
            if order.owner_account.account_type in (
                AccountType.PLAYER,
                AccountType.TRADER,
                AccountType.GOV,
            ):
                avail_money_raw = market.ledger.balance_of(order.owner_account).raw
                if avail_money_raw <= 0:
                    continue
                eff_price = effective_buy_order_unit_price(order, market)
                if eff_price.numerator > 0:
                    r_max = (
                        (avail_money_raw + 1) * self._qty_scale * eff_price.denominator - 1
                    ) // (eff_price.numerator * market.ledger.money_scale)
                    if r_max <= 0:
                        continue
                    max_affordable = Quantity(raw=r_max, scale=self._qty_scale)
                    if max_affordable < deliver_qty:
                        deliver_qty = max_affordable

            if deliver_qty.raw <= 0:
                continue
            if deliver_qty < held and (deliver_qty.raw % self._qty_scale) != 0:
                whole_raw = (deliver_qty.raw // self._qty_scale) * self._qty_scale
                if whole_raw <= 0:
                    continue
                deliver_qty = Quantity(raw=whole_raw, scale=self._qty_scale)

            receipt = self.execute_fleet_delivery_to_order(
                order_id=order.order_id,
                fleet=fleet,
                market=market,
                round_index=round_index,
                quantity=deliver_qty,
                warehouses=warehouses,
                on_construction_delivery=on_construction_delivery,
                on_shipbuilding_delivery=on_shipbuilding_delivery,
                on_official_procurement_delivery=on_official_procurement_delivery,
            )
            receipts.append(receipt)
            remaining_to_deliver = remaining_to_deliver - deliver_qty

        return tuple(receipts)

    def inspect_market_sell_display(
        self,
        good_id: str,
        market: CityMarket,
        *,
        exclude_owner: AccountId | None = None,
    ) -> MarketSellDisplaySnapshot:
        """回傳港口市場介面單一貨物之雙價快照（急單最高有效價＋總剩餘需求量 vs 普通市場價）。"""
        normal_price = market.current_price(good_id)
        orders = self.active_orders_for_good(
            good_id, market, exclude_owner=exclude_owner
        )
        if not orders:
            return MarketSellDisplaySnapshot(
                city_id=self._city_id,
                good_id=good_id,
                normal_market_price=normal_price,
                urgent_remaining_qty=Quantity.zero(self._qty_scale),
                urgent_top_unit_price=None,
            )
        total_raw = sum(o.remaining_qty.raw for o in orders)
        top_price = effective_buy_order_unit_price(orders[0], market)
        return MarketSellDisplaySnapshot(
            city_id=self._city_id,
            good_id=good_id,
            normal_market_price=normal_price,
            urgent_remaining_qty=Quantity(raw=total_raw, scale=self._qty_scale),
            urgent_top_unit_price=top_price,
        )

extends RefCounted
## M4A 黃金測試彙總入口（buy_orders／auto_route／construction／shipbuilding）。

const BuyOrdersSuite = preload("res://tests/m4a_buy_orders_suite.gd")
const AutoRouteSuite = preload("res://tests/m4a_auto_route_suite.gd")
const ConstructionSuite = preload("res://tests/m4a_construction_suite.gd")
const ShipbuildingSuite = preload("res://tests/m4a_shipbuilding_suite.gd")


static func run_buy_orders(g: Dictionary, fails: Array) -> Dictionary:
	return BuyOrdersSuite.run(g, fails)


static func run_auto_route(g: Dictionary, fails: Array) -> Dictionary:
	return AutoRouteSuite.run(g, fails)


static func run_construction(g: Dictionary, fails: Array) -> Dictionary:
	return ConstructionSuite.run(g, fails)


static func run_shipbuilding(g: Dictionary, fails: Array) -> Dictionary:
	return ShipbuildingSuite.run(g, fails)

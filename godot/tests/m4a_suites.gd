extends RefCounted
## M4A 黃金測試彙總入口（批次一：buy_orders／auto_route；批次二再補齊 construction／shipbuilding）。

const BuyOrdersSuite = preload("res://tests/m4a_buy_orders_suite.gd")
const AutoRouteSuite = preload("res://tests/m4a_auto_route_suite.gd")


static func run_buy_orders(g: Dictionary, fails: Array) -> Dictionary:
	return BuyOrdersSuite.run(g, fails)


static func run_auto_route(g: Dictionary, fails: Array) -> Dictionary:
	return AutoRouteSuite.run(g, fails)

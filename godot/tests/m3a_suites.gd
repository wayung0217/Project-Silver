extends RefCounted
## M3A 套件統一匯總入口（market／settlement／lighterage／hull_repair）。

const MarketSuite = preload("res://tests/m3a_market_suite.gd")
const SettlementSuite = preload("res://tests/m3a_settlement_suite.gd")
const LighterageSuite = preload("res://tests/m3a_lighterage_suite.gd")
const HullRepairSuite = preload("res://tests/m3a_hull_repair_suite.gd")


static func run_market(g: Dictionary, fails: Array) -> Dictionary:
	return MarketSuite.run(g, fails)


static func run_settlement(g: Dictionary, fails: Array) -> Dictionary:
	return SettlementSuite.run(g, fails)


static func run_lighterage(g: Dictionary, fails: Array) -> Dictionary:
	return LighterageSuite.run(g, fails)


static func run_hull_repair(g: Dictionary, fails: Array) -> Dictionary:
	return HullRepairSuite.run(g, fails)

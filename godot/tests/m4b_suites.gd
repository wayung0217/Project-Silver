extends RefCounted
## M4B 測試套件彙總（Batch 1：trader_planner；Batch 2：trader_liner_expansion）。

const M4BTraderPlannerSuite = preload("res://tests/m4b_trader_planner_suite.gd")
const M4BTraderLinerExpansionSuite = preload("res://tests/m4b_trader_liner_expansion_suite.gd")


static func run_trader_planner(g: Dictionary, fails: Array) -> Dictionary:
	return M4BTraderPlannerSuite.run(g, fails)


static func run_trader_liner_expansion(g: Dictionary, fails: Array) -> Dictionary:
	return M4BTraderLinerExpansionSuite.run(g, fails)

extends RefCounted
## M4B 測試套件彙總（Batch 1：trader_planner）。

const M4BTraderPlannerSuite = preload("res://tests/m4b_trader_planner_suite.gd")


static func run_trader_planner(g: Dictionary, fails: Array) -> Dictionary:
	return M4BTraderPlannerSuite.run(g, fails)

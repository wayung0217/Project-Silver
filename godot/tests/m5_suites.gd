extends RefCounted
## M5 批次一測試套件彙總（city_expansion ＋ world_data）。

const M5CityExpansionSuite = preload("res://tests/m5_city_expansion_suite.gd")
const M5WorldDataSuite = preload("res://tests/m5_world_data_suite.gd")


static func run_city_expansion(g: Dictionary, fails: Array) -> Dictionary:
	return M5CityExpansionSuite.run(g, fails)


static func run_world_data(g: Dictionary, fails: Array) -> Dictionary:
	return M5WorldDataSuite.run(g, fails)

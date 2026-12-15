extends RefCounted
## M4C 測試套件彙總（accounting ＋ broker_intel ＋ merchant_advisor ＋ simulation）。

const M4CAccountingSuite = preload("res://tests/m4c_accounting_suite.gd")
const M4CBrokerIntelSuite = preload("res://tests/m4c_broker_intel_suite.gd")
const M4CMerchantAdvisorSuite = preload("res://tests/m4c_merchant_advisor_suite.gd")
const M4CSimulationSuite = preload("res://tests/m4c_simulation_suite.gd")


static func run_accounting(g: Dictionary, fails: Array) -> Dictionary:
	return M4CAccountingSuite.run(g, fails)


static func run_broker_intel(g: Dictionary, fails: Array) -> Dictionary:
	return M4CBrokerIntelSuite.run(g, fails)


static func run_merchant_advisor(g: Dictionary, fails: Array) -> Dictionary:
	return M4CMerchantAdvisorSuite.run(g, fails)


static func run_simulation(g: Dictionary, fails: Array) -> Dictionary:
	return M4CSimulationSuite.run(g, fails)

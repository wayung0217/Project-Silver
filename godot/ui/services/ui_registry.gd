extends RefCounted
## UI 全域共享服務快取（避免主選單與大海圖重複建構 44 項貼圖與字體主題），
## 並提供 clear() 讓無頭整合測試離場前完整釋放引用、維持零 ObjectDB 洩漏。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")

static var _assets: AssetProvider = null
static var _theme_builder: ThemeBuilder = null
static var _session: RefCounted = null


static func get_assets() -> AssetProvider:
	if _assets == null:
		_assets = AssetProvider.new()
	return _assets


static func get_theme_builder() -> ThemeBuilder:
	if _theme_builder == null:
		_theme_builder = ThemeBuilder.new(get_assets())
	return _theme_builder


static func set_session(session: RefCounted) -> void:
	_session = session


static func get_session() -> RefCounted:
	return _session


static func clear() -> void:
	_session = null
	_theme_builder = null
	_assets = null

extends RefCounted
## UI 全域共享服務快取（避免主選單與大海圖重複建構 44 項貼圖與字體主題），
## 並提供 clear() 讓無頭整合測試離場前完整釋放引用、維持零 ObjectDB 洩漏。

const AssetProvider = preload("res://ui/services/asset_provider.gd")
const ThemeBuilder = preload("res://ui/services/theme_builder.gd")
const SaveSlotManager = preload("res://ui/services/save_slot_manager.gd")

static var _assets: AssetProvider = null
static var _theme_builder: ThemeBuilder = null
static var _session: RefCounted = null
static var _save_manager: SaveSlotManager = null
static var _save_dir_override: String = ""


static func get_assets() -> AssetProvider:
	if _assets == null:
		_assets = AssetProvider.new()
	return _assets


static func get_theme_builder() -> ThemeBuilder:
	if _theme_builder == null:
		_theme_builder = ThemeBuilder.new(get_assets())
	return _theme_builder


static func get_save_manager() -> SaveSlotManager:
	if _save_manager == null:
		_save_manager = SaveSlotManager.new(_save_dir_override)
	return _save_manager


static func set_save_dir_override(dir_path: String) -> void:
	_save_dir_override = dir_path.strip_edges()
	if _save_manager != null:
		_save_manager.set_save_dir(_save_dir_override)


static func set_session(session: RefCounted) -> void:
	_session = session


static func get_session() -> RefCounted:
	return _session


static func clear() -> void:
	_session = null
	_save_manager = null
	_save_dir_override = ""
	_theme_builder = null
	_assets = null

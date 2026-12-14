extends RefCounted
## 跨平台倉庫路徑解析器（免 Git Symlink）。
##
## 優先讀取 res://（日後匯出打包時由腳本暫時複製進去）；
## 否則由 res:// 往上定位至倉庫根目錄，讀取唯一一份根目錄 data/ 與 tests/golden/。

const DATA_DIR_NAME: String = "data"
const GOLDEN_DIR_NAME: String = "tests/golden"
## godot/ 專案資料夾相對倉庫根目錄的上溯路徑。
const PROJECT_TO_REPO_ROOT: String = ".."


## 倉庫根目錄的絕對路徑（結尾無斜線）。
static func repo_root() -> String:
	var project_dir: String = ProjectSettings.globalize_path("res://")
	return project_dir.path_join(PROJECT_TO_REPO_ROOT).simplify_path()


## 依相對路徑（如 "data/goods.json"）解析實際檔案路徑；找不到回傳空字串。
static func resolve(rel_path: String) -> String:
	var res_path: String = "res://".path_join(rel_path)
	if FileAccess.file_exists(res_path):
		return res_path
	var root_path: String = repo_root().path_join(rel_path)
	if FileAccess.file_exists(root_path):
		return root_path
	return ""


static func data_path(file_name: String) -> String:
	return resolve(DATA_DIR_NAME.path_join(file_name))


## 先找 godot/tests/golden（res://），再找倉庫根目錄 tests/golden。
static func golden_path(file_name: String) -> String:
	return resolve(GOLDEN_DIR_NAME.path_join(file_name))


## 列出資料目錄內全部 *.json 檔名（已排序）。
static func list_data_json() -> PackedStringArray:
	var dir_path: String = ""
	if DirAccess.dir_exists_absolute("res://".path_join(DATA_DIR_NAME)):
		dir_path = "res://".path_join(DATA_DIR_NAME)
	else:
		dir_path = repo_root().path_join(DATA_DIR_NAME)
	var names: PackedStringArray = PackedStringArray()
	for f in DirAccess.get_files_at(dir_path):
		if f.ends_with(".json"):
			names.append(f)
	names.sort()
	return names


static func data_dir_actual() -> String:
	if DirAccess.dir_exists_absolute("res://".path_join(DATA_DIR_NAME)):
		return "res://".path_join(DATA_DIR_NAME)
	return repo_root().path_join(DATA_DIR_NAME)

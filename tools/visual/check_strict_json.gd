extends SceneTree
## 《白銀世紀》Godot StrictJson 零浮點驗證腳本（供本地與雲端 CI 重複呼叫）。
## 掃描 res://config/ 與 res://ui/config/ 下全部 .json 檔案，
## 以核心 StrictJson.parse(txt, false) 驗證無語法錯誤且零浮點數。

const StrictJson = preload("res://core/io/strict_json.gd")

const SCAN_DIRS: PackedStringArray = [
	"res://config",
	"res://ui/config",
	"res://ui/config/ships",
	"res://ui/config/city_v2_meta",
	"res://ui/config/city_v3_meta",
]
const MIN_EXPECTED_JSON_COUNT: int = 9


func _initialize() -> void:
	var targets: Array[String] = []
	for dir_path in SCAN_DIRS:
		var da: DirAccess = DirAccess.open(dir_path)
		if da == null:
			push_error("FAIL StrictJson: cannot open directory %s" % dir_path)
			quit(1)
			return
		var files: PackedStringArray = da.get_files()
		files.sort()
		for fname in files:
			if fname.to_lower().ends_with(".json"):
				targets.append("%s/%s" % [dir_path, fname])

	if targets.size() < MIN_EXPECTED_JSON_COUNT:
		push_error("FAIL StrictJson: expected at least %d JSON files, found %d" % [
			MIN_EXPECTED_JSON_COUNT, targets.size()
		])
		quit(1)
		return

	var failures: int = 0
	for res_path in targets:
		var txt: String = FileAccess.get_file_as_string(res_path)
		if txt.is_empty():
			push_error("FAIL StrictJson: empty or unreadable %s" % res_path)
			failures += 1
			continue
		var res: Dictionary = StrictJson.parse(txt, false)
		if not bool(res.get("ok", false)):
			push_error("FAIL StrictJson: %s (%s)" % [res_path, String(res.get("error", ""))])
			failures += 1
			continue
		print("OK StrictJson: %s type=%d" % [res_path, typeof(res.get("value", null))])

	if failures > 0:
		push_error("Godot StrictJson.parse(txt, false): FAIL (%d/%d failed)" % [failures, targets.size()])
		quit(1)
		return

	print("Godot StrictJson.parse(txt, false): PASS (%d/%d files)" % [targets.size(), targets.size()])
	quit(0)

extends RefCounted
## 嚴格 JSON 解析器：整數直接解析為 64-bit int（不經 float）。
##
## 預設禁止裸小數／科學記號（allow_json_float = false），對齊 Python world_data.py 禁浮點紅線。
## 十進位字串（如 "0.25"）維持 String，留給定點數模組解析。
## 回傳 Dictionary：{ "ok": bool, "value": Variant, "error": String }。

const INT64_MAX_DIGITS: String = "9223372036854775807"
const INT64_MIN_DIGITS: String = "9223372036854775808"
const DECIMAL_BASE: int = 10
const HEX_BASE: int = 16
const UNICODE_ESCAPE_LEN: int = 4
const ASCII_CTRL_LIMIT: int = 32
const ASCII_BS: int = 8
const ASCII_TAB: int = 9
const ASCII_LF: int = 10
const ASCII_FF: int = 12
const ASCII_CR: int = 13
const ASCII_SPACE: int = 32
const ASCII_QUOTE: int = 34
const ASCII_PLUS: int = 43
const ASCII_COMMA: int = 44
const ASCII_MINUS: int = 45
const ASCII_DOT: int = 46
const ASCII_ZERO: int = 48
const ASCII_NINE: int = 57
const ASCII_COLON: int = 58
const ASCII_UPPER_E: int = 69
const ASCII_LBRACKET: int = 91
const ASCII_BSLASH: int = 92
const ASCII_RBRACKET: int = 93
const ASCII_LOWER_E: int = 101
const ASCII_LOWER_F: int = 102
const ASCII_LOWER_N: int = 110
const ASCII_LOWER_T: int = 116
const ASCII_LBRACE: int = 123
const ASCII_RBRACE: int = 125
const SURROGATE_HI_MIN: int = 0xD800
const SURROGATE_HI_MAX: int = 0xDBFF
const SURROGATE_LO_BASE: int = 0xDC00
const UNICODE_SUPPLEMENT_BASE: int = 0x10000
const SURROGATE_BIT_SHIFT: int = 10

var allow_json_float: bool = false

var _text: String = ""
var _pos: int = 0
var _error: String = ""


static func parse(text: String, allow_float: bool = false) -> Dictionary:
	var p = load("res://core/io/strict_json.gd").new()
	p.allow_json_float = allow_float
	return p._run(text)


static var _ctrl_regex: RegEx = null


static func stringify(value: Variant) -> Dictionary:
	var err_box := PackedStringArray([""])
	_validate_strict_types(value, err_box)
	if err_box[0] != "":
		return {"ok": false, "text": "", "error": err_box[0]}
	return stringify_prevalidated(value)


## 供已完成全樹嚴格型別驗證之呼叫端（如 WorldSave.export_world_save）使用，跳過重複型別走訪。
static func stringify_prevalidated(value: Variant) -> Dictionary:
	var text: String = JSON.stringify(value, "", true)
	if _ctrl_regex == null:
		_ctrl_regex = RegEx.new()
		_ctrl_regex.compile("[\\x00-\\x1f]")
	var first_match: RegExMatch = _ctrl_regex.search(text)
	if first_match == null:
		return {"ok": true, "text": text, "error": ""}
	# Godot C++ JSON.stringify 不會跳脫少數控制字元（例如 \u001f 鍵分隔符）；僅就地修補命中處以免退回慢速全量重寫。
	var parts := PackedStringArray()
	var pos: int = 0
	var m: RegExMatch = first_match
	while m != null:
		var ms: int = m.get_start()
		if ms > pos:
			parts.append(text.substr(pos, ms - pos))
		var code: int = text.unicode_at(ms)
		parts.append("\\u00%02x" % code)
		pos = m.get_end()
		m = _ctrl_regex.search(text, pos)
	if pos < text.length():
		parts.append(text.substr(pos))
	return {"ok": true, "text": "".join(parts), "error": ""}


## 單趟零配置型別檢查：拒絕浮點數、非字串鍵與不支援型別（不掃描字串字元）。
static func _validate_strict_types(val: Variant, err_box: PackedStringArray) -> void:
	var t: int = typeof(val)
	if t == TYPE_INT or t == TYPE_STRING or t == TYPE_BOOL or t == TYPE_NIL:
		return
	if t == TYPE_FLOAT:
		err_box[0] = "StrictJson.stringify 禁止浮點數"
		return
	if t == TYPE_ARRAY:
		var arr: Array = val
		for elem in arr:
			_validate_strict_types(elem, err_box)
			if err_box[0] != "":
				return
		return
	if t == TYPE_DICTIONARY:
		var d: Dictionary = val
		for k in d:
			if typeof(k) != TYPE_STRING:
				err_box[0] = "StrictJson.stringify 物件鍵必須為字串（收到型別 %d）" % typeof(k)
				return
			_validate_strict_types(d[k], err_box)
			if err_box[0] != "":
				return
		return
	err_box[0] = "StrictJson.stringify 不支援之型別 %d（請先轉為整數或字串結構）" % t


static func _append_escaped_string(s: String, buf: PackedStringArray) -> void:
	buf.append("\"")
	var start: int = 0
	var n: int = s.length()
	for i in range(n):
		var c: int = s.unicode_at(i)
		var esc: String = ""
		if c == ASCII_QUOTE:
			esc = "\\\""
		elif c == ASCII_BSLASH:
			esc = "\\\\"
		elif c == ASCII_BS:
			esc = "\\b"
		elif c == ASCII_FF:
			esc = "\\f"
		elif c == ASCII_LF:
			esc = "\\n"
		elif c == ASCII_CR:
			esc = "\\r"
		elif c == ASCII_TAB:
			esc = "\\t"
		elif c < ASCII_CTRL_LIMIT:
			esc = "\\u00%02x" % c
		if esc != "":
			if i > start:
				buf.append(s.substr(start, i - start))
			buf.append(esc)
			start = i + 1
	if start < n:
		buf.append(s.substr(start, n - start))
	buf.append("\"")


static func _write_value(val: Variant, buf: PackedStringArray) -> String:
	var t: int = typeof(val)
	if t == TYPE_NIL:
		buf.append("null")
		return ""
	if t == TYPE_BOOL:
		buf.append("true" if bool(val) else "false")
		return ""
	if t == TYPE_INT:
		buf.append(String.num_int64(int(val)))
		return ""
	if t == TYPE_FLOAT:
		return "StrictJson.stringify 禁止浮點數"
	if t == TYPE_STRING:
		_append_escaped_string(String(val), buf)
		return ""
	if t == TYPE_ARRAY:
		var arr: Array = val
		buf.append("[")
		for i in range(arr.size()):
			if i > 0:
				buf.append(",")
			var err: String = _write_value(arr[i], buf)
			if err != "":
				return err
		buf.append("]")
		return ""
	if t == TYPE_DICTIONARY:
		var d: Dictionary = val
		var keys: Array = []
		for k in d.keys():
			if typeof(k) != TYPE_STRING:
				return "StrictJson.stringify 物件鍵必須為字串（收到型別 %d）" % typeof(k)
			keys.append(String(k))
		keys.sort()
		buf.append("{")
		for i in range(keys.size()):
			if i > 0:
				buf.append(",")
			var ks: String = keys[i]
			_append_escaped_string(ks, buf)
			buf.append(":")
			var err: String = _write_value(d[ks], buf)
			if err != "":
				return err
		buf.append("}")
		return ""
	return "StrictJson.stringify 不支援之型別 %d（請先轉為整數或字串結構）" % t


func _run(text: String) -> Dictionary:
	_text = text
	_pos = 0
	_error = ""
	# 略過 UTF-8 BOM。
	if _text.length() > 0 and _text.unicode_at(0) == 0xFEFF:
		_pos = 1
	var value: Variant = _parse_value()
	if _error == "":
		_skip_ws()
		if _pos < _text.length():
			_fail("多餘內容")
	if _error != "":
		return {"ok": false, "value": null, "error": _error}
	return {"ok": true, "value": value, "error": ""}


func _fail(msg: String) -> void:
	if _error != "":
		return
	var line: int = 1
	var col: int = 1
	var limit: int = mini(_pos, _text.length())
	for i in range(limit):
		if _text.unicode_at(i) == 10:
			line += 1
			col = 1
		else:
			col += 1
	_error = "%s（第 %d 行第 %d 欄）" % [msg, line, col]


func _skip_ws() -> void:
	var n: int = _text.length()
	while _pos < n:
		var c: int = _text.unicode_at(_pos)
		if c == ASCII_SPACE or c == ASCII_TAB or c == ASCII_LF or c == ASCII_CR:
			_pos += 1
		else:
			break


func _parse_value() -> Variant:
	_skip_ws()
	var n: int = _text.length()
	if _pos >= n:
		_fail("非預期的結尾")
		return null
	var cu: int = _text.unicode_at(_pos)
	if cu == ASCII_LBRACE:
		return _parse_object()
	if cu == ASCII_LBRACKET:
		return _parse_array()
	if cu == ASCII_QUOTE:
		return _parse_string()
	if cu == ASCII_MINUS or (cu >= ASCII_ZERO and cu <= ASCII_NINE):
		return _parse_number()
	if cu == ASCII_LOWER_T and _text.substr(_pos, 4) == "true":
		_pos += 4
		return true
	if cu == ASCII_LOWER_F and _text.substr(_pos, 5) == "false":
		_pos += 5
		return false
	if cu == ASCII_LOWER_N and _text.substr(_pos, 4) == "null":
		_pos += 4
		return null
	_fail("無法辨識的字元 '%s'" % _text[_pos])
	return null


func _parse_object() -> Variant:
	var result: Dictionary = {}
	var n: int = _text.length()
	_pos += 1
	_skip_ws()
	if _pos < n and _text.unicode_at(_pos) == ASCII_RBRACE:
		_pos += 1
		return result
	while _error == "":
		_skip_ws()
		if _pos >= n or _text.unicode_at(_pos) != ASCII_QUOTE:
			_fail("物件鍵必須是字串")
			return null
		var key: Variant = _parse_string()
		if _error != "":
			return null
		_skip_ws()
		if _pos >= n or _text.unicode_at(_pos) != ASCII_COLON:
			_fail("缺少 ':'")
			return null
		_pos += 1
		var val: Variant = _parse_value()
		if _error != "":
			return null
		if result.has(key):
			_fail("重複的鍵 '%s'" % key)
			return null
		result[key] = val
		_skip_ws()
		if _pos >= n:
			_fail("物件未結束")
			return null
		var sep: int = _text.unicode_at(_pos)
		if sep == ASCII_COMMA:
			_pos += 1
			continue
		if sep == ASCII_RBRACE:
			_pos += 1
			return result
		_fail("物件內預期 ',' 或 '}'")
	return null


func _parse_array() -> Variant:
	var result: Array = []
	var n: int = _text.length()
	_pos += 1
	_skip_ws()
	if _pos < n and _text.unicode_at(_pos) == ASCII_RBRACKET:
		_pos += 1
		return result
	while _error == "":
		var val: Variant = _parse_value()
		if _error != "":
			return null
		result.append(val)
		_skip_ws()
		if _pos >= n:
			_fail("陣列未結束")
			return null
		var sep: int = _text.unicode_at(_pos)
		if sep == ASCII_COMMA:
			_pos += 1
			continue
		if sep == ASCII_RBRACKET:
			_pos += 1
			return result
		_fail("陣列內預期 ',' 或 ']'")
	return null


func _read_hex4() -> int:
	if _pos + UNICODE_ESCAPE_LEN > _text.length():
		_fail("\\u 跳脫不完整")
		return -1
	var h: String = _text.substr(_pos, UNICODE_ESCAPE_LEN)
	if not h.is_valid_hex_number(false):
		_fail("\\u 跳脫非十六進位")
		return -1
	_pos += UNICODE_ESCAPE_LEN
	return h.hex_to_int()


func _parse_string() -> Variant:
	_pos += 1
	var n: int = _text.length()
	var chunk_start: int = _pos
	var parts := PackedStringArray()
	while _pos < n:
		var cu: int = _text.unicode_at(_pos)
		if cu == ASCII_QUOTE:
			if parts.is_empty():
				var fast: String = _text.substr(chunk_start, _pos - chunk_start)
				_pos += 1
				return fast
			if _pos > chunk_start:
				parts.append(_text.substr(chunk_start, _pos - chunk_start))
			_pos += 1
			return "".join(parts)
		if cu == ASCII_BSLASH:
			if _pos > chunk_start:
				parts.append(_text.substr(chunk_start, _pos - chunk_start))
			_pos += 1
			if _pos >= n:
				break
			var e: String = _text[_pos]
			_pos += 1
			match e:
				"\"": parts.append("\"")
				"\\": parts.append("\\")
				"/": parts.append("/")
				"b": parts.append(char(ASCII_BS))
				"f": parts.append(char(ASCII_FF))
				"n": parts.append("\n")
				"r": parts.append("\r")
				"t": parts.append("\t")
				"u":
					var cp: int = _read_hex4()
					if cp < 0:
						return null
					if cp >= SURROGATE_HI_MIN and cp <= SURROGATE_HI_MAX:
						if _text.substr(_pos, 2) == "\\u":
							_pos += 2
							var lo: int = _read_hex4()
							if lo < 0:
								return null
							cp = UNICODE_SUPPLEMENT_BASE + ((cp - SURROGATE_HI_MIN) << SURROGATE_BIT_SHIFT) + (lo - SURROGATE_LO_BASE)
						else:
							_fail("孤立的高位代理")
							return null
					parts.append(char(cp))
				_:
					_fail("未知跳脫 '\\%s'" % e)
					return null
			chunk_start = _pos
			continue
		if cu < ASCII_CTRL_LIMIT:
			_fail("字串內不可有未跳脫控制字元")
			return null
		_pos += 1
	_fail("字串未結束")
	return null


func _parse_number() -> Variant:
	var n: int = _text.length()
	var start: int = _pos
	var negative: bool = false
	if _pos < n and _text.unicode_at(_pos) == ASCII_MINUS:
		negative = true
		_pos += 1
	var digit_start: int = _pos
	while _pos < n:
		var dc: int = _text.unicode_at(_pos)
		if dc < ASCII_ZERO or dc > ASCII_NINE:
			break
		_pos += 1
	var digit_len: int = _pos - digit_start
	if digit_len == 0:
		_fail("數字缺少整數位")
		return null
	var digits: String = _text.substr(digit_start, digit_len)
	if digit_len > 1 and digits.unicode_at(0) == ASCII_ZERO:
		_fail("數字不可有前導 0")
		return null
	var is_float: bool = false
	if _pos < n:
		var nc: int = _text.unicode_at(_pos)
		if nc == ASCII_DOT or nc == ASCII_LOWER_E or nc == ASCII_UPPER_E:
			is_float = true
			while _pos < n:
				var fc: int = _text.unicode_at(_pos)
				var is_fchar: bool = (fc >= ASCII_ZERO and fc <= ASCII_NINE) or fc == ASCII_PLUS or fc == ASCII_MINUS or fc == ASCII_DOT or fc == ASCII_LOWER_E or fc == ASCII_UPPER_E
				if not is_fchar:
					break
				_pos += 1
	if is_float:
		var lit: String = _text.substr(start, _pos - start)
		if not allow_json_float:
			_pos = start
			_fail("禁止裸浮點數 %s（小數請用十進位字串）" % lit)
			return null
		return lit.to_float()
	# 64-bit 範圍檢查（以位數字串比較，不經 float）。
	var limit: String = INT64_MIN_DIGITS if negative else INT64_MAX_DIGITS
	var too_big: bool = digit_len > limit.length()
	if digit_len == limit.length() and digits > limit:
		too_big = true
	if too_big:
		_pos = start
		_fail("整數超出 64-bit 範圍 %s" % digits)
		return null
	# 以負向累加避免 int64 最小值溢位。
	var acc: int = 0
	for i in range(digit_len):
		acc = acc * DECIMAL_BASE - (digits.unicode_at(i) - ASCII_ZERO)
	if not negative:
		acc = -acc
	return acc

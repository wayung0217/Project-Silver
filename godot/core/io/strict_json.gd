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

var allow_json_float: bool = false

var _text: String = ""
var _pos: int = 0
var _error: String = ""


static func parse(text: String, allow_float: bool = false) -> Dictionary:
	var p = load("res://core/io/strict_json.gd").new()
	p.allow_json_float = allow_float
	return p._run(text)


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
	while _pos < _text.length():
		var c: int = _text.unicode_at(_pos)
		if c == 32 or c == 9 or c == 10 or c == 13:
			_pos += 1
		else:
			break


func _parse_value() -> Variant:
	_skip_ws()
	if _pos >= _text.length():
		_fail("非預期的結尾")
		return null
	var c: String = _text[_pos]
	if c == "{":
		return _parse_object()
	if c == "[":
		return _parse_array()
	if c == "\"":
		return _parse_string()
	if c == "-" or (c >= "0" and c <= "9"):
		return _parse_number()
	if _text.substr(_pos, 4) == "true":
		_pos += 4
		return true
	if _text.substr(_pos, 5) == "false":
		_pos += 5
		return false
	if _text.substr(_pos, 4) == "null":
		_pos += 4
		return null
	_fail("無法辨識的字元 '%s'" % c)
	return null


func _parse_object() -> Variant:
	var result: Dictionary = {}
	_pos += 1
	_skip_ws()
	if _pos < _text.length() and _text[_pos] == "}":
		_pos += 1
		return result
	while _error == "":
		_skip_ws()
		if _pos >= _text.length() or _text[_pos] != "\"":
			_fail("物件鍵必須是字串")
			return null
		var key: Variant = _parse_string()
		if _error != "":
			return null
		_skip_ws()
		if _pos >= _text.length() or _text[_pos] != ":":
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
		if _pos >= _text.length():
			_fail("物件未結束")
			return null
		if _text[_pos] == ",":
			_pos += 1
			continue
		if _text[_pos] == "}":
			_pos += 1
			return result
		_fail("物件內預期 ',' 或 '}'")
	return null


func _parse_array() -> Variant:
	var result: Array = []
	_pos += 1
	_skip_ws()
	if _pos < _text.length() and _text[_pos] == "]":
		_pos += 1
		return result
	while _error == "":
		var val: Variant = _parse_value()
		if _error != "":
			return null
		result.append(val)
		_skip_ws()
		if _pos >= _text.length():
			_fail("陣列未結束")
			return null
		if _text[_pos] == ",":
			_pos += 1
			continue
		if _text[_pos] == "]":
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
	var out: String = ""
	while _pos < _text.length():
		var c: String = _text[_pos]
		if c == "\"":
			_pos += 1
			return out
		if c == "\\":
			_pos += 1
			if _pos >= _text.length():
				break
			var e: String = _text[_pos]
			_pos += 1
			match e:
				"\"": out += "\""
				"\\": out += "\\"
				"/": out += "/"
				"b": out += char(8)
				"f": out += char(12)
				"n": out += "\n"
				"r": out += "\r"
				"t": out += "\t"
				"u":
					var cp: int = _read_hex4()
					if cp < 0:
						return null
					if cp >= 0xD800 and cp <= 0xDBFF:
						if _text.substr(_pos, 2) == "\\u":
							_pos += 2
							var lo: int = _read_hex4()
							if lo < 0:
								return null
							cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
						else:
							_fail("孤立的高位代理")
							return null
					out += char(cp)
				_:
					_fail("未知跳脫 '\\%s'" % e)
					return null
			continue
		if c.unicode_at(0) < 32:
			_fail("字串內不可有未跳脫控制字元")
			return null
		out += c
		_pos += 1
	_fail("字串未結束")
	return null


func _parse_number() -> Variant:
	var start: int = _pos
	var negative: bool = false
	if _text[_pos] == "-":
		negative = true
		_pos += 1
	var digit_start: int = _pos
	while _pos < _text.length() and _text[_pos] >= "0" and _text[_pos] <= "9":
		_pos += 1
	var digits: String = _text.substr(digit_start, _pos - digit_start)
	if digits.is_empty():
		_fail("數字缺少整數位")
		return null
	if digits.length() > 1 and digits[0] == "0":
		_fail("數字不可有前導 0")
		return null
	var is_float: bool = false
	if _pos < _text.length() and (_text[_pos] == "." or _text[_pos] == "e" or _text[_pos] == "E"):
		is_float = true
		while _pos < _text.length() and "0123456789+-.eE".contains(_text[_pos]):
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
	var too_big: bool = digits.length() > limit.length()
	if digits.length() == limit.length() and digits > limit:
		too_big = true
	if too_big:
		_pos = start
		_fail("整數超出 64-bit 範圍 %s" % digits)
		return null
	# 以負向累加避免 int64 最小值溢位。
	var acc: int = 0
	for i in range(digits.length()):
		acc = acc * DECIMAL_BASE - (digits.unicode_at(i) - 48)
	if not negative:
		acc = -acc
	return acc

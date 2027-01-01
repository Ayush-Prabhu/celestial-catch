extends Node

## Fetches updated static JSON catalogs (stars.json, planets.json) into user://data_cache/
## using a 3-tier fallback chain:
##   1. Cloudflare Pages (cdn_primary)
##   2. GitHub Pages (cdn_fallback)
##   3. Existing user://data_cache/ copy or bundled res://data/ copy inside the APK

signal asset_updated(filename: String, source: String)
signal all_assets_checked(updated_count: int)

const CONFIG_PATH: String = "res://config.cfg"
const CACHE_DIR: String = "user://data_cache/"
const BUNDLED_DIR: String = "res://data/"

## Relative paths on the CDN repo -> local filename inside CACHE_DIR / BUNDLED_DIR.
const TRACKED_ASSETS: Array[Dictionary] = [
	{"remote": "data/stars.json", "local": "stars.json", "expect": "array"},
	{"remote": "data/planets.json", "local": "planets.json", "expect": "dict"},
]

@export var auto_check_on_ready: bool = true
@export var request_timeout_sec: float = 12.0

var _cdn_primary: String = ""
var _cdn_fallback: String = ""
var _http: HTTPRequest

var _pending: Array[Dictionary] = []
var _active_asset: Dictionary = {}
var _attempt_tier: int = 0 # 0 = primary, 1 = fallback
var _updated_count: int = 0
var _checking: bool = false


func _ready() -> void:
	_ensure_cache_dir()
	_load_config()

	_http = HTTPRequest.new()
	_http.timeout = request_timeout_sec
	add_child(_http)
	_http.request_completed.connect(_on_request_completed)

	if auto_check_on_ready:
		check_for_updates()


## Returns the best available path for a data file (cached remote copy if present,
## otherwise the bundled res://data/ copy shipped inside the APK).
func get_data_path(filename: String) -> String:
	var cached_path: String = CACHE_DIR + filename
	if FileAccess.file_exists(cached_path):
		return cached_path
	return BUNDLED_DIR + filename


## Loads and parses a JSON data file using the best available path.
func load_json_data(filename: String) -> Variant:
	var path: String = get_data_path(filename)
	if not FileAccess.file_exists(path):
		push_warning("[AssetUpdater] Missing data file: %s" % path)
		return null
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_warning("[AssetUpdater] Failed to open: %s" % path)
		return null
	var text: String = file.get_as_text()
	file.close()
	return JSON.parse_string(text)


## Starts checking all tracked assets sequentially.
func check_for_updates() -> void:
	if _checking:
		return
	if _cdn_primary.is_empty() and _cdn_fallback.is_empty():
		print("[AssetUpdater] No CDN URLs configured; using local/bundled data.")
		all_assets_checked.emit(0)
		return

	_checking = true
	_updated_count = 0
	_pending = TRACKED_ASSETS.duplicate(true)
	_start_next_asset()


func _start_next_asset() -> void:
	if _pending.is_empty():
		_checking = false
		_active_asset = {}
		all_assets_checked.emit(_updated_count)
		return

	_active_asset = _pending.pop_front()
	_attempt_tier = 0 if not _cdn_primary.is_empty() else 1
	_request_current_tier()


func _request_current_tier() -> void:
	var base_url: String = _cdn_primary if _attempt_tier == 0 else _cdn_fallback
	if base_url.is_empty():
		_advance_or_fallback()
		return

	var remote_rel: String = str(_active_asset.get("remote", ""))
	var url: String = base_url.trim_suffix("/") + "/" + remote_rel.trim_prefix("/")
	var err: Error = _http.request(url)
	if err != OK:
		push_warning("[AssetUpdater] Request start failed (%d) for %s" % [err, url])
		_advance_or_fallback()


func _on_request_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	var local_name: String = str(_active_asset.get("local", ""))
	var expected_type: String = str(_active_asset.get("expect", ""))
	var source_label: String = "cloudflare_pages" if _attempt_tier == 0 else "github_pages"

	if result == HTTPRequest.RESULT_SUCCESS and response_code >= 200 and response_code < 300:
		var text: String = body.get_string_from_utf8()
		var parsed: Variant = JSON.parse_string(text)
		if _is_valid_payload(parsed, expected_type) and _write_cache_atomic(local_name, text):
			_updated_count += 1
			print("[AssetUpdater] Updated %s via %s." % [local_name, source_label])
			asset_updated.emit(local_name, source_label)
			_start_next_asset()
			return
		push_warning("[AssetUpdater] Invalid JSON from %s for %s; trying fallback." % [source_label, local_name])
	else:
		push_warning("[AssetUpdater] Fetch failed (%s, result=%d, HTTP=%d) for %s." % [source_label, result, response_code, local_name])

	_advance_or_fallback()


func _advance_or_fallback() -> void:
	if _attempt_tier == 0 and not _cdn_fallback.is_empty():
		_attempt_tier = 1
		_request_current_tier()
		return

	var local_name: String = str(_active_asset.get("local", ""))
	var fallback_path: String = get_data_path(local_name)
	print("[AssetUpdater] Using local fallback for %s: %s" % [local_name, fallback_path])
	asset_updated.emit(local_name, "local_fallback")
	_start_next_asset()


func _is_valid_payload(parsed: Variant, expected_type: String) -> bool:
	if parsed == null:
		return false
	if expected_type == "array":
		return typeof(parsed) == TYPE_ARRAY and not (parsed as Array).is_empty()
	if expected_type == "dict":
		return typeof(parsed) == TYPE_DICTIONARY and not (parsed as Dictionary).is_empty()
	return true


func _write_cache_atomic(filename: String, content: String) -> bool:
	_ensure_cache_dir()
	var tmp_path: String = CACHE_DIR + filename + ".tmp"
	var final_path: String = CACHE_DIR + filename

	var file: FileAccess = FileAccess.open(tmp_path, FileAccess.WRITE)
	if file == null:
		push_warning("[AssetUpdater] Could not write temp file: %s" % tmp_path)
		return false
	file.store_string(content)
	file.close()

	var dir: DirAccess = DirAccess.open(CACHE_DIR)
	if dir == null:
		return false
	if FileAccess.file_exists(final_path):
		dir.remove(filename)
	var err: Error = dir.rename(filename + ".tmp", filename)
	if err != OK:
		push_warning("[AssetUpdater] Atomic rename failed (%d) for %s" % [err, filename])
		return false
	return true


func _ensure_cache_dir() -> void:
	if not DirAccess.dir_exists_absolute(CACHE_DIR):
		DirAccess.make_dir_recursive_absolute(CACHE_DIR)


func _load_config() -> void:
	if not FileAccess.file_exists(CONFIG_PATH):
		return
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return

	_cdn_primary = str(cfg.get_value("assets", "cdn_primary", cfg.get_value("assets", "cdn_base", ""))).strip_edges()
	_cdn_fallback = str(cfg.get_value("assets", "cdn_fallback", "")).strip_edges()

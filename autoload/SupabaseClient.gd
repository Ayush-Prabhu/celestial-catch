extends Node

signal save_synced(success: bool)
signal capture_verified(body_id: String, approved: bool)

const CONFIG_PATH: String = "res://config.cfg"
const QUEUE_PATH: String = "user://save_queue.json"
const PERMANENT_REJECT_CODES: Array[int] = [400, 403, 404, 409, 422]

@export var players_table: String = "players"
@export var request_timeout_sec: float = 15.0

var _supabase_url: String = ""
var _functions_base_url: String = ""
var _auth_base_url: String = ""
var _anon_key: String = ""
var _access_token: String = ""
var _refresh_token: String = ""
var _user_id: String = ""
var _offline_only: bool = true

var _http: HTTPRequest
var _request_in_flight: bool = false
var _active_op: String = ""
var _active_payload: Dictionary = {}
var _refresh_attempted_for_retry: bool = false
var _pending_retry_op: String = ""
var _pending_retry_payload: Dictionary = {}
var _queue: Array[Dictionary] = []


func _ready() -> void:
	_load_config()
	_load_queue()

	_http = HTTPRequest.new()
	_http.name = "SupabaseHTTPRequest"
	_http.timeout = request_timeout_sec
	_http.request_completed.connect(_on_request_completed)
	add_child(_http)

	if not _offline_only and not _access_token.is_empty() and not _queue.is_empty():
		flush_offline_queue()


func is_online_configured() -> bool:
	return not _offline_only


func set_session(access_token: String, refresh_token: String = "", user_id: String = "") -> void:
	_access_token = access_token.strip_edges()
	_refresh_token = refresh_token.strip_edges()
	_user_id = user_id.strip_edges()
	if _user_id.is_empty() and not _access_token.is_empty():
		_user_id = _extract_jwt_sub(_access_token)
	_refresh_attempted_for_retry = false
	if not _offline_only and not _access_token.is_empty() and not _queue.is_empty():
		flush_offline_queue()


func login_with_password(email: String, password: String) -> void:
	if _offline_only or _request_in_flight:
		return
	var endpoint: String = _auth_base_url + "/token?grant_type=password"
	var body: String = JSON.stringify({"email": email, "password": password})
	var headers: PackedStringArray = PackedStringArray([
		"Content-Type: application/json",
		"apikey: " + _anon_key,
		"Authorization: Bearer " + _anon_key,
	])
	_start_request(endpoint, headers, body, "login", {}, HTTPClient.METHOD_POST)


func submit_capture(body_id: String, lat: float, lon: float, unix_utc: float) -> void:
	var clean_id: String = body_id.strip_edges().to_lower()

	# alpha_centauri is outside the Solar System and handled locally until server support is added.
	if clean_id == "alpha_centauri":
		capture_verified.emit(clean_id, true)
		return

	var payload: Dictionary = {
		"body_id": clean_id,
		"lat": float(lat),
		"lon": float(lon),
		"unix_utc": float(unix_utc),
	}

	if _offline_only or _access_token.is_empty() or _request_in_flight:
		_enqueue_capture(payload)
		capture_verified.emit(clean_id, false)
		return

	_send_verify_capture(payload, "submit_capture")


func flush_offline_queue() -> void:
	if _offline_only or _access_token.is_empty() or _request_in_flight or _queue.is_empty():
		return
	var next_item: Dictionary = _queue[0]
	_send_verify_capture(next_item, "flush_queue")


func sync_player_save() -> void:
	if _offline_only or _access_token.is_empty() or _user_id.is_empty() or _request_in_flight:
		save_synced.emit(false)
		return

	var payload: Dictionary = {
		"current_world_id": GameState.current_world_id,
		"energy": maxi(GameState.energy, 0),
	}
	var endpoint: String = "%s/%s?id=eq.%s" % [_supabase_url, players_table, _user_id.uri_encode()]
	var headers: PackedStringArray = _build_auth_headers()
	_start_request(endpoint, headers, JSON.stringify(payload), "sync_save", payload, HTTPClient.METHOD_PATCH)



func _send_verify_capture(payload: Dictionary, op_name: String) -> void:
	var endpoint: String = _functions_base_url + "/verify-capture"
	var headers: PackedStringArray = _build_auth_headers()
	_start_request(endpoint, headers, JSON.stringify(payload), op_name, payload, HTTPClient.METHOD_POST)


func _refresh_access_token() -> bool:
	if _offline_only or _refresh_token.is_empty() or _request_in_flight:
		return false
	var endpoint: String = _auth_base_url + "/token?grant_type=refresh_token"
	var body: String = JSON.stringify({"refresh_token": _refresh_token})
	var headers: PackedStringArray = PackedStringArray([
		"Content-Type: application/json",
		"apikey: " + _anon_key,
	])
	_start_request(endpoint, headers, body, "refresh_token", {}, HTTPClient.METHOD_POST)
	return true


func _build_auth_headers() -> PackedStringArray:
	return PackedStringArray([
		"Content-Type: application/json",
		"apikey: " + _anon_key,
		"Authorization: Bearer " + _access_token,
	])


func _start_request(
	endpoint: String,
	headers: PackedStringArray,
	body: String,
	op_name: String,
	payload: Dictionary,
	method: HTTPClient.Method = HTTPClient.METHOD_POST
) -> void:
	_request_in_flight = true
	_active_op = op_name
	_active_payload = payload

	var err: Error = _http.request(endpoint, headers, method, body)
	if err != OK:
		_request_in_flight = false
		_active_op = ""
		if op_name == "submit_capture":
			_enqueue_capture(payload)
			capture_verified.emit(str(payload.get("body_id", "")), false)
		elif op_name == "sync_save":
			save_synced.emit(false)


func _on_request_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	var op: String = _active_op
	var payload: Dictionary = _active_payload
	_request_in_flight = false
	_active_op = ""
	_active_payload = {}

	var parsed_var: Variant = JSON.parse_string(body.get_string_from_utf8())
	var parsed: Dictionary = parsed_var if typeof(parsed_var) == TYPE_DICTIONARY else {}
	var transport_ok: bool = (result == HTTPRequest.RESULT_SUCCESS)

	if op == "login" or op == "refresh_token":
		if transport_ok and response_code >= 200 and response_code < 300 and not parsed.is_empty():
			_access_token = str(parsed.get("access_token", ""))
			if parsed.has("refresh_token"):
				_refresh_token = str(parsed.get("refresh_token", ""))
			var user_var: Variant = parsed.get("user", null)
			if typeof(user_var) == TYPE_DICTIONARY:
				_user_id = str((user_var as Dictionary).get("id", _user_id))
			if _user_id.is_empty() and not _access_token.is_empty():
				_user_id = _extract_jwt_sub(_access_token)
			_refresh_attempted_for_retry = false
			if op == "refresh_token" and not _pending_retry_op.is_empty():
				var retry_op: String = _pending_retry_op
				var retry_payload: Dictionary = _pending_retry_payload
				_pending_retry_op = ""
				_pending_retry_payload = {}
				if retry_op == "submit_capture" or retry_op == "flush_queue":
					_send_verify_capture(retry_payload, retry_op)
				elif retry_op == "sync_save":
					sync_player_save()
			elif not _queue.is_empty():
				flush_offline_queue()
		else:
			push_warning("[SupabaseClient] Auth %s failed (HTTP %d)." % [op, response_code])
			_pending_retry_op = ""
			_pending_retry_payload = {}
		return

	if op == "submit_capture" or op == "flush_queue":
		var body_id: String = str(payload.get("body_id", ""))
		if transport_ok and response_code >= 200 and response_code < 300 and not parsed.is_empty():
			var approved: bool = bool(parsed.get("approved", false))
			if op == "flush_queue" and not _queue.is_empty():
				_queue.pop_front()
				_save_queue()
			if approved:
				_refresh_attempted_for_retry = false
				capture_verified.emit(body_id, true)
			else:
				push_warning("[SupabaseClient] Capture rejected for %s: %s" % [body_id, str(parsed.get("reason", "unknown"))])
				capture_verified.emit(body_id, false)
			if not _queue.is_empty():
				flush_offline_queue()
			return

		if transport_ok and response_code == 401 and not _refresh_attempted_for_retry and not _refresh_token.is_empty():
			_refresh_attempted_for_retry = true
			_pending_retry_op = op
			_pending_retry_payload = payload
			if not _refresh_access_token() and op == "submit_capture":
				_enqueue_capture(payload)
				capture_verified.emit(body_id, false)
			return

		if transport_ok and PERMANENT_REJECT_CODES.has(response_code):
			var reason: String = str(parsed.get("reason", "HTTP %d" % response_code))
			push_warning("[SupabaseClient] Permanently rejected capture %s (%d): %s" % [body_id, response_code, reason])
			if op == "flush_queue" and not _queue.is_empty():
				_queue.pop_front()
				_save_queue()
			capture_verified.emit(body_id, false)
			if not _queue.is_empty():
				flush_offline_queue()
			return

		# Transient failure (network/timeout/429/5xx): keep in queue preserving original unix_utc.
		if op == "submit_capture":
			_enqueue_capture(payload)
		capture_verified.emit(body_id, false)
		return

	if op == "sync_save":
		if transport_ok and response_code == 401 and not _refresh_attempted_for_retry and not _refresh_token.is_empty():
			_refresh_attempted_for_retry = true
			_pending_retry_op = op
			_pending_retry_payload = payload
			if not _refresh_access_token():
				save_synced.emit(false)
			return
		var ok: bool = transport_ok and response_code >= 200 and response_code < 300
		if ok:
			_refresh_attempted_for_retry = false
		save_synced.emit(ok)


func _extract_jwt_sub(jwt: String) -> String:
	var parts: PackedStringArray = jwt.split(".")
	if parts.size() < 2:
		return ""
	var b64: String = parts[1].replace("-", "+").replace("_", "/")
	var pad: int = (4 - (b64.length() % 4)) % 4
	b64 += "=".repeat(pad)
	var decoded: String = Marshalls.base64_to_raw(b64).get_string_from_utf8()
	var claims: Variant = JSON.parse_string(decoded)
	if typeof(claims) == TYPE_DICTIONARY:
		return str((claims as Dictionary).get("sub", ""))
	return ""


func _load_config() -> void:
	if not FileAccess.file_exists(CONFIG_PATH):
		_offline_only = true
		return

	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		_offline_only = true
		return

	var raw_url: String = str(cfg.get_value("supabase", "url", "")).strip_edges().trim_suffix("/")
	var custom_functions_url: String = str(cfg.get_value("supabase", "functions_url", "")).strip_edges().trim_suffix("/")
	_anon_key = str(cfg.get_value("supabase", "anon_key", "")).strip_edges()

	var project_root: String = raw_url
	if project_root.ends_with("/rest/v1"):
		project_root = project_root.trim_suffix("/rest/v1")

	_supabase_url = raw_url if raw_url.ends_with("/rest/v1") else (project_root + "/rest/v1")
	_auth_base_url = project_root + "/auth/v1"
	_functions_base_url = custom_functions_url if not custom_functions_url.is_empty() else (project_root + "/functions/v1")
	_offline_only = project_root.is_empty() or _anon_key.is_empty()


func _enqueue_capture(payload: Dictionary) -> void:
	_queue.append(payload)
	_save_queue()


func _load_queue() -> void:
	_queue.clear()
	if not FileAccess.file_exists(QUEUE_PATH):
		return
	var file: FileAccess = FileAccess.open(QUEUE_PATH, FileAccess.READ)
	if file == null:
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) == TYPE_ARRAY:
		for item: Variant in parsed:
			if typeof(item) == TYPE_DICTIONARY:
				_queue.append(item)


func _save_queue() -> void:
	var file: FileAccess = FileAccess.open(QUEUE_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(_queue))
	file.close()

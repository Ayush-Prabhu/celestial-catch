extends Control

@export var debug_gps_lat: float = 13.3409
@export var debug_gps_lon: float = 74.7421
@export var debug_step_deg: float = 0.0005
@export var debug_gyro_speed: float = 1.5

@onready var _sensor_label: Label = $SensorLabel

var _debug_gyro: Vector3 = Vector3.ZERO


func _process(delta: float) -> void:
	var gyro: Vector3 = Input.get_gyroscope()
	var mag: Vector3 = Input.get_magnetometer()
	var accel: Vector3 = Input.get_accelerometer()
	var gps_lat: float = debug_gps_lat
	var gps_lon: float = debug_gps_lon
	var mode_text: String = "LIVE SENSORS"

	if GameState.DEBUG_MODE:
		mode_text = "DEBUG_MODE (WASD: GPS, Arrows: Gyro, Space: Reset)"
		if Input.is_key_pressed(KEY_W):
			debug_gps_lat += debug_step_deg * delta * 10.0
		if Input.is_key_pressed(KEY_S):
			debug_gps_lat -= debug_step_deg * delta * 10.0
		if Input.is_key_pressed(KEY_D):
			debug_gps_lon += debug_step_deg * delta * 10.0
		if Input.is_key_pressed(KEY_A):
			debug_gps_lon -= debug_step_deg * delta * 10.0

		var pitch_input: float = Input.get_axis("ui_down", "ui_up")
		var yaw_input: float = Input.get_axis("ui_left", "ui_right")
		_debug_gyro = Vector3(pitch_input * debug_gyro_speed, yaw_input * debug_gyro_speed, 0.0)
		if Input.is_key_pressed(KEY_SPACE):
			_debug_gyro = Vector3.ZERO

		gps_lat = debug_gps_lat
		gps_lon = debug_gps_lon
		gyro = _debug_gyro
		accel = Vector3(0.0, -9.81, 0.0)

	_sensor_label.text = (
		"Mode: %s\n"
		+ "GPS: %.5f, %.5f\n"
		+ "Gyro: (%.2f, %.2f, %.2f)\n"
		+ "Mag: (%.2f, %.2f, %.2f)\n"
		+ "Accel: (%.2f, %.2f, %.2f)"
	) % [
		mode_text,
		gps_lat, gps_lon,
		gyro.x, gyro.y, gyro.z,
		mag.x, mag.y, mag.z,
		accel.x, accel.y, accel.z,
	]

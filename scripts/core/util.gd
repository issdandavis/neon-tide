class_name Util
## Small math helpers shared across the game.

## Frame-rate independent exponential approach.
static func damp(a: float, b: float, lambda: float, dt: float) -> float:
	return lerpf(a, b, 1.0 - exp(-lambda * dt))


static func damp_v3(a: Vector3, b: Vector3, lambda: float, dt: float) -> Vector3:
	return a.lerp(b, 1.0 - exp(-lambda * dt))


static func damp_angle(a: float, b: float, lambda: float, dt: float) -> float:
	return lerp_angle(a, b, 1.0 - exp(-lambda * dt))


static func damp_basis(a: Basis, b: Basis, lambda: float, dt: float) -> Basis:
	return a.slerp(b, 1.0 - exp(-lambda * dt)).orthonormalized()


## Smoothstep that also accepts reversed edges (from > to).
static func sstep(from: float, to: float, x: float) -> float:
	var t := clampf((x - from) / (to - from), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


static func remap01(x: float, a: float, b: float) -> float:
	return clampf((x - a) / (b - a), 0.0, 1.0)


## Deterministic hash -> [0, 1).
static func hash01(a: int, b: int = 0, c: int = 0) -> float:
	var h: int = (a * 73856093) ^ (b * 19349663) ^ (c * 83492791)
	h = (h ^ (h >> 13)) * 1274126177
	h = h ^ (h >> 16)
	return float(h & 0xFFFFFF) / float(0x1000000)


static func make_rng(seed_value: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = seed_value
	return r


## Yaw (radians, 0 = facing -Z, positive = turning left) to a basis.
static func yaw_basis(yaw: float) -> Basis:
	return Basis(Vector3.UP, yaw)


static func forward_from_yaw(yaw: float) -> Vector3:
	return Vector3(-sin(yaw), 0.0, -cos(yaw))


static func yaw_from_dir(d: Vector3) -> float:
	return atan2(-d.x, -d.z)


## Polynomial smooth maximum (k = blend distance).
static func smax(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (a - b) / k, 0.0, 1.0)
	return lerpf(b, a, h) + k * h * (1.0 - h)


## Pick a random element of an array.
static func pick(arr: Array, rng: RandomNumberGenerator) -> Variant:
	return arr[rng.randi() % arr.size()]

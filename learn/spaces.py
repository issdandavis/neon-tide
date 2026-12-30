"""Observation and action spaces of the Neon Tide tasks, as plain JSON any client can read."""

# Discrete: stay, then the eight compass points. North is -z, east is +x, matching the city.
DISCRETE = (
    ("stay", (0.0, 0.0)),
    ("north", (0.0, -1.0)),
    ("north-east", (0.7071, -0.7071)),
    ("east", (1.0, 0.0)),
    ("south-east", (0.7071, 0.7071)),
    ("south", (0.0, 1.0)),
    ("south-west", (-0.7071, 0.7071)),
    ("west", (-1.0, 0.0)),
    ("north-west", (-0.7071, -0.7071)),
)

VECTOR_NAMES = (
    "x", "z", "yaw", "goal_dx", "goal_dz", "goal_dist",
    "sin_yaw", "cos_yaw", "stick_x", "stick_z", "arrived", "steps_left",
)


def spaces(task="walk_dest"):
    return {
        "task": task,
        "observation": {
            "kind": "dict",
            "vector": {"shape": [len(VECTOR_NAMES)], "dtype": "float32", "names": list(VECTOR_NAMES), "low": -1.0, "high": 1.0},
            "text": "a short English line an LLM can read",
            "fields": ["x", "z", "y", "yaw", "goal", "goal_dx", "goal_dz", "goal_dist", "health", "wanted", "in_vehicle", "speed", "text", "vector", "nearby"],
        },
        "action": {
            "discrete": {"n": len(DISCRETE), "names": [n for n, _ in DISCRETE]},
            "continuous": {"shape": [2], "low": -1.0, "high": 1.0, "meaning": "stick [x, z] in world metres: +x east, +z south"},
            "json": "an int 0..8, or {\"stick\": [x, z]}, or {\"discrete\": n}",
        },
    }


def stick_of(action):
    """Turn a JSON action into a stick [x, z] in -1..1."""
    if action is None:
        return (0.0, 0.0)
    if isinstance(action, (int, float)) and not isinstance(action, bool):
        i = int(action)
        if i < 0 or i >= len(DISCRETE):
            raise ValueError("discrete action must be 0..%d" % (len(DISCRETE) - 1))
        return DISCRETE[i][1]
    if isinstance(action, (list, tuple)) and len(action) == 2:
        return _clip_stick(action[0], action[1])
    if isinstance(action, dict):
        if "discrete" in action:
            return stick_of(action["discrete"])
        if "stick" in action:
            v = action["stick"]
            if not isinstance(v, (list, tuple)) or len(v) != 2:
                raise ValueError("stick must be [x, z]")
            return _clip_stick(v[0], v[1])
        if "move" in action:
            return stick_of(action["move"])
    raise ValueError("action must be an int, [x, z], {stick:[x,z]} or {discrete:n}")


def _clip_stick(x, z):
    x, z = float(x), float(z)
    n = (x * x + z * z) ** 0.5
    if n > 1.0:
        x, z = x / n, z / n
    return (x, z)

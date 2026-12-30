"""Unit checks that do not need Godot: NumPy actions must survive JSON encoding.

    python tools/test_learn_unit.py
"""
import json
import os
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from learn.client import _jsonable  # noqa: E402
from learn.env import HarborLearnEnv, _native_action  # noqa: E402
from learn.protocol import encode  # noqa: E402

good, bad = 0, []


def ok(what, yes, more=""):
    global good
    good += bool(yes)
    if not yes:
        bad.append(what)
        print("FAIL ", what, more)
    else:
        print("PASS ", what)


def main():
    sampled = np.int64(5)
    try:
        json.dumps(sampled)
        raw_ok = True
    except TypeError:
        raw_ok = False
    ok("raw numpy int is not JSON serializable", not raw_ok)

    native = _native_action(sampled)
    ok("env converts numpy scalar to int", native == 5 and type(native) is int, repr(native))
    encode({"cmd": "step", "action": _jsonable(sampled)})
    ok("client jsonable numpy scalar encodes", True)

    encode({"cmd": "step", "action": _jsonable(np.array([1.0, 0.0]))})
    ok("client jsonable numpy array encodes", True)

    env = HarborLearnEnv(task="drive_waypoint")
    ok("drive env defaults to drive_waypoint reward", env.reward_name == "drive_waypoint", env.reward_name)
    walk = HarborLearnEnv(task="walk_dest")
    ok("walk env defaults to walk_dest reward", walk.reward_name == "walk_dest", walk.reward_name)

    print("%d ok, %d failed" % (good, len(bad)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

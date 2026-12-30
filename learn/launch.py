"""Start Neon Tide headless with the learn bridge."""
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def godot_bin():
    return os.environ.get("GODOT_BIN") or os.environ.get("GODOT") or "godot"


def launch_godot(port=8870, speed=8.0, task="walk_dest", stdout_path=None, godot=None):
    exe = godot or godot_bin()
    args = [exe, "--headless", "--fixed-fps", "60", "--path", ROOT, "--",
            "--learn-bridge", "--learn-port", str(port), "--learn-speed", str(speed), "--learn-task", task]
    out = open(stdout_path or os.devnull, "w")
    return subprocess.Popen(args, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)


def wait_ready(port, seconds=180.0):
    from learn.client import LearnClient, LearnError
    t = time.time()
    last = None
    while time.time() - t < seconds:
        try:
            c = LearnClient(port=port, connect_timeout=1.0)
            h = c.hello()
            c.close()
            return h
        except (LearnError, OSError) as e:
            last = e
            time.sleep(0.3)
    raise RuntimeError("learn bridge on port %d did not answer (%s)" % (port, last))

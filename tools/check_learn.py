"""Launch Neon Tide headless with the learn bridge and run the example loop.

    python tools/check_learn.py
"""
import os
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from learn.client import LearnClient  # noqa: E402
from learn.launch import launch_godot  # noqa: E402
from learn.spaces import DISCRETE  # noqa: E402


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def greedy(obs):
    dx, dz = obs["goal_dx"], obs["goal_dz"]
    best, sbest = 0, -1e9
    for i, (_, (sx, sz)) in enumerate(DISCRETE):
        s = sx * dx + sz * dz
        if s > sbest:
            best, sbest = i, s
    return best


def wait_client(port, seconds=180.0):
    t0 = time.time()
    last = None
    while time.time() - t0 < seconds:
        try:
            c = LearnClient(port=port, connect_timeout=1.0)
            return c
        except Exception as e:
            last = e
            time.sleep(0.3)
    raise RuntimeError("bridge did not answer: %s" % last)


def run_task(client, task, limit):
    r = client.reset(seed=1, task=task)
    if not r.get("ok"):
        raise RuntimeError(r)
    start = r["obs"]["goal_dist"]
    n, arrived = 0, False
    out = r
    while n < limit:
        out = client.step(greedy(out["obs"]))
        n += 1
        if not out.get("ok"):
            raise RuntimeError(out)
        if out.get("done") or out.get("truncated"):
            arrived = bool(out["info"].get("arrived"))
            break
    return n, arrived, start, out["obs"]["goal_dist"], out


def main():
    port = free_port()
    log = os.path.join(ROOT, ".vibe", "learn_godot.log")
    os.makedirs(os.path.dirname(log), exist_ok=True)
    proc = launch_godot(port=port, speed=8.0, task="walk_dest", stdout_path=log)
    good, bad = 0, []

    def ok(what, yes, more=""):
        nonlocal good
        good += bool(yes)
        if not yes:
            bad.append(what)
            print("FAIL ", what, str(more)[:400])
        else:
            print("PASS ", what)

    try:
        c = wait_client(port)
        h = c.hello()
        ok("hello names the protocol", h.get("protocol") == "whbt-learn/1" and h.get("backend") == "godot", h)
        sp = c.spaces()["spaces"]
        ok("spaces describe a discrete and a continuous action", sp["action"]["discrete"]["n"] == 9 and sp["action"]["continuous"]["shape"] == [2], sp)
        n, arrived, start, dist, out = run_task(c, "walk_dest", 80)
        ok("walk starts away from the goal", start > 5, start)
        ok("a greedy walker reaches the destination", arrived, (n, dist, out.get("info")))
        n2, arrived2, start2, dist2, out2 = run_task(c, "drive_waypoint", 120)
        ok("drive starts away from the waypoint", start2 > 10, start2)
        ok("a greedy driver reaches the waypoint or makes progress", arrived2 or dist2 < start2 * 0.5, (n2, arrived2, start2, dist2, out2.get("info")))
        c.close()
    finally:
        try:
            os.killpg(proc.pid, 15)
        except OSError:
            proc.kill()
        try:
            proc.wait(timeout=8)
        except Exception:
            proc.kill()
    print("%d ok, %d failed" % (good, len(bad)))
    if bad:
        print("log", log)
        sys.exit(1)


if __name__ == "__main__":
    main()

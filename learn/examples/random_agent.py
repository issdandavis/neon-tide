"""Random or greedy agent on Neon Tide: proves reset/step/reward/done run end to end.

    python learn/examples/random_agent.py --port 8870
    python learn/examples/random_agent.py --port 8870 --task drive_waypoint --greedy
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(os.path.dirname(HERE)))

from learn.env import HarborLearnEnv  # noqa: E402
from learn.spaces import DISCRETE  # noqa: E402


def greedy_action(obs_json):
    dx, dz = obs_json["goal_dx"], obs_json["goal_dz"]
    best, score = 0, -1e9
    for i, (_, (sx, sz)) in enumerate(DISCRETE):
        s = sx * dx + sz * dz
        if s > score:
            best, score = i, s
    return best


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--episodes", type=int, default=1)
    p.add_argument("--task", default="walk_dest")
    p.add_argument("--greedy", action="store_true")
    a = p.parse_args()
    env = HarborLearnEnv(port=a.port, task=a.task, discrete=True)
    rng = __import__("random").Random(a.seed)
    last_arrived = False
    for ep in range(a.episodes):
        obs, info = env.reset(seed=a.seed + ep, options={"task": a.task})
        total, n = 0.0, 0
        done = False
        while not done:
            if a.greedy:
                act = greedy_action(info["obs_json"])
            else:
                act = rng.randrange(9)
            obs, r, term, trunc, info = env.step(act)
            total += r
            n += 1
            done = term or trunc
        last_arrived = bool(info.get("arrived"))
        print("episode %d task=%s steps=%d return=%.3f arrived=%s dist=%.2f" % (
            ep, a.task, n, total, last_arrived, info["obs_json"]["goal_dist"]))
    env.close()
    print("RANDOM_AGENT_OK arrived=%s" % last_arrived)


if __name__ == "__main__":
    main()

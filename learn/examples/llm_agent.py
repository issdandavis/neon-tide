"""An LLM-style agent that only speaks JSON: reads obs.text, answers with a discrete action.

    python learn/examples/llm_agent.py --port 8870 --task walk_dest

No model is called. The stand-in reads goal_dx/goal_dz from the observation, which is what a real
LLM would have to infer from obs.text or the JSON fields. Swap choose() for your own model.
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(os.path.dirname(HERE)))

from learn.client import LearnClient  # noqa: E402
from learn.spaces import DISCRETE  # noqa: E402


def choose(obs):
    """Replace this with a call to your model. Must return an action the spaces describe."""
    dx, dz = float(obs["goal_dx"]), float(obs["goal_dz"])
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
    p.add_argument("--task", default="walk_dest")
    a = p.parse_args()
    c = LearnClient(port=a.port)
    print(c.hello())
    print("spaces", c.spaces()["spaces"]["action"]["json"])
    out = c.reset(seed=a.seed, task=a.task)
    n, total = 0, 0.0
    while not (out.get("done") or out.get("truncated")):
        action = choose(out["obs"])
        out = c.step(action)
        n += 1
        total += float(out.get("reward") or 0)
        print("step", n, "action", action, "reward", round(out["reward"], 3), "dist", out["obs"]["goal_dist"], "|", out["obs"]["text"])
        if n > 200:
            break
    print("LLM_AGENT_OK steps=%d return=%.3f arrived=%s" % (n, total, out.get("info", {}).get("arrived")))
    c.close()


if __name__ == "__main__":
    main()

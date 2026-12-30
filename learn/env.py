"""Gymnasium-compatible env for Neon Tide. Works with or without the gymnasium package.

    env = HarborLearnEnv(port=8870)         talk to a running learn bridge
    obs, info = env.reset(seed=1)
    obs, reward, terminated, truncated, info = env.step(action)

A custom reward: pass reward="sparse_arrive", or reward=my_fn where my_fn(prev, obs, action) -> float.
HarborLearnEnv is the same class name as the White Hat, Black Tricks client, so that env can connect
here with only a port (and optional task) change.
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

from learn.client import LearnClient  # noqa: E402
from learn.rewards import REWARDS, score  # noqa: E402
from learn.spaces import DISCRETE, VECTOR_NAMES  # noqa: E402

try:
    import gymnasium as gym
    from gymnasium import spaces as gym_spaces
except ImportError:
    gym = None
    gym_spaces = None


def _native_action(action):
    """Gymnasium Discrete.sample() returns a NumPy integer; JSON needs a Python int."""
    if isinstance(action, np.ndarray):
        action = action.tolist()
    elif isinstance(action, np.generic):
        action = action.item()
    return action


def _base():
    return gym.Env if gym is not None else object


class HarborLearnEnv(_base()):
    metadata = {"render_modes": []}

    def __init__(self, port=None, task="walk_dest", reward=None, speed=8.0, discrete=True, seed=1):
        if reward is None:
            reward = "drive_waypoint" if task == "drive_waypoint" else "walk_dest"
        self.port, self.task, self.speed, self.discrete, self._seed = port, task, speed, discrete, seed
        self.reward_name = reward if isinstance(reward, str) else "custom"
        self.reward_fn = reward if callable(reward) else None
        self.client = None
        self._prev = None
        n = len(DISCRETE)
        if gym_spaces is not None:
            self.observation_space = gym_spaces.Box(low=-1.0, high=1.0, shape=(len(VECTOR_NAMES),), dtype=np.float32)
            self.action_space = gym_spaces.Discrete(n) if discrete else gym_spaces.Box(low=-1.0, high=1.0, shape=(2,), dtype=np.float32)
        else:
            self.observation_space = {"shape": (len(VECTOR_NAMES),), "dtype": "float32"}
            self.action_space = {"n": n} if discrete else {"shape": (2,)}

    def _vector(self, obs):
        return np.asarray(obs["vector"], dtype=np.float32)

    def _ensure(self):
        if self.port is None:
            raise RuntimeError("Neon Tide trains through Godot. Start the game with --learn-bridge and pass port=.")
        if self.client is None:
            self.client = LearnClient(port=self.port)
            self.client.hello()

    def reset(self, seed=None, options=None):
        if seed is not None:
            self._seed = int(seed)
        self._ensure()
        options = options or {}
        task = options.get("task", self.task)
        reward = self.reward_name if self.reward_fn is None else "stay_put"
        out = self.client.reset(seed=self._seed, task=task, reward=reward if reward in REWARDS else self.reward_name)
        if not out.get("ok"):
            raise RuntimeError(out.get("error", out))
        self._prev = out["obs"]
        info = dict(out.get("info") or {})
        info["obs_json"] = out["obs"]
        return self._vector(out["obs"]), info

    def step(self, action):
        self._ensure()
        action = _native_action(action)
        if self.discrete and isinstance(action, (list, tuple)) and len(action) == 1:
            action = int(action[0])
        out = self.client.step(action)
        if not out.get("ok"):
            raise RuntimeError(out.get("error", out))
        obs = out["obs"]
        reward = float(out["reward"])
        if self.reward_fn is not None:
            reward = float(self.reward_fn(self._prev, obs, action))
        elif self.reward_name in REWARDS and self.reward_name != (out.get("info") or {}).get("reward"):
            reward = score(self.reward_name, self._prev, obs, action)
        self._prev = obs
        info = dict(out.get("info") or {})
        info["obs_json"] = obs
        terminated = bool(out.get("done"))
        truncated = bool(out.get("truncated"))
        return self._vector(obs), reward, terminated, truncated, info

    def close(self):
        if self.client:
            self.client.close()
            self.client = None


NeonTideLearnEnv = HarborLearnEnv

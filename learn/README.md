# Learn bridge: train and play NEON TIDE with any AI

This is the game's machine-learning door. A client reads the state, sends an action, and gets an observation,
a reward, and whether the episode is over. The city hands over its own numbers: player or vehicle pose,
speed, health, wanted level, and nearby cars and people.

The normal game is unchanged. Godot opens the learn socket only with `-- --learn-bridge`.

The wire protocol is `whbt-learn/1`, the same JSON-lines loop as White Hat, Black Tricks. The owner's
Python client can connect here with a port change. This folder also ships that client.

## Protocol (`whbt-learn/1`)

One JSON object per line, UTF-8, TCP on **127.0.0.1 only**. Default port **8870**, or whatever `--learn-port` you give Godot.

| cmd | what it does |
|---|---|
| `hello` | protocol, backend (`godot`), game (`neon-tide`), task, reward name |
| `spaces` | observation and action spaces |
| `reset` | `{seed, task?, reward?}` starts an episode; reply has `obs` |
| `step` | `{action}` advances one step; reply has `obs`, `reward`, `done`, `truncated`, `info` |
| `observe` | current observation, no step |
| `close` | hang up |

Action, any of: `0`..`8` (stay and the eight compass points), `[x, z]`, `{"stick": [x, z]}`, `{"discrete": n}`. `+x` is east, `+z` is south.

Driving also accepts `{"throttle": t, "steer": s}` (`steer` +1 is right), plus `"enter"` / `"exit"` / `"jump"` / `"sprint"` / `"handbrake"`.

Observation always includes `vector` (12 floats for a net), `text` (one English line for an LLM), position, velocity, heading, health, wanted level, nearby targets, and the vector to the goal.

## Tasks

- **`walk_dest`** (alias `walk_campus`): walk on foot along Av. Central to a sidewalk destination. Arrival is 2.5 m. At most 80 steps.
- **`drive_waypoint`**: drive the parked car to a waypoint on the same avenue without wrecking it. Arrival is 8 m. At most 120 steps. A crash, flip, or leaving the car ends the episode.

A greedy agent that always steps toward the goal is the sanity check.

## Reward

Write rewards in **`learn/rewards.py`**. Built-in names: `walk_dest`, `walk_campus`, `drive_waypoint`, `sparse_arrive`, `stay_put`. Pass `reward=` to `reset` or to `HarborLearnEnv`. A Python callable also works on the env: `HarborLearnEnv(port=8870, reward=my_fn)`.

Godot scores with the same names, so a JSON-only client still gets a reward.

## Windows, your machines

Python 3.11 or newer. Godot 4.7+. From the repository root:

```
godot --path . -- --learn-bridge --learn-port 8870 --learn-speed 8
```

Headless:

```
godot --headless --fixed-fps 60 --path . -- --learn-bridge --learn-port 8870 --learn-speed 8 --learn-task walk_dest
```

In another terminal:

```
python learn/examples/random_agent.py --port 8870 --greedy
python learn/examples/llm_agent.py --port 8870 --task walk_dest
python learn/examples/random_agent.py --port 8870 --task drive_waypoint --greedy
```

Several copies: give each its own port (`8870`, `8871`, ...). Each copy is one player.

Gymnasium is optional: `pip install gymnasium numpy`. Without gymnasium, `HarborLearnEnv` still has `reset` and `step`. Numpy is used for the observation vector.

```
import sys
sys.path.insert(0, ".")
from learn.env import HarborLearnEnv
env = HarborLearnEnv(port=8870, task="walk_dest")
obs, info = env.reset(seed=1)
obs, reward, terminated, truncated, info = env.step(7)   # west
```

A custom PyTorch net reads `obs` (the 12-vector) and returns an action. An LLM reads `info["obs_json"]["text"]`
or the JSON observation and answers with one action object.

The White Hat client (`from learn.env import HarborLearnEnv`) can talk to this game unchanged if it is pointed at this port. Task names `walk_campus` and `walk_dest` both start the on-foot episode.

## Speed and headless

`--learn-speed 8` means each step covers eight slices of 0.25 s of city time. Time moves only when you `step`. `--headless --fixed-fps 60` needs no window.

## Check

```
python tools/test_learn_unit.py
godot --headless --path . -- --learn-bridge --learn-test --learn-port 8891
python tools/check_learn.py
```

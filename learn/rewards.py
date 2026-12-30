"""Reward functions for the learn bridge. This is the one place a reward is written.

    r = score("walk_dest", prev_obs, obs, action)

A reward takes the observation before the step, the observation after it, and the action, and hands back a float.
Add a function here and put its name in REWARDS. The Godot bridge uses the same names and numbers,
so a client that only reads JSON still gets a reward.
"""

ARRIVE_M = 2.5
DRIVE_ARRIVE_M = 8.0
STEP_COST = 0.01
PROGRESS = 0.1
DRIVE_PROGRESS = 0.05
ARRIVE_BONUS = 1.0
CRASH_PENALTY = 0.5


def walk_dest(prev, obs, action=None):
    """Closer to the walk goal is better; arriving pays a bonus; each step costs a little."""
    before = float(prev.get("goal_dist", obs.get("goal_dist", 0.0)))
    after = float(obs.get("goal_dist", 0.0))
    r = (before - after) * PROGRESS - STEP_COST
    if after <= ARRIVE_M:
        r += ARRIVE_BONUS
    return float(r)


def walk_campus(prev, obs, action=None):
    """Alias so a client written for the town walk task still scores."""
    return walk_dest(prev, obs, action)


def drive_waypoint(prev, obs, action=None):
    """Closer to the driving waypoint is better; a crash costs extra."""
    before = float(prev.get("goal_dist", obs.get("goal_dist", 0.0)))
    after = float(obs.get("goal_dist", 0.0))
    r = (before - after) * DRIVE_PROGRESS - STEP_COST
    if after <= DRIVE_ARRIVE_M:
        r += ARRIVE_BONUS
    if obs.get("crashed"):
        r -= CRASH_PENALTY
    r -= (1.0 - float(obs.get("vehicle_health", 1.0))) * 0.05
    return float(r)


def sparse_arrive(prev, obs, action=None):
    """One when the agent stands at the goal, otherwise a small step cost."""
    arrive = DRIVE_ARRIVE_M if obs.get("in_vehicle") else ARRIVE_M
    return 1.0 if float(obs.get("goal_dist", 99.0)) <= arrive else -STEP_COST


def stay_put(prev, obs, action=None):
    """A dummy that pays nothing: useful when a client wants to score the episode itself."""
    return 0.0


REWARDS = {
    "walk_dest": walk_dest,
    "walk_campus": walk_campus,
    "drive_waypoint": drive_waypoint,
    "sparse_arrive": sparse_arrive,
    "stay_put": stay_put,
}


def score(name, prev, obs, action=None):
    fn = REWARDS.get(name)
    if fn is None:
        raise KeyError("unknown reward '%s'. Known: %s" % (name, ", ".join(sorted(REWARDS))))
    return float(fn(prev, obs, action))

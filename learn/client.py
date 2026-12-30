"""Standard-library client for whbt-learn/1: one JSON object per line on 127.0.0.1."""
import json
import socket
import time

from .protocol import DEFAULT_PORT, PROTOCOL, encode


class LearnError(Exception):
    pass


def _jsonable(value):
    """Turn NumPy scalars and arrays into JSON-native values.

    Gymnasium Discrete.sample() returns a NumPy integer, which json.dumps rejects.
    """
    if isinstance(value, dict):
        return {k: _jsonable(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_jsonable(v) for v in value]
    item = getattr(value, "item", None)
    if callable(item) and getattr(value, "shape", None) == ():
        return item()
    tolist = getattr(value, "tolist", None)
    if callable(tolist) and not isinstance(value, (str, bytes, bytearray)):
        return _jsonable(tolist())
    return value


class LearnClient:
    def __init__(self, port=DEFAULT_PORT, host="127.0.0.1", connect_timeout=60.0):
        deadline = time.time() + connect_timeout
        last = None
        while time.time() < deadline:
            try:
                self.sock = socket.create_connection((host, port), timeout=5)
                break
            except OSError as e:
                last = e
                time.sleep(0.2)
        else:
            raise LearnError("could not connect to %s:%d (%s)" % (host, port, last))
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.sock.settimeout(120)
        self.f = self.sock.makefile("rwb")
        self.last = None

    def call(self, cmd, **kw):
        req = dict(kw)
        req["cmd"] = cmd
        self.f.write(encode(req))
        self.f.flush()
        line = self.f.readline()
        if not line:
            raise LearnError("learn bridge closed the connection")
        self.last = json.loads(line)
        return self.last

    def hello(self):
        h = self.call("hello")
        if h.get("protocol") != PROTOCOL:
            raise LearnError("unexpected protocol %s" % h.get("protocol"))
        return h

    def spaces(self):
        return self.call("spaces")

    def reset(self, seed=1, task=None, reward=None):
        kw = {"seed": seed}
        if task:
            kw["task"] = task
        if reward:
            kw["reward"] = reward
        return self.call("reset", **kw)

    def step(self, action):
        return self.call("step", action=_jsonable(action))

    def observe(self):
        return self.call("observe")

    def close(self):
        try:
            self.call("close")
        except (OSError, LearnError, json.JSONDecodeError):
            pass
        try:
            self.f.close()
            self.sock.close()
        except OSError:
            pass

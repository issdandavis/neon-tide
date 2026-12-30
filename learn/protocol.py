"""JSON lines of the learn bridge (protocol whbt-learn/1), one object per line, UTF-8.

Any language can speak it. A request is one JSON object with a "cmd" field. The reply always carries
ok, and after reset or step it also carries obs, reward, done, truncated and info.
"""
import json

PROTOCOL = "whbt-learn/1"
DEFAULT_PORT = 8870
COMMANDS = ("hello", "spaces", "reset", "step", "observe", "close")


def encode(obj):
    return (json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")


def decode(line):
    if isinstance(line, bytes):
        line = line.decode("utf-8")
    return json.loads(line)


def fail(code, message, rid=None):
    out = {"ok": False, "error": {"code": code, "message": message}}
    if rid is not None:
        out["id"] = rid
    return out

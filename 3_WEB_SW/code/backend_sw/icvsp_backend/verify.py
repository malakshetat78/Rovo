"""Checks on one signed device message (a hazard report or a beacon batch), in the order a gateway would apply them
(cheapest and least trusting first). The device signs the exact payload bytes, so the payload is cut out of the received
line, never re-serialised (signer.h: domain 0x00 sender 0x00 msg_id 0x00 utc_ms(8, big-endian) payload)."""
from __future__ import annotations

import json
import struct
from dataclasses import dataclass

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

SUFFIX = ',"sender":'
MAX_LINE = 2048
MAX_DEVICE_ID = 64
MAX_EVENT_ID = 128
MAX_INT64 = 2**63 - 1
MAX_BATCH_POINTS = 10


@dataclass(frozen=True)
class Kind:
    """The two signed messages. Each has its own signing domain, so a signature on one is never valid for the other."""
    key: str              # the first JSON key of the line
    domain: bytes
    name: str


REPORT = Kind("event", b"ICVSP-v1", "report")
BEACONS = Kind("beacons", b"ICVSP-beacon-v1", "beacon batch")


class Rejected(Exception):
    """A final answer about this message: the phone must not retry it (a retry would get the same answer)."""

    def __init__(self, status: int, reason: str, code: str = "rejected"):
        super().__init__(reason)
        self.status, self.reason, self.code = status, reason, code


@dataclass
class Envelope:
    line: str             # the received line without surrounding whitespace
    event: dict           # the signed payload, parsed
    payload: bytes        # the signed payload bytes
    sender: str
    msg_id: str
    utc_ms: int
    signature: bytes


def signed_bytes(sender: str, msg_id: str, utc_ms: int, payload: bytes, kind: Kind = REPORT) -> bytes:
    return kind.domain + b"\0" + sender.encode() + b"\0" + msg_id.encode() + b"\0" + struct.pack(">q", utc_ms) + payload


def parse(raw: bytes, kind: Kind = REPORT) -> Envelope:
    if len(raw) > MAX_LINE:
        raise Rejected(413, f"{kind.name} too large", "too_large")
    try:
        line = raw.decode().strip()   # line endings and spaces around the line are not part of the signed bytes
        if "\\u0000" in line:         # PostgreSQL text cannot hold NUL, and no real message contains one
            raise ValueError
        d = json.loads(line)
        prefix = f'{{"{kind.key}":'
        start, end = len(prefix), line.index(SUFFIX)
        if not line.startswith(prefix):
            raise ValueError
        payload = line[start:end].encode()
        if json.loads(payload) != d[kind.key] or not isinstance(d[kind.key], dict):
            raise ValueError
        sig = bytes.fromhex(d["signature"])
        sender, msg_id, utc_ms = d["sender"], d["msg_id"], d["utc_ms"]
        if len(sig) != 64 or not isinstance(utc_ms, int) or isinstance(utc_ms, bool) or abs(utc_ms) > MAX_INT64:
            raise ValueError
        if not (isinstance(sender, str) and isinstance(msg_id, str)
                and 0 < len(sender) <= MAX_DEVICE_ID and 0 < len(msg_id) <= MAX_EVENT_ID):
            raise ValueError
        sender.encode(), msg_id.encode()   # lone surrogates from \\ud800 escapes raise here
        return Envelope(line, d[kind.key], payload, sender, msg_id, utc_ms, sig)
    except (ValueError, KeyError, TypeError, RecursionError):
        raise Rejected(400, f"not a signed ICVSP {kind.name} (forward the device's line unchanged)", "malformed") from None


def verify_signature(env: Envelope, public_key_hex: str, kind: Kind = REPORT) -> None:
    key = Ed25519PublicKey.from_public_bytes(bytes.fromhex(public_key_hex))
    try:
        key.verify(env.signature, signed_bytes(env.sender, env.msg_id, env.utc_ms, env.payload, kind))
    except InvalidSignature:
        raise Rejected(401, "signature does not verify with the registered key", "bad_signature") from None


def _number(v, low: float, high: float) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and low <= v <= high   # NaN fails too


def _counter(v, low: int) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and low <= v <= MAX_INT64


def beacon_errors(batch: dict) -> list[str]:
    """Format check of a beacon batch. A point is [utc_ms, lat, lon, speed_mps, heading_deg, detector_on]."""
    errs = [f"{name} must be {rule}" for name, ok, rule in (
        ("schema_version", batch.get("schema_version") == 1 and _counter(batch.get("schema_version"), 1), "1"),
        ("boot_id", _counter(batch.get("boot_id"), 0), "a whole number, 0 or more"),
        ("batch_seq", _counter(batch.get("batch_seq"), 1), "a whole number, 1 or more")) if not ok]
    points = batch.get("points")
    if not isinstance(points, list) or not 1 <= len(points) <= MAX_BATCH_POINTS:
        return errs + [f"points must be a list of 1 to {MAX_BATCH_POINTS}"]
    last = -1
    for i, p in enumerate(points):
        if not (isinstance(p, list) and len(p) == 6 and _counter(p[0], 0) and _number(p[1], -90, 90)
                and _number(p[2], -180, 180) and _number(p[3], 0, 150) and _number(p[4], 0, 360) and p[4] < 360
                and isinstance(p[5], bool)):
            errs.append(f"points[{i}] is not [utc_ms, lat, lon, speed_mps, heading_deg, detector_on]")
        elif p[0] <= last:
            errs.append(f"points[{i}] is not later than the point before it")
        else:
            last = p[0]
    return errs

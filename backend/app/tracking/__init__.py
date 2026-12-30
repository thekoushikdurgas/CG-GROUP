"""GPS policy. The caller authenticates raw bytes and locks current mappings and samples."""
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from re import fullmatch
from uuid import UUID


@dataclass(frozen=True)
class Binding:
    """Trusted intersection of device provisioning, active trip and driver assignment."""
    device_id: UUID
    vehicle_id: UUID
    assignment_id: UUID
    start: datetime
    end: datetime
    active: bool


@dataclass(frozen=True)
class Sample:
    device_id: UUID
    vehicle_id: UUID
    assignment_id: UUID
    sequence_no: int
    latitude_e7: int
    longitude_e7: int
    accuracy_m: int
    captured_at: datetime
    received_at: datetime


def utc(value):
    if not isinstance(value, datetime) or value.utcoffset() is None:
        raise ValueError("offset required")
    return value.astimezone(timezone.utc)


def validate(payload, *, verified_device: UUID, bindings, now: datetime) -> Sample:
    """Pass the verified identity separately, never take device IDs from the payload."""
    if not isinstance(verified_device, UUID):
        raise PermissionError("device authentication required")
    bounds = {"latitude_e7": (-900000000, 900000000),
              "longitude_e7": (-1800000000, 1800000000),
              "accuracy_m": (0, 2147483647), "sequence_no": (0, 9007199254740991)}
    if not isinstance(payload, dict) or set(payload) != set(bounds) | {"assignment_id", "captured_at"}:
        raise ValueError("unexpected point fields")
    for key, (low, high) in bounds.items():
        if type(payload[key]) is not int or not low <= payload[key] <= high:
            raise ValueError(key)
    raw = payload["captured_at"]
    if not isinstance(raw, str) or not fullmatch(
            r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)", raw):
        raise ValueError("invalid capture time")
    captured = utc(datetime.fromisoformat(raw))
    received = utc(now)
    if not -timedelta(seconds=30) <= received - captured <= timedelta(hours=24):
        raise ValueError("capture outside buffer")
    matching = [b for b in bindings if b.active and b.device_id == verified_device
                and utc(b.start) <= captured < utc(b.end)]
    if len(matching) != 1:
        raise PermissionError("no unique device assignment")
    binding = matching[0]
    if not utc(binding.start) <= received < utc(binding.end) or str(binding.assignment_id) != payload["assignment_id"]:
        raise PermissionError("assignment mismatch")
    return Sample(verified_device, binding.vehicle_id, binding.assignment_id,
                  payload["sequence_no"], payload["latitude_e7"], payload["longitude_e7"],
                  payload["accuracy_m"], captured, received)


def classify(point: Sample, *, existing: Sample | None, latest: Sample | None) -> str:
    """Within one transaction lookup existing by device and sequence, latest by assignment."""
    if existing is not None:
        if existing != Sample(**{**vars(point), "received_at": existing.received_at}):
            raise ValueError("conflicting replay")
        return "duplicate"
    if latest is not None:
        if latest.assignment_id != point.assignment_id:
            raise PermissionError("wrong assignment history")
        if point.captured_at <= latest.captured_at:
            return "history"
    return "latest"


def tracking(*, authorized_assignment: UUID, milestone: str, latest: Sample | None,
             now: datetime, provider_available: bool, disconnected: bool,
             max_accuracy_m: int) -> dict:
    """Require a server-authorized, currently visible assignment for every read."""
    if not isinstance(authorized_assignment, UUID) or (latest and latest.assignment_id != authorized_assignment):
        raise PermissionError("tracking unavailable")
    if not latest:
        return {"freshness": "unavailable", "milestone": milestone}
    age = (utc(now) - latest.captured_at).total_seconds()
    if disconnected or age > 300:
        status = "offline"
    elif age > 60 or not provider_available or latest.accuracy_m > max_accuracy_m:
        status = "stale"
    else:
        status = "live"
    return {"milestone": milestone, "freshness": status,
            "last_fix": {"latitude_e7": latest.latitude_e7, "longitude_e7": latest.longitude_e7,
                         "accuracy_m": latest.accuracy_m, "captured_at": latest.captured_at.isoformat()}}

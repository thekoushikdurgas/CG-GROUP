import unittest
from datetime import datetime, timedelta, timezone
from uuid import uuid4

from app.tracking import Binding, validate, classify, tracking


class TrackingTest(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2030, 1, 1, tzinfo=timezone.utc)
        self.binding = Binding(uuid4(), uuid4(), uuid4(), self.now - timedelta(days=2),
                               self.now + timedelta(days=1), True)
        self.payload = dict(latitude_e7=0, longitude_e7=0, accuracy_m=12, sequence_no=1,
                            captured_at=self.now.isoformat(), assignment_id=str(self.binding.assignment_id))
        self.args = dict(verified_device=self.binding.device_id, bindings=[self.binding], now=self.now)
        self.point = validate(self.payload, **self.args)

    def test_binding(self):
        for override in [dict(verified_device=None), dict(verified_device=uuid4()),
                         dict(bindings=[]), dict(bindings=[self.binding]*2)]:
            with self.assertRaises(PermissionError):
                validate(self.payload, **(self.args | override))
        with self.assertRaises(PermissionError):
            validate(dict(self.payload, assignment_id=str(uuid4())), **self.args)

    def test_validation(self):
        for patch in [dict(accuracy_m=-1), dict(latitude_e7=900000001), dict(sequence_no=True),
                      dict(longitude_e7=-1800000001), dict(captured_at="2030-01-01T00:00:00"),
                      dict(captured_at="2030-01-01T00:00:31Z"), dict(captured_at="2029-12-30T23:59:59Z"),
                      dict(device_id=str(uuid4()))]:
            with self.assertRaises(ValueError):
                validate(self.payload | patch, **self.args)

    def test_replay(self):
        retry = validate(self.payload, **dict(self.args, now=self.now+timedelta(minutes=1)))
        self.assertEqual(classify(retry, existing=self.point, latest=self.point), "duplicate")
        changed = validate(dict(self.payload, latitude_e7=1), **self.args)
        with self.assertRaises(ValueError):
            classify(changed, existing=self.point, latest=self.point)
        older = validate(dict(self.payload, sequence_no=0, captured_at="2029-12-31T23:59:59Z"), **self.args)
        self.assertEqual(classify(older, existing=None, latest=self.point), "history")
        self.assertEqual(classify(self.point, existing=None, latest=older), "latest")

    def test_projection(self):
        args = dict(authorized_assignment=self.binding.assignment_id, milestone="in_transit",
                    latest=self.point, provider_available=True, disconnected=False,
                    max_accuracy_m=50, now=self.now)
        for age, expected in [(60, "live"), (61, "stale"), (300, "stale"), (301, "offline")]:
            result = tracking(**dict(args, now=self.now+timedelta(seconds=age)))
            self.assertEqual(result["freshness"], expected)
            self.assertNotIn("device_id", result["last_fix"])
        self.assertEqual(tracking(**dict(args, provider_available=False))["freshness"], "stale")
        self.assertEqual(tracking(**dict(args, disconnected=True))["freshness"], "offline")
        self.assertNotIn("last_fix", tracking(**dict(args, latest=None)))
        with self.assertRaises(PermissionError):
            tracking(**dict(args, authorized_assignment=uuid4()))

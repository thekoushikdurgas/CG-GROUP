from dataclasses import replace
from datetime import datetime, timezone
from unittest import TestCase
from unittest.mock import Mock
from uuid import uuid4

from app.finance import Capture, Payment, allocate, customer_due, paise, verify_offline, verify_online
from app.finance.invoice import preview


class FinanceTests(TestCase):
    def setUp(self):
        self.now = datetime.now(timezone.utc)
        self.p = Payment(uuid4(), uuid4(), uuid4(), 75000, "test", "order", "online")
        self.capture = Capture(uuid4(), "test", "account", "order", self.p.intended_invoice_id,
                               "INR", 75000, "capture", "captured", self.now)
        self.gateway = Mock()
        self.gateway.verify_and_fetch.return_value = self.capture

    def verify(self, payment):
        return verify_online(payment, b"event", "test", gateway=self.gateway, merchant="account", now=self.now)

    def test_invalid_currency_values(self):
        for value in [True, 1.0, "1", 0, -2, 2**53]:
            with self.assertRaises(ValueError):
                paise(value)

    def test_gateway_disabled(self):
        self.gateway = None
        with self.assertRaises(PermissionError):
            self.verify(self.p)

    def test_capture_mismatch(self):
        for change in [dict(currency="USD"), dict(status="pending"), dict(invoice_id=uuid4()),
                       dict(amount_paise=1), dict(merchant="other"), dict(reference="other")]:
            self.gateway.verify_and_fetch.return_value = replace(self.capture, **change)
            with self.assertRaises(ValueError):
                self.verify(self.p)

    def test_replay_and_conflict(self):
        posted = self.verify(self.p)
        self.assertIs(self.verify(posted), posted)
        self.gateway.verify_and_fetch.return_value = replace(self.capture, event_id=uuid4())
        with self.assertRaises(ValueError):
            self.verify(posted)

    def test_offline(self):
        owner = uuid4()
        p = replace(self.p, method="offline", evidence_id=uuid4(), paid_at=self.now)
        args = dict(owner_id=owner, reference=p.reference, now=self.now,
                    active_mfa_owners=set(), clean_evidence=set())
        with self.assertRaises(PermissionError):
            verify_offline(p, **args)
        args["active_mfa_owners"].add(owner)
        with self.assertRaises(PermissionError):
            verify_offline(p, **args)
        args["clean_evidence"].add(p.evidence_id)
        self.assertEqual(verify_offline(p, **args).verified_by, owner)

    def test_allocation(self):
        args = dict(invoice_id=self.p.intended_invoice_id, customer_id=self.p.customer_id,
                    outstanding_paise=100000, allocated_paise=0, amount_paise=75000)
        with self.assertRaises(PermissionError):
            allocate(self.p, **args)
        posted = self.verify(self.p)
        with self.assertRaises(PermissionError):
            allocate(posted, **(args | dict(customer_id=uuid4())))
        for change in [dict(outstanding_paise=1), dict(allocated_paise=1)]:
            with self.assertRaises(ValueError):
                allocate(posted, **(args | change))
        entry = allocate(posted, **args)
        self.assertEqual(customer_due(100000 - entry.amount_paise, 0), 25000)
        self.assertEqual(customer_due(100000, 75000), 25000)

    def test_invoice_pdf(self):
        items = [("Synthetic line", 10001)] * 21
        data = preview("TEST-1", "Synthetic", self.now, items, 210021, "Unpaid")
        self.assertTrue(data.startswith(b"%PDF"))
        with self.assertRaises(ValueError):
            preview("TEST-1", "Synthetic", self.now, items, 100, "Paid")

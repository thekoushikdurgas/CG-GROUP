"""Finance rules for trusted command handlers, never bind these objects to HTTP input.

Run against locked payment and invoice rows. Persist the returned transition, event,
audit and outbox atomically. Database unique keys reject cross-payment reuse.
"""
from dataclasses import dataclass, replace
from datetime import datetime
from typing import Protocol
from uuid import UUID

MAX_PAISE = 2**53 - 1


def paise(value: int, minimum: int = 1) -> int:
    if type(value) is not int or not minimum <= value <= MAX_PAISE:
        raise ValueError("Invalid integer paise")
    return value


@dataclass(frozen=True)
class Payment:
    id: UUID
    customer_id: UUID
    intended_invoice_id: UUID
    amount_paise: int
    provider: str
    reference: str
    method: str
    state: str = "pending"
    evidence_id: UUID | None = None
    paid_at: datetime | None = None
    verified_at: datetime | None = None
    verified_by: UUID | None = None
    verification_event_id: UUID | None = None

    def __post_init__(self):
        paise(self.amount_paise)
        if self.method not in ("online", "offline") or self.state not in ("pending", "verified", "failed"):
            raise ValueError("Unsupported payment")
        if not self.provider.strip() or not self.reference.strip():
            raise ValueError("Missing payment identity")
        if self.state == "verified":
            if not self.verified_at or not self.paid_at or self.paid_at > self.verified_at:
                raise ValueError("Invalid settlement time")
            if self.method == "online" and not self.verification_event_id:
                raise ValueError("Missing verified event")
            if self.method == "offline" and not (self.evidence_id and self.verified_by):
                raise ValueError("Missing evidence or approval")


@dataclass(frozen=True)
class Capture:
    event_id: UUID  # internal key resolved by provider + external event ID
    provider: str
    merchant: str
    reference: str
    invoice_id: UUID
    currency: str
    amount_paise: int
    capture_ref: str
    status: str
    paid_at: datetime


class Gateway(Protocol):
    def verify_and_fetch(self, raw: bytes, signature: str) -> Capture:
        """Authenticate raw bytes and fetch canonical status or raise."""
        ...


def verify_online(payment: Payment, raw: bytes, signature: str, *, gateway: Gateway | None,
                  merchant: str, now: datetime) -> Payment:
    if gateway is None or not merchant.strip() or not raw or not signature.strip():
        raise PermissionError("Gateway verification unavailable")
    capture = gateway.verify_and_fetch(raw, signature)
    if payment.method != "online" or capture.status != "captured" or not capture.capture_ref.strip():
        raise ValueError("No valid capture")
    if (capture.provider, capture.merchant, capture.reference, capture.invoice_id,
        capture.currency, paise(capture.amount_paise)) != (
        payment.provider, merchant, payment.reference, payment.intended_invoice_id,
        "INR", payment.amount_paise
    ):
        raise ValueError("Mismatched capture")
    if payment.state == "verified" and payment.verification_event_id == capture.event_id:
        return payment
    if payment.state != "pending":
        raise ValueError("Requires reconciliation")
    return replace(payment, state="verified", verification_event_id=capture.event_id,
                   paid_at=capture.paid_at, verified_at=now)


def verify_offline(payment: Payment, *, owner_id: UUID, active_mfa_owners: set[UUID],
                   clean_evidence: set[UUID], reference: str, now: datetime) -> Payment:
    if owner_id not in active_mfa_owners or not payment.evidence_id or payment.evidence_id not in clean_evidence:
        raise PermissionError("Owner approval and clean receipt required")
    if payment.method != "offline" or payment.reference != reference:
        raise ValueError("Mismatched offline receipt")
    if payment.state == "verified" and payment.verified_by == owner_id:
        return payment
    if payment.state != "pending":
        raise ValueError("Requires reconciliation")
    return replace(payment, state="verified", verified_by=owner_id, verified_at=now)


@dataclass(frozen=True)
class Allocation:
    invoice_id: UUID
    payment_id: UUID
    customer_id: UUID
    amount_paise: int


def allocate(payment: Payment, *, invoice_id: UUID, customer_id: UUID, outstanding_paise: int,
             allocated_paise: int, amount_paise: int) -> Allocation:
    if payment.state != "verified" or customer_id != payment.customer_id:
        raise PermissionError("Verified funds for the same customer required")
    available = payment.amount_paise - paise(allocated_paise, 0)
    if paise(amount_paise) > min(available, paise(outstanding_paise, 0)):
        raise ValueError("Allocation exceeds funds or balance")
    return Allocation(invoice_id, payment.id, customer_id, amount_paise)


def customer_due(outstanding_paise: int, unapplied_credit_paise: int) -> int:
    """Both aggregate inputs are already net of allocations."""
    return paise(outstanding_paise, 0) - paise(unapplied_credit_paise, 0)

from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Header
from psycopg.types.json import Jsonb
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StringConstraints, model_validator

from .auth import session

router = APIRouter()
Text = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=512)]
Positive = Annotated[int, Field(strict=True, gt=0, le=9007199254740991)]
Key = Annotated[UUID, Header(alias="Idempotency-Key")]
Database = Depends(session, scope="function")


class Model(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Stop(Model):
    address_line: Text
    contact_name: Text
    phone: Text


class Cargo(Model):
    goods: Text
    packages: Positive
    weight_g: Positive
    length_mm: Positive
    width_mm: Positive
    height_mm: Positive
    handling: Text | None = None


class Draft(Model):
    pickup: Stop | None = None
    delivery: Stop | None = None
    pickup_at: AwareDatetime | None = None
    delivery_at: AwareDatetime | None = None
    category_id: UUID | None = None
    cargo_items: list[Cargo] | None = Field(default=None, min_length=1, max_length=100)
    requirements: Text | None = None

    @model_validator(mode="after")
    def validate_changes(self):
        if any(getattr(self, key) is None for key in self.model_fields_set):
            raise ValueError("Omit unchanged fields")
        if self.model_fields_set == {"expected_revision"}:
            raise ValueError("No changes")
        return self


class Revision(Model):
    expected_revision: Positive


class Save(Draft, Revision):
    pass


class Submit(Revision):
    consent: Literal["accepted"]


class Charge(Model):
    description: Text
    amount_paise: Annotated[int, Field(strict=True, ge=0, le=9007199254740991)]


class Quote(Model):
    enquiry_id: UUID
    expires_at: AwareDatetime
    items: list[Charge] = Field(min_length=1, max_length=100)


class Decision(Revision):
    version: Positive


class RevisionRequest(Decision):
    reason: Text


class Cancellation(Revision):
    reason: Text


def run(db, operation, target, key, data):
    args = (operation, target, key, Jsonb(data.model_dump(mode="json", exclude_none=True)))
    return db.execute("SELECT cg.workflow(%s,%s,%s,%s) AS result", args).fetchone()["result"]


@router.post("/enquiries", status_code=201)
def create(data: Draft, key: Key, db=Database):
    return run(db, "create", None, key, data)


@router.post("/enquiries/{id}/save")
def save(id: UUID, data: Save, key: Key, db=Database):
    return run(db, "save", id, key, data)


@router.post("/enquiries/{id}/submit")
def submit(id: UUID, data: Submit, key: Key, db=Database):
    return run(db, "submit", id, key, data)


@router.post("/quotations", status_code=201)
def draft(data: Quote, key: Key, db=Database):
    return run(db, "draft", data.enquiry_id, key, data)


def register_decision(operation, model):
    @router.post("/quotation-versions/{id}/" + operation, name=operation,
                 status_code=201 if operation == "confirm" else 200)
    def action(id: UUID, data: model, key: Key, db=Database):
        return run(db, operation, id, key, data)


for operation in ("send", "accept", "decline", "confirm", "request-revision"):
    register_decision(operation, RevisionRequest if operation == "request-revision" else Decision)


@router.post("/bookings/{id}/request-cancellation")
def request_cancellation(id: UUID, data: Cancellation, key: Key, db=Database):
    return run(db, "request-cancellation", id, key, data)

class Assign(Revision):
    vehicle_id: UUID
    driver_id: UUID
    start_at: AwareDatetime
    end_at: AwareDatetime


@router.post("/bookings/{id}/assign", status_code=201)
def assign(id: UUID, data: Assign, key: Key, db=Database):
    payload = Jsonb(data.model_dump(mode="json"))
    return db.execute("SELECT cg.assign_booking(%s,%s,%s) AS result", (id, key, payload)).fetchone()["result"]

class Milestone(Revision):
    assignment_id: UUID
    event_key: UUID
    occurred_at: AwareDatetime


class Pickup(Milestone):
    checklist: list[Text] = Field(min_length=1, max_length=100)
    evidence_id: UUID


class Delivery(Milestone):
    recipient: Text
    exceptions: list[Text] = Field(max_length=100)


def register_milestone(operation, model):
    @router.post("/trips/{id}/" + operation, name="trip_" + operation)
    def action(id: UUID, data: model, key: Key, db=Database):
        payload = Jsonb(data.model_dump(mode="json"))
        return db.execute(
            "SELECT cg.record_trip_milestone(%s,%s,%s,%s) AS result",
            (id, operation, key, payload),
        ).fetchone()["result"]


for operation, model in (("pickup", Pickup), ("start", Milestone), ("deliver", Delivery)):
    register_milestone(operation, model)

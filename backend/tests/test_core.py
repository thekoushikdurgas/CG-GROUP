from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.commands import Charge, Save
from app.main import app

client = TestClient(app)


def test_demo_credentials_rejected():
    response = client.get("/v1/me", headers={"Authorization": "Bearer demo-1"})
    assert response.status_code == 401
    assert response.headers["cache-control"] == "no-store"
    assert "demo-1" not in response.text


def test_unauthenticated_commands_rejected():
    response = client.post("/v1/enquiries", json={}, headers={"Idempotency-Key": str(uuid4())})
    assert response.status_code == 401


@pytest.mark.parametrize("amount", [True, "1", 1.5, -1, 2**53])
def test_strict_paise(amount):
    with pytest.raises(ValidationError):
        Charge(description="Synthetic", amount_paise=amount)


def test_empty_or_forged_save():
    for payload in ({}, {"customer_id": str(uuid4())}, {"delivery": None}):
        with pytest.raises(ValidationError):
            Save(expected_revision=1, **payload)

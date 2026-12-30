"""Authenticated sessions and audited customer and quote commands."""
from migration_sql import apply_sql

revision = "002"
down_revision = "001"


def upgrade():
    apply_sql("002_up.sql")


def downgrade():
    apply_sql("002_down.sql")

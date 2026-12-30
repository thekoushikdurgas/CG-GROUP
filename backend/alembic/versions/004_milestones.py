"""Audited assigned-driver milestones."""
from migration_sql import apply_sql

revision = "004"
down_revision = "003"


def upgrade():
    apply_sql("004_up.sql")


def downgrade():
    apply_sql("004_down.sql")

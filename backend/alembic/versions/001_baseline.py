"""Own-fleet schema, constraints and restricted runtime role."""
from migration_sql import apply_sql

revision = "001"
down_revision = None


def upgrade():
    apply_sql("001_up.sql")


def downgrade():
    apply_sql("001_down.sql")

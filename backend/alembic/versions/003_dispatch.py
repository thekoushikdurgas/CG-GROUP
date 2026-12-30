"""Owner-only initial dispatch assignment."""
from migration_sql import apply_sql

revision = "003"
down_revision = "002"


def upgrade():
    apply_sql("003_up.sql")


def downgrade():
    apply_sql("003_down.sql")

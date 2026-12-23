"""Track version search and review queue."""
from alembic import op

from musik.db.migrations import TRACK_REPLACEMENTS_DDL, migrate_connection

revision = "musik_16"
down_revision = "musik_15"
branch_labels = None
depends_on = None


def upgrade() -> None:
    connection = op.get_bind()
    if connection.dialect.name == "sqlite":
        migrate_connection(connection.connection.driver_connection)
    else:
        connection.exec_driver_sql(TRACK_REPLACEMENTS_DDL)


def downgrade() -> None:
    raise RuntimeError("musik data migrations are forward-only; restore a verified backup to roll back")

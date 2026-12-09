"""上架前的加固：留存统计、游客注册限流、Apple 授权的撤销；每周回顾对登录用户开放。

Revision ID: 0002
Revises: 0001
"""
import sqlalchemy as sa
from alembic import op

revision = "0002"
down_revision = "0001"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "activity_days",
        sa.Column("user_id", sa.String(36), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("day", sa.String(10), primary_key=True),
    )
    op.create_index("ix_activity_days_day", "activity_days", ["day"])
    op.create_table(
        "rate_buckets",
        sa.Column("bucket", sa.String(64), primary_key=True),
        sa.Column("period", sa.String(32), primary_key=True),
        sa.Column("hits", sa.Integer(), nullable=False),
    )
    with op.batch_alter_table("identities") as batch:
        batch.add_column(sa.Column("apple_refresh_token", sa.Text(), nullable=True))
    # 路由表在第一次启动时写入，之后以数据库为准，所以已有的库要在这里改。
    op.get_bind().execute(
        sa.text('UPDATE model_routes SET enabled = :on WHERE task = :task AND plan = :plan '
                'AND "primary" LIKE :provider'),
        {"on": True, "task": "weekly_review", "plan": "free", "provider": "anthropic:%"},
    )


def downgrade() -> None:
    op.get_bind().execute(
        sa.text('UPDATE model_routes SET enabled = :off WHERE task = :task AND plan = :plan '
                'AND "primary" LIKE :provider'),
        {"off": False, "task": "weekly_review", "plan": "free", "provider": "anthropic:%"},
    )
    with op.batch_alter_table("identities") as batch:
        batch.drop_column("apple_refresh_token")
    op.drop_table("rate_buckets")
    op.drop_index("ix_activity_days_day", table_name="activity_days")
    op.drop_table("activity_days")

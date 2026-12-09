"""接入版本管理之前的结构：0.1.0 测试版上线时按模型建的表。

已经存在的库不会执行这一步，只登记版本号（见 app.db.migrate.upgrade）。

Revision ID: 0001
Revises:
"""
import sqlalchemy as sa
from alembic import op

revision = "0001"
down_revision = None
branch_labels = None
depends_on = None


def _user_fk() -> sa.ForeignKey:
    return sa.ForeignKey("users.id", ondelete="CASCADE")


def _synced(name: str, *columns: sa.Column) -> None:
    """可同步的记录：客户端生成编号，删除只打标记。"""
    op.create_table(
        name,
        sa.Column("user_id", sa.String(36), primary_key=True),
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
        sa.Column("deleted", sa.Boolean(), nullable=False),
        sa.Column("rev", sa.Integer(), nullable=False),
        *columns,
    )
    op.create_index(f"ix_{name}_rev", name, ["rev"])


def upgrade() -> None:
    op.create_table(
        "users",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("region", sa.String(16), nullable=False),
        sa.Column("plan", sa.String(16), nullable=False),
        sa.Column("rev", sa.Integer(), nullable=False),
    )
    op.create_table(
        "identities",
        sa.Column("id", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(36), _user_fk(), nullable=False),
        sa.Column("provider", sa.String(16), nullable=False),
        sa.Column("subject", sa.String(255), nullable=False),
        sa.Column("email", sa.String(320), nullable=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.UniqueConstraint("provider", "subject"),
    )
    op.create_index("ix_identities_user_id", "identities", ["user_id"])
    op.create_table(
        "refresh_tokens",
        sa.Column("id", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(36), _user_fk(), nullable=False),
        sa.Column("token_hash", sa.String(64), nullable=False, unique=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("expires_at", sa.DateTime(), nullable=False),
        sa.Column("revoked_at", sa.DateTime(), nullable=True),
    )
    op.create_index("ix_refresh_tokens_user_id", "refresh_tokens", ["user_id"])
    op.create_table(
        "email_codes",
        sa.Column("email", sa.String(320), primary_key=True),
        sa.Column("code_hash", sa.String(64), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("expires_at", sa.DateTime(), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
    )
    op.create_table(
        "profiles",
        sa.Column("user_id", sa.String(36), _user_fk(), primary_key=True),
        sa.Column("constraints", sa.JSON(), nullable=False),
        sa.Column("taste", sa.JSON(), nullable=False),
        sa.Column("goals", sa.JSON(), nullable=False),
        sa.Column("body", sa.JSON(), nullable=False),
        sa.Column("kitchen", sa.JSON(), nullable=False),
        sa.Column("onboarding_done", sa.Boolean(), nullable=False),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
        sa.Column("rev", sa.Integer(), nullable=False),
    )
    _synced(
        "meal_logs",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("meal_type", sa.String(16), nullable=False),
        sa.Column("source", sa.String(16), nullable=False),
        sa.Column("photo_file", sa.String(255), nullable=True),
        sa.Column("recipe_id", sa.String(64), nullable=True),
        sa.Column("title", sa.String(255), nullable=False),
        sa.Column("kcal", sa.Float(), nullable=False),
        sa.Column("kcal_low", sa.Integer(), nullable=False),
        sa.Column("kcal_high", sa.Integer(), nullable=False),
        sa.Column("protein", sa.Float(), nullable=False),
        sa.Column("fat", sa.Float(), nullable=False),
        sa.Column("carbs", sa.Float(), nullable=False),
    )
    op.create_index("ix_meal_logs_date", "meal_logs", ["date"])
    op.create_table(
        "meal_items",
        sa.Column("pk", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(36), _user_fk(), nullable=False),
        sa.Column("meal_id", sa.String(36), nullable=False),
        sa.Column("position", sa.Integer(), nullable=False),
        sa.Column("item_id", sa.String(36), nullable=False),
        sa.Column("food_id", sa.String(64), nullable=False),
        sa.Column("name", sa.String(255), nullable=False),
        sa.Column("grams", sa.Float(), nullable=False),
        sa.Column("method", sa.String(16), nullable=False),
        sa.Column("oil_level", sa.String(16), nullable=False),
        sa.Column("confidence", sa.Float(), nullable=True),
        sa.Column("user_edited", sa.Boolean(), nullable=False),
    )
    op.create_index("ix_meal_items_meal", "meal_items", ["user_id", "meal_id"])
    _synced(
        "water_logs",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("ml", sa.Integer(), nullable=False),
        sa.Column("drink", sa.String(16), nullable=False),
    )
    op.create_index("ix_water_logs_date", "water_logs", ["date"])
    _synced(
        "weight_logs",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("kg", sa.Float(), nullable=False),
        sa.Column("from_health", sa.Boolean(), nullable=False),
    )
    op.create_index("ix_weight_logs_date", "weight_logs", ["date"])
    _synced(
        "state_logs",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("states", sa.JSON(), nullable=False),
    )
    op.create_index("ix_state_logs_date", "state_logs", ["date"])
    _synced(
        "recommendations",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("meal_type", sa.String(16), nullable=False),
        sa.Column("candidates", sa.JSON(), nullable=False),
        sa.Column("engine", sa.String(128), nullable=False),
        sa.Column("scene", sa.JSON(), nullable=True),
    )
    op.create_index("ix_recommendations_date", "recommendations", ["date"])
    _synced(
        "feedback",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("recommendation_id", sa.String(36), nullable=True),
        sa.Column("recipe_id", sa.String(64), nullable=False),
        sa.Column("action", sa.String(16), nullable=False),
        sa.Column("reason", sa.String(255), nullable=True),
    )
    _synced(
        "consents",
        sa.Column("date", sa.DateTime(), nullable=False),
        sa.Column("item", sa.String(64), nullable=False),
        sa.Column("version", sa.String(32), nullable=False),
        sa.Column("granted", sa.Boolean(), nullable=False),
    )
    op.create_table(
        "model_routes",
        sa.Column("task", sa.String(32), primary_key=True),
        sa.Column("plan", sa.String(16), primary_key=True),
        sa.Column("primary", sa.String(128), nullable=False),
        sa.Column("fallback", sa.String(128), nullable=True),
        sa.Column("params", sa.JSON(), nullable=False),
        sa.Column("enabled", sa.Boolean(), nullable=False),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
    )
    op.create_table(
        "model_calls",
        sa.Column("id", sa.Integer(), primary_key=True, autoincrement=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("user_id", sa.String(36), nullable=True),
        sa.Column("task", sa.String(32), nullable=False),
        sa.Column("model", sa.String(128), nullable=False),
        sa.Column("input_tokens", sa.Integer(), nullable=False),
        sa.Column("output_tokens", sa.Integer(), nullable=False),
        sa.Column("cost_usd", sa.Float(), nullable=True),
        sa.Column("latency_ms", sa.Integer(), nullable=False),
        sa.Column("ok", sa.Boolean(), nullable=False),
        sa.Column("error", sa.Text(), nullable=True),
    )
    op.create_index("ix_model_calls_created_at", "model_calls", ["created_at"])
    op.create_index("ix_model_calls_user_id", "model_calls", ["user_id"])
    op.create_table(
        "usage_days",
        sa.Column("user_id", sa.String(36), _user_fk(), primary_key=True),
        sa.Column("day", sa.String(10), primary_key=True),
        sa.Column("requests", sa.Integer(), nullable=False),
    )


def downgrade() -> None:
    for name in ("usage_days", "model_calls", "model_routes", "consents", "feedback", "recommendations",
                 "state_logs", "weight_logs", "water_logs", "meal_items", "meal_logs", "profiles", "email_codes",
                 "refresh_tokens", "identities", "users"):
        op.drop_table(name)

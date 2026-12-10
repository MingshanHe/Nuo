"""数据表。对应开发规格里的“数据表”一节。

食物成分表和食谱库（规格里的 foods、recipes）目前随代码发布，见 app/data；
换成正式数据源并接入向量检索时再落到数据库里。
"""
import uuid
from datetime import datetime, timezone

from sqlalchemy import JSON, Boolean, DateTime, Float, ForeignKey, Index, Integer, String, Text, UniqueConstraint
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column
from sqlalchemy.types import TypeDecorator


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


def new_id() -> str:
    return str(uuid.uuid4())


class UTCDateTime(TypeDecorator):
    """统一按 UTC 存取。SQLite 不保存时区，读出来时补上。"""

    impl = DateTime
    cache_ok = True

    def process_bind_param(self, value, dialect):
        if value is None:
            return None
        if value.tzinfo is None:
            value = value.replace(tzinfo=timezone.utc)
        return value.astimezone(timezone.utc).replace(tzinfo=None)

    def process_result_value(self, value, dialect):
        if value is None:
            return None
        return value.replace(tzinfo=timezone.utc)


class Base(DeclarativeBase):
    pass


# ---------- 账户 ----------

class User(Base):
    __tablename__ = "users"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    region: Mapped[str] = mapped_column(String(16))
    # 账户类型：guest 或 free。是否付费看 paid_until，不改这一栏（游客也可以订阅）。
    plan: Mapped[str] = mapped_column(String(16), default="free")
    # 同步用的变更序号：这个用户的任何一条记录变了就加一。
    rev: Mapped[int] = mapped_column(Integer, default=0)
    # 订阅的到期时间，由 subscriptions 表算出来。为空或已过期表示没有订阅。
    paid_until: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)

    @property
    def tier(self) -> str:
        """用模型时按哪个套餐算：订阅有效时是 paid，否则是账户类型。"""
        if self.paid_until is not None and self.paid_until > utcnow():
            return "paid"
        return self.plan


class Identity(Base):
    """一个用户可以有多条登录身份：Apple、Google、邮箱、游客各占一行。"""

    __tablename__ = "identities"
    __table_args__ = (UniqueConstraint("provider", "subject"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    provider: Mapped[str] = mapped_column(String(16))
    subject: Mapped[str] = mapped_column(String(255))
    email: Mapped[str | None] = mapped_column(String(320), nullable=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    # Apple 登录时用授权码换来的刷新令牌。删除账户时用它向 Apple 撤销授权（审核条款 5.1.1(v)）。
    apple_refresh_token: Mapped[str | None] = mapped_column(Text, nullable=True)


class RefreshToken(Base):
    __tablename__ = "refresh_tokens"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    # 只存哈希，不存令牌本身。
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    expires_at: Mapped[datetime] = mapped_column(UTCDateTime)
    revoked_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)


class EmailCode(Base):
    __tablename__ = "email_codes"

    email: Mapped[str] = mapped_column(String(320), primary_key=True)
    code_hash: Mapped[str] = mapped_column(String(64))
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    expires_at: Mapped[datetime] = mapped_column(UTCDateTime)
    attempts: Mapped[int] = mapped_column(Integer, default=0)


# ---------- 画像 ----------

class Profile(Base):
    __tablename__ = "profiles"

    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    # 硬约束单独一列，规则校验只读这一列。
    constraints: Mapped[dict] = mapped_column(JSON, default=dict)
    taste: Mapped[dict] = mapped_column(JSON, default=dict)
    goals: Mapped[dict] = mapped_column(JSON, default=dict)
    # 身体信息属于健康信息，只有在用户单独同意后才保存。
    body: Mapped[dict] = mapped_column(JSON, default=dict)
    kitchen: Mapped[dict] = mapped_column(JSON, default=dict)
    onboarding_done: Mapped[bool] = mapped_column(Boolean, default=False)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    rev: Mapped[int] = mapped_column(Integer, default=0)


# ---------- 记录（都可以同步） ----------

class SyncedRecord:
    """客户端生成编号的记录。删除只打标记，好让别的设备也知道。"""

    user_id: Mapped[str] = mapped_column(String(36), primary_key=True)
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    # 客户端最后一次修改的时间，冲突时新的覆盖旧的。
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    deleted: Mapped[bool] = mapped_column(Boolean, default=False)
    rev: Mapped[int] = mapped_column(Integer, default=0, index=True)


class MealLog(SyncedRecord, Base):
    __tablename__ = "meal_logs"

    date: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    meal_type: Mapped[str] = mapped_column(String(16))
    # photo、manual、recipe
    source: Mapped[str] = mapped_column(String(16))
    photo_file: Mapped[str | None] = mapped_column(String(255), nullable=True)
    recipe_id: Mapped[str | None] = mapped_column(String(64), nullable=True)
    title: Mapped[str] = mapped_column(String(255), default="")
    # 以下由服务端按成分表算出，供统计用。
    kcal: Mapped[float] = mapped_column(Float, default=0)
    kcal_low: Mapped[int] = mapped_column(Integer, default=0)
    kcal_high: Mapped[int] = mapped_column(Integer, default=0)
    protein: Mapped[float] = mapped_column(Float, default=0)
    fat: Mapped[float] = mapped_column(Float, default=0)
    carbs: Mapped[float] = mapped_column(Float, default=0)


class MealItem(Base):
    __tablename__ = "meal_items"
    __table_args__ = (Index("ix_meal_items_meal", "user_id", "meal_id"),)

    pk: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    meal_id: Mapped[str] = mapped_column(String(36))
    position: Mapped[int] = mapped_column(Integer)
    item_id: Mapped[str] = mapped_column(String(36))
    food_id: Mapped[str] = mapped_column(String(64))
    name: Mapped[str] = mapped_column(String(255))
    grams: Mapped[float] = mapped_column(Float)
    method: Mapped[str] = mapped_column(String(16))
    oil_level: Mapped[str] = mapped_column(String(16))
    # 识别时的把握程度；手动记录为空。
    confidence: Mapped[float | None] = mapped_column(Float, nullable=True)
    # 用户改过的份量用来校正估算。
    user_edited: Mapped[bool] = mapped_column(Boolean, default=False)


class WaterLog(SyncedRecord, Base):
    __tablename__ = "water_logs"

    date: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    ml: Mapped[int] = mapped_column(Integer)
    drink: Mapped[str] = mapped_column(String(16))


class WeightLog(SyncedRecord, Base):
    __tablename__ = "weight_logs"

    date: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    kg: Mapped[float] = mapped_column(Float)
    from_health: Mapped[bool] = mapped_column(Boolean, default=False)


class StateLog(SyncedRecord, Base):
    __tablename__ = "state_logs"

    date: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    states: Mapped[list] = mapped_column(JSON, default=list)


class Recommendation(SyncedRecord, Base):
    __tablename__ = "recommendations"

    date: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    meal_type: Mapped[str] = mapped_column(String(16))
    candidates: Mapped[list] = mapped_column(JSON, default=list)
    # 给出方案的模型，或者 rules（规则兜底）、local-rules-v1（App 本机）。
    engine: Mapped[str] = mapped_column(String(128))
    # 服务端生成时的场景：状态、可用时间等。
    scene: Mapped[dict | None] = mapped_column(JSON, nullable=True)


class Feedback(SyncedRecord, Base):
    __tablename__ = "feedback"

    date: Mapped[datetime] = mapped_column(UTCDateTime)
    recommendation_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    recipe_id: Mapped[str] = mapped_column(String(64))
    action: Mapped[str] = mapped_column(String(16))
    reason: Mapped[str | None] = mapped_column(String(255), nullable=True)


class Consent(SyncedRecord, Base):
    __tablename__ = "consents"

    date: Mapped[datetime] = mapped_column(UTCDateTime)
    item: Mapped[str] = mapped_column(String(64))
    version: Mapped[str] = mapped_column(String(32))
    granted: Mapped[bool] = mapped_column(Boolean)


# ---------- 模型网关 ----------

class ModelRoute(Base):
    """路由表：每类任务、每个套餐对应一个主模型和一个备用模型。改一行，下一次请求就生效。"""

    __tablename__ = "model_routes"

    task: Mapped[str] = mapped_column(String(32), primary_key=True)
    plan: Mapped[str] = mapped_column(String(16), primary_key=True)
    # “提供方:模型名”
    primary: Mapped[str] = mapped_column(String(128))
    fallback: Mapped[str | None] = mapped_column(String(128), nullable=True)
    params: Mapped[dict] = mapped_column(JSON, default=dict)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, onupdate=utcnow)


class ModelCall(Base):
    """每次模型调用一行，用于用量和成本统计。"""

    __tablename__ = "model_calls"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, index=True)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    task: Mapped[str] = mapped_column(String(32))
    model: Mapped[str] = mapped_column(String(128))
    input_tokens: Mapped[int] = mapped_column(Integer, default=0)
    output_tokens: Mapped[int] = mapped_column(Integer, default=0)
    # 没有登记价格的模型留空。
    cost_usd: Mapped[float | None] = mapped_column(Float, nullable=True)
    latency_ms: Mapped[int] = mapped_column(Integer, default=0)
    ok: Mapped[bool] = mapped_column(Boolean, default=True)
    error: Mapped[str | None] = mapped_column(Text, nullable=True)


class UsageDay(Base):
    """每日限额的计数。"""

    __tablename__ = "usage_days"

    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    day: Mapped[str] = mapped_column(String(10), primary_key=True)
    requests: Mapped[int] = mapped_column(Integer, default=0)


class ActivityDay(Base):
    """某个账户在某一天（UTC）用过 App。只用来算留存，不记录做了什么。"""

    __tablename__ = "activity_days"

    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    day: Mapped[str] = mapped_column(String(10), primary_key=True, index=True)


class RateBucket(Base):
    """按时间段计数的限流，例如同一个网络地址每小时新建游客账号的数量。地址只存哈希。"""

    __tablename__ = "rate_buckets"

    bucket: Mapped[str] = mapped_column(String(64), primary_key=True)
    period: Mapped[str] = mapped_column(String(32), primary_key=True)
    hits: Mapped[int] = mapped_column(Integer, default=0)


class PlaceRating(Base):
    """用户给一家店的评分。按地图条款只存店铺编号，不存店名和坐标。"""

    __tablename__ = "place_ratings"

    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    # apple 或 google。两家的店铺编号不通用，评分分开算。
    source: Mapped[str] = mapped_column(String(16), primary_key=True)
    place_id: Mapped[str] = mapped_column(String(255), primary_key=True)
    stars: Mapped[int] = mapped_column(Integer)
    tags: Mapped[list] = mapped_column(JSON, default=list)
    # 后台作废了这个账户的评分时为真：不再计入平均分，本人仍然看得到。
    voided: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)

    __table_args__ = (Index("ix_place_ratings_place", "source", "place_id"),)


class PlaceReport(Base):
    """“这家店的信息有问题”的举报。"""

    __tablename__ = "place_reports"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    source: Mapped[str] = mapped_column(String(16))
    place_id: Mapped[str] = mapped_column(String(255))
    reason: Mapped[str] = mapped_column(String(32))
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, index=True)


class Subscription(Base):
    """App Store 的自动续期订阅。一个订阅（原始交易编号）只属于一个账户，恢复购买时转到当前账户。"""

    __tablename__ = "subscriptions"

    original_transaction_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    product_id: Mapped[str] = mapped_column(String(128))
    # Sandbox 或 Production
    environment: Mapped[str] = mapped_column(String(16))
    expires_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    revoked: Mapped[bool] = mapped_column(Boolean, default=False)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)


class AppFeedback(Base):
    """“我 › 意见反馈”里写的意见。只有文字和 App 版本，不附带记录和画像。"""

    __tablename__ = "app_feedback"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    text: Mapped[str] = mapped_column(Text)
    app_version: Mapped[str] = mapped_column(String(32), default="")
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, index=True)


SYNCED_TABLES = (MealLog, WaterLog, WeightLog, StateLog, Recommendation, Feedback, Consent)
USER_TABLES = (*SYNCED_TABLES, MealItem, Profile, UsageDay, ActivityDay, PlaceRating, PlaceReport,
               Subscription, AppFeedback, RefreshToken, Identity)

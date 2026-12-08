"""用户数据的读写：画像、各类记录、同步、每日汇总。接口和 Agent 工具都走这里。"""
from collections.abc import Callable
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone

from pydantic import BaseModel
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from app import schemas as s
from app.config import CONSENT_HEALTH
from app.db import models as m
from app.rules.catalog import Catalog
from app.rules.nutrition import items_nutrients, kcal_range, water_nutrients
from app.rules.summary import DaySummary, day_bounds, local_day, local_hour

PULL_LIMIT = 500


def lock_user(db: Session, user_id: str) -> m.User:
    """同一个用户的写入排队进行，变更序号才不会重复。"""
    return db.scalars(select(m.User).where(m.User.id == user_id).with_for_update()).one()


def next_rev(user: m.User) -> int:
    user.rev += 1
    return user.rev


# ---------- 同意 ----------

def health_consent_granted(db: Session, user_id: str) -> bool:
    """健康信息的单独同意：以最近一条为准。"""
    row = db.scalars(
        select(m.Consent)
        .where(m.Consent.user_id == user_id, m.Consent.item == CONSENT_HEALTH, m.Consent.deleted.is_(False))
        .order_by(m.Consent.date.desc())
        .limit(1)
    ).first()
    return bool(row and row.granted)


def clear_health_data(db: Session, user: m.User) -> None:
    """撤回同意后，清掉身体信息和状态标签。"""
    profile = db.get(m.Profile, user.id)
    if profile is not None and profile.body:
        profile.body = {}
        profile.rev = next_rev(user)
    now = datetime.now(timezone.utc)
    for row in db.scalars(select(m.StateLog).where(m.StateLog.user_id == user.id, m.StateLog.deleted.is_(False))):
        row.deleted = True
        row.states = []
        row.updated_at = now
        row.rev = next_rev(user)


# ---------- 画像 ----------

def load_profile(db: Session, user_id: str) -> s.Profile:
    row = db.get(m.Profile, user_id)
    if row is None:
        return s.Profile()
    return s.Profile.model_validate({
        "constraints": row.constraints or {}, "taste": row.taste or {}, "goals": row.goals or {},
        "body": row.body or {}, "kitchen": row.kitchen or {}, "onboarding_done": row.onboarding_done,
    })


def profile_envelope(db: Session, user_id: str) -> s.ProfileEnvelope | None:
    row = db.get(m.Profile, user_id)
    if row is None:
        return None
    return s.ProfileEnvelope(value=load_profile(db, user_id), updated_at=row.updated_at)


def save_profile(db: Session, user: m.User, profile: s.Profile, updated_at: datetime, force: bool = False) -> bool:
    """保存画像。服务端已有更新的版本时不覆盖，返回 False。"""
    row = db.get(m.Profile, user.id)
    if row is not None and not force and row.updated_at > updated_at:
        return False
    if row is None:
        row = m.Profile(user_id=user.id)
        db.add(row)
    # 没有单独同意时不保存身体信息。
    body = profile.body if health_consent_granted(db, user.id) else s.BodyInfo()
    dump = lambda model: model.model_dump(mode="json", by_alias=True)  # noqa: E731
    row.constraints = dump(profile.constraints)
    row.taste = dump(profile.taste)
    row.goals = dump(profile.goals)
    row.body = dump(body)
    row.kitchen = dump(profile.kitchen)
    row.onboarding_done = profile.onboarding_done
    row.updated_at = updated_at
    row.rev = next_rev(user)
    return True


# ---------- 各类记录 ----------

@dataclass
class Kind:
    name: str
    table: type
    schema: type[BaseModel]
    write: Callable[[Session, object, BaseModel, Catalog], None]
    read: Callable[[Session, list], dict[str, BaseModel]]


def _write_meal(db: Session, row: m.MealLog, value: s.Meal, catalog: Catalog) -> None:
    row.date, row.meal_type, row.source = value.date, value.meal_type, value.source
    row.photo_file, row.recipe_id, row.title = value.photo_file, value.recipe_id, value.title
    nutrients = items_nutrients(value.items, catalog)
    row.kcal, row.protein, row.fat, row.carbs = nutrients.kcal, nutrients.protein, nutrients.fat, nutrients.carbs
    row.kcal_low, row.kcal_high = kcal_range(nutrients.kcal)
    db.execute(delete(m.MealItem).where(m.MealItem.user_id == row.user_id, m.MealItem.meal_id == row.id))
    for position, item in enumerate(value.items):
        db.add(m.MealItem(
            user_id=row.user_id, meal_id=row.id, position=position, item_id=str(item.id), food_id=item.food_id,
            name=item.name, grams=item.grams, method=item.method, oil_level=item.oil_level,
            confidence=item.confidence, user_edited=item.user_edited,
        ))


def _read_meals(db: Session, rows: list[m.MealLog]) -> dict[str, s.Meal]:
    if not rows:
        return {}
    user_id = rows[0].user_id
    items: dict[str, list[m.MealItem]] = {}
    query = (
        select(m.MealItem)
        .where(m.MealItem.user_id == user_id, m.MealItem.meal_id.in_([row.id for row in rows]))
        .order_by(m.MealItem.meal_id, m.MealItem.position)
    )
    for item in db.scalars(query):
        items.setdefault(item.meal_id, []).append(item)
    return {
        row.id: s.Meal(
            id=row.id, date=row.date, meal_type=row.meal_type, source=row.source, photo_file=row.photo_file,
            recipe_id=row.recipe_id, title=row.title,
            items=[
                s.MealItem(id=i.item_id, food_id=i.food_id, name=i.name, grams=i.grams, method=i.method,
                           oil_level=i.oil_level, confidence=i.confidence, user_edited=i.user_edited)
                for i in items.get(row.id, [])
            ],
        )
        for row in rows
    }


def _simple(fields: tuple[str, ...], schema: type[BaseModel]):
    """字段一一对应的记录。"""

    def write(db: Session, row, value: BaseModel, catalog: Catalog) -> None:
        for name in fields:
            data = getattr(value, name)
            if isinstance(data, list):
                data = [item.model_dump(mode="json", by_alias=True) if isinstance(item, BaseModel) else item
                        for item in data]
            setattr(row, name, str(data) if name.endswith("_id") and data is not None else data)

    def read(db: Session, rows: list) -> dict[str, BaseModel]:
        return {row.id: schema.model_validate({"id": row.id, **{name: getattr(row, name) for name in fields}})
                for row in rows}

    return write, read


KINDS: dict[str, Kind] = {
    "meals": Kind("meals", m.MealLog, s.Meal, _write_meal, _read_meals),
    "waters": Kind("waters", m.WaterLog, s.Water, *_simple(("date", "ml", "drink"), s.Water)),
    "weights": Kind("weights", m.WeightLog, s.Weight, *_simple(("date", "kg", "from_health"), s.Weight)),
    "states": Kind("states", m.StateLog, s.StateRecord, *_simple(("date", "states"), s.StateRecord)),
    "recommendations": Kind(
        "recommendations", m.Recommendation, s.RecommendationRecord,
        *_simple(("date", "meal_type", "candidates", "engine"), s.RecommendationRecord)),
    "feedback": Kind(
        "feedback", m.Feedback, s.FeedbackRecord,
        *_simple(("date", "recommendation_id", "recipe_id", "action", "reason"), s.FeedbackRecord)),
    "consents": Kind("consents", m.Consent, s.ConsentRecord,
                     *_simple(("date", "item", "version", "granted"), s.ConsentRecord)),
}

# 先处理同意：它决定身体信息和状态标签能不能保存。
APPLY_ORDER = ("consents", "meals", "waters", "weights", "states", "recommendations", "feedback")


def apply_changes(db: Session, user: m.User, kind_name: str, changes: list[s.Change], catalog: Catalog) -> set[str]:
    """写入一批变更，返回被接受的记录编号。同一条记录以修改时间新的为准。"""
    kind = KINDS[kind_name]
    accepted: set[str] = set()
    for change in changes:
        record_id = str(change.id)
        deleted = change.deleted or change.value is None
        if kind_name == "states" and not deleted and not health_consent_granted(db, user.id):
            # 没有单独同意时不保存状态标签。
            continue
        row = db.get(kind.table, (user.id, record_id))
        if row is not None and row.updated_at > change.updated_at:
            continue
        is_new = row is None
        if is_new:
            row = kind.table(user_id=user.id, id=record_id)
            if deleted:
                # 服务端本来就没有，记一条删除标记即可。
                _blank(kind_name, row, change.updated_at)
        if not deleted:
            kind.write(db, row, change.value, catalog)
        elif kind_name == "meals":
            db.execute(delete(m.MealItem).where(m.MealItem.user_id == user.id, m.MealItem.meal_id == record_id))
        row.deleted = deleted
        row.updated_at = change.updated_at
        row.rev = next_rev(user)
        if is_new:
            db.add(row)
        # 立刻落库：同一批里再出现这条记录时能查到。
        db.flush()
        accepted.add(record_id)
        if kind_name == "consents" and not deleted and change.value.item == CONSENT_HEALTH:
            db.flush()
            if not health_consent_granted(db, user.id):
                clear_health_data(db, user)
    db.flush()
    return accepted


def _blank(kind_name: str, row, moment: datetime) -> None:
    """删除标记也要满足非空列。"""
    defaults: dict[str, dict] = {
        "meals": {"date": moment, "meal_type": "snack", "source": "manual"},
        "waters": {"date": moment, "ml": 0, "drink": "water"},
        "weights": {"date": moment, "kg": 0.0},
        "states": {"date": moment, "states": []},
        "recommendations": {"date": moment, "meal_type": "snack", "candidates": [], "engine": ""},
        "feedback": {"date": moment, "recipe_id": "", "action": "skipped"},
        "consents": {"date": moment, "item": "", "version": "", "granted": False},
    }
    for name, value in defaults[kind_name].items():
        setattr(row, name, value)


def upsert_one(db: Session, user: m.User, kind_name: str, value: BaseModel, catalog: Catalog) -> None:
    """单条写入的接口（POST /meals、POST /water 等）用。"""
    change = s.Change(id=value.id, updated_at=datetime.now(timezone.utc), value=value)
    apply_changes(db, user, kind_name, [change], catalog)


def delete_one(db: Session, user: m.User, kind_name: str, record_id: str, catalog: Catalog) -> None:
    change = s.Change(id=record_id, updated_at=datetime.now(timezone.utc), deleted=True)
    apply_changes(db, user, kind_name, [change], catalog)


def changes_since(db: Session, user: m.User, since: int, skip: dict[str, set[str]]) -> tuple[s.ChangeSet, int, bool]:
    """取出 since 之后的变更。一次取不完时返回 more=True 和取到哪里的序号。"""
    rows_by_kind: dict[str, list] = {}
    cutoff = user.rev
    more = False
    for name, kind in KINDS.items():
        rows = list(db.scalars(
            select(kind.table)
            .where(kind.table.user_id == user.id, kind.table.rev > since)
            .order_by(kind.table.rev)
            .limit(PULL_LIMIT + 1)
        ))
        if len(rows) > PULL_LIMIT:
            more = True
            cutoff = min(cutoff, rows[PULL_LIMIT - 1].rev)
        rows_by_kind[name] = rows

    result: dict[str, list[s.Change]] = {}
    for name, kind in KINDS.items():
        rows = [row for row in rows_by_kind[name] if row.rev <= cutoff and row.id not in skip.get(name, set())]
        values = kind.read(db, [row for row in rows if not row.deleted])
        result[name] = [
            s.Change[kind.schema](id=row.id, updated_at=row.updated_at, deleted=row.deleted, value=values.get(row.id))
            for row in rows
        ]
    return s.ChangeSet(**result), cutoff, more


def current_versions(db: Session, user: m.User, kind_name: str, ids: set[str]) -> list[s.Change]:
    """这些记录在云端现在的样子。客户端推上来的改动被拒绝时，用它把云端的版本带回去。"""
    kind = KINDS[kind_name]
    rows = [row for record_id in sorted(ids) if (row := db.get(kind.table, (user.id, record_id))) is not None]
    values = kind.read(db, [row for row in rows if not row.deleted])
    return [
        s.Change[kind.schema](id=row.id, updated_at=row.updated_at, deleted=row.deleted, value=values.get(row.id))
        for row in rows
    ]


# ---------- 查询与汇总 ----------

def meals_between(db: Session, user_id: str, start: datetime, end: datetime) -> list[tuple[m.MealLog, s.Meal]]:
    rows = list(db.scalars(
        select(m.MealLog)
        .where(m.MealLog.user_id == user_id, m.MealLog.deleted.is_(False), m.MealLog.date >= start,
               m.MealLog.date < end)
        .order_by(m.MealLog.date)
    ))
    values = _read_meals(db, rows)
    return [(row, values[row.id]) for row in rows]


def waters_between(db: Session, user_id: str, start: datetime, end: datetime) -> list[m.WaterLog]:
    return list(db.scalars(
        select(m.WaterLog)
        .where(m.WaterLog.user_id == user_id, m.WaterLog.deleted.is_(False), m.WaterLog.date >= start,
               m.WaterLog.date < end)
        .order_by(m.WaterLog.date)
    ))


def states_between(db: Session, user_id: str, start: datetime, end: datetime) -> list[m.StateLog]:
    return list(db.scalars(
        select(m.StateLog)
        .where(m.StateLog.user_id == user_id, m.StateLog.deleted.is_(False), m.StateLog.date >= start,
               m.StateLog.date < end)
        .order_by(m.StateLog.date)
    ))


def weights_between(db: Session, user_id: str, start: datetime, end: datetime) -> list[m.WeightLog]:
    return list(db.scalars(
        select(m.WeightLog)
        .where(m.WeightLog.user_id == user_id, m.WeightLog.deleted.is_(False), m.WeightLog.date >= start,
               m.WeightLog.date < end)
        .order_by(m.WeightLog.date)
    ))


def current_states(db: Session, user_id: str, day: date, tz_offset_minutes: int) -> list[str]:
    """当天最近一次点选的状态。"""
    start, end = day_bounds(day, tz_offset_minutes)
    rows = states_between(db, user_id, start, end)
    return list(rows[-1].states) if rows else []


def recent_recipe_ids(db: Session, user_id: str, now: datetime, days: int = 3) -> set[str]:
    rows = db.scalars(
        select(m.MealLog.recipe_id)
        .where(m.MealLog.user_id == user_id, m.MealLog.deleted.is_(False), m.MealLog.recipe_id.is_not(None),
               m.MealLog.date >= now - timedelta(days=days))
    )
    return {recipe_id for recipe_id in rows if recipe_id}


def day_summaries(db: Session, user_id: str, first: date, last: date, tz_offset_minutes: int) -> list[DaySummary]:
    """从 first 到 last（含）每天一条，按时间正序。"""
    start, _ = day_bounds(first, tz_offset_minutes)
    _, end = day_bounds(last, tz_offset_minutes)
    days = {first + timedelta(days=offset): DaySummary(first + timedelta(days=offset))
            for offset in range((last - first).days + 1)}
    for row, _meal in meals_between(db, user_id, start, end):
        summary = days.get(local_day(row.date, tz_offset_minutes))
        if summary is None:
            continue
        summary.intake = summary.intake.plus(s.Nutrients(kcal=row.kcal, protein=row.protein, fat=row.fat,
                                                         carbs=row.carbs))
        summary.meal_count += 1
        if row.meal_type == "dinner" and (summary.last_dinner_at is None or row.date > summary.last_dinner_at):
            summary.last_dinner_at = row.date
            summary.last_dinner_hour = local_hour(row.date, tz_offset_minutes)
    for water in waters_between(db, user_id, start, end):
        summary = days.get(local_day(water.date, tz_offset_minutes))
        if summary is None:
            continue
        summary.water_ml += water.ml
        summary.intake = summary.intake.plus(water_nutrients(water.ml, water.drink))
    return [days[key] for key in sorted(days)]


def delete_user(db: Session, user_id: str) -> None:
    """删除账户：清除这个用户在云端的全部数据。"""
    for table in m.USER_TABLES:
        db.execute(delete(table).where(table.user_id == user_id))
    # 用量记录保留，但不再能对应到人。
    db.execute(m.ModelCall.__table__.update().where(m.ModelCall.user_id == user_id).values(user_id=None))
    db.execute(delete(m.User).where(m.User.id == user_id))

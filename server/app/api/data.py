"""画像、记录、时间线和同步。这些接口不调用模型。"""
from datetime import date, datetime, timedelta, timezone
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, HTTPException, Query

from app import records
from app import schemas as s
from app.api.deps import CurrentUser, Db, State, TzOffset
from app.db import models as m
from app.rules.nutrition import items_nutrients, kcal_range, water_nutrients
from app.rules.summary import day_bounds, local_day

router = APIRouter()

EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
MAX_TIMELINE_DAYS = 62


# ---------- 画像 ----------

@router.get("/profile")
def get_profile(user: CurrentUser, db: Db) -> s.ProfileEnvelope:
    return records.profile_envelope(db, user.id) or s.ProfileEnvelope(value=s.Profile(), updated_at=EPOCH)


@router.put("/profile")
def put_profile(body: s.ProfileEnvelope, user: CurrentUser, db: Db) -> s.ProfileEnvelope:
    """保存画像。云端已有更新的版本时不覆盖，返回云端的那一份。"""
    locked = records.lock_user(db, user.id)
    records.save_profile(db, locked, body.value, body.updated_at)
    db.commit()
    return records.profile_envelope(db, user.id)


# ---------- 饮食与饮水 ----------

class MealView(s.ApiModel):
    meal: s.Meal
    # 由服务端按成分表算出，含默认计入的烹调用油。
    nutrients: s.Nutrients
    kcal_low: int
    kcal_high: int
    # 成分表里找不到的食物，不计入合计。
    unknown_food_ids: list[str] = []


def _meal_view(meal: s.Meal, catalog) -> MealView:
    nutrients = items_nutrients(meal.items, catalog)
    low, high = kcal_range(nutrients.kcal)
    unknown = [item.food_id for item in meal.items if catalog.food(item.food_id) is None]
    return MealView(meal=meal, nutrients=nutrients, kcal_low=low, kcal_high=high, unknown_food_ids=unknown)


@router.post("/meals")
def post_meal(body: s.Meal, user: CurrentUser, db: Db, state: State) -> MealView:
    """记录一餐，或者修改已有的一餐（编号相同）。拍照识别的草稿由用户确认后也走这里。"""
    locked = records.lock_user(db, user.id)
    records.upsert_one(db, locked, "meals", body, state.catalog)
    db.commit()
    return _meal_view(body, state.catalog)


@router.delete("/meals/{meal_id}", status_code=204)
def delete_meal(meal_id: UUID, user: CurrentUser, db: Db, state: State) -> None:
    locked = records.lock_user(db, user.id)
    records.delete_one(db, locked, "meals", str(meal_id), state.catalog)
    db.commit()


class WaterView(s.ApiModel):
    water: s.Water
    # 这一天（按用户的本地日期）的合计和目标。
    total_ml: int
    target_ml: int


@router.post("/water")
def post_water(body: s.Water, user: CurrentUser, db: Db, state: State, tz: TzOffset = 0) -> WaterView:
    locked = records.lock_user(db, user.id)
    records.upsert_one(db, locked, "waters", body, state.catalog)
    db.commit()
    start, end = day_bounds(local_day(body.date, tz), tz)
    total = sum(row.ml for row in records.waters_between(db, user.id, start, end))
    return WaterView(water=body, total_ml=total, target_ml=records.load_profile(db, user.id).goals.water_target_ml)


@router.delete("/water/{water_id}", status_code=204)
def delete_water(water_id: UUID, user: CurrentUser, db: Db, state: State) -> None:
    locked = records.lock_user(db, user.id)
    records.delete_one(db, locked, "waters", str(water_id), state.catalog)
    db.commit()


@router.post("/feedback", status_code=204)
def post_feedback(body: s.FeedbackRecord, user: CurrentUser, db: Db, state: State) -> None:
    """采纳、跳过、不喜欢。用于调整之后的推荐。"""
    locked = records.lock_user(db, user.id)
    records.upsert_one(db, locked, "feedback", body, state.catalog)
    db.commit()


# ---------- 时间线 ----------

class TimelineDay(s.ApiModel):
    day: date
    intake: s.Nutrients
    water_ml: int
    meals: list[MealView]
    waters: list[s.Water]
    states: list[s.BodyState]


class Timeline(s.ApiModel):
    days: list[TimelineDay]
    weights: list[s.Weight]


@router.get("/timeline")
def timeline(
    user: CurrentUser, db: Db, state: State,
    first: Annotated[date, Query(alias="from")],
    last: Annotated[date, Query(alias="to")],
    tz: TzOffset = 0,
) -> Timeline:
    if last < first or (last - first).days >= MAX_TIMELINE_DAYS:
        raise HTTPException(422, f"时间范围要在 {MAX_TIMELINE_DAYS} 天以内")
    start, _ = day_bounds(first, tz)
    _, end = day_bounds(last, tz)
    days = {first + timedelta(days=offset): TimelineDay(day=first + timedelta(days=offset), intake=s.Nutrients(),
                                                        water_ml=0, meals=[], waters=[], states=[])
            for offset in range((last - first).days + 1)}
    for row, meal in records.meals_between(db, user.id, start, end):
        entry = days.get(local_day(row.date, tz))
        if entry is None:
            continue
        view = _meal_view(meal, state.catalog)
        entry.meals.append(view)
        entry.intake = entry.intake.plus(view.nutrients)
    for row in records.waters_between(db, user.id, start, end):
        entry = days.get(local_day(row.date, tz))
        if entry is None:
            continue
        entry.waters.append(s.Water(id=row.id, date=row.date, ml=row.ml, drink=row.drink))
        entry.water_ml += row.ml
        entry.intake = entry.intake.plus(water_nutrients(row.ml, row.drink))
    for row in records.states_between(db, user.id, start, end):
        entry = days.get(local_day(row.date, tz))
        if entry is not None:
            # 一天里以最近一次点选的为准。
            entry.states = list(row.states)
    weights = [s.Weight(id=row.id, date=row.date, kg=row.kg, from_health=row.from_health)
               for row in records.weights_between(db, user.id, start, end)]
    return Timeline(days=[days[key] for key in sorted(days)], weights=weights)


# ---------- 同步 ----------

@router.post("/sync")
def sync(body: s.SyncRequest, user: CurrentUser, db: Db, state: State) -> s.SyncResponse:
    """上传本机的改动，取回 since 之后云端的改动。

    数据先写在手机上，这里只负责在设备之间对齐：同一条记录以修改时间新的为准，删除用标记传播。
    """
    locked = records.lock_user(db, user.id)
    accepted: dict[str, set[str]] = {}
    for name in records.APPLY_ORDER:
        accepted[name] = records.apply_changes(db, locked, name, getattr(body.changes, name), state.catalog)

    profile_accepted = False
    if body.profile is not None:
        profile_accepted = records.save_profile(db, locked, body.profile.value, body.profile.updated_at)
    db.flush()

    changes, cursor, more = records.changes_since(db, locked, body.since, accepted)
    # 云端有更新的版本、所以没被接受的改动：把云端的版本带回去，两边才不会各执一词。
    for name in records.APPLY_ORDER:
        rejected = {str(change.id) for change in getattr(body.changes, name)} - accepted[name]
        if rejected:
            listed = getattr(changes, name)
            present = {str(change.id) for change in listed}
            listed.extend(change for change in records.current_versions(db, locked, name, rejected)
                          if str(change.id) not in present)
    profile = None
    row = db.get(m.Profile, user.id)
    if row is not None and row.rev > body.since and not profile_accepted:
        profile = records.profile_envelope(db, user.id)
    db.commit()
    return s.SyncResponse(cursor=cursor, changes=changes, profile=profile, more=more)


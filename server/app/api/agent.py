"""调用模型的接口：今天吃什么、做菜问答、拍照识别、每周回顾。

每个接口先扣当天的限额，再调用模型；模型的输出都要先过代码校验才会返回。
"""
import json
import logging
import uuid
from collections.abc import Iterator
from datetime import datetime, timezone
from typing import Annotated

from fastapi import APIRouter, File, Header, HTTPException, Query, UploadFile
from fastapi.responses import StreamingResponse
from pydantic import Field

from app import records
from app import schemas as s
from app.agent.cook import run_cook_qa
from app.agent.decide import DecideOutcome, run_decide
from app.agent.eatout import EatOutPlace, run_eat_out
from app.agent.vision import PhotoDraft, detect_image, run_photo
from app.agent.weekly import WeeklyOutcome, rule_sentences, run_weekly
from app.api.deps import AppState, CurrentUser, Db, State, TzOffset
from app.config import TASK_COOK_QA, TASK_DECIDE, TASK_VISION_FOOD, TASK_WEEKLY_REVIEW
from app.db import models as m
from app.gateway.types import ImagePart, QuotaExceeded, TaskUnavailable
from app.rules import recommend
from app.rules.dish_guide import get_guide
from app.rules.summary import local_day, local_hour

router = APIRouter()
log = logging.getLogger("nuo.agent")


def suggested_meal_type(hour: int) -> str:
    """没有指定餐次时按用户当地的钟点推断。与 iOS 端 MealType.suggested 相同。"""
    if 4 <= hour < 10:
        return "breakfast"
    if 10 <= hour < 15:
        return "lunch"
    if 17 <= hour < 21:
        return "dinner"
    return "snack"


# ---------- 今天吃什么 ----------

class DecideRequest(s.ApiModel):
    meal_type: s.MealType | None = None
    minutes_available: int | None = Field(default=None, ge=5, le=480)
    max_spicy: int | None = Field(default=None, ge=0, le=3)
    # 这一次的状态标签；不传时用当天最近一次记录的。没有健康信息的单独同意时不使用。
    states: list[s.BodyState] | None = None
    # “换一批”时带上已经看过的食谱。
    excluded_recipe_ids: list[str] = Field(default=[], max_length=80)
    reroll_reason: str | None = Field(default=None, max_length=40)
    tz_offset_minutes: int = Field(default=0, ge=-720, le=840)


class DecideResponse(s.ApiModel):
    recommendation_id: uuid.UUID
    date: s.Timestamp
    meal_type: s.MealType
    candidates: list[s.Candidate]
    # 给出方案的模型；全部由规则给出时是 rules。
    engine: str
    # 为真时界面要标明“AI 生成”。
    ai_generated: bool
    # 今天的模型请求次数用完了，这一次由规则给出。
    limited: bool = False


def _decide_context(db, user: m.User, body: DecideRequest, now: datetime) -> recommend.DecideContext:
    tz = body.tz_offset_minutes
    day = local_day(now, tz)
    states: list[str] = []
    if records.health_consent_granted(db, user.id):
        states = list(body.states) if body.states is not None else records.current_states(db, user.id, day, tz)
    return recommend.DecideContext(
        profile=records.load_profile(db, user.id),
        meal_type=body.meal_type or suggested_meal_type(local_hour(now, tz)),
        now=now,
        states=states,
        minutes_available=body.minutes_available,
        max_spicy=body.max_spicy,
        eaten_today=records.day_summaries(db, user.id, day, day, tz)[0].intake,
        recent_recipe_ids=records.recent_recipe_ids(db, user.id, now),
        excluded_recipe_ids=set(body.excluded_recipe_ids),
    )


def _decide(state: AppState, db, user: m.User, body: DecideRequest, use_model: bool, limited: bool) -> DecideResponse:
    now = datetime.now(timezone.utc).replace(microsecond=0)
    ctx = _decide_context(db, user, body, now)
    outcome: DecideOutcome = run_decide(state.gateway, db, user, ctx, state.catalog, body.tz_offset_minutes,
                                        body.reroll_reason, use_model=use_model)
    if outcome.rejected:
        # 只记数量：拦下的原因里有用户的忌口和饮食内容，不写进日志。
        log.info("decide 校验拦下 %d 项", len(outcome.rejected))
    response = DecideResponse(recommendation_id=uuid.uuid4(), date=now, meal_type=ctx.meal_type,
                              candidates=outcome.candidates, engine=outcome.engine,
                              ai_generated=outcome.ai_generated, limited=limited)
    if outcome.candidates:
        locked = records.lock_user(db, user.id)
        record = s.RecommendationRecord(id=response.recommendation_id, date=now, meal_type=ctx.meal_type,
                                        candidates=outcome.candidates, engine=outcome.engine)
        records.upsert_one(db, locked, "recommendations", record, state.catalog)
        row = db.get(m.Recommendation, (user.id, str(response.recommendation_id)))
        row.scene = {"states": ctx.states, "minutesAvailable": ctx.minutes_available, "maxSpicy": ctx.max_spicy,
                     "rerollReason": body.reroll_reason, "rejected": len(outcome.rejected)}
        db.commit()
    return response


def _event(name: str, payload: dict) -> str:
    return f"event: {name}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"


def _decide_stream(state: AppState, user_id: str, body: DecideRequest, use_model: bool,
                   limited: bool) -> Iterator[str]:
    """按事件流返回：先报状态，再一个一个给方案，最后给出记录编号。"""
    yield _event("status", {"text": "正在看你今天的记录…"})
    try:
        # 流在接口函数返回之后才开始发送，所以这里自己开一个数据库会话。
        with state.database.sessions() as db:
            user = db.get(m.User, user_id)
            if user is None:
                yield _event("error", {"message": "账户不存在"})
                return
            response = _decide(state, db, user, body, use_model, limited)
    except Exception:  # noqa: BLE001 —— 流已经开始，只能用事件把错误告诉客户端。
        log.exception("decide 失败")
        yield _event("error", {"message": "这次没能给出方案，请稍后再试"})
        return
    for candidate in response.candidates:
        yield _event("candidate", candidate.model_dump(mode="json", by_alias=True))
    yield _event("done", response.model_dump(mode="json", by_alias=True, exclude={"candidates"}))


@router.post("/decide", response_model=DecideResponse)
def decide(body: DecideRequest, user: CurrentUser, db: Db, state: State,
           accept: Annotated[str | None, Header()] = None):
    """给出三个可以直接照做的方案。

    默认按事件流（text/event-stream）返回：status、candidate（每个方案一条）、done。
    请求头带 Accept: application/json 时一次返回全部。
    """
    # 模型请求次数用完时不报错，改由规则给出方案。
    use_model = state.gateway.available(db, TASK_DECIDE, user.tier)
    limited = False
    if use_model:
        try:
            state.gateway.charge(db, user)
        except QuotaExceeded:
            use_model, limited = False, True
    if accept and "application/json" in accept and "text/event-stream" not in accept:
        return _decide(state, db, user, body, use_model, limited)
    return StreamingResponse(_decide_stream(state, user.id, body, use_model, limited), media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


# ---------- 做菜问答 ----------

class CookAskRequest(s.ApiModel):
    recipe_id: str = Field(max_length=64)
    step_index: int = Field(default=0, ge=0, le=60)
    servings: float = Field(default=1, gt=0, le=12)
    question: str = Field(min_length=1, max_length=300)


class CookAskResponse(s.ApiModel):
    answer: str
    engine: str
    ai_generated: bool


@router.post("/cook/ask")
def cook_ask(body: CookAskRequest, user: CurrentUser, db: Db, state: State) -> CookAskResponse:
    """做菜途中的提问：能不能替换、火候怎么判断。回答同样要过忌口校验。"""
    recipe = state.catalog.recipe(body.recipe_id)
    if recipe is None:
        raise HTTPException(404, "没有这道食谱")
    if not state.gateway.available(db, TASK_COOK_QA, user.tier):
        raise TaskUnavailable(TASK_COOK_QA)
    state.gateway.charge(db, user)
    outcome = run_cook_qa(state.gateway, db, user, recipe, min(body.step_index, max(len(recipe.steps) - 1, 0)),
                          body.servings, body.question.strip(), records.load_profile(db, user.id), state.catalog)
    return CookAskResponse(answer=outcome.answer, engine=outcome.engine, ai_generated=outcome.ai_generated)


# ---------- 出去吃 ----------

class EatOutPlaceBody(s.ApiModel):
    # App 自己起的编号，例如 p1。不传店名和坐标。
    key: str = Field(min_length=1, max_length=16, pattern=r"^[A-Za-z0-9_-]+$")
    cuisine: str = Field(max_length=32)
    distance_meters: int = Field(ge=0, le=50_000)
    dish_ids: list[str] = Field(min_length=1, max_length=4)


class EatOutRequest(s.ApiModel):
    meal_type: s.MealType | None = None
    places: list[EatOutPlaceBody] = Field(min_length=1, max_length=6)
    tz_offset_minutes: int = Field(default=0, ge=-720, le=840)


class EatOutResponse(s.ApiModel):
    # key → 理由。没有通过复核的店不在里面，App 用自己按规则写的理由。
    reasons: dict[str, str]
    engine: str
    ai_generated: bool


@router.post("/eatout/reasons")
def eat_out_reasons(body: EatOutRequest, user: CurrentUser, db: Db, state: State) -> EatOutResponse:
    """出去吃：给 App 选好的店各写一句理由。菜式先按用户的忌口复查一遍。"""
    guide = get_guide()
    profile = records.load_profile(db, user.id)
    places = []
    for item in body.places:
        if item.cuisine not in guide.cuisines:
            continue
        dishes = [d for dish_id in dict.fromkeys(item.dish_ids)
                  if (d := guide.dish(dish_id)) is not None and d.cuisine == item.cuisine
                  and guide.allows(d, profile.constraints, state.catalog)]
        if dishes:
            places.append(EatOutPlace(item.key, item.cuisine, item.distance_meters, dishes))
    if not places:
        return EatOutResponse(reasons={}, engine="rules", ai_generated=False)
    if not state.gateway.available(db, TASK_DECIDE, user.tier):
        raise TaskUnavailable(TASK_DECIDE)
    state.gateway.charge(db, user)
    now = datetime.now(timezone.utc)
    tz = body.tz_offset_minutes
    day = local_day(now, tz)
    outcome = run_eat_out(state.gateway, db, user, places, profile,
                          body.meal_type or suggested_meal_type(local_hour(now, tz)),
                          records.day_summaries(db, user.id, day, day, tz)[0].intake, state.catalog, guide)
    if outcome.rejected:
        log.info("eatout 校验拦下 %d 项", outcome.rejected)
    return EatOutResponse(reasons=outcome.reasons, engine=outcome.engine, ai_generated=bool(outcome.reasons))


# ---------- 拍照识别 ----------

@router.post("/meals/photo")
def meal_photo(user: CurrentUser, db: Db, state: State, photo: Annotated[UploadFile, File()]) -> PhotoDraft:
    """识别一张餐食照片，返回待确认的记录卡片。

    App 上传前已经压缩并去掉了位置信息。照片只用于这一次识别，服务端不保存；
    用户确认或修改后，App 再用 POST /meals 写入记录。
    """
    limit = state.settings.max_photo_bytes
    data = photo.file.read(limit + 1)
    if len(data) > limit:
        raise HTTPException(413, f"照片太大，请压缩到 {limit // 1_000_000} MB 以内")
    media_type = detect_image(data)
    if media_type is None:
        raise HTTPException(415, "只接受 JPEG、PNG 或 WebP 图片")
    if not state.gateway.available(db, TASK_VISION_FOOD, user.tier):
        raise TaskUnavailable(TASK_VISION_FOOD)
    state.gateway.charge(db, user)
    return run_photo(state.gateway, db, user, ImagePart(media_type=media_type, data=data),
                     records.load_profile(db, user.id), state.catalog)


# ---------- 每周回顾 ----------

class WeeklyResponse(s.ApiModel):
    sentences: list[str]
    engine: str
    ai_generated: bool


@router.get("/insights/weekly")
def weekly(user: CurrentUser, db: Db, state: State, tz: TzOffset = 0,
           hide_calories: Annotated[bool, Query(alias="hideCalories")] = False) -> WeeklyResponse:
    """最近七天的回顾，不超过五句话。数字都由代码从记录里算出，模型只负责把话说顺。"""
    today = local_day(datetime.now(timezone.utc), tz)
    profile = records.load_profile(db, user.id)
    try:
        if state.gateway.available(db, TASK_WEEKLY_REVIEW, user.tier):
            state.gateway.charge(db, user)
        outcome = run_weekly(state.gateway, db, user, profile, today, tz, hide_calories, state.catalog)
    except QuotaExceeded:
        # 次数用完时给规则生成的版本。
        outcome = WeeklyOutcome(rule_sentences(db, user.id, profile, today, tz, hide_calories, state.catalog),
                                "rules", False)
    return WeeklyResponse(sentences=outcome.sentences, engine=outcome.engine, ai_generated=outcome.ai_generated)

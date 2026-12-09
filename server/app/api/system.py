"""启动配置和运营后台。"""
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import Field
from sqlalchemy import case, func, select

from app import schemas as s
from app.api.deps import Db, OptionalUser, State, require_admin
from app.config import CONSENT_HEALTH, CONSENT_VERSION, PLANS, TASK_COOK_QA, TASK_DECIDE, TASK_VISION_FOOD
from app.config import TASK_WEEKLY_REVIEW, TASKS
from app.db import models as m

router = APIRouter()
admin = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])


@router.get("/health")
def health() -> dict:
    return {"ok": True}


# ---------- 启动配置 ----------

class Features(s.ApiModel):
    # 以下各项为真，表示这个账户当前可以用模型来做。为假时 App 用本机的规则版本。
    decide: bool
    cook_qa: bool
    photo: bool
    weekly_review: bool


class ConfigResponse(s.ApiModel):
    region: str
    plan: str
    features: Features
    # 每天可以发起的模型请求数，和今天已经用掉的。
    daily_limit: int
    used_today: int
    auth_providers: list[str]
    consent_version: str
    health_consent_item: str
    # 为真表示后端在用内置的演示模型，结果不是真实的 AI 输出。
    demo_models: bool


@router.get("/config")
def config(state: State, db: Db, user: OptionalUser) -> ConfigResponse:
    """App 启动时取：区域、功能开关、限额。"""
    settings, gateway = state.settings, state.gateway
    plan = user.plan if user is not None else "guest"
    providers = ["email"] if state.email is not None else []
    if settings.apple_audiences:
        providers.insert(0, "apple")
    # 国内版不提供 Google 登录。
    if settings.region == "global" and settings.google_audiences:
        providers.append("google")
    if settings.allow_guest:
        providers.append("guest")
    used = 0
    if user is not None:
        row = db.get(m.UsageDay, (user.id, datetime.now(timezone.utc).strftime("%Y-%m-%d")))
        used = row.requests if row else 0
    demo = db.scalar(select(func.count()).select_from(m.ModelRoute).where(
        m.ModelRoute.enabled.is_(True), m.ModelRoute.primary.like("mock:%"))) or 0
    return ConfigResponse(
        region=settings.region, plan=plan,
        features=Features(
            decide=gateway.available(db, TASK_DECIDE, plan),
            cook_qa=gateway.available(db, TASK_COOK_QA, plan),
            photo=gateway.available(db, TASK_VISION_FOOD, plan),
            weekly_review=gateway.available(db, TASK_WEEKLY_REVIEW, plan),
        ),
        daily_limit=settings.daily_limits.get(plan, 0), used_today=used, auth_providers=providers,
        consent_version=CONSENT_VERSION, health_consent_item=CONSENT_HEALTH, demo_models=demo > 0,
    )


# ---------- 后台：模型路由表 ----------

class RouteModel(s.ApiModel):
    task: str
    plan: str
    # “提供方:模型名”
    primary: str = Field(max_length=128)
    fallback: str | None = Field(default=None, max_length=128)
    params: dict = {}
    enabled: bool = True
    updated_at: s.Timestamp | None = None


class RoutesBody(s.ApiModel):
    routes: list[RouteModel] = Field(max_length=64)


class RoutesResponse(s.ApiModel):
    routes: list[RouteModel]
    # 这个区域已经配置好的提供方。路由里只能用这些。
    providers: list[str]


def _routes(state, db) -> RoutesResponse:
    rows = db.scalars(select(m.ModelRoute).order_by(m.ModelRoute.task, m.ModelRoute.plan))
    return RoutesResponse(
        routes=[RouteModel(task=row.task, plan=row.plan, primary=row.primary, fallback=row.fallback,
                           params=row.params or {}, enabled=row.enabled, updated_at=row.updated_at) for row in rows],
        providers=sorted(state.gateway.adapters),
    )


@admin.get("/model-routes")
def get_routes(state: State, db: Db) -> RoutesResponse:
    return _routes(state, db)


@admin.put("/model-routes")
def put_routes(body: RoutesBody, state: State, db: Db) -> RoutesResponse:
    """修改路由表。提交的行被新增或覆盖，没有提到的行不动。改完下一次请求就生效，不用发版。"""
    for route in body.routes:
        if route.task not in TASKS:
            raise HTTPException(422, f"没有这个任务类型：{route.task}")
        if route.plan not in PLANS:
            raise HTTPException(422, f"没有这个套餐：{route.plan}")
        for name in (route.primary, route.fallback):
            if name is None:
                continue
            try:
                state.gateway.validate_model(name)
            except ValueError as error:
                raise HTTPException(422, str(error)) from error
    for route in body.routes:
        row = db.get(m.ModelRoute, (route.task, route.plan))
        if row is None:
            row = m.ModelRoute(task=route.task, plan=route.plan)
            db.add(row)
        row.primary, row.fallback = route.primary, route.fallback
        row.params, row.enabled = route.params, route.enabled
    db.commit()
    return _routes(state, db)


# ---------- 后台：用量与成本 ----------

class UsageRow(s.ApiModel):
    day: str
    task: str
    model: str
    calls: int
    failures: int
    input_tokens: int
    output_tokens: int
    # 没有登记价格的模型为空。
    cost_usd: float | None
    average_latency_ms: int


class UsageResponse(s.ApiModel):
    days: int
    rows: list[UsageRow]
    total_calls: int
    total_cost_usd: float
    # 发起过模型请求的账户数。
    active_users: int


@admin.get("/usage")
def usage(db: Db, days: int = Query(default=7, ge=1, le=90)) -> UsageResponse:
    """按天、任务和模型汇总的用量。"""
    since = datetime.now(timezone.utc) - timedelta(days=days)
    day = func.date(m.ModelCall.created_at)
    query = (
        select(
            day, m.ModelCall.task, m.ModelCall.model, func.count(),
            func.sum(case((m.ModelCall.ok.is_(False), 1), else_=0)),
            func.sum(m.ModelCall.input_tokens), func.sum(m.ModelCall.output_tokens),
            func.sum(m.ModelCall.cost_usd), func.avg(m.ModelCall.latency_ms),
        )
        .where(m.ModelCall.created_at >= since)
        .group_by(day, m.ModelCall.task, m.ModelCall.model)
        .order_by(day.desc(), m.ModelCall.task, m.ModelCall.model)
    )
    rows = [
        UsageRow(day=str(r[0]), task=r[1], model=r[2], calls=r[3], failures=int(r[4] or 0),
                 input_tokens=int(r[5] or 0), output_tokens=int(r[6] or 0),
                 cost_usd=float(r[7]) if r[7] is not None else None, average_latency_ms=int(r[8] or 0))
        for r in db.execute(query)
    ]
    users = db.scalar(select(func.count(func.distinct(m.ModelCall.user_id))).where(
        m.ModelCall.created_at >= since)) or 0
    return UsageResponse(days=days, rows=rows, total_calls=sum(row.calls for row in rows),
                         total_cost_usd=round(sum(row.cost_usd or 0 for row in rows), 6), active_users=users)

"""模型网关。

业务代码只调用 Gateway.call：传入任务类型、消息、工具和输出结构，
网关按路由表选模型并返回结果。具体的模型名只出现在路由表里。
"""
import json
import logging
import time
from dataclasses import dataclass
from datetime import datetime, timezone

from pydantic import BaseModel, ValidationError
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.config import PLANS, TASK_COOK_QA, TASK_DECIDE, TASK_VISION_FOOD, TASK_WEEKLY_REVIEW, Settings
from app.db import models as m
from app.gateway.adapters import anthropic_adapter
from app.gateway.adapters.mock import MockAdapter
from app.gateway.adapters.openai_compat import OpenAICompatAdapter
from app.gateway.types import (
    Adapter, BudgetExceeded, Message, ModelError, ModelRequest, ModelResponse, QuotaExceeded, TaskUnavailable,
    ToolSpec,
)

log = logging.getLogger("nuo.gateway")

# 当天的总费用多久从数据库重新算一次。两次之间，本实例自己的调用直接累加。
SPENT_REFRESH_SECONDS = 30

# 每百万 token 的价格（美元）：输入、输出。其他模型在 NUO_MODEL_PRICES 里登记。
DEFAULT_PRICES: dict[str, tuple[float, float]] = {
    "anthropic:claude-haiku-5-5": (0.10, 0.50),
    "anthropic:claude-opus-5-5": (4.00, 20.00),
}


def split_model(name: str) -> tuple[str, str]:
    provider, _, model = name.partition(":")
    if not provider or not model:
        raise ValueError(f"模型要写成“提供方:模型名”，收到的是 {name!r}")
    return provider, model


def strict_schema(model: type[BaseModel]) -> dict:
    """由 pydantic 模型生成约束输出用的 JSON Schema：展开引用，禁止多余字段，所有字段必填。"""
    schema = model.model_json_schema(by_alias=True)
    defs = schema.pop("$defs", {})

    def walk(node):
        if isinstance(node, list):
            return [walk(item) for item in node]
        if not isinstance(node, dict):
            return node
        if "$ref" in node:
            return walk(defs[node["$ref"].split("/")[-1]])
        result = {key: walk(value) for key, value in node.items() if key not in ("title", "default")}
        if result.get("type") == "object":
            result["additionalProperties"] = False
            result["required"] = list(result.get("properties", {}).keys())
        return result

    return walk(schema)


@dataclass
class GatewayResult:
    response: ModelResponse
    # 用了哪个模型，“提供方:模型名”。
    model: str
    provider: str
    # 按输出结构校验过的结果；没有要求结构或者这一步是工具调用时为空。
    parsed: BaseModel | None = None


class Gateway:
    def __init__(self, settings: Settings, adapters: dict[str, Adapter] | None = None):
        self.settings = settings
        self.adapters: dict[str, Adapter] = adapters if adapters is not None else default_adapters(settings)
        self.prices = {**DEFAULT_PRICES, **{k: (v[0], v[1]) for k, v in settings.model_prices.items()}}
        # （日期, 当天总费用, 上次从数据库算的时刻）
        self._spent: tuple[str, float, float] | None = None
        self._budget_alerted_on: str | None = None

    # ----- 路由 -----

    def route(self, db: Session, task: str, plan: str) -> m.ModelRoute | None:
        row = db.get(m.ModelRoute, (task, plan))
        if row is None and plan != "free":
            row = db.get(m.ModelRoute, (task, "free"))
        return row

    def available(self, db: Session, task: str, plan: str) -> bool:
        row = self.route(db, task, plan)
        return row is not None and row.enabled

    def validate_model(self, name: str) -> None:
        provider, _ = split_model(name)
        if provider not in self.adapters:
            raise ValueError(f"这个区域没有配置提供方 {provider!r}")

    # ----- 限额 -----

    def spent_today(self, db: Session) -> float:
        """全体用户今天（UTC）的模型费用，美元。"""
        day = _utc_day()
        now = time.monotonic()
        if self._spent is not None and self._spent[0] == day and now - self._spent[2] < SPENT_REFRESH_SECONDS:
            return self._spent[1]
        start = datetime.now(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)
        total = db.scalar(select(func.coalesce(func.sum(m.ModelCall.cost_usd), 0.0))
                          .where(m.ModelCall.created_at >= start))
        self._spent = (day, float(total or 0), now)
        return self._spent[1]

    def charge(self, db: Session, user: m.User) -> None:
        """每个发起模型请求的接口先调用这里。

        当天的总费用到了上限时抛出 BudgetExceeded；这个账户的每日限额用完时抛出 QuotaExceeded。
        """
        budget = self.settings.daily_budget_usd
        if budget > 0 and self.spent_today(db) >= budget:
            if self._budget_alerted_on != _utc_day():
                self._budget_alerted_on = _utc_day()
                # 告警规则按这条日志触发。
                log.error("NUO_BUDGET_EXCEEDED 今天的模型费用到了上限 %.2f 美元，所有人改用规则版本。", budget)
            raise BudgetExceeded()
        limit = self.settings.daily_limits.get(user.tier, self.settings.daily_limits.get("free", 0))
        day = _utc_day()
        row = db.get(m.UsageDay, (user.id, day))
        if row is None:
            row = m.UsageDay(user_id=user.id, day=day, requests=0)
            db.add(row)
        if row.requests >= limit:
            db.rollback()
            raise QuotaExceeded()
        row.requests += 1
        db.commit()

    # ----- 调用 -----

    def call(
        self,
        db: Session,
        *,
        task: str,
        user: m.User | None,
        system: str,
        messages: list[Message],
        tools: list[ToolSpec] | None = None,
        output_model: type[BaseModel] | None = None,
        prefer: str | None = None,
    ) -> GatewayResult:
        """按路由表调用模型。主模型出错或超时时改用备用模型；输出不合结构时重试一次。

        注意：每次调用都会提交 db（写入用量记录），调用前不要留着不想提交的改动。
        """
        plan = user.tier if user is not None else "free"
        route = self.route(db, task, plan)
        if route is None or not route.enabled:
            raise TaskUnavailable(task)
        names = [name for name in (prefer, route.primary, route.fallback) if name]
        names = list(dict.fromkeys(names))
        schema = strict_schema(output_model) if output_model is not None else None

        last_error: ModelError | None = None
        for name in names:
            try:
                return self._call_model(db, name, task, user, system, messages, tools or [], output_model, schema,
                                        dict(route.params or {}))
            except ModelError as error:
                last_error = error
        raise last_error or ModelError("no_model")

    def _call_model(self, db, name, task, user, system, messages, tools, output_model, schema, params) -> GatewayResult:
        provider, model = split_model(name)
        adapter = self.adapters.get(provider)
        if adapter is None:
            self._log(db, user, task, name, None, 0, ModelError("not_configured", provider))
            raise ModelError("not_configured", provider)

        attempt_messages = list(messages)
        for attempt in range(2):
            request = ModelRequest(task=task, model=model, system=system, messages=attempt_messages, tools=tools,
                                   output_schema=schema, timeout=self.settings.model_timeout_seconds, params=params)
            started = time.monotonic()
            try:
                response = adapter.complete(request)
            except ModelError as error:
                self._log(db, user, task, name, None, started, error)
                raise
            self._log(db, user, task, name, response, started, None)

            if output_model is None or response.tool_calls:
                return GatewayResult(response, name, provider)
            try:
                parsed = output_model.model_validate(json.loads(_strip_fence(response.text)))
                return GatewayResult(response, name, provider, parsed)
            except (ValueError, ValidationError) as error:
                if attempt == 1:
                    raise ModelError("invalid_output", str(error)[:300]) from error
                # 输出不合约定的结构：把问题告诉模型，重试一次。
                attempt_messages = [
                    *messages,
                    Message(role="assistant", text=response.text or "（空）"),
                    Message(role="user", text="上一次的输出不符合约定的 JSON 结构。只输出一个符合结构的 JSON 对象，不要加任何说明。"),
                ]
        raise ModelError("invalid_output")

    def _log(self, db: Session, user, task: str, name: str, response: ModelResponse | None, started: float,
             error: ModelError | None) -> None:
        input_tokens = response.input_tokens if response else 0
        output_tokens = response.output_tokens if response else 0
        price = self.prices.get(name)
        cost = (input_tokens * price[0] + output_tokens * price[1]) / 1_000_000 if price and response else None
        if cost and self._spent is not None and self._spent[0] == _utc_day():
            self._spent = (self._spent[0], self._spent[1] + cost, self._spent[2])
        db.add(m.ModelCall(
            user_id=user.id if user is not None else None, task=task, model=name,
            input_tokens=input_tokens, output_tokens=output_tokens, cost_usd=cost,
            latency_ms=int((time.monotonic() - started) * 1000) if started else 0,
            ok=error is None, error=str(error)[:500] if error else None,
        ))
        db.commit()


def _utc_day() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d")


def _strip_fence(text: str) -> str:
    """有的模型会把 JSON 包在 ```json 代码块里。"""
    text = text.strip()
    if text.startswith("```"):
        text = text.split("\n", 1)[1] if "\n" in text else ""
        text = text.rsplit("```", 1)[0]
    return text.strip()


def default_adapters(settings: Settings) -> dict[str, Adapter]:
    adapters: dict[str, Adapter] = {}
    # Claude 只在海外区域注册：国内版不调用海外模型。
    if settings.region == "global" and anthropic_adapter.is_configured():
        adapters[anthropic_adapter.PROVIDER] = anthropic_adapter.AnthropicAdapter()
    for name, conf in settings.openai_compat_providers.items():
        regions = conf.get("regions")
        if regions and settings.region not in regions:
            continue
        adapters[name] = OpenAICompatAdapter(name, conf["base_url"], conf["api_key_env"],
                                             conf.get("json_mode", "json_object"))
    if settings.allow_mock_models:
        adapters["mock"] = MockAdapter()
    return adapters


def default_routes(adapters: dict[str, Adapter]) -> list[dict]:
    """第一次启动时写入路由表的内容。之后以数据库里的为准，在后台修改。"""
    if anthropic_adapter.PROVIDER in adapters:
        cheap, strong = "anthropic:claude-haiku-5-5", "anthropic:claude-opus-5-5"
        rows = []
        for plan in PLANS:
            paid = plan == "paid"
            rows += [
                # 付费用户的推荐走强模型，出问题时退回便宜模型。
                {"task": TASK_DECIDE, "plan": plan, "primary": strong if paid else cheap,
                 "fallback": cheap if paid else None, "params": {"fallbacks": "default"} if paid else {}},
                {"task": TASK_COOK_QA, "plan": plan, "primary": cheap, "fallback": None, "params": {"effort": "low"}},
                {"task": TASK_VISION_FOOD, "plan": plan, "primary": cheap, "fallback": None,
                 "params": {"effort": "low"}},
                # 每周回顾对登录用户开放；游客看规则生成的版本。
                {"task": TASK_WEEKLY_REVIEW, "plan": plan, "primary": strong if paid else cheap, "fallback": None,
                 "params": {"fallbacks": "default"} if paid else {}, "enabled": plan != "guest"},
            ]
        return rows
    if "mock" in adapters:
        return [
            {"task": task, "plan": plan, "primary": "mock:default", "fallback": None, "params": {}}
            for task in (TASK_DECIDE, TASK_COOK_QA, TASK_VISION_FOOD, TASK_WEEKLY_REVIEW) for plan in PLANS
        ]
    # 只配置了兼容接口的平台：模型名由运营在后台填写，这里不猜。
    return []


def seed_routes(db: Session, gateway: Gateway) -> None:
    if db.scalar(select(m.ModelRoute).limit(1)) is not None:
        return
    for row in default_routes(gateway.adapters):
        db.add(m.ModelRoute(**row))
    db.commit()

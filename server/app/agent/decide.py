"""今天吃什么。

模型负责在候选里挑选并写理由；能不能给这位用户吃，由代码决定：
每个方案在返回之前都要过忌口校验，不通过的丢掉并要求重新生成，仍然不够就用规则补齐。
"""
from dataclasses import dataclass, field

from sqlalchemy.orm import Session

from app import schemas as s
from app.agent import prompts
from app.agent.loop import run_agent
from app.agent.tools import ToolContext, read_tools
from app.config import TASK_DECIDE
from app.db import models as m
from app.gateway.gateway import Gateway
from app.gateway.types import ModelError, TaskUnavailable
from app.rules import recommend
from app.rules.catalog import Catalog
from app.rules.constraints import is_allowed, violations_in_text

REASON_LIMIT = 60
COUNT = 3


class DecideItem(s.ApiModel):
    recipe_id: str
    reason: str


class DecideOutput(s.ApiModel):
    candidates: list[DecideItem]


@dataclass
class DecideOutcome:
    candidates: list[s.Candidate]
    # 给出方案的模型；全部由规则给出时是 rules。
    engine: str
    # 有模型写的内容时为真，App 要标明“AI 生成”。
    ai_generated: bool
    # 被校验拦下的方案和原因，写进日志和评测。
    rejected: list[str] = field(default_factory=list)


def _request_text(ctx: recommend.DecideContext, reroll_reason: str | None) -> str:
    lines = [f"餐次：{recommend.MEAL_LABELS[ctx.meal_type]}。"]
    lines.append(f"可用时间：{ctx.minutes_available} 分钟。" if ctx.minutes_available else "可用时间：不限。")
    if reroll_reason:
        lines.append(f"用户要求换一批，原因：{reroll_reason}。")
    lines.append("请给出三个方案。")
    return "\n".join(lines)


def run_decide(
    gateway: Gateway,
    db: Session,
    user: m.User,
    ctx: recommend.DecideContext,
    catalog: Catalog,
    tz_offset_minutes: int,
    reroll_reason: str | None = None,
    use_model: bool = True,
) -> DecideOutcome:
    constraints = ctx.profile.constraints
    scored = recommend.rank(ctx, catalog)
    # 只有通过全部硬性过滤的食谱才在这里面。
    allowed = {entry.recipe.id: entry for entry in scored}

    picked: list[s.Candidate] = []
    rejected: list[str] = []
    engine = recommend.ENGINE_RULES
    ai_generated = False

    if allowed and use_model and gateway.available(db, TASK_DECIDE, user.plan):
        tool_ctx = ToolContext(db=db, user=user, catalog=catalog, decide=ctx, tz_offset_minutes=tz_offset_minutes)
        tools = read_tools(tool_ctx)
        prompt = _request_text(ctx, reroll_reason)
        history = None
        try:
            for _round in range(2):
                result = run_agent(gateway, db, task=TASK_DECIDE, user=user, system=prompts.DECIDE, prompt=prompt,
                                   tools=tools, output_model=DecideOutput, history=history)
                problems: list[str] = []
                for item in result.parsed.candidates if result.parsed else []:
                    entry = allowed.get(item.recipe_id)
                    if entry is None:
                        recipe = catalog.recipe(item.recipe_id)
                        why = recommend.rejection(recipe, ctx, catalog) if recipe else "没有这道食谱"
                        problems.append(f"{item.recipe_id}：{why}")
                        continue
                    if any(c.recipe_id == entry.recipe.id for c in picked):
                        continue
                    reason = item.reason.strip()[:REASON_LIMIT]
                    if not reason or violations_in_text(reason, constraints, catalog):
                        # 菜本身可以吃，但理由里提到了忌口的东西：换成规则写的理由。
                        problems.append(f"{item.recipe_id}：理由里提到了用户忌口的食物")
                        picked.append(entry.candidate())
                    else:
                        picked.append(entry.candidate(reason))
                        ai_generated = True
                    engine = result.model
                    if len(picked) >= COUNT:
                        break
                rejected.extend(problems)
                if len(picked) >= COUNT:
                    break
                # 不够三个：把问题告诉模型，重新生成一次。
                history = result.messages
                missing = COUNT - len(picked)
                prompt = (
                    "以下方案不能用：" + "；".join(problems or ["数量不够"]) + "。\n"
                    f"请再给出 {missing} 道不同的菜，仍然只能从 search_recipes 返回的列表里选，"
                    "并且不要和已经给过的重复。"
                )
        except (ModelError, TaskUnavailable) as error:
            rejected.append(f"模型不可用：{error}")

    if len(picked) < COUNT:
        taken = {c.recipe_id for c in picked}
        picked.extend(entry.candidate() for entry in recommend.pick(scored, COUNT - len(picked), taken))

    # 返回之前最后复核一遍，任何违反忌口的都不放出去。
    final = [c for c in picked
             if (recipe := catalog.recipe(c.recipe_id)) is not None and is_allowed(recipe, constraints, catalog)]
    return DecideOutcome(final[:COUNT], engine if ai_generated else recommend.ENGINE_RULES, ai_generated, rejected)

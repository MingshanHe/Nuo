"""做菜过程中的追问。"""
from dataclasses import dataclass

from sqlalchemy.orm import Session

from app import schemas as s
from app.agent import prompts
from app.agent.loop import run_agent
from app.config import TASK_COOK_QA
from app.db import models as m
from app.gateway.gateway import Gateway
from app.rules.catalog import Catalog, Recipe
from app.rules.constraints import forbidden_tags, violations_in_text

ANSWER_LIMIT = 400


class CookAnswer(s.ApiModel):
    answer: str


@dataclass
class CookOutcome:
    answer: str
    engine: str
    ai_generated: bool


def _context(recipe: Recipe, step_index: int, servings: float, profile: s.Profile, catalog: Catalog,
             question: str) -> str:
    lines = [f"食谱：{recipe.name}（{servings:g} 人份）", "食材："]
    for ingredient in recipe.ingredients:
        food = catalog.food(ingredient.food_id)
        lines.append(f"- {food.name if food else ingredient.food_id} {ingredient.grams * servings:g} 克")
    lines.append(f"调味：{recipe.seasonings}")
    lines.append("步骤：")
    for index, step in enumerate(recipe.steps):
        marker = "（用户正在做这一步）" if index == step_index else ""
        lines.append(f"{index + 1}. {step.text}{marker}")
    forbidden = sorted(set(forbidden_tags(profile.constraints).values()))
    forbidden += [f"不吃{food.name}" for food_id in profile.constraints.avoided_food_ids
                  if (food := catalog.food(food_id)) is not None]
    lines.append("用户不能吃的：" + ("；".join(forbidden) if forbidden else "没有特别的忌口"))
    lines.append(f"用户的问题：{question}")
    return "\n".join(lines)


def run_cook_qa(gateway: Gateway, db: Session, user: m.User, recipe: Recipe, step_index: int, servings: float,
                question: str, profile: s.Profile, catalog: Catalog) -> CookOutcome:
    prompt = _context(recipe, step_index, servings, profile, catalog, question)
    history = None
    for _round in range(2):
        result = run_agent(gateway, db, task=TASK_COOK_QA, user=user, system=prompts.COOK_QA, prompt=prompt,
                           output_model=CookAnswer, history=history)
        answer = result.parsed.answer.strip()[:ANSWER_LIMIT] if result.parsed else ""
        found = violations_in_text(answer, profile.constraints, catalog)
        if answer and not found:
            return CookOutcome(answer, result.model, True)
        # 回答里提到了忌口的东西：重新生成一次。
        history = result.messages
        names = "、".join(sorted({v.food_name for v in found})) or "空白"
        prompt = f"上一次的回答不能用（{names}）。用户不能吃这些，请换一种说法重新回答，不要提到它们。"
    # 两次都不合格：不把有风险的内容发给用户。
    return CookOutcome("这个问题我没法给出稳妥的建议。可以先按食谱原来的写法做；拿不准的食材先不要换。",
                       "rules", False)


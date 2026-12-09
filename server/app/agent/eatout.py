"""出去吃：给 App 选好的几家店各写一句理由。

找店、排序、挑菜式都在手机上完成；这里只拿到菜系、距离和菜式编号，不含店名和坐标。
模型写的每句理由都要过代码复核，不合格的丢掉，App 改用自己按规则写的理由。
"""
from dataclasses import dataclass

from sqlalchemy.orm import Session

from app import schemas as s
from app.agent import prompts
from app.agent.loop import run_agent
from app.config import TASK_DECIDE
from app.db import models as m
from app.gateway.gateway import Gateway
from app.rules.catalog import Catalog
from app.rules.dish_guide import DishGuide, GuideDish

REASON_LIMIT = 60
MEAL_LABELS = {"breakfast": "早餐", "lunch": "午餐", "dinner": "晚餐", "snack": "加餐"}
GOAL_LABELS = {"loseFat": "减脂", "gainMuscle": "增肌", "maintain": "保持体重", "eatHealthy": "吃得更健康"}


class ReasonItem(s.ApiModel):
    key: str
    reason: str


class ReasonsOutput(s.ApiModel):
    reasons: list[ReasonItem] = []


@dataclass
class EatOutPlace:
    key: str
    cuisine: str
    distance_m: int
    dishes: list[GuideDish]


@dataclass
class EatOutOutcome:
    reasons: dict[str, str]
    engine: str
    rejected: int


def _prompt(places: list[EatOutPlace], profile: s.Profile, meal_type: str, eaten: s.Nutrients,
            guide: DishGuide) -> str:
    goals = profile.goals
    lines = [
        f"这一顿：{MEAL_LABELS.get(meal_type, meal_type)}",
        f"用户的目标：{GOAL_LABELS.get(goals.goal, goals.goal)}；每天约 {goals.kcal_target} 千卡、蛋白质 {goals.protein_target} 克",
        f"今天已经吃了：约 {eaten.kcal:.0f} 千卡、蛋白质 {eaten.protein:.0f} 克",
        f"口味：辣度 {profile.taste.spicy}（0 不辣到 3 重辣）",
        "候选的店：",
    ]
    for place in places:
        cuisine = guide.cuisines[place.cuisine]
        dishes = "；".join(f"{d.name}（约 {d.kcal:.0f} 千卡，蛋白质 {d.protein:.0f} 克）" for d in place.dishes)
        lines.append(f"- key={place.key}：{cuisine.name}，距离约 {place.distance_m} 米。菜式：{dishes}")
    return "\n".join(lines)


def _acceptable(reason: str, place: EatOutPlace, profile: s.Profile, catalog: Catalog, guide: DishGuide) -> bool:
    from app.rules.constraints import violations_in_text
    if not reason or len(reason) > REASON_LIMIT:
        return False
    if violations_in_text(reason, profile.constraints, catalog):
        return False
    # 不能提到这家没有给出的菜式。
    own = {d.id for d in place.dishes}
    for dish in guide.dishes.values():
        if dish.id not in own and len(dish.name) >= 3 and dish.name in reason:
            return False
    return True


def run_eat_out(gateway: Gateway, db: Session, user: m.User, places: list[EatOutPlace], profile: s.Profile,
                meal_type: str, eaten: s.Nutrients, catalog: Catalog, guide: DishGuide) -> EatOutOutcome:
    result = run_agent(gateway, db, task=TASK_DECIDE, user=user, system=prompts.EAT_OUT,
                       prompt=_prompt(places, profile, meal_type, eaten, guide), output_model=ReasonsOutput)
    by_key = {place.key: place for place in places}
    reasons: dict[str, str] = {}
    rejected = 0
    for item in (result.parsed.reasons if result.parsed else []):
        place = by_key.get(item.key)
        text = item.reason.strip()
        if place is None or item.key in reasons:
            continue
        if _acceptable(text, place, profile, catalog, guide):
            reasons[item.key] = text
        else:
            rejected += 1
    return EatOutOutcome(reasons, result.model if reasons else "rules", rejected)

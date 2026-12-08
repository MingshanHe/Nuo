"""Agent 工具。同一套工具可以挂到不同模型上。

忌口校验不依赖模型记得调用工具：服务端在把方案返回给 App 之前，会用代码再校验一遍。
"""
import json
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from uuid import uuid4

from sqlalchemy.orm import Session

from app import records
from app import schemas as s
from app.db import models as m
from app.gateway.types import ToolSpec
from app.rules import recommend
from app.rules.catalog import Catalog
from app.rules.constraints import forbidden_tags, violations_for_foods, violations_for_recipe
from app.rules.nutrition import food_nutrients, kcal_range, swift_round
from app.rules.summary import day_bounds, local_day


class ToolInputError(Exception):
    """模型传来的参数不对。把原因告诉模型，让它改。"""


@dataclass
class Tool:
    spec: ToolSpec
    run: Callable[[dict], dict]


@dataclass
class ToolContext:
    db: Session
    user: m.User
    catalog: Catalog
    decide: recommend.DecideContext
    tz_offset_minutes: int

    @property
    def now(self) -> datetime:
        return self.decide.now


def _object(properties: dict, required: list[str] | None = None) -> dict:
    return {"type": "object", "properties": properties, "required": required or [], "additionalProperties": False}


def today_snapshot(ctx: ToolContext) -> dict:
    """今天已吃的内容、剩余热量与蛋白质、饮水进度、状态标签。"""
    day = local_day(ctx.now, ctx.tz_offset_minutes)
    summary = records.day_summaries(ctx.db, ctx.user.id, day, day, ctx.tz_offset_minutes)[0]
    goals = ctx.decide.profile.goals
    start, end = day_bounds(day, ctx.tz_offset_minutes)
    eaten = [
        {"mealType": recommend.MEAL_LABELS.get(row.meal_type, row.meal_type),
         "title": row.title or "、".join(item.name for item in meal.items[:3]),
         "kcal": swift_round(row.kcal), "proteinGrams": swift_round(row.protein)}
        for row, meal in records.meals_between(ctx.db, ctx.user.id, start, end)
    ]
    return {
        "eaten": eaten,
        "intakeKcal": swift_round(summary.intake.kcal),
        "intakeProteinGrams": swift_round(summary.intake.protein),
        "remainingKcal": swift_round(goals.kcal_target - summary.intake.kcal),
        "proteinGapGrams": swift_round(goals.protein_target - summary.intake.protein),
        "thisMealBudgetKcal": swift_round(recommend.meal_budget(ctx.decide)),
        "waterML": summary.water_ml,
        "waterTargetML": goals.water_target_ml,
        "states": [recommend.STATE_LABELS.get(state, state) for state in ctx.decide.states],
    }


def profile_snapshot(ctx: ToolContext) -> dict:
    """硬约束、偏好、目标。身体信息不给模型。"""
    profile = ctx.decide.profile
    return {
        "forbidden": sorted(set(forbidden_tags(profile.constraints).values()))
        + [f"不吃{food.name}" for food_id in profile.constraints.avoided_food_ids
           if (food := ctx.catalog.food(food_id)) is not None],
        "taste": {
            "spicy": recommend.SPICY_LABELS[min(profile.taste.spicy, 3)],
            "richness": ["清淡", "适中", "浓郁"][min(profile.taste.richness, 2)],
            "likedCuisines": [recommend.CUISINE_LABELS.get(c, c) for c in profile.taste.liked_cuisines],
        },
        "goal": {"loseFat": "减脂", "gainMuscle": "增肌", "maintain": "保持体重", "eatHealthy": "吃得更健康"}[
            profile.goals.goal],
        "dailyKcalTarget": profile.goals.kcal_target,
        "dailyProteinTargetGrams": profile.goals.protein_target,
        "cookingSkill": ["新手", "会做家常菜", "熟练"][min(max(profile.kitchen.skill, 1), 3) - 1],
    }


def search_recipes(ctx: ToolContext, keyword: str = "", max_minutes: int | None = None, limit: int = 12) -> dict:
    """只返回这位用户可以吃、可以做的食谱：忌口、厨具、餐次、时间都已经过滤。"""
    scored = recommend.rank(ctx.decide, ctx.catalog)
    keyword = keyword.strip().lower()
    if keyword:
        scored = [
            entry for entry in scored
            if keyword in entry.recipe.name.lower() or keyword in entry.recipe.summary.lower()
            or any(keyword in (food.name.lower() if (food := ctx.catalog.food(i.food_id)) else "")
                   for i in entry.recipe.ingredients)
        ]
    if max_minutes is not None:
        scored = [entry for entry in scored if entry.recipe.minutes <= max_minutes]
    recipes = []
    for entry in scored[: max(1, min(limit, 20))]:
        recipe = entry.recipe
        low, high = kcal_range(entry.nutrients.kcal)
        recipes.append({
            "recipeID": recipe.id,
            "name": recipe.name,
            "summary": recipe.summary,
            "minutes": recipe.minutes,
            "spicy": recommend.SPICY_LABELS[min(recipe.spicy, 3)],
            "cuisine": recommend.CUISINE_LABELS.get(recipe.cuisine, recipe.cuisine),
            "tags": sorted(recipe.tags),
            "kcalRange": f"{low}–{high}",
            "proteinGrams": swift_round(entry.nutrients.protein),
            "mainIngredients": [food.name for i in recipe.ingredients[:3] if (food := ctx.catalog.food(i.food_id))],
            # 规则算出的匹配理由，可以参考，也可以改写。
            "hint": entry.reason,
        })
    return {"recipes": recipes, "note": "只能从这份列表里选。列表已经排除了用户忌口的菜。"}


def check_constraints(ctx: ToolContext, recipe_id: str) -> dict:
    recipe = ctx.catalog.recipe(recipe_id)
    if recipe is None:
        raise ToolInputError(f"没有编号为 {recipe_id} 的食谱")
    found = violations_for_recipe(recipe, ctx.decide.profile.constraints, ctx.catalog)
    return {"allowed": not found, "violations": [f"{v.food_name}：{v.reason}" for v in found]}


def compute_nutrition(ctx: ToolContext, items: list[dict]) -> dict:
    total = s.Nutrients()
    unknown = []
    for item in items:
        food_id, grams = str(item.get("foodID", "")), float(item.get("grams", 0))
        if ctx.catalog.food(food_id) is None:
            unknown.append(food_id)
            continue
        total = total.plus(food_nutrients(food_id, grams, ctx.catalog))
    low, high = kcal_range(total.kcal)
    return {"kcalRange": f"{low}–{high}", "proteinGrams": swift_round(total.protein),
            "fatGrams": swift_round(total.fat), "carbsGrams": swift_round(total.carbs), "unknownFoodIDs": unknown}


def log_meal(ctx: ToolContext, items: list[dict], meal_type: str) -> dict:
    """写入一条饮食记录。只在用户明确要求记录时才提供给模型。"""
    if meal_type not in recommend.MEAL_LABELS:
        raise ToolInputError("mealType 只能是 breakfast、lunch、dinner、snack")
    entries = []
    for item in items:
        food = ctx.catalog.food(str(item.get("foodID", "")))
        if food is None:
            raise ToolInputError(f"成分表里没有 {item.get('foodID')}")
        entries.append(s.MealItem(id=uuid4(), food_id=food.id, name=food.name, grams=float(item.get("grams", 0))))
    meal = s.Meal(id=uuid4(), date=ctx.now, meal_type=meal_type, source="manual", items=entries)
    user = records.lock_user(ctx.db, ctx.user.id)
    records.upsert_one(ctx.db, user, "meals", meal, ctx.catalog)
    ctx.db.commit()
    return {"mealID": str(meal.id)}


def log_water(ctx: ToolContext, ml: int, drink: str = "water") -> dict:
    if drink not in ("water", "tea", "coffee", "sugary"):
        raise ToolInputError("drink 只能是 water、tea、coffee、sugary")
    if not 1 <= ml <= 5000:
        raise ToolInputError("ml 要在 1 到 5000 之间")
    user = records.lock_user(ctx.db, ctx.user.id)
    records.upsert_one(ctx.db, user, "waters", s.Water(id=uuid4(), date=ctx.now, ml=ml, drink=drink), ctx.catalog)
    ctx.db.commit()
    return {"waterML": today_snapshot(ctx)["waterML"], "waterTargetML": ctx.decide.profile.goals.water_target_ml}


def _arg(arguments: dict, name: str, kind, default=None, required: bool = False):
    value = arguments.get(name, default)
    if value is None:
        if required:
            raise ToolInputError(f"缺少参数 {name}")
        return None
    try:
        return kind(value)
    except (TypeError, ValueError) as error:
        raise ToolInputError(f"参数 {name} 的类型不对") from error


def _items(arguments: dict) -> list[dict]:
    items = arguments.get("items")
    if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
        raise ToolInputError("items 要是一个数组，每项包含 foodID 和 grams")
    return items


_ITEMS_SCHEMA = {
    "type": "array",
    "items": _object({"foodID": {"type": "string"}, "grams": {"type": "number"}}, ["foodID", "grams"]),
}


def read_tools(ctx: ToolContext) -> list[Tool]:
    """只读工具，推荐时使用。"""
    return [
        Tool(ToolSpec("get_profile", "读取用户的忌口、口味偏好和目标。", _object({})),
             lambda a: profile_snapshot(ctx)),
        Tool(ToolSpec("get_today", "读取今天已经吃了什么、还剩多少热量和蛋白质、饮水进度和当下的身体状态。", _object({})),
             lambda a: today_snapshot(ctx)),
        Tool(ToolSpec(
            "search_recipes",
            "查找这位用户可以吃、可以做的食谱。结果已经排除了忌口、缺厨具、不合餐次和超时的菜，按匹配程度排序。"
            "推荐的菜只能出自这个工具返回的列表。",
            _object({
                "keyword": {"type": "string", "description": "菜名或食材的关键词，可以不填"},
                "maxMinutes": {"type": "integer", "description": "最长制作时间（分钟），可以不填"},
            })),
            lambda a: search_recipes(ctx, _arg(a, "keyword", str, "") or "", _arg(a, "maxMinutes", int))),
        Tool(ToolSpec("check_constraints", "检查一道食谱是否违反用户的忌口，返回原因。",
                      _object({"recipeID": {"type": "string"}}, ["recipeID"])),
             lambda a: check_constraints(ctx, _arg(a, "recipeID", str, required=True))),
        Tool(ToolSpec("compute_nutrition", "按食物和克数计算热量和营养素。数值来自食物成分表。",
                      _object({"items": _ITEMS_SCHEMA}, ["items"])),
             lambda a: compute_nutrition(ctx, _items(a))),
    ]


def write_tools(ctx: ToolContext) -> list[Tool]:
    """会写入记录的工具。只在用户明确要求记录的对话里提供。"""
    return [
        Tool(ToolSpec("log_meal", "记录一餐。",
                      _object({"items": _ITEMS_SCHEMA, "mealType": {"type": "string"}}, ["items", "mealType"])),
             lambda a: log_meal(ctx, _items(a), _arg(a, "mealType", str, required=True))),
        Tool(ToolSpec("log_water", "记录一次饮水。",
                      _object({"ml": {"type": "integer"}, "drink": {"type": "string"}}, ["ml"])),
             lambda a: log_water(ctx, _arg(a, "ml", int, required=True), _arg(a, "drink", str, "water"))),
    ]


def run_tool(tools: list[Tool], name: str, arguments: dict) -> tuple[str, bool]:
    """执行一次工具调用，返回（结果文本，是否出错）。"""
    tool = next((tool for tool in tools if tool.spec.name == name), None)
    if tool is None:
        return f"没有名为 {name} 的工具", True
    try:
        return json.dumps(tool.run(arguments or {}), ensure_ascii=False), False
    except ToolInputError as error:
        return str(error), True

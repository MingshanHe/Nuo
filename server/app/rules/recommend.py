"""规则推荐。与 iOS 端的 LocalAdvisor 相同的过滤和打分。

两个用途：给模型提供已经过了忌口校验的候选（search_recipes 工具），
以及在模型出错或输出不合格时兜底。
"""
from dataclasses import dataclass, field
from datetime import datetime

from app.rules.catalog import Catalog, Recipe
from app.rules.constraints import is_allowed
from app.rules.nutrition import MEAL_KCAL_SHARE, recipe_nutrients, swift_round
from app.schemas import Candidate, Nutrients, Profile

ENGINE_RULES = "rules"

SPICY_LABELS = ["不辣", "微辣", "中辣", "重辣"]
CUISINE_LABELS = {"home": "家常", "sichuan": "川湘", "cantonese": "粤式", "northern": "北方", "western": "西式",
                  "japanese": "日式"}
STATE_LABELS = {"tired": "疲惫", "postWorkout": "运动后", "upsetStomach": "肠胃不舒服", "cold": "感冒",
                "lateNight": "熬夜后", "afterDrinking": "饮酒后", "noAppetite": "没胃口", "treat": "想吃点好的"}
MEAL_LABELS = {"breakfast": "早餐", "lunch": "午餐", "dinner": "晚餐", "snack": "加餐"}


@dataclass
class DecideContext:
    profile: Profile
    meal_type: str
    now: datetime
    states: list[str] = field(default_factory=list)
    minutes_available: int | None = None
    max_spicy: int | None = None
    eaten_today: Nutrients = field(default_factory=Nutrients)
    recent_recipe_ids: set[str] = field(default_factory=set)
    excluded_recipe_ids: set[str] = field(default_factory=set)


@dataclass
class Scored:
    recipe: Recipe
    nutrients: Nutrients
    score: float
    reason: str

    def candidate(self, reason: str | None = None) -> Candidate:
        return Candidate(recipe_id=self.recipe.id, name=self.recipe.name, reason=reason or self.reason,
                         nutrients=self.nutrients, minutes=self.recipe.minutes, score=self.score)


def meal_budget(ctx: DecideContext) -> float:
    """这一餐的热量额度：按餐次比例分，且不超过今天剩下的。"""
    target = float(ctx.profile.goals.kcal_target)
    share = target * MEAL_KCAL_SHARE[ctx.meal_type]
    remaining = target - ctx.eaten_today.kcal
    return max(min(share, remaining), share * 0.6)


def allowed_meal_types(meal_type: str) -> set[str]:
    # 加餐时也可以给早餐类的轻食。
    return {"snack", "breakfast"} if meal_type == "snack" else {meal_type}


def rejection(recipe: Recipe, ctx: DecideContext, catalog: Catalog) -> str | None:
    """这道菜不能给这位用户的原因；可以给时返回 None。"""
    profile = ctx.profile
    if not is_allowed(recipe, profile.constraints, catalog):
        return "违反忌口"
    if recipe.id in ctx.excluded_recipe_ids:
        return "这一轮已经换掉"
    if recipe.id in profile.taste.disliked_recipe_ids:
        return "用户标记过不喜欢"
    if not (allowed_meal_types(ctx.meal_type) & recipe.meal_types):
        return "不适合这个餐次"
    if ctx.minutes_available is not None and recipe.minutes > ctx.minutes_available:
        return "超出可用时间"
    if ctx.max_spicy is not None and recipe.spicy > ctx.max_spicy:
        return "超出辣度上限"
    if profile.kitchen.equipment and not recipe.equipment <= set(profile.kitchen.equipment):
        return "缺少厨具"
    return None


def _stable_hash(text: str) -> int:
    """FNV-1a，跨进程稳定。"""
    value = 0xCBF29CE484222325
    for byte in text.encode("utf-8"):
        value ^= byte
        value = (value * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def rank(ctx: DecideContext, catalog: Catalog) -> list[Scored]:
    """所有可以给的食谱，按分数从高到低。"""
    profile = ctx.profile
    budget = meal_budget(ctx)
    protein_gap = profile.goals.protein_target - ctx.eaten_today.protein
    day_key = int(ctx.now.timestamp() // 86_400)
    states = set(ctx.states)

    scored: list[Scored] = []
    for recipe in catalog.recipes:
        if rejection(recipe, ctx, catalog) is not None:
            continue
        n = recipe_nutrients(recipe, catalog)
        score = 0.0
        reasons: list[tuple[int, str]] = []

        # 口味
        spicy_diff = abs(recipe.spicy - profile.taste.spicy)
        score -= 0.8 * spicy_diff
        if recipe.spicy > profile.taste.spicy + 1:
            score -= 2
        if recipe.spicy > 0 and spicy_diff == 0:
            reasons.append((3, f"正好是你习惯的{SPICY_LABELS[min(recipe.spicy, 3)]}"))
        score -= 0.6 * abs(recipe.richness - profile.taste.richness)
        if recipe.cuisine in profile.taste.liked_cuisines:
            score += 1
            reasons.append((4, f"你偏好{CUISINE_LABELS.get(recipe.cuisine, recipe.cuisine)}口味"))
        if recipe.id in profile.taste.liked_recipe_ids:
            score += 0.8
        if recipe.id in ctx.recent_recipe_ids:
            score -= 3
        if recipe.difficulty > profile.kitchen.skill:
            score -= 1.5 * (recipe.difficulty - profile.kitchen.skill)

        # 当下状态
        gentle, light, soup = "gentle" in recipe.tags, "light" in recipe.tags, "soup" in recipe.tags
        if "tired" in states:
            if recipe.minutes <= 20:
                score += 2
                reasons.append((0, f"你说有点累，这道 {recipe.minutes} 分钟就能做完"))
            elif recipe.minutes > 40:
                score -= 2
            if recipe.difficulty == 1:
                score += 0.5
        if "postWorkout" in states:
            if n.protein >= 30:
                score += 2.5
                reasons.append((0, f"运动后补蛋白质，这道约有 {swift_round(n.protein)} 克"))
            elif n.protein < 20:
                score -= 1
        if "upsetStomach" in states:
            if recipe.spicy > 0:
                score -= 5
            if recipe.richness == 2:
                score -= 2.5
            if gentle:
                score += 3
                reasons.append((0, "肠胃不舒服，选了温和好消化的"))
        if "cold" in states:
            if recipe.spicy >= 2:
                score -= 2
            if soup:
                score += 2.5
                reasons.append((0, "感冒时来点热乎的汤粥"))
        if "lateNight" in states:
            if recipe.richness == 2:
                score -= 1.5
            if light:
                score += 1.5
                reasons.append((0, "熬夜后吃清淡些，负担小"))
        if "afterDrinking" in states:
            if recipe.spicy >= 2:
                score -= 2
            if recipe.richness == 2:
                score -= 1.5
            if soup or gentle:
                score += 2
                reasons.append((0, "酒后选温和的汤粥类"))
        if "noAppetite" in states:
            if "appetizing" in recipe.tags:
                score += 2.5
                reasons.append((0, "没胃口时，酸甜开胃的更容易吃下"))
            elif light:
                score += 1
            if recipe.richness == 2:
                score -= 1
        if "treat" in states and "treat" in recipe.tags:
            score += 3
            reasons.append((0, "想吃点好的，这道值得花点时间"))

        # 当天的摄入：记录直接进入推荐。
        score -= 2 * min(1.0, abs(n.kcal - budget) / max(budget, 1.0))
        if protein_gap >= 20:
            score += min(2.0, n.protein / 20)
            already_about_protein = "postWorkout" in states and n.protein >= 30
            if n.protein >= 25 and not already_about_protein:
                reasons.append((1, f"今天还差 {swift_round(protein_gap)} 克蛋白质，这道约有 {swift_round(n.protein)} 克"))
        if profile.goals.goal == "loseFat" and n.kcal <= budget:
            reasons.append((2, "热量在这一餐的额度内"))
        if ctx.minutes_available is not None and recipe.minutes <= 15 and "tired" not in states:
            reasons.append((3, f"{recipe.minutes} 分钟能做完"))

        # 分数接近时按日期轮换，避免每天都是同样三道。
        score += (_stable_hash(f"{recipe.id}#{day_key}") % 100) / 100 * 0.6

        reasons.sort(key=lambda r: r[0])
        top = [text for _, text in reasons[:2]]
        scored.append(Scored(recipe, n, score, "；".join(top) if top else "符合你的口味和忌口"))

    scored.sort(key=lambda s: (-s.score, s.recipe.id))
    return scored


def pick(scored: list[Scored], count: int = 3, taken: set[str] | None = None) -> list[Scored]:
    """取前几个，主料尽量不重复。taken 是已经选走的食谱。"""
    taken = set(taken or ())
    pool = [s for s in scored if s.recipe.id not in taken]
    picked: list[Scored] = []
    used_mains: set[str] = set()
    for entry in pool:
        if len(picked) >= count:
            break
        main = entry.recipe.ingredients[0].food_id if entry.recipe.ingredients else entry.recipe.id
        if main not in used_mains:
            used_mains.add(main)
            picked.append(entry)
    for entry in pool:
        if len(picked) >= count:
            break
        if all(entry.recipe.id != p.recipe.id for p in picked):
            picked.append(entry)
    return picked


def decide(ctx: DecideContext, catalog: Catalog, count: int = 3) -> list[Candidate]:
    """纯规则给方案。返回前再复核一遍忌口。"""
    return [s.candidate() for s in pick(rank(ctx, catalog), count)
            if is_allowed(s.recipe, ctx.profile.constraints, catalog)]

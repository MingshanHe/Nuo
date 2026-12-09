"""食物成分表和食谱库。数据由 scripts/export_seed.py 从 iOS 端导出，两边保持一致。"""
import json
import re
from dataclasses import dataclass
from difflib import SequenceMatcher
from functools import lru_cache
from pathlib import Path

DATA = Path(__file__).resolve().parent.parent / "data"

# 不另算烹调用油的类别：成品、油脂、调味、饮品。
NO_HIDDEN_OIL = frozenset({"dish", "oil", "condiment", "drink"})


@dataclass(frozen=True)
class Food:
    id: str
    name: str
    category: str
    kcal: float
    protein: float
    fat: float
    carbs: float
    tags: frozenset[str]
    aliases: tuple[str, ...]
    source: str


@dataclass(frozen=True)
class Ingredient:
    food_id: str
    grams: float
    note: str | None


@dataclass(frozen=True)
class Step:
    text: str
    timer_seconds: int | None


@dataclass(frozen=True)
class Recipe:
    id: str
    name: str
    emoji: str
    summary: str
    cuisine: str
    spicy: int
    richness: int
    minutes: int
    difficulty: int
    equipment: frozenset[str]
    meal_types: frozenset[str]
    tags: frozenset[str]
    ingredients: tuple[Ingredient, ...]
    seasonings: str
    steps: tuple[Step, ...]
    tip: str | None


@dataclass(frozen=True)
class FoodMatch:
    food: Food
    # 1 为名称或别名完全一致。
    score: float


class Catalog:
    def __init__(self, foods: list[Food], recipes: list[Recipe], substitutions: dict[str, str],
                 eat_out: list[Food] | None = None):
        self.foods = foods
        self.recipes = recipes
        self.substitutions = substitutions
        # 点菜指南里的菜式：出去吃时按它记录，所以要查得到营养；但不参与搜索、照片识别和文字检查。
        self._foods = {food.id: food for food in [*(eat_out or []), *foods]}
        self._recipes = {recipe.id: recipe for recipe in recipes}

    def food(self, food_id: str) -> Food | None:
        return self._foods.get(food_id)

    def recipe(self, recipe_id: str) -> Recipe | None:
        return self._recipes.get(recipe_id)

    def search_foods(self, query: str, limit: int = 30) -> list[Food]:
        """名称或别名包含关键词；名称以关键词开头的排前面。"""
        q = query.strip().lower()
        if not q:
            return self.foods[:limit]
        hits = [f for f in self.foods if q in f.name.lower() or any(q in a.lower() for a in f.aliases)]
        hits.sort(key=lambda f: (not f.name.lower().startswith(q), len(f.name)))
        return hits[:limit]

    def match_foods(self, name: str, limit: int = 3) -> list[FoodMatch]:
        """把模型给出的食物名对到成分表上，最接近的排前面。"""
        q = _normalize(name)
        if not q:
            return []
        scored: list[FoodMatch] = []
        for food in self.foods:
            best = 0.0
            for label in _labels(food):
                candidate = _normalize(label)
                if candidate == q:
                    score = 1.0
                elif q in candidate or candidate in q:
                    # 一方包含另一方：重合得越多越好。
                    score = 0.6 + 0.35 * min(len(q), len(candidate)) / max(len(q), len(candidate))
                else:
                    score = SequenceMatcher(None, q, candidate).ratio() * 0.8
                best = max(best, score)
            if best > 0:
                scored.append(FoodMatch(food, best))
        scored.sort(key=lambda m: (-m.score, len(m.food.name), m.food.id))
        return scored[:limit]

    def foods_mentioned(self, text: str) -> list[Food]:
        """文字里提到的食物（按名称和别名）。用于检查模型的回答有没有提到忌口的东西。"""
        lowered = text.lower()
        return [f for f in self.foods if any(label.lower() in lowered for label in _labels(f) if len(label) >= 2)]


_QUALIFIER = re.compile(r"（[^）]*）|\([^)]*\)")


def _labels(food: Food) -> tuple[str, ...]:
    """名称、去掉括号说明的名称（“酸奶（无糖）”→“酸奶”）和别名。"""
    base = _QUALIFIER.sub("", food.name).strip()
    names = (food.name, base) if base and base != food.name else (food.name,)
    return (*names, *food.aliases)


def _normalize(text: str) -> str:
    text = text.strip().lower()
    for ch in "（）()、，, ":
        text = text.replace(ch, "")
    return text


@lru_cache
def get_catalog() -> Catalog:
    foods = [
        Food(id=f["id"], name=f["name"], category=f["category"], kcal=f["kcal"], protein=f["protein"],
             fat=f["fat"], carbs=f["carbs"], tags=frozenset(f["tags"]), aliases=tuple(f["aliases"]), source=f["source"])
        for f in json.loads((DATA / "foods.json").read_text(encoding="utf-8"))
    ]
    recipes = [
        Recipe(
            id=r["id"], name=r["name"], emoji=r["emoji"], summary=r["summary"], cuisine=r["cuisine"],
            spicy=r["spicy"], richness=r["richness"], minutes=r["minutes"], difficulty=r["difficulty"],
            equipment=frozenset(r["equipment"]), meal_types=frozenset(r["meal_types"]), tags=frozenset(r["tags"]),
            ingredients=tuple(Ingredient(i["food_id"], i["grams"], i["note"]) for i in r["ingredients"]),
            seasonings=r["seasonings"],
            steps=tuple(Step(s["text"], s["timer_seconds"]) for s in r["steps"]),
            tip=r["tip"],
        )
        for r in json.loads((DATA / "recipes.json").read_text(encoding="utf-8"))
    ]
    substitutions = json.loads((DATA / "substitutions.json").read_text(encoding="utf-8"))
    return Catalog(foods, recipes, substitutions, eat_out_foods(foods))


def eat_out_foods(foods: list[Food]) -> list[Food]:
    """把点菜指南的菜式换算成每 100 克的营养，标签带上主要食材的。与 iOS 端 DishGuide.asFoods 相同。"""
    by_id = {food.id: food for food in foods}
    guide = json.loads((DATA / "dish_guide.json").read_text(encoding="utf-8"))
    result = []
    for dish in guide["dishes"]:
        k = 100 / dish["grams"]
        tags = set(dish["tags"])
        for food_id in dish["foods"]:
            if food_id in by_id:
                tags |= by_id[food_id].tags
        result.append(Food(id=dish["id"], name=dish["name"], category="dish", kcal=dish["kcal"] * k,
                           protein=dish["protein"] * k, fat=dish["fat"] * k, carbs=dish["carbs"] * k,
                           tags=frozenset(tags), aliases=(), source="点菜指南估算"))
    return result

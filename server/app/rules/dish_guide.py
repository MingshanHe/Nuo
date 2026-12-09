"""菜系点菜指南：出去吃时“可以点什么”的来源。数据由 scripts/export_seed.py 从 iOS 端复制，两边一致。

两家地图都没有菜单，所以这里的菜式是“这类店的常见菜式”，不是某一家店的菜单。
"""
import json
from dataclasses import dataclass
from functools import lru_cache

from app import schemas as s
from app.rules.catalog import DATA, Catalog
from app.rules.constraints import forbidden_tags


@dataclass(frozen=True)
class GuideCuisine:
    id: str
    name: str
    profile_cuisine: str | None
    spicy: int
    google_types: tuple[str, ...]
    caution: str


@dataclass(frozen=True)
class GuideDish:
    id: str
    cuisine: str
    name: str
    foods: tuple[str, ...]
    tags: frozenset[str]
    kcal: float
    protein: float
    fat: float
    carbs: float
    spicy: int
    light: bool
    note: str | None


class DishGuide:
    def __init__(self, raw: dict):
        self.cuisines = {c["id"]: GuideCuisine(c["id"], c["name"], c.get("profileCuisine"), c["spicy"],
                                               tuple(c["googleTypes"]), c["caution"]) for c in raw["cuisines"]}
        self.dishes = {d["id"]: GuideDish(d["id"], d["cuisine"], d["name"], tuple(d["foods"]), frozenset(d["tags"]),
                                          d["kcal"], d["protein"], d["fat"], d["carbs"], d["spicy"], d["light"],
                                          d.get("note")) for d in raw["dishes"]}
        # 允许转给 Google 的店铺类型：指南里用到的，加上通用的 restaurant。
        self.google_types = frozenset(t for c in self.cuisines.values() for t in c.google_types) | {"restaurant"}

    def dish(self, dish_id: str) -> GuideDish | None:
        return self.dishes.get(dish_id)

    def tags(self, dish: GuideDish, catalog: Catalog) -> set[str]:
        tags = set(dish.tags)
        for food_id in dish.foods:
            food = catalog.food(food_id)
            if food is not None:
                tags |= food.tags
        return tags

    def allows(self, dish: GuideDish, constraints: s.HardConstraints, catalog: Catalog) -> bool:
        """菜式没有碰到忌口：标签（含配料带进来的）和用户明确不吃的食物都要查。"""
        if set(dish.foods) & set(constraints.avoided_food_ids):
            return False
        if any(catalog.food(food_id) is None for food_id in dish.foods):
            return False
        return not (self.tags(dish, catalog) & set(forbidden_tags(constraints)))


@lru_cache
def get_guide() -> DishGuide:
    return DishGuide(json.loads((DATA / "dish_guide.json").read_text(encoding="utf-8")))

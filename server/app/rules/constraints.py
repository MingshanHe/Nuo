"""忌口校验。纯代码，不依赖模型；任何方案在返回给 App 之前都要过这里。

逻辑与 iOS 端的 ConstraintChecker 相同。
"""
from dataclasses import dataclass

from app.rules.catalog import Catalog, Recipe
from app.schemas import HardConstraints

MEAT = frozenset({"pork", "beef", "lamb", "poultry", "offal"})
SEAFOOD = frozenset({"fish", "shellfish"})
ANIMAL = MEAT | SEAFOOD | {"egg", "dairy"}

DIET_RULES: dict[str, tuple[str, frozenset[str]]] = {
    "vegetarian": ("蛋奶素", MEAT | SEAFOOD),
    "vegan": ("纯素", ANIMAL),
    "noPorkNoAlcohol": ("不含猪肉和酒精", frozenset({"pork", "alcohol"})),
    "noPork": ("不吃猪肉", frozenset({"pork"})),
    "noBeef": ("不吃牛肉", frozenset({"beef"})),
    "noLamb": ("不吃羊肉", frozenset({"lamb"})),
    "noAlcohol": ("不含酒精", frozenset({"alcohol"})),
}

TAG_LABELS = {
    "peanut": "花生", "treeNut": "坚果", "shellfish": "甲壳贝类", "fish": "鱼", "egg": "蛋", "dairy": "奶",
    "gluten": "麸质", "soy": "大豆", "sesame": "芝麻", "pork": "猪肉", "beef": "牛肉", "lamb": "羊肉",
    "poultry": "禽肉", "offal": "内脏", "alcohol": "酒精", "cilantro": "香菜", "spicy": "辣椒",
}

ALLERGEN_LABELS = {
    "peanut": "花生", "treeNut": "坚果", "shellfish": "虾蟹贝类", "fish": "鱼", "egg": "鸡蛋", "dairy": "牛奶",
    "gluten": "麸质（小麦）", "soy": "大豆", "sesame": "芝麻",
}


@dataclass(frozen=True)
class Violation:
    food_id: str
    food_name: str
    reason: str


def forbidden_tags(c: HardConstraints) -> dict[str, str]:
    """每个被禁的标签对应一句原因。过敏的优先级最高，最后写入。"""
    result: dict[str, str] = {}
    for tag in sorted(c.avoided_tags):
        result[tag] = f"你不吃{TAG_LABELS.get(tag, tag)}"
    for rule in sorted(c.diet_rules):
        label, tags = DIET_RULES[rule]
        for tag in tags:
            result[tag] = f"不符合“{label}”"
    for allergen in sorted(c.allergens):
        result[allergen] = f"含过敏原：{ALLERGEN_LABELS.get(allergen, allergen)}"
    return result


def violations_for_foods(food_ids: list[str], c: HardConstraints, catalog: Catalog) -> list[Violation]:
    """查不到的食材一律算违规：无法校验的东西不放出去。"""
    forbidden = forbidden_tags(c)
    allergens = set(c.allergens)
    avoided_foods = set(c.avoided_food_ids)
    result: list[Violation] = []
    seen: set[str] = set()
    for food_id in food_ids:
        if food_id in seen:
            continue
        seen.add(food_id)
        food = catalog.food(food_id)
        if food is None:
            result.append(Violation(food_id, food_id, "食材不在成分表里，无法校验"))
            continue
        if food_id in avoided_foods:
            result.append(Violation(food_id, food.name, f"你不吃{food.name}"))
            continue
        # 过敏原先报。
        for tag in sorted(food.tags, key=lambda t: (t not in allergens, t)):
            if tag in forbidden:
                result.append(Violation(food_id, food.name, forbidden[tag]))
                break
    return result


def violations_for_recipe(recipe: Recipe, c: HardConstraints, catalog: Catalog) -> list[Violation]:
    return violations_for_foods([i.food_id for i in recipe.ingredients], c, catalog)


def is_allowed(recipe: Recipe, c: HardConstraints, catalog: Catalog) -> bool:
    return not violations_for_recipe(recipe, c, catalog)


def violations_in_text(text: str, c: HardConstraints, catalog: Catalog) -> list[Violation]:
    """模型写的文字里提到了忌口的食物。没有忌口时不查。"""
    if c.is_empty:
        return []
    mentioned = [food.id for food in catalog.foods_mentioned(text)]
    return violations_for_foods(mentioned, c, catalog)

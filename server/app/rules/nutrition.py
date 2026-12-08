"""营养计算。数值一律由成分表加代码算出，不让模型估算。与 iOS 端的算法相同。"""
from app.rules.catalog import NO_HIDDEN_OIL, Catalog, Recipe
from app.schemas import BodyInfo, Goals, MealItem, Nutrients

OIL_FOOD_ID = "oil"
# 热量显示为区间：上下各 20%，之后按评测结果调整。
RANGE_MARGIN = 0.2

# 每克食物默认带进去的油（克）。看不见的油按常见用量计入，不按零计算。
OIL_PER_GRAM = {"asIs": 0.0, "boiled": 0.0, "stirFried": 0.05, "panFried": 0.03, "braised": 0.03, "deepFried": 0.10}
OIL_LEVEL_FACTOR = {"light": 0.5, "normal": 1.0, "heavy": 1.6}

MEAL_KCAL_SHARE = {"breakfast": 0.25, "lunch": 0.35, "dinner": 0.30, "snack": 0.10}
SUGARY_KCAL_PER_100ML = 43.0
SUGARY_CARBS_PER_100ML = 10.6

ACTIVITY_FACTOR = {"sedentary": 1.2, "light": 1.375, "moderate": 1.55, "active": 1.725}


def swift_round(value: float) -> int:
    """Swift 的 rounded()：四舍五入，.5 远离零。Python 的 round() 是银行家舍入，不能直接用。"""
    return int(value + 0.5) if value >= 0 else -int(-value + 0.5)


def kcal_range(kcal: float) -> tuple[int, int]:
    low = swift_round(kcal * (1 - RANGE_MARGIN) / 10) * 10
    high = swift_round(kcal * (1 + RANGE_MARGIN) / 10) * 10
    return low, max(low, high)


def food_nutrients(food_id: str, grams: float, catalog: Catalog) -> Nutrients:
    food = catalog.food(food_id)
    if food is None or grams <= 0:
        return Nutrients()
    k = grams / 100
    return Nutrients(kcal=food.kcal * k, protein=food.protein * k, fat=food.fat * k, carbs=food.carbs * k)


def hidden_oil_grams(category: str, grams: float, method: str, oil_level: str) -> float:
    if category in NO_HIDDEN_OIL:
        return 0.0
    return grams * OIL_PER_GRAM.get(method, 0.0) * OIL_LEVEL_FACTOR.get(oil_level, 1.0)


def item_nutrients(item: MealItem, catalog: Catalog) -> Nutrients:
    food = catalog.food(item.food_id)
    if food is None:
        return Nutrients()
    total = food_nutrients(item.food_id, item.grams, catalog)
    oil = hidden_oil_grams(food.category, item.grams, item.method, item.oil_level)
    if oil > 0:
        total = total.plus(food_nutrients(OIL_FOOD_ID, oil, catalog))
    return total


def items_nutrients(items: list[MealItem], catalog: Catalog) -> Nutrients:
    total = Nutrients()
    for item in items:
        total = total.plus(item_nutrients(item, catalog))
    return total


def recipe_nutrients(recipe: Recipe, catalog: Catalog) -> Nutrients:
    """一人份。食谱里的油已经写在食材里，用量是已知的。"""
    total = Nutrients()
    for ingredient in recipe.ingredients:
        total = total.plus(food_nutrients(ingredient.food_id, ingredient.grams, catalog))
    return total


def water_nutrients(ml: int, drink: str) -> Nutrients:
    if drink != "sugary":
        return Nutrients()
    k = ml / 100
    return Nutrients(kcal=SUGARY_KCAL_PER_100ML * k, carbs=SUGARY_CARBS_PER_100ML * k)


def water_target_ml(sex: str | None) -> int:
    """《中国居民膳食指南（2022）》：成年男性 1,700 毫升，成年女性 1,500 毫升。"""
    return 1700 if sex == "male" else 1500


def default_goals(goal: str, body: BodyInfo) -> Goals:
    """由身体信息和目标估算每日目标（Mifflin-St Jeor）。都是估算，用户可以自行调整。"""
    water = water_target_ml(body.sex)
    if body.sex is None or body.age is None or body.height_cm is None or body.weight_kg is None:
        female = body.sex == "female"
        return Goals(goal=goal, kcal_target=1800 if female else 2000, protein_target=55 if female else 65,
                     water_target_ml=water)
    bmr = 10 * body.weight_kg + 6.25 * body.height_cm - 5 * body.age + (5 if body.sex == "male" else -161)
    kcal = bmr * ACTIVITY_FACTOR[body.activity]
    protein_per_kg = 1.2
    if goal == "loseFat":
        kcal *= 0.85
        protein_per_kg = 1.6
    elif goal == "gainMuscle":
        kcal *= 1.10
        protein_per_kg = 1.8
    kcal = max(kcal, 1500 if body.sex == "male" else 1200)
    return Goals(goal=goal, kcal_target=swift_round(kcal / 50) * 50,
                 protein_target=swift_round(body.weight_kg * protein_per_kg / 5) * 5, water_target_ml=water)

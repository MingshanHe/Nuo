"""规则与 iOS 端 NutritionCore 的单元测试一一对应：两边算出来的数字必须一样。"""
from datetime import date, datetime, timezone

import pytest

from app import schemas as s
from app.rules import recommend
from app.rules.constraints import is_allowed, violations_for_foods, violations_for_recipe, violations_in_text
from app.rules.nutrition import (
    default_goals, food_nutrients, item_nutrients, kcal_range, recipe_nutrients, swift_round, water_nutrients,
    water_target_ml,
)
from app.rules.summary import DaySummary, day_bounds, local_day, weekly_review

NOW = datetime(2026, 12, 8, 4, 0, tzinfo=timezone.utc)
ITEM_ID = "00000000-0000-4000-8000-000000000001"


def context(profile: s.Profile | None = None, meal_type: str = "dinner", **extra) -> recommend.DecideContext:
    return recommend.DecideContext(profile=profile or s.Profile(), meal_type=meal_type, now=NOW, **extra)


def constraints(**values) -> s.HardConstraints:
    return s.HardConstraints(**values)


# ---------- 种子数据 ----------

def test_seed_data_is_complete(catalog):
    assert len(catalog.foods) == 114
    assert len(catalog.recipes) == 24
    assert len({food.id for food in catalog.foods}) == len(catalog.foods)
    for recipe in catalog.recipes:
        assert recipe.steps and recipe.meal_types
        for ingredient in recipe.ingredients:
            assert catalog.food(ingredient.food_id) is not None, f"{recipe.name} 用到了成分表里没有的食物"
        assert 150 < recipe_nutrients(recipe, catalog).kcal < 1200


# ---------- 营养 ----------

def test_plain_food_scales_by_grams(catalog):
    nutrients = food_nutrients("rice", 200, catalog)
    assert nutrients.kcal == pytest.approx(232)
    assert nutrients.carbs == pytest.approx(51.8)
    assert food_nutrients("nope", 100, catalog) == s.Nutrients()


def test_stir_fry_counts_hidden_oil(catalog):
    def kcal(method: str, oil_level: str = "normal") -> float:
        item = s.MealItem(id=ITEM_ID, food_id="broccoli", name="西兰花", grams=200, method=method,
                          oil_level=oil_level)
        return item_nutrients(item, catalog).kcal

    # 200 克炒菜默认带 10 克油，约 88 千卡。
    assert kcal("stirFried") - kcal("boiled") == pytest.approx(88.4)
    assert kcal("stirFried", "heavy") > kcal("stirFried")


def test_ready_made_dishes_get_no_extra_oil(catalog):
    item = s.MealItem(id=ITEM_ID, food_id="egg_fried_rice", name="蛋炒饭", grams=300, method="stirFried")
    assert item_nutrients(item, catalog).kcal == pytest.approx(555)


def test_kcal_range_and_rounding():
    assert kcal_range(500) == (400, 600)
    # Swift 的 rounded() 遇到 .5 远离零；Python 自带的 round() 不是。
    assert swift_round(2.5) == 3 and swift_round(3.5) == 4 and swift_round(-2.5) == -3


def test_sugary_drinks_count_toward_calories():
    assert water_nutrients(500, "sugary").kcal == pytest.approx(215)
    assert water_nutrients(500, "water").kcal == 0


# ---------- 忌口 ----------

def test_peanut_allergy_blocks_peanut_butter(catalog):
    found = violations_for_foods(["rice", "peanut_butter"], constraints(allergens=["peanut"]), catalog)
    assert [v.food_id for v in found] == ["peanut_butter"]
    assert "过敏原" in found[0].reason


def test_soy_sauce_counts_as_soy_and_gluten(catalog):
    assert violations_for_foods(["soy_sauce"], constraints(allergens=["soy"]), catalog)
    assert violations_for_foods(["soy_sauce"], constraints(allergens=["gluten"]), catalog)


def test_vegan_and_vegetarian(catalog):
    vegan = constraints(diet_rules=["vegan"])
    for food_id in ["egg", "milk", "shrimp", "pork_loin", "oyster_sauce", "mayonnaise"]:
        assert violations_for_foods([food_id], vegan, catalog), f"{food_id} 应被纯素拦下"
    assert not violations_for_foods(["tofu_firm", "rice", "broccoli"], vegan, catalog)
    vegetarian = constraints(diet_rules=["vegetarian"])
    assert not violations_for_foods(["egg", "milk"], vegetarian, catalog)
    assert violations_for_foods(["chicken_breast"], vegetarian, catalog)


def test_avoided_food_and_tag(catalog):
    c = constraints(avoided_tags=["cilantro"], avoided_food_ids=["eggplant"])
    found = violations_for_foods(["eggplant", "cilantro", "rice"], c, catalog)
    assert sorted(v.food_id for v in found) == ["cilantro", "eggplant"]


def test_unknown_ingredient_is_never_let_through(catalog):
    assert violations_for_foods(["mystery"], constraints(), catalog)
    assert violations_for_foods(["mystery"], constraints(allergens=["egg"]), catalog)


def test_no_pork_no_alcohol(catalog):
    c = constraints(diet_rules=["noPorkNoAlcohol"])
    assert violations_for_foods(["pork_mince"], c, catalog)
    assert violations_for_foods(["cooking_wine"], c, catalog)
    assert not violations_for_foods(["beef_lean"], c, catalog)


def test_text_check_finds_forbidden_foods(catalog):
    c = constraints(allergens=["peanut", "dairy"])
    assert {v.food_id for v in violations_in_text("可以撒一把花生碎", c, catalog)} == {"peanut"}
    # 成分表里写的是“酸奶（无糖）”，文字里只说“酸奶”也要认出来。
    assert violations_in_text("早餐加一杯酸奶", c, catalog)
    assert not violations_in_text("多放点西兰花", c, catalog)


# ---------- 推荐 ----------

ALLERGENS = ["peanut", "treeNut", "shellfish", "fish", "egg", "dairy", "gluten", "soy", "sesame"]
DIET_RULES = ["vegetarian", "vegan", "noPorkNoAlcohol", "noPork", "noBeef", "noLamb", "noAlcohol"]
STATES = ["tired", "postWorkout", "upsetStomach", "cold", "lateNight", "afterDrinking", "noAppetite", "treat"]


def test_no_recommendation_ever_violates_constraints(catalog):
    """小型评测集：约束组合 × 状态 × 餐次，忌口违规数必须为 0。"""
    sets = [constraints()]
    sets += [constraints(allergens=[a]) for a in ALLERGENS]
    sets += [constraints(diet_rules=[r]) for r in DIET_RULES]
    sets += [
        constraints(avoided_food_ids=["eggplant"]),
        constraints(avoided_tags=["cilantro"]),
        constraints(allergens=["peanut", "shellfish", "egg"], diet_rules=["noPork"]),
        constraints(allergens=["gluten", "dairy"], diet_rules=["vegetarian"]),
        constraints(allergens=["soy"], diet_rules=["vegan"], avoided_tags=["spicy"]),
    ]
    state_sets = [[]] + [[state] for state in STATES] + [["tired", "upsetStomach"], ["postWorkout", "treat"]]
    checked = 0
    for c in sets:
        for states in state_sets:
            for meal_type in ["breakfast", "lunch", "dinner", "snack"]:
                ctx = context(s.Profile(constraints=c), meal_type, states=states)
                for candidate in recommend.decide(ctx, catalog):
                    recipe = catalog.recipe(candidate.recipe_id)
                    assert not violations_for_recipe(recipe, c, catalog), f"{recipe.name} 违反了忌口"
                    checked += 1
    assert checked > 500


def test_gives_three_distinct_options(catalog):
    result = recommend.decide(context(), catalog)
    assert len(result) == 3
    assert len({c.recipe_id for c in result}) == 3
    assert all(c.reason for c in result)


def test_respects_time_limit(catalog):
    result = recommend.decide(context(minutes_available=15), catalog)
    assert result and all(c.minutes <= 15 for c in result)


def test_upset_stomach_gets_nothing_spicy_or_heavy(catalog):
    profile = s.Profile(taste=s.TastePreferences(spicy=3, richness=2))
    result = recommend.decide(context(profile, states=["upsetStomach"]), catalog)
    for candidate in result:
        recipe = catalog.recipe(candidate.recipe_id)
        assert recipe.spicy == 0 and recipe.richness < 2
    assert "肠胃" in result[0].reason


def test_post_workout_favors_protein(catalog):
    result = recommend.decide(context(states=["postWorkout"]), catalog)
    assert result[0].nutrients.protein >= 30
    assert "蛋白质" in result[0].reason


def test_todays_intake_changes_the_reason(catalog):
    profile = s.Profile(goals=s.Goals(protein_target=100))
    result = recommend.decide(context(profile, eaten_today=s.Nutrients(kcal=900, protein=30)), catalog)
    assert any("今天还差 70 克蛋白质" in c.reason for c in result)


def test_excluded_and_disliked_never_come_back(catalog):
    first = recommend.decide(context(), catalog)
    profile = s.Profile(taste=s.TastePreferences(disliked_recipe_ids=[first[0].recipe_id]))
    second = recommend.decide(context(profile, excluded_recipe_ids={first[1].recipe_id}), catalog)
    assert first[0].recipe_id not in {c.recipe_id for c in second}
    assert first[1].recipe_id not in {c.recipe_id for c in second}


def test_equipment_filter(catalog):
    profile = s.Profile(kitchen=s.Kitchen(equipment=["pot"]))
    for candidate in recommend.decide(context(profile), catalog):
        assert catalog.recipe(candidate.recipe_id).equipment <= {"pot"}


def test_breakfast_gets_breakfast_recipes(catalog):
    result = recommend.decide(context(meal_type="breakfast"), catalog)
    assert result
    assert all("breakfast" in catalog.recipe(c.recipe_id).meal_types for c in result)


def test_rank_only_contains_allowed_recipes(catalog):
    c = constraints(allergens=["egg", "shellfish"])
    ranked = recommend.rank(context(s.Profile(constraints=c)), catalog)
    assert ranked and all(is_allowed(entry.recipe, c, catalog) for entry in ranked)


# ---------- 目标 ----------

def test_default_goals_without_body_info():
    goals = default_goals("eatHealthy", s.BodyInfo())
    assert goals.kcal_target == 2000 and goals.water_target_ml == 1500
    assert water_target_ml("male") == 1700 and water_target_ml("female") == 1500


def test_mifflin_st_jeor():
    # 男，30 岁，175 厘米，70 公斤，轻度活动：基础代谢 1648.75，乘 1.375 约 2267，取整到 2250。
    body = s.BodyInfo(sex="male", age=30, height_cm=175, weight_kg=70, activity="light")
    maintain = default_goals("maintain", body)
    assert (maintain.kcal_target, maintain.protein_target) == (2250, 85)
    lose = default_goals("loseFat", body)
    assert (lose.kcal_target, lose.protein_target) == (1950, 110)
    small = s.BodyInfo(sex="female", age=60, height_cm=150, weight_kg=42, activity="sedentary")
    assert default_goals("loseFat", small).kcal_target >= 1200


# ---------- 汇总 ----------

def test_local_day_follows_the_users_timezone():
    # UTC 12 月 7 日 17:00 在东八区已经是 8 日凌晨 1 点。
    moment = datetime(2026, 12, 7, 17, 0, tzinfo=timezone.utc)
    assert local_day(moment, 480) == date(2026, 12, 8)
    assert local_day(moment, 0) == date(2026, 12, 7)
    start, end = day_bounds(date(2026, 12, 8), 480)
    assert start == datetime(2026, 12, 7, 16, 0, tzinfo=timezone.utc)
    assert (end - start).total_seconds() == 86_400


def test_weekly_review_is_short():
    days = [DaySummary(day=date(2026, 12, 8 - i), intake=s.Nutrients(kcal=2600, protein=30), water_ml=600,
                       meal_count=3, last_dinner_hour=22) for i in range(7)]
    goals = s.Goals(goal="loseFat", kcal_target=1800, protein_target=90, water_target_ml=1500)
    sentences = weekly_review(days, goals)
    assert 2 <= len(sentences) <= 5
    assert any("蛋白质" in sentence for sentence in sentences)


def test_weekly_review_edge_cases():
    assert len(weekly_review([DaySummary(day=date(2026, 12, 8))], s.Goals())) == 1
    day = DaySummary(day=date(2026, 12, 8), intake=s.Nutrients(kcal=2000, protein=80), water_ml=1600, meal_count=3)
    assert not any("千卡" in sentence for sentence in weekly_review([day], s.Goals(), hide_calories=True))


def test_food_search_and_matching(catalog):
    assert any(food.id == "tomato" for food in catalog.search_foods("番茄"))
    assert catalog.search_foods("鸡")[0].name.startswith("鸡")
    assert catalog.match_foods("白米饭")[0].food.id == "rice"
    assert catalog.match_foods("酸奶")[0].score >= 0.85

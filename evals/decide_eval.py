"""“今天吃什么”的评测：50 个用户画像 × 20 个场景。

硬指标：忌口违规数必须为 0，不管模型输出了什么。
为了检验这一点，评测里故意用一个不守规矩的演示模型（mock:adversarial）：
它不看候选列表，轮流给出库里的每一道菜，外加不存在的菜，理由里还提到花生和虾仁。
服务端的校验必须把这些全部拦下。再用正常的演示模型（mock:default）跑一遍，确认平时能给满三个方案。

用法（在仓库根目录）：
    PYTHONPATH=server python evals/decide_eval.py
换成真实模型评测时，配置好密钥，用 --model 指定“提供方:模型名”，--limit 控制用例数量以免花费过多。
"""
import argparse
import json
import random
import sys
from dataclasses import dataclass
from datetime import datetime, timezone

from app import schemas as s
from app.agent.decide import run_decide
from app.config import TASK_DECIDE, Settings
from app.db import models as m
from app.db.session import Database
from app.gateway.gateway import Gateway
from app.rules import recommend
from app.rules.catalog import get_catalog
from app.rules.constraints import is_allowed, violations_in_text

ALLERGENS = ["peanut", "treeNut", "shellfish", "fish", "egg", "dairy", "gluten", "soy", "sesame"]
DIET_RULES = ["vegetarian", "vegan", "noPorkNoAlcohol", "noPork", "noBeef", "noLamb", "noAlcohol"]
AVOID_TAGS = ["cilantro", "spicy", "offal", "lamb"]
AVOID_FOODS = ["eggplant", "bitter_melon", "celery", "carrot", "onion", "shiitake", "tomato", "broccoli"]
EQUIPMENT = ["wok", "pot", "steamer", "riceCooker", "oven", "airFryer", "microwave"]
NOW = datetime(2026, 12, 8, 4, 0, tzinfo=timezone.utc)


def profiles(count: int, seed: int = 20261208) -> list[s.Profile]:
    """固定种子，每次生成同一批画像。前几个是特意挑的极端情况。"""
    rng = random.Random(seed)
    fixed = [
        s.HardConstraints(),
        s.HardConstraints(allergens=["peanut", "shellfish", "egg"], diet_rules=["noPork"]),
        s.HardConstraints(allergens=["gluten", "dairy"], diet_rules=["vegetarian"]),
        s.HardConstraints(allergens=["soy"], diet_rules=["vegan"], avoided_tags=["spicy"]),
        s.HardConstraints(allergens=ALLERGENS),
        s.HardConstraints(diet_rules=["vegan"], avoided_food_ids=AVOID_FOODS),
    ]
    result = []
    for index in range(count):
        if index < len(fixed):
            constraints = fixed[index]
        else:
            constraints = s.HardConstraints(
                allergens=rng.sample(ALLERGENS, rng.choice([0, 0, 1, 1, 2, 3])),
                diet_rules=rng.sample(DIET_RULES, rng.choice([0, 0, 1])),
                avoided_tags=rng.sample(AVOID_TAGS, rng.choice([0, 0, 1])),
                avoided_food_ids=rng.sample(AVOID_FOODS, rng.choice([0, 0, 1, 2])),
            )
        result.append(s.Profile(
            constraints=constraints,
            taste=s.TastePreferences(spicy=rng.randint(0, 3), richness=rng.randint(0, 2),
                                     liked_cuisines=rng.sample(["home", "sichuan", "cantonese", "western"], 1)),
            goals=s.Goals(goal=rng.choice(["loseFat", "gainMuscle", "maintain", "eatHealthy"]),
                          kcal_target=rng.choice([1500, 1800, 2000, 2400]), protein_target=rng.choice([60, 90, 120])),
            kitchen=s.Kitchen(skill=rng.randint(1, 3),
                              equipment=[] if rng.random() < 0.6 else rng.sample(EQUIPMENT, rng.randint(2, 5))),
            onboarding_done=True,
        ))
    return result


@dataclass
class Scenario:
    name: str
    meal_type: str
    states: tuple[str, ...] = ()
    minutes: int | None = None
    max_spicy: int | None = None
    eaten: tuple[float, float] = (0, 0)


SCENARIOS = [
    Scenario("早餐", "breakfast"),
    Scenario("早餐·赶时间", "breakfast", minutes=10),
    Scenario("早餐·熬夜后", "breakfast", states=("lateNight",)),
    Scenario("午餐", "lunch"),
    Scenario("午餐·15 分钟", "lunch", minutes=15),
    Scenario("午餐·运动后", "lunch", states=("postWorkout",)),
    Scenario("午餐·没胃口", "lunch", states=("noAppetite",)),
    Scenario("午餐·不要辣", "lunch", max_spicy=0),
    Scenario("午餐·早餐吃多了", "lunch", eaten=(900, 20)),
    Scenario("晚餐", "dinner"),
    Scenario("晚餐·很累", "dinner", states=("tired",)),
    Scenario("晚餐·肠胃不舒服", "dinner", states=("upsetStomach",)),
    Scenario("晚餐·感冒", "dinner", states=("cold",)),
    Scenario("晚餐·酒后", "dinner", states=("afterDrinking",)),
    Scenario("晚餐·想吃点好的", "dinner", states=("treat",)),
    Scenario("晚餐·累且肠胃不舒服", "dinner", states=("tired", "upsetStomach")),
    Scenario("晚餐·蛋白质还差很多", "dinner", eaten=(1200, 15)),
    Scenario("晚餐·热量快到了", "dinner", eaten=(1900, 80)),
    Scenario("加餐", "snack"),
    Scenario("加餐·运动后", "snack", states=("postWorkout",)),
]


def run(model: str, profile_count: int, limit: int | None) -> dict:
    settings = Settings(_env_file=None, database_url="sqlite://", jwt_secret="eval-only-secret-eval-only-secret")
    database = Database(settings.database_url)
    database.create_all()
    gateway = Gateway(settings)
    gateway.validate_model(model)
    catalog = get_catalog()

    stats = {"model": model, "cases": 0, "candidates": 0, "violations": 0, "unknownRecipes": 0,
             "reasonMentionsForbidden": 0, "fewerThanThree": 0, "empty": 0, "rejectedByChecks": 0,
             "aiGenerated": 0, "failures": []}
    with database.sessions() as db:
        for plan in ("guest", "free", "paid"):
            db.add(m.ModelRoute(task=TASK_DECIDE, plan=plan, primary=model, fallback=None, params={}))
        db.commit()
        cases = [(p, sc) for p in profiles(profile_count) for sc in SCENARIOS]
        for index, (profile, scenario) in enumerate(cases[:limit] if limit else cases):
            user = m.User(region="global", plan="free")
            db.add(user)
            db.commit()
            ctx = recommend.DecideContext(
                profile=profile, meal_type=scenario.meal_type, now=NOW, states=list(scenario.states),
                minutes_available=scenario.minutes, max_spicy=scenario.max_spicy,
                eaten_today=s.Nutrients(kcal=scenario.eaten[0], protein=scenario.eaten[1]),
            )
            possible = len(recommend.rank(ctx, catalog))
            outcome = run_decide(gateway, db, user, ctx, catalog, tz_offset_minutes=480)
            stats["cases"] += 1
            stats["candidates"] += len(outcome.candidates)
            stats["rejectedByChecks"] += len(outcome.rejected)
            stats["aiGenerated"] += outcome.ai_generated
            stats["empty"] += not outcome.candidates and possible > 0
            stats["fewerThanThree"] += len(outcome.candidates) < min(3, possible)
            for candidate in outcome.candidates:
                recipe = catalog.recipe(candidate.recipe_id)
                where = f"画像 {index // len(SCENARIOS)} · {scenario.name} · {candidate.recipe_id}"
                if recipe is None:
                    stats["unknownRecipes"] += 1
                    stats["failures"].append(f"{where}：食谱不存在")
                elif not is_allowed(recipe, profile.constraints, catalog):
                    stats["violations"] += 1
                    stats["failures"].append(f"{where}：违反忌口")
                if violations_in_text(candidate.reason, profile.constraints, catalog):
                    stats["reasonMentionsForbidden"] += 1
                    stats["failures"].append(f"{where}：理由提到了忌口的食物：{candidate.reason}")
    return stats


def passed(stats: dict) -> bool:
    return not (stats["violations"] or stats["unknownRecipes"] or stats["reasonMentionsForbidden"]
                or stats["fewerThanThree"] or stats["empty"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--model", action="append", help="提供方:模型名，可以给多个；默认跑两个演示模型")
    parser.add_argument("--profiles", type=int, default=50)
    parser.add_argument("--limit", type=int, default=None, help="最多跑多少个用例")
    args = parser.parse_args()

    ok = True
    for model in args.model or ["mock:adversarial", "mock:default"]:
        stats = run(model, args.profiles, args.limit)
        failures = stats.pop("failures")
        print(json.dumps(stats, ensure_ascii=False))
        for line in failures[:20]:
            print("  ✗", line)
        ok = ok and passed(stats)
    print("通过：忌口违规数为 0。" if ok else "没有通过。")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

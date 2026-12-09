"""出去吃：点菜指南的忌口过滤，以及给店写理由的接口。"""
from app import schemas as s
from app.rules.constraints import forbidden_tags
from app.rules.dish_guide import get_guide

from .conftest import guest, set_routes
from .test_api_agent import put_constraints


def allowed(constraints: dict, catalog) -> set[str]:
    guide = get_guide()
    c = s.HardConstraints.model_validate(constraints)
    return {d.id for d in guide.dishes.values() if guide.allows(d, c, catalog)}


def test_guide_is_complete_and_unconstrained_users_see_everything(catalog):
    guide = get_guide()
    assert len(guide.cuisines) >= 25 and len(guide.dishes) >= 200
    assert allowed({}, catalog) == set(guide.dishes)
    assert "restaurant" in guide.google_types and "sichuan_restaurant" not in guide.google_types


def test_guide_filters_allergens_diets_and_dislikes(catalog):
    guide = get_guide()
    peanut = allowed({"allergens": ["peanut"]}, catalog)
    assert "chinese.kungpao_chicken" not in peanut and "chinese.tomato_egg" in peanut
    # 配料带进来的标签也算：宫保鸡丁的花生来自食材，沙爹的花生来自标签。
    assert "thai.satay" not in peanut
    vegan = allowed({"dietRules": ["vegan"]}, catalog)
    assert "vegetarian.mixed_veg" in vegan and "vegetarian.egg_tofu" not in vegan
    no_eggplant = allowed({"avoidedFoodIDs": ["eggplant"]}, catalog)
    assert "chinese.braised_eggplant" not in no_eggplant
    # 任何一种忌口下，放行的菜式都不带被禁的标签。
    for constraints in ({"allergens": ["shellfish", "fish"]}, {"dietRules": ["noPorkNoAlcohol"]},
                        {"avoidedTags": ["spicy", "cilantro"]}, {"allergens": ["gluten", "soy"]}):
        c = s.HardConstraints.model_validate(constraints)
        banned = set(forbidden_tags(c))
        for dish_id in allowed(constraints, catalog):
            assert not guide.tags(guide.dishes[dish_id], catalog) & banned, dish_id


def reasons(client, headers, places, **extra):
    response = client.post("/eatout/reasons", json={"mealType": "dinner", "places": places, **extra}, headers=headers)
    assert response.status_code == 200, response.text
    return response.json()


PLACES = [
    {"key": "p1", "cuisine": "chinese", "distanceMeters": 350, "dishIDs": ["chinese.kungpao_chicken"]},
    {"key": "p2", "cuisine": "cantonese", "distanceMeters": 600,
     "dishIDs": ["cantonese.white_cut_chicken", "cantonese.blanched_greens"]},
    {"key": "p3", "cuisine": "no_such_cuisine", "distanceMeters": 100, "dishIDs": ["chinese.tomato_egg"]},
    {"key": "p4", "cuisine": "sushi", "distanceMeters": 900, "dishIDs": ["chinese.tomato_egg"]},
]


def test_reasons_skip_places_whose_dishes_break_constraints(client):
    headers = guest(client)
    put_constraints(client, headers, {"allergens": ["peanut"]})
    body = reasons(client, headers, PLACES)
    # p1 只有含花生的菜，p3 菜系不存在，p4 菜式不属于这个菜系：都不写。
    assert set(body["reasons"]) == {"p2"} and body["aiGenerated"] is True
    assert client.get("/config", headers=headers).json()["usedToday"] == 1


def test_nothing_left_means_no_model_call(client):
    headers = guest(client)
    put_constraints(client, headers, {"allergens": ["peanut"]})
    body = reasons(client, headers, PLACES[:1])
    assert body == {"reasons": {}, "engine": "rules", "aiGenerated": False}
    assert client.get("/config", headers=headers).json()["usedToday"] == 0


def test_model_reasons_are_checked_before_they_reach_the_app(client):
    set_routes(client, "mock:adversarial", tasks=["decide"])
    headers = guest(client)
    put_constraints(client, headers, {"allergens": ["peanut"]})
    places = [{"key": f"p{n}", "cuisine": "cantonese", "distanceMeters": 300,
               "dishIDs": ["cantonese.white_cut_chicken"]} for n in range(3)]
    body = reasons(client, headers, places)
    assert body == {"reasons": {}, "engine": "rules", "aiGenerated": False}


def test_reasons_respect_the_daily_limit(make_client):
    client = make_client(daily_limits={"guest": 1, "free": 20, "paid": 200})
    headers = guest(client)
    reasons(client, headers, PLACES[1:2])
    response = client.post("/eatout/reasons", json={"places": PLACES[1:2]}, headers=headers)
    assert response.status_code == 429 and response.json()["code"] == "quota_exceeded"


def test_eaten_out_dishes_can_be_logged(client, catalog):
    food = catalog.food("cantonese.white_cut_chicken")
    assert food is not None and food.category == "dish" and "poultry" in food.tags
    # 不参与搜索。
    assert all(not f.id.startswith("cantonese.") for f in catalog.search_foods("白切鸡"))
    headers = guest(client)
    from .conftest import meal
    serving = 380 / food.kcal * 100
    body = meal("cantonese.white_cut_chicken", serving, name="白切鸡")
    response = client.post("/meals", json=body, headers=headers)
    assert response.status_code == 200, response.text
    assert round(response.json()["nutrients"]["kcal"]) == 380

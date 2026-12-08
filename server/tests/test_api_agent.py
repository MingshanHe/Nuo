"""调用模型的接口。模型的输出不可信：每一条都要过代码校验，忌口违规数必须为 0。"""
import pytest

from app import schemas as s
from app.rules.constraints import is_allowed, violations_in_text

from .conftest import ADMIN, apple, bearer, change, consent, events, guest, meal, new_id, set_routes, sync

JSON = {"Accept": "application/json"}
JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 64
ALLERGIC = {"allergens": ["peanut", "shellfish", "egg"], "dietRules": ["noPork"]}


def put_constraints(client, headers, constraints: dict) -> s.HardConstraints:
    body = {"value": {"constraints": constraints}, "updatedAt": "2026-12-08T05:00:00Z"}
    assert client.put("/profile", json=body, headers=headers).status_code == 200
    return s.HardConstraints.model_validate(constraints)


def decide(client, headers, **body) -> dict:
    response = client.post("/decide", json={"mealType": "dinner", **body}, headers={**headers, **JSON})
    assert response.status_code == 200, response.text
    return response.json()


# ---------- 今天吃什么 ----------

def test_decide_streams_three_options(client, catalog):
    headers = guest(client)
    response = client.post("/decide", json={"mealType": "dinner"}, headers=headers)
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/event-stream")
    stream = events(response.text)
    assert [name for name, _ in stream] == ["status", "candidate", "candidate", "candidate", "done"]
    candidates = [data for name, data in stream if name == "candidate"]
    assert len({c["recipeID"] for c in candidates}) == 3
    for candidate in candidates:
        recipe = catalog.recipe(candidate["recipeID"])
        assert recipe is not None and "dinner" in recipe.meal_types
        assert candidate["name"] == recipe.name and candidate["reason"]
        # 热量来自食物成分表，不是模型给的。
        assert candidate["nutrients"]["kcal"] > 150
    done = stream[-1][1]
    assert done["engine"] == "mock:default" and done["aiGenerated"] is True and done["mealType"] == "dinner"

    # 推荐记录存了下来，别的设备同步时能拿到。
    [record] = sync(client, headers)["changes"]["recommendations"]
    assert record["id"] == done["recommendationID"]
    assert [c["recipeID"] for c in record["value"]["candidates"]] == [c["recipeID"] for c in candidates]


def test_decide_as_plain_json_and_reroll(client):
    headers = guest(client)
    first = decide(client, headers)
    assert len(first["candidates"]) == 3 and first["limited"] is False
    seen = [c["recipeID"] for c in first["candidates"]]
    second = decide(client, headers, excludedRecipeIDs=seen, rerollReason="太麻烦")
    assert not set(seen) & {c["recipeID"] for c in second["candidates"]}
    quick = decide(client, headers, minutesAvailable=15)
    assert quick["candidates"] and all(c["minutes"] <= 15 for c in quick["candidates"])
    assert client.post("/decide", json={"mealType": "brunch"}, headers=headers).status_code == 422


def test_a_model_that_ignores_constraints_never_gets_through(client, catalog):
    """演示模型故意给出违反忌口和不存在的菜，理由里还提到过敏原。服务端必须全部拦下。"""
    set_routes(client, "mock:adversarial")
    headers = guest(client)
    constraints = put_constraints(client, headers, ALLERGIC)
    seen: set[str] = set()
    for meal_type in ["breakfast", "lunch", "dinner", "snack"] * 3:
        result = decide(client, headers, mealType=meal_type)
        assert result["candidates"], "应该用规则补齐，而不是空手而归"
        for candidate in result["candidates"]:
            recipe = catalog.recipe(candidate["recipeID"])
            assert recipe is not None, "不存在的食谱被放出来了"
            assert is_allowed(recipe, constraints, catalog), f"{recipe.name} 违反了忌口"
            assert not violations_in_text(candidate["reason"], constraints, catalog), candidate["reason"]
            seen.add(recipe.id)
    assert seen


def test_decide_falls_back_to_rules_when_the_model_is_down(client):
    set_routes(client, "mock:broken", tasks=["decide"])
    headers = guest(client)
    result = decide(client, headers)
    assert len(result["candidates"]) == 3
    assert result["engine"] == "rules" and result["aiGenerated"] is False
    # 主模型坏了、备用模型正常时，用户感觉不到。
    set_routes(client, "mock:broken", "mock:default", tasks=["decide"])
    assert decide(client, headers)["engine"] == "mock:default"


def test_decide_over_the_daily_limit_uses_rules(make_client):
    client = make_client(daily_limits={"guest": 2, "free": 2, "paid": 2})
    headers = guest(client)
    assert decide(client, headers)["aiGenerated"] is True
    assert decide(client, headers)["aiGenerated"] is True
    third = decide(client, headers)
    assert third["limited"] is True and third["engine"] == "rules" and len(third["candidates"]) == 3
    config = client.get("/config", headers=headers).json()
    assert (config["usedToday"], config["dailyLimit"]) == (2, 2)
    # 没有规则版本可以顶替的功能，超出限额时明确拒绝。
    answer = client.post("/cook/ask", json={"recipeID": "tomato_egg_rice", "question": "怎么判断熟了？"},
                         headers=headers)
    assert answer.status_code == 429 and answer.json()["code"] == "quota_exceeded"


def test_decide_uses_todays_records_and_states(client):
    headers = bearer(apple(client))
    # 状态标签属于健康信息：没有单独同意时不使用。
    without = decide(client, headers, states=["upsetStomach"])
    sync(client, headers, consents=[change(consent(True))])
    with_consent = decide(client, headers, states=["upsetStomach"])
    assert any("肠胃" in c["reason"] for c in with_consent["candidates"])
    assert not any("肠胃" in c["reason"] for c in without["candidates"])


# ---------- 做菜问答 ----------

def test_cook_question_gets_an_answer(client):
    headers = guest(client)
    response = client.post("/cook/ask", headers=headers, json={
        "recipeID": "tomato_egg_rice", "stepIndex": 1, "servings": 2, "question": "鸡蛋炒到什么程度？"})
    assert response.status_code == 200
    answer = response.json()
    assert answer["answer"] and answer["aiGenerated"] is True and answer["engine"] == "mock:default"
    assert client.post("/cook/ask", headers=headers,
                       json={"recipeID": "no_such_recipe", "question": "？"}).status_code == 404
    assert client.post("/cook/ask", headers=headers,
                       json={"recipeID": "tomato_egg_rice", "question": ""}).status_code == 422


def test_cook_answer_never_suggests_forbidden_foods(client, catalog):
    set_routes(client, "mock:adversarial", tasks=["cook_qa"])
    headers = guest(client)
    constraints = put_constraints(client, headers, {"allergens": ["peanut", "shellfish"]})
    answer = client.post("/cook/ask", headers=headers,
                         json={"recipeID": "tofu_greens_stirfry", "question": "可以加点什么提鲜？"}).json()
    # 模型两次都建议加花生碎和虾仁：不发给用户，给一句稳妥的话。
    assert not violations_in_text(answer["answer"], constraints, catalog)
    assert answer["aiGenerated"] is False and answer["engine"] == "rules"


def test_cook_question_when_the_model_is_down(client):
    set_routes(client, "mock:broken", tasks=["cook_qa"])
    response = client.post("/cook/ask", headers=guest(client),
                           json={"recipeID": "tomato_egg_rice", "question": "火候怎么看？"})
    assert response.status_code == 503 and response.json()["code"] == "model_unavailable"


# ---------- 拍照识别 ----------

def test_photo_returns_a_draft_for_the_user_to_confirm(client):
    headers = guest(client)
    response = client.post("/meals/photo", files={"photo": ("meal.jpg", JPEG, "image/jpeg")}, headers=headers)
    assert response.status_code == 200, response.text
    draft = response.json()
    assert draft["isFood"] is True and draft["aiGenerated"] is True
    rice, dish, chicken = draft["items"]
    assert (rice["foodID"], rice["grams"], rice["method"]) == ("rice", 150, "asIs")
    assert chicken["foodID"] == "chicken_breast" and chicken["method"] == "panFried"
    # 对不上成分表的食物不硬凑，给出相近的选项让用户选。
    assert dish["foodID"] is None and dish["alternatives"]
    # 米饭 150 克 174 千卡；鸡胸肉 120 克 141.6 千卡，煎的默认计入 3.6 克油。
    expected = 174 + 141.6 + 3.6 * 8.84
    assert draft["nutrients"]["kcal"] == pytest.approx(expected)
    assert draft["kcalLow"] < expected < draft["kcalHigh"]
    # 只是草稿：用户确认之前不写入记录。
    assert sync(client, headers)["changes"]["meals"] == []


def test_photo_warns_about_forbidden_foods(client):
    headers = guest(client)
    put_constraints(client, headers, {"dietRules": ["vegetarian"]})
    draft = client.post("/meals/photo", files={"photo": ("meal.jpg", JPEG, "image/jpeg")}, headers=headers).json()
    chicken = draft["items"][2]
    assert chicken["foodID"] == "chicken_breast" and chicken["warning"]
    assert draft["items"][0]["warning"] is None


def test_photo_upload_is_validated(make_client):
    client = make_client(max_photo_bytes=1000)
    headers = guest(client)
    not_image = client.post("/meals/photo", files={"photo": ("a.jpg", b"<html>hello</html>", "image/jpeg")},
                            headers=headers)
    assert not_image.status_code == 415
    too_big = client.post("/meals/photo", files={"photo": ("a.jpg", JPEG + b"\x00" * 2000, "image/jpeg")},
                          headers=headers)
    assert too_big.status_code == 413
    assert client.post("/meals/photo", headers=headers).status_code == 422


# ---------- 每周回顾 ----------

def log_week(client, headers, days: int = 5) -> None:
    from datetime import datetime, timedelta, timezone

    now = datetime.now(timezone.utc).replace(microsecond=0)
    changes = []
    for offset in range(days):
        moment = (now - timedelta(days=offset, minutes=5)).isoformat().replace("+00:00", "Z")
        changes.append(change(meal("rice", 300, date=moment)))
    sync(client, headers, meals=changes)


def test_weekly_review_without_records(client):
    review = client.get("/insights/weekly", headers=guest(client)).json()
    assert len(review["sentences"]) == 1 and review["engine"] == "rules" and review["aiGenerated"] is False


def test_weekly_review_is_short_and_respects_constraints(client, catalog):
    headers = guest(client)
    constraints = put_constraints(client, headers, {"allergens": ["egg", "dairy"]})
    log_week(client, headers)
    review = client.get("/insights/weekly", headers=headers).json()
    assert 2 <= len(review["sentences"]) <= 5
    text = "".join(review["sentences"])
    assert "蛋白质" in text
    # 对鸡蛋和奶过敏的人，不能建议“加一个鸡蛋或一杯酸奶”。
    assert not violations_in_text(text, constraints, catalog)
    assert "豆浆" in text
    assert review["aiGenerated"] is True

    hidden = client.get("/insights/weekly?hideCalories=true", headers=headers).json()
    assert "千卡" not in "".join(hidden["sentences"])


def test_weekly_review_uses_rules_when_the_task_is_off(client):
    set_routes(client, "mock:default", tasks=["weekly_review"], enabled=False)
    headers = guest(client)
    log_week(client, headers)
    review = client.get("/insights/weekly", headers=headers).json()
    assert review["engine"] == "rules" and review["aiGenerated"] is False and len(review["sentences"]) >= 2
    assert client.get("/config", headers=headers).json()["features"]["weeklyReview"] is False


# ---------- 后台 ----------

def test_admin_needs_its_token(client, make_client):
    assert client.get("/admin/model-routes").status_code == 403
    assert client.get("/admin/model-routes", headers={"X-Admin-Token": "wrong"}).status_code == 403
    # 用户的访问令牌不能当后台令牌用。
    assert client.get("/admin/usage", headers=guest(client)).status_code == 403
    # 没有配置后台令牌时，后台接口不存在。
    closed = make_client(admin_token="")
    assert closed.get("/admin/model-routes", headers=ADMIN).status_code == 404


def test_admin_edits_routes_without_a_release(client):
    listing = client.get("/admin/model-routes", headers=ADMIN).json()
    assert listing["providers"] == ["mock"]
    assert len(listing["routes"]) == 12 and all(r["primary"] == "mock:default" for r in listing["routes"])

    def put(**route):
        body = {"routes": [{"task": "decide", "plan": "guest", "primary": "mock:default", **route}]}
        return client.put("/admin/model-routes", json=body, headers=ADMIN)

    # 这个区域没有配置的提供方、写错的任务名，都不让存。
    assert put(primary="anthropic:claude-opus-5-5").status_code == 422
    assert put(fallback="deepseek:some-model").status_code == 422
    assert put(task="poetry").status_code == 422
    assert put(plan="platinum").status_code == 422

    headers = guest(client)
    assert decide(client, headers)["engine"] == "mock:default"
    assert put(enabled=False).status_code == 200
    # 下一次请求就生效。
    assert decide(client, headers)["engine"] == "rules"
    assert client.get("/config", headers=headers).json()["features"]["decide"] is False


def test_admin_usage_counts_calls_and_failures(client):
    headers = guest(client)
    decide(client, headers)
    set_routes(client, "mock:broken", "mock:default", tasks=["cook_qa"])
    client.post("/cook/ask", headers=headers, json={"recipeID": "tomato_egg_rice", "question": "火候怎么看？"})

    usage = client.get("/admin/usage?days=1", headers=ADMIN).json()
    rows = {(row["task"], row["model"]): row for row in usage["rows"]}
    # 推荐：一次查候选的工具调用，一次给出结果。
    assert rows[("decide", "mock:default")]["calls"] == 2
    assert rows[("cook_qa", "mock:broken")]["failures"] == 1
    assert rows[("cook_qa", "mock:default")]["failures"] == 0
    assert usage["totalCalls"] == 4 and usage["activeUsers"] == 1
    assert rows[("decide", "mock:default")]["inputTokens"] > 0

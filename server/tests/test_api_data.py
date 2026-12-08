"""画像、记录、时间线、同步。"""
import pytest

from .conftest import apple, bearer, change, consent, guest, meal, new_id, sync

PROFILE = {
    "constraints": {"allergens": ["peanut"], "dietRules": ["noPork"], "avoidedTags": ["cilantro"],
                    "avoidedFoodIDs": ["eggplant"]},
    "taste": {"spicy": 2, "richness": 1, "likedCuisines": ["sichuan"], "likedRecipeIDs": [],
              "dislikedRecipeIDs": ["mapo_tofu_rice"]},
    "goals": {"goal": "loseFat", "kcalTarget": 1800, "proteinTarget": 90, "waterTargetML": 1700, "isCustom": True},
    "body": {"sex": "male", "age": 30, "heightCM": 175, "weightKG": 70, "activity": "light"},
    "kitchen": {"skill": 3, "equipment": ["wok", "riceCooker"]},
    "onboardingDone": True,
}
EMPTY_BODY = {"sex": None, "age": None, "heightCM": None, "weightKG": None, "activity": "light"}


def envelope(value: dict = PROFILE, updated_at: str = "2026-12-08T05:00:00Z") -> dict:
    return {"value": value, "updatedAt": updated_at}


# ---------- 画像 ----------

def test_profile_defaults_then_round_trip(client):
    headers = guest(client)
    initial = client.get("/profile", headers=headers).json()
    assert initial["value"]["onboardingDone"] is False and initial["updatedAt"] == "1970-01-01T00:00:00Z"

    saved = client.put("/profile", json=envelope(), headers=headers).json()
    assert saved["updatedAt"] == "2026-12-08T05:00:00Z"
    # 字段名和 iOS 端的属性名一致，硬约束原样保存。
    assert saved["value"]["constraints"] == PROFILE["constraints"]
    assert saved["value"]["goals"] == PROFILE["goals"]
    assert saved["value"]["taste"] == PROFILE["taste"]
    assert saved["value"]["kitchen"] == PROFILE["kitchen"]
    assert client.get("/profile", headers=headers).json() == saved


def test_body_info_is_only_stored_with_health_consent(client):
    headers = guest(client)
    saved = client.put("/profile", json=envelope(), headers=headers).json()
    assert saved["value"]["body"] == EMPTY_BODY

    sync(client, headers, consents=[change(consent(True))])
    saved = client.put("/profile", json=envelope(updated_at="2026-12-08T06:00:00Z"), headers=headers).json()
    assert saved["value"]["body"] == PROFILE["body"]


def test_older_profile_does_not_overwrite_newer(client):
    headers = guest(client)
    client.put("/profile", json=envelope(), headers=headers)
    stale = {**PROFILE, "goals": {**PROFILE["goals"], "kcalTarget": 2500}}
    answer = client.put("/profile", json=envelope(stale, "2026-12-01T00:00:00Z"), headers=headers).json()
    assert answer["value"]["goals"]["kcalTarget"] == 1800 and answer["updatedAt"] == "2026-12-08T05:00:00Z"


def test_invalid_profile_is_rejected(client):
    headers = guest(client)
    bad = {**PROFILE, "constraints": {"allergens": ["unicorn"]}}
    assert client.put("/profile", json=envelope(bad), headers=headers).status_code == 422


# ---------- 饮食、饮水、时间线 ----------

def test_meal_nutrition_comes_from_the_food_table(client):
    headers = guest(client)
    view = client.post("/meals", json=meal("rice", 200), headers=headers).json()
    assert view["nutrients"]["kcal"] == pytest.approx(232)
    assert (view["kcalLow"], view["kcalHigh"]) == (190, 280)
    # 炒菜默认计入看不见的油。
    fried = client.post("/meals", json=meal("broccoli", 200, method="stirFried", name="西兰花"), headers=headers).json()
    boiled = client.post("/meals", json=meal("broccoli", 200, method="boiled", name="西兰花"), headers=headers).json()
    assert fried["nutrients"]["kcal"] - boiled["nutrients"]["kcal"] == pytest.approx(88.4)
    # 成分表里没有的食物不计入，并且明确指出来。
    unknown = client.post("/meals", json=meal("dragon_meat", 100, name="龙肉"), headers=headers).json()
    assert unknown["nutrients"]["kcal"] == 0 and unknown["unknownFoodIDs"] == ["dragon_meat"]


def test_timeline_groups_by_the_users_local_day(client):
    headers = guest(client)
    # UTC 12 月 7 日 17:00 在东八区是 8 日凌晨。
    late = meal("rice", 200, date="2026-12-07T17:00:00Z", meal_type="snack")
    noon = meal("chicken_breast", 100, date="2026-12-08T04:00:00Z", name="鸡胸肉")
    for value in (late, noon):
        assert client.post("/meals", json=value, headers=headers).status_code == 200
    water = {"id": new_id(), "date": "2026-12-08T02:00:00Z", "ml": 250, "drink": "water"}
    sugary = {"id": new_id(), "date": "2026-12-08T03:00:00Z", "ml": 500, "drink": "sugary"}
    first = client.post("/water?tzOffsetMinutes=480", json=water, headers=headers).json()
    second = client.post("/water?tzOffsetMinutes=480", json=sugary, headers=headers).json()
    assert first["totalML"] == 250 and second["totalML"] == 750 and second["targetML"] == 1500

    shanghai = client.get("/timeline?from=2026-12-07&to=2026-12-08&tzOffsetMinutes=480", headers=headers).json()
    assert [day["day"] for day in shanghai["days"]] == ["2026-12-07", "2026-12-08"]
    assert shanghai["days"][0]["meals"] == []
    today = shanghai["days"][1]
    assert [view["meal"]["id"] for view in today["meals"]] == [late["id"], noon["id"]]
    assert today["waterML"] == 750
    assert today["intake"]["kcal"] == pytest.approx(232 + 118 + 215)

    utc = client.get("/timeline?from=2026-12-07&to=2026-12-08", headers=headers).json()
    assert [view["meal"]["id"] for view in utc["days"][0]["meals"]] == [late["id"]]

    assert client.delete(f"/meals/{late['id']}", headers=headers).status_code == 204
    assert client.delete(f"/water/{sugary['id']}", headers=headers).status_code == 204
    after = client.get("/timeline?from=2026-12-08&to=2026-12-08&tzOffsetMinutes=480", headers=headers).json()
    assert [view["meal"]["id"] for view in after["days"][0]["meals"]] == [noon["id"]]
    assert after["days"][0]["waterML"] == 250
    assert client.get("/timeline?from=2026-01-01&to=2026-12-08", headers=headers).status_code == 422


def test_users_cannot_see_each_others_records(client):
    one, two = guest(client, "device-0000-0000-0001"), guest(client, "device-0000-0000-0002")
    value = meal()
    client.post("/meals", json=value, headers=one)
    assert sync(client, two)["changes"]["meals"] == []
    # 另一个用户删不掉它。
    client.delete(f"/meals/{value['id']}", headers=two)
    assert [c["deleted"] for c in sync(client, one)["changes"]["meals"]] == [False]


# ---------- 同步 ----------

def test_sync_moves_records_between_devices(client):
    headers = bearer(apple(client))
    value = meal()
    water = {"id": new_id(), "date": "2026-12-08T02:00:00Z", "ml": 250, "drink": "tea"}
    weight = {"id": new_id(), "date": "2026-12-08T01:00:00Z", "kg": 70.5, "fromHealth": False}
    feedback = {"id": new_id(), "date": "2026-12-08T04:30:00Z", "recommendationID": None,
                "recipeID": "tomato_egg_rice", "action": "liked", "reason": None}

    pushed = sync(client, headers, meals=[change(value)], waters=[change(water)], weights=[change(weight)],
                  feedback=[change(feedback)])
    # 自己刚推上去的记录不会被原样发回来。
    assert all(pushed["changes"][kind] == [] for kind in pushed["changes"])
    assert pushed["cursor"] == 4 and pushed["more"] is False

    # 另一台设备从头拉取。
    pulled = sync(client, headers)
    assert pulled["cursor"] == 4
    [got] = pulled["changes"]["meals"]
    assert got["value"]["items"] == value["items"] and got["value"]["mealType"] == "lunch"
    assert got["updatedAt"] == "2026-12-08T05:00:00Z" and got["deleted"] is False
    assert pulled["changes"]["waters"][0]["value"] == water
    assert pulled["changes"]["weights"][0]["value"] == weight
    assert pulled["changes"]["feedback"][0]["value"] == feedback
    # 已经同步到的位置之后没有新东西。
    assert all(rows == [] for rows in sync(client, headers, since=4)["changes"].values())


def test_newer_edit_wins_and_stale_edit_gets_the_server_copy(client):
    headers = bearer(apple(client))
    value = meal("rice", 200)
    sync(client, headers, meals=[change(value, "2026-12-08T05:00:00Z")])

    newer = {**value, "title": "改过的"}
    cursor = sync(client, headers, since=1, meals=[change(newer, "2026-12-08T06:00:00Z")])["cursor"]
    assert sync(client, headers)["changes"]["meals"][0]["value"]["title"] == "改过的"

    # 另一台设备带着更早的修改来：不覆盖，并且把云端的版本带回去。
    stale = {**value, "title": "过时的"}
    answer = sync(client, headers, since=cursor, meals=[change(stale, "2026-12-08T05:30:00Z")])
    assert [c["value"]["title"] for c in answer["changes"]["meals"]] == ["改过的"]
    assert answer["cursor"] == cursor


def test_deletes_travel_as_tombstones(client):
    headers = bearer(apple(client))
    value = meal()
    cursor = sync(client, headers, meals=[change(value)])["cursor"]
    sync(client, headers, since=cursor, meals=[change(value, "2026-12-08T07:00:00Z", deleted=True)])

    [gone] = sync(client, headers, since=cursor)["changes"]["meals"]
    assert gone["id"] == value["id"] and gone["deleted"] is True and gone["value"] is None
    # 删除之后，更早的修改不能让它复活。
    sync(client, headers, meals=[change(value, "2026-12-08T06:00:00Z")])
    assert sync(client, headers)["changes"]["meals"][0]["deleted"] is True
    assert client.get("/timeline?from=2026-12-08&to=2026-12-08", headers=headers).json()["days"][0]["meals"] == []


def test_health_data_needs_consent_and_is_cleared_when_withdrawn(client):
    headers = bearer(apple(client))
    state = {"id": new_id(), "date": "2026-12-08T03:30:00Z", "states": ["tired", "postWorkout"]}

    # 没有单独同意：状态标签和身体信息都不保存。
    sync(client, headers, states=[change(state)], profile=envelope())
    pulled = sync(client, headers)
    assert pulled["changes"]["states"] == [] and pulled["profile"]["value"]["body"] == EMPTY_BODY

    # 同意之后可以保存。同意和数据在同一次请求里时，先处理同意。
    granted = consent(True, "2026-12-08T04:00:00Z")
    sync(client, headers, consents=[change(granted)], states=[change(state)],
         profile=envelope(updated_at="2026-12-08T06:00:00Z"))
    pulled = sync(client, headers)
    assert pulled["changes"]["states"][0]["value"]["states"] == ["tired", "postWorkout"]
    assert pulled["profile"]["value"]["body"] == PROFILE["body"]
    timeline = client.get("/timeline?from=2026-12-08&to=2026-12-08", headers=headers).json()
    assert timeline["days"][0]["states"] == ["tired", "postWorkout"]

    # 撤回同意：云端的身体信息和状态标签一并清除，其他设备会收到。
    cursor = pulled["cursor"]
    withdrawn = consent(False, "2026-12-08T08:00:00Z")
    answer = sync(client, headers, since=cursor, consents=[change(withdrawn, "2026-12-08T08:00:00Z")])
    assert answer["profile"]["value"]["body"] == EMPTY_BODY
    [tombstone] = answer["changes"]["states"]
    assert tombstone["deleted"] is True and tombstone["value"] is None
    assert answer["profile"]["value"]["constraints"] == PROFILE["constraints"]


def test_sync_rejects_malformed_changes(client):
    headers = guest(client)
    bad = meal()
    bad["mealType"] = "brunch"
    assert client.post("/sync", json={"changes": {"meals": [change(bad)]}}, headers=headers).status_code == 422
    assert client.post("/sync", json={"since": -1}, headers=headers).status_code == 422

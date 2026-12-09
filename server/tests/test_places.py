"""出去吃：Google 找店的中转和限额、店铺评分、举报。"""
from datetime import datetime, timedelta, timezone

import httpx

from app.activity import allow
from app.db import models as m
from app.providers.google_places import (FIELDS, GooglePlacesClient, Place, PlacesError, PlacesQuotaExceeded,
                                         google_places_client, parse_place)

from .conftest import ADMIN, apple, bearer, guest

RAW = {
    "id": "ChIJ-test-place-1",
    "displayName": {"text": "小馆", "languageCode": "zh"},
    "types": ["chinese_restaurant", "restaurant", "food"],
    "primaryType": "chinese_restaurant",
    "location": {"latitude": 1.30012, "longitude": 103.85543},
    "rating": 4.4, "userRatingCount": 321, "priceLevel": "PRICE_LEVEL_MODERATE",
    "currentOpeningHours": {"openNow": True},
    "googleMapsUri": "https://maps.google.com/?cid=1",
    "shortFormattedAddress": "1 Test Road",
}


class FakePlaces:
    def __init__(self, error: Exception | None = None):
        self.error = error
        self.calls: list[tuple] = []

    def nearby(self, latitude, longitude, radius_m, types, language):
        self.calls.append((latitude, longitude, radius_m, types, language))
        if self.error:
            raise self.error
        return [parse_place(RAW)]


def search(client, headers, **extra):
    body = {"latitude": 1.300123, "longitude": 103.855432, "radiusMeters": 800,
            "includedTypes": ["chinese_restaurant", "Bad Type", "sichuan_restaurant", "chinese_restaurant"], **extra}
    return client.post("/places/nearby", json=body, headers=headers)


def test_google_search_is_relayed_with_a_rounded_location(make_client):
    places = FakePlaces()
    client = make_client(places=places)
    headers = guest(client)
    assert client.get("/config", headers=headers).json()["features"]["googlePlaces"] is True
    response = search(client, headers)
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["remainingToday"] == 2
    place = body["places"][0]
    assert place["placeID"] == "ChIJ-test-place-1" and place["name"] == "小馆"
    assert place["priceLevel"] == 2 and place["openNow"] is True and place["ratingCount"] == 321
    assert place["mapsURL"].startswith("https://maps.google.com")
    # 位置取整到三位小数（约 100 米），类型去重、去掉不合规的。
    assert places.calls == [(1.3, 103.855, 800, ["chinese_restaurant"], "zh-CN")]


def test_google_search_limits_per_user_and_overall(make_client):
    client = make_client(places=FakePlaces(), google_places_per_day=4)
    first = guest(client, "device-0000-0000-0001")
    for _ in range(3):
        assert search(client, first).status_code == 200
    blocked = search(client, first)
    assert blocked.status_code == 429 and blocked.json()["code"] == "places_user_limit"
    second = guest(client, "device-0000-0000-0002")
    assert search(client, second).status_code == 200
    overall = search(client, second)
    assert overall.status_code == 429 and overall.json()["code"] == "places_global_limit"


def test_google_search_problems_point_back_to_apple_maps(make_client):
    client = make_client()
    headers = guest(client)
    assert client.get("/config", headers=headers).json()["features"]["googlePlaces"] is False
    assert search(client, headers).json()["code"] == "places_unavailable"

    quota = make_client(places=FakePlaces(PlacesQuotaExceeded("quota")))
    assert search(quota, guest(quota)).json()["code"] == "places_global_limit"
    failing = make_client(places=FakePlaces(PlacesError("down")))
    response = search(failing, guest(failing))
    assert response.status_code == 502 and response.json()["code"] == "places_failed"


def test_google_client_request_and_parsing():
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["headers"] = request.headers
        seen["body"] = request.read()
        return httpx.Response(200, json={"places": [RAW, {"id": "no-location"}]})

    client = GooglePlacesClient("key-for-tests", http=httpx.Client(transport=httpx.MockTransport(handler)))
    places = client.nearby(1.3, 103.855, 800, [], "zh-CN")
    assert [p.place_id for p in places] == ["ChIJ-test-place-1"]
    assert seen["headers"]["X-Goog-FieldMask"] == FIELDS
    assert b'"includedTypes":["restaurant"]' in seen["body"].replace(b" ", b"")
    assert b'"rankPreference":"DISTANCE"' in seen["body"].replace(b" ", b"")

    limited = GooglePlacesClient("k", http=httpx.Client(transport=httpx.MockTransport(
        lambda r: httpx.Response(429, json={}))))
    try:
        limited.nearby(1.3, 103.8, 500, [], "en")
        raise AssertionError("应当报配额用完")
    except PlacesQuotaExceeded:
        pass
    assert parse_place({"id": "x", "location": {"latitude": 1, "longitude": 2}}) == Place(
        "x", "", [], None, 1.0, 2.0, None, None, None, None, None, None)
    assert google_places_client("", "global") is None and google_places_client("k", "cn") is None


def rate(client, headers, place="apple-place-1", stars=4, tags=None, source="apple"):
    return client.put(f"/places/ratings/{source}/{place}", json={"stars": stars, "tags": tags or []},
                      headers=headers)


def lookup(client, headers, places, source="apple"):
    response = client.post("/places/ratings/lookup", json={"source": source, "placeIDs": places}, headers=headers)
    assert response.status_code == 200, response.text
    return {row["placeID"]: row for row in response.json()["ratings"]}


def test_own_rating_round_trip(client):
    headers = guest(client)
    response = rate(client, headers, tags=["healthyOptions", "pricey", "healthyOptions"])
    assert response.status_code == 200, response.text
    assert response.json()["mine"]["tags"] == ["healthyOptions", "pricey"]
    assert rate(client, headers, stars=2).status_code == 200
    found = lookup(client, headers, ["apple-place-1", "apple-place-2"])
    assert list(found) == ["apple-place-1"]
    assert found["apple-place-1"]["mine"]["stars"] == 2 and found["apple-place-1"]["community"] is None
    # 两个来源的评分分开。
    assert lookup(client, headers, ["apple-place-1"], source="google") == {}
    assert client.get("/places/ratings/mine", headers=headers).json()[0]["placeID"] == "apple-place-1"
    assert client.delete("/places/ratings/apple/apple-place-1", headers=headers).status_code == 204
    assert lookup(client, headers, ["apple-place-1"]) == {}


def test_bad_ratings_are_rejected(client):
    headers = guest(client)
    assert rate(client, headers, stars=6).status_code == 422
    assert rate(client, headers, tags=["great"]).status_code == 422
    assert rate(client, headers, source="yelp").status_code == 422


def test_average_needs_five_signed_in_users_and_ignores_guests(client):
    viewer = guest(client, "device-0000-0000-0099")
    for n in range(6):
        rate(client, guest(client, f"device-0000-0000-00{n:02d}"), stars=1)
    signed = [bearer(apple(client, f"apple-user-{n}")) for n in range(5)]
    for n, headers in enumerate(signed[:4]):
        rate(client, headers, stars=5, tags=["healthyOptions"] if n % 2 else [])
    assert lookup(client, viewer, ["apple-place-1"]) == {}
    rate(client, signed[4], stars=4, tags=["healthyOptions", "goodPortions"])
    shared = lookup(client, viewer, ["apple-place-1"])["apple-place-1"]["community"]
    # 游客的 1 星不计入。
    assert shared == {"average": 4.8, "count": 5, "tagShares": {"goodPortions": 0.2, "healthyOptions": 0.6}}

    # 后台作废一个账户的评分后，人数不够，平均分不再显示。
    with client.nuo.database.sessions() as db:
        user_id = db.query(m.Identity.user_id).filter(m.Identity.subject == "apple-user-0").scalar()
    voided = client.post(f"/admin/users/{user_id}/void-ratings", headers=ADMIN)
    assert voided.json() == {"voided": 1}
    assert lookup(client, viewer, ["apple-place-1"]) == {}
    # 本人仍然看得到自己的评分。
    assert lookup(client, signed[0], ["apple-place-1"])["apple-place-1"]["mine"]["stars"] == 5

    # 删除账户后它的评分消失，平均分随之重算。
    rate(client, bearer(apple(client, "apple-user-9")), stars=1)
    assert lookup(client, viewer, ["apple-place-1"])["apple-place-1"]["community"]["count"] == 5
    assert client.delete("/account", headers=signed[1]).status_code == 204
    assert lookup(client, viewer, ["apple-place-1"]) == {}


def test_new_ratings_per_day_are_capped_but_edits_are_free(make_client):
    client = make_client(place_ratings_per_user_day=2)
    headers = guest(client)
    assert rate(client, headers, "p1").status_code == 200
    assert rate(client, headers, "p2").status_code == 200
    blocked = rate(client, headers, "p3")
    assert blocked.status_code == 429 and blocked.json()["code"] == "ratings_limit"
    assert rate(client, headers, "p1", stars=1).status_code == 200


def test_reports_reach_the_admin_list(make_client):
    client = make_client(place_reports_per_user_day=2)
    headers = guest(client)
    body = {"source": "google", "placeID": "ChIJ-test-place-1", "reason": "closed"}
    assert client.post("/places/reports", json=body, headers=headers).status_code == 204
    assert client.post("/places/reports", json=body, headers=headers).status_code == 204
    assert client.post("/places/reports", json=body, headers=headers).status_code == 429
    assert client.post("/places/reports", json={**body, "reason": "spam"}, headers=headers).status_code == 422
    assert client.get("/admin/place-reports").status_code in (401, 403)
    rows = client.get("/admin/place-reports", headers=ADMIN).json()
    assert rows[0]["reports"] == 2 and rows[0]["placeID"] == "ChIJ-test-place-1"


def test_daily_and_hourly_counters_do_not_clean_each_other_up(client):
    now = datetime(2026, 12, 9, 10, tzinfo=timezone.utc)
    with client.nuo.database.sessions() as db:
        assert allow(db, "daily", 1, now=now, daily=True)
        db.commit()
        # 几个小时后，按小时的计数清理旧时间段，不能把今天按天的计数清掉。
        assert allow(db, "hourly", 5, now=now + timedelta(hours=5))
        db.commit()
        assert not allow(db, "daily", 1, now=now + timedelta(hours=5), daily=True)
        # 第二天重新计数，前天的计数被清掉。
        assert allow(db, "daily", 1, now=now + timedelta(days=3), daily=True)
        db.commit()
        periods = {row.period for row in db.query(m.RateBucket).filter(m.RateBucket.bucket == "daily")}
        assert periods == {"D2026-12-12"}

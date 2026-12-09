"""Google 地图的附近搜索（Places API (New) 的 searchNearby）。

只做转发：手机给出取整后的位置和范围，这里向 Google 请求一次，原样转回手机。
按 Google 的条款，店名、地址、评分都不保存；位置不写进日志。
"""
import logging
from dataclasses import dataclass
from typing import Protocol

import httpx

log = logging.getLogger("nuo.places")

SEARCH_URL = "https://places.googleapis.com/v1/places:searchNearby"
# 评分、人均和营业时间属于 Enterprise 档，按次计费。只要用得上的字段。
FIELDS = ",".join([
    "places.id", "places.displayName", "places.types", "places.primaryType", "places.location",
    "places.rating", "places.userRatingCount", "places.priceLevel", "places.currentOpeningHours.openNow",
    "places.googleMapsUri", "places.shortFormattedAddress",
])
PRICE_LEVELS = {
    "PRICE_LEVEL_FREE": 0, "PRICE_LEVEL_INEXPENSIVE": 1, "PRICE_LEVEL_MODERATE": 2,
    "PRICE_LEVEL_EXPENSIVE": 3, "PRICE_LEVEL_VERY_EXPENSIVE": 4,
}


class PlacesError(Exception):
    pass


class PlacesQuotaExceeded(PlacesError):
    """Google 那边的配额（项目里设的每日上限）用完了。"""


@dataclass
class Place:
    place_id: str
    name: str
    types: list[str]
    primary_type: str | None
    latitude: float
    longitude: float
    rating: float | None
    rating_count: int | None
    price_level: int | None
    open_now: bool | None
    maps_url: str | None
    address: str | None


class PlacesClient(Protocol):
    def nearby(self, latitude: float, longitude: float, radius_m: float, types: list[str],
               language: str) -> list[Place]: ...


def parse_place(raw: dict) -> Place | None:
    location = raw.get("location") or {}
    if not raw.get("id") or "latitude" not in location or "longitude" not in location:
        return None
    hours = raw.get("currentOpeningHours") or {}
    return Place(
        place_id=raw["id"],
        name=(raw.get("displayName") or {}).get("text") or "",
        types=list(raw.get("types") or []),
        primary_type=raw.get("primaryType"),
        latitude=float(location["latitude"]),
        longitude=float(location["longitude"]),
        rating=raw.get("rating"),
        rating_count=raw.get("userRatingCount"),
        price_level=PRICE_LEVELS.get(raw.get("priceLevel", "")),
        open_now=hours.get("openNow"),
        maps_url=raw.get("googleMapsUri"),
        address=raw.get("shortFormattedAddress"),
    )


class GooglePlacesClient:
    def __init__(self, api_key: str, http: httpx.Client | None = None):
        self.api_key = api_key
        self.http = http or httpx.Client(timeout=8)

    def nearby(self, latitude: float, longitude: float, radius_m: float, types: list[str],
               language: str) -> list[Place]:
        body = {
            "includedTypes": types or ["restaurant"],
            "maxResultCount": 20,
            "rankPreference": "DISTANCE",
            "languageCode": language,
            "locationRestriction": {"circle": {"center": {"latitude": latitude, "longitude": longitude},
                                               "radius": radius_m}},
        }
        headers = {"X-Goog-Api-Key": self.api_key, "X-Goog-FieldMask": FIELDS}
        try:
            response = self.http.post(SEARCH_URL, json=body, headers=headers)
        except httpx.HTTPError as error:
            # 不记录请求内容：里面有位置。
            log.warning("Google 找店请求失败：%s", type(error).__name__)
            raise PlacesError("request failed") from error
        if response.status_code == 429:
            log.warning("Google 找店的配额用完了")
            raise PlacesQuotaExceeded("quota")
        if response.status_code != 200:
            log.warning("Google 找店返回 %s", response.status_code)
            raise PlacesError(f"status {response.status_code}")
        places = [parse_place(raw) for raw in response.json().get("places", [])]
        return [place for place in places if place is not None]


def google_places_client(api_key: str, region: str) -> PlacesClient | None:
    """没有密钥，或者是国内版，就不提供 Google 找店。"""
    if not api_key.strip() or region != "global":
        return None
    return GooglePlacesClient(api_key.strip())

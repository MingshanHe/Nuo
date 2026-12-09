"""出去吃：Google 找店的中转、店铺评分和举报。

找店的结果不落库，位置不写日志；评分只存店铺编号、星级和标签。
"""
import logging
from datetime import datetime, timezone
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import JSONResponse
from pydantic import Field
from sqlalchemy import delete, func, select, update

from app import schemas as s
from app.activity import allow, remaining
from app.api.deps import CurrentUser, Db, State, require_admin
from app.db import models as m
from app.providers.google_places import PlacesError, PlacesQuotaExceeded
from app.rules.dish_guide import get_guide

router = APIRouter()
admin_router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])
log = logging.getLogger("nuo.places")

Source = Literal["apple", "google"]
RatingTag = Literal["healthyOptions", "goodPortions", "customizable", "oilySalty", "pricey"]
ReportReason = Literal["closed", "wrongInfo", "wrongCuisine", "other"]


def _limited(code: str, detail: str) -> JSONResponse:
    return JSONResponse({"detail": detail, "code": code}, status_code=429)


# ---------- Google 找店 ----------

class NearbyRequest(s.ApiModel):
    # 手机先把位置取整到约 100 米；这里再取整一次，不信任手机。
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    radius_meters: float = Field(ge=100, le=5000)
    included_types: list[str] = Field(default=[], max_length=20)
    language: Literal["zh-CN", "zh-TW", "en"] = "zh-CN"


class NearbyPlace(s.ApiModel):
    place_id: str
    name: str
    types: list[str]
    primary_type: str | None
    latitude: float
    longitude: float
    rating: float | None
    rating_count: int | None
    # 0 到 4，Google 的人均档位。
    price_level: int | None
    open_now: bool | None
    maps_url: str | None
    address: str | None


class NearbyResponse(s.ApiModel):
    places: list[NearbyPlace]
    # 今天这个账户还能用 Google 找几次。
    remaining_today: int


def _valid_types(types: list[str]) -> list[str]:
    """只转发点菜指南里用到的类型：Google 不认识的类型会让整个请求失败。"""
    allowed = get_guide().google_types
    return [t for t in dict.fromkeys(types) if t in allowed]


@router.post("/places/nearby", response_model=NearbyResponse)
def nearby(body: NearbyRequest, user: CurrentUser, db: Db, state: State):
    """用 Google 地图找附近的店。用户在 App 里同意把位置发给 Google 之后才会调用。"""
    settings = state.settings
    if state.places is None:
        return JSONResponse({"detail": "Google 地图找店暂时不可用，请改用苹果地图", "code": "places_unavailable"},
                            status_code=503)
    mine = f"gplaces:{user.id}"
    if not allow(db, mine, settings.google_places_per_user_day, daily=True):
        db.rollback()
        return _limited("places_user_limit", "今天用 Google 地图找店的次数用完了，先用苹果地图")
    if not allow(db, "gplaces:all", settings.google_places_per_day, daily=True):
        db.rollback()
        return _limited("places_global_limit", "今天 Google 地图找店的总量到了上限，先用苹果地图")
    db.commit()
    try:
        places = state.places.nearby(round(body.latitude, 3), round(body.longitude, 3), body.radius_meters,
                                     _valid_types(body.included_types), body.language)
    except PlacesQuotaExceeded:
        return _limited("places_global_limit", "今天 Google 地图找店的总量到了上限，先用苹果地图")
    except PlacesError:
        return JSONResponse({"detail": "Google 地图暂时没有响应，请稍后再试或改用苹果地图",
                             "code": "places_failed"}, status_code=502)
    return NearbyResponse(
        places=[NearbyPlace(**place.__dict__) for place in places],
        remaining_today=remaining(db, mine, settings.google_places_per_user_day, daily=True),
    )


# ---------- 评分 ----------

class RatingBody(s.ApiModel):
    stars: int = Field(ge=1, le=5)
    tags: list[RatingTag] = Field(default=[], max_length=5)


class MyRating(s.ApiModel):
    stars: int
    tags: list[str]
    updated_at: s.Timestamp


class CommunityRating(s.ApiModel):
    average: float
    count: int
    # 每个标签被多少比例的评分选中，0 到 1。
    tag_shares: dict[str, float]


class PlaceRatings(s.ApiModel):
    place_id: str
    mine: MyRating | None = None
    community: CommunityRating | None = None


class LookupRequest(s.ApiModel):
    source: Source
    place_ids: list[str] = Field(max_length=60)


class LookupResponse(s.ApiModel):
    ratings: list[PlaceRatings]
    # 公开平均分要求的最少评分人数。
    min_count: int


def _counted_users():
    """计入平均分的账户：用 Apple 登录过的。游客可以无限创建，不计入。"""
    return select(m.Identity.user_id).where(m.Identity.provider == "apple")


def community(db, source: str, place_ids: list[str], min_count: int) -> dict[str, CommunityRating]:
    if not place_ids:
        return {}
    rows = db.execute(select(m.PlaceRating.place_id, m.PlaceRating.stars, m.PlaceRating.tags).where(
        m.PlaceRating.source == source, m.PlaceRating.place_id.in_(place_ids), m.PlaceRating.voided.is_(False),
        m.PlaceRating.user_id.in_(_counted_users()))).all()
    grouped: dict[str, list] = {}
    for place_id, stars, tags in rows:
        grouped.setdefault(place_id, []).append((stars, tags or []))
    result = {}
    for place_id, items in grouped.items():
        if len(items) < min_count:
            continue
        shares: dict[str, float] = {}
        for _, tags in items:
            for tag in set(tags):
                shares[tag] = shares.get(tag, 0) + 1
        result[place_id] = CommunityRating(
            average=round(sum(stars for stars, _ in items) / len(items), 1), count=len(items),
            tag_shares={tag: round(n / len(items), 2) for tag, n in sorted(shares.items())})
    return result


@router.post("/places/ratings/lookup", response_model=LookupResponse)
def lookup(body: LookupRequest, user: CurrentUser, db: Db, state: State) -> LookupResponse:
    """一批店的评分：自己的，和满人数之后的平均分。"""
    ids = list(dict.fromkeys(p for p in body.place_ids if p and len(p) <= 255))
    mine = {row.place_id: row for row in db.scalars(select(m.PlaceRating).where(
        m.PlaceRating.user_id == user.id, m.PlaceRating.source == body.source, m.PlaceRating.place_id.in_(ids)))}
    shared = community(db, body.source, ids, state.settings.place_rating_min_count)
    ratings = []
    for place_id in ids:
        own = mine.get(place_id)
        if own is None and place_id not in shared:
            continue
        ratings.append(PlaceRatings(
            place_id=place_id,
            mine=MyRating(stars=own.stars, tags=list(own.tags or []), updated_at=own.updated_at) if own else None,
            community=shared.get(place_id)))
    return LookupResponse(ratings=ratings, min_count=state.settings.place_rating_min_count)


@router.put("/places/ratings/{source}/{place_id}", response_model=PlaceRatings)
def put_rating(source: Source, place_id: str, body: RatingBody, user: CurrentUser, db: Db,
               state: State) -> PlaceRatings:
    if not place_id or len(place_id) > 255 or any(ch.isspace() for ch in place_id):
        raise HTTPException(422, "店铺编号不对")
    row = db.get(m.PlaceRating, (user.id, source, place_id))
    now = datetime.now(timezone.utc)
    if row is None:
        if not allow(db, f"rate:{user.id}", state.settings.place_ratings_per_user_day, daily=True):
            db.rollback()
            return _limited("ratings_limit", "今天评分的店太多了，明天再来")
        row = m.PlaceRating(user_id=user.id, source=source, place_id=place_id, created_at=now, voided=False)
        db.add(row)
    row.stars = body.stars
    row.tags = sorted(set(body.tags))
    row.updated_at = now
    db.commit()
    shared = community(db, source, [place_id], state.settings.place_rating_min_count)
    return PlaceRatings(place_id=place_id, mine=MyRating(stars=row.stars, tags=row.tags, updated_at=row.updated_at),
                        community=shared.get(place_id))


@router.delete("/places/ratings/{source}/{place_id}", status_code=204)
def delete_rating(source: Source, place_id: str, user: CurrentUser, db: Db) -> None:
    db.execute(delete(m.PlaceRating).where(m.PlaceRating.user_id == user.id, m.PlaceRating.source == source,
                                           m.PlaceRating.place_id == place_id))
    db.commit()


class MyRatingRow(s.ApiModel):
    source: str
    place_id: str
    stars: int
    tags: list[str]
    updated_at: s.Timestamp


@router.get("/places/ratings/mine")
def my_ratings(user: CurrentUser, db: Db) -> list[MyRatingRow]:
    """自己的全部评分，用于导出和换设备。"""
    rows = db.scalars(select(m.PlaceRating).where(m.PlaceRating.user_id == user.id)
                      .order_by(m.PlaceRating.updated_at.desc()))
    return [MyRatingRow(source=r.source, place_id=r.place_id, stars=r.stars, tags=list(r.tags or []),
                        updated_at=r.updated_at) for r in rows]


# ---------- 举报 ----------

class ReportBody(s.ApiModel):
    source: Source
    place_id: str = Field(min_length=1, max_length=255, pattern=r"^\S+$")
    reason: ReportReason


@router.post("/places/reports", status_code=204)
def report(body: ReportBody, user: CurrentUser, db: Db, state: State):
    if not allow(db, f"report:{user.id}", state.settings.place_reports_per_user_day, daily=True):
        db.rollback()
        return _limited("reports_limit", "今天的举报次数到了上限，明天再来")
    db.add(m.PlaceReport(user_id=user.id, source=body.source, place_id=body.place_id, reason=body.reason))
    db.commit()
    return None


# ---------- 后台 ----------

class ReportRow(s.ApiModel):
    source: str
    place_id: str
    reason: str
    reports: int
    last_reported_at: s.Timestamp


@admin_router.get("/place-reports")
def place_reports(db: Db) -> list[ReportRow]:
    """被举报的店，按次数排。"""
    rows = db.execute(select(m.PlaceReport.source, m.PlaceReport.place_id, m.PlaceReport.reason,
                             func.count(), func.max(m.PlaceReport.created_at))
                      .group_by(m.PlaceReport.source, m.PlaceReport.place_id, m.PlaceReport.reason)
                      .order_by(func.count().desc()).limit(200)).all()
    return [ReportRow(source=r[0], place_id=r[1], reason=r[2], reports=r[3], last_reported_at=r[4]) for r in rows]


class VoidResponse(s.ApiModel):
    voided: int


@admin_router.post("/users/{user_id}/void-ratings")
def void_ratings(user_id: str, db: Db) -> VoidResponse:
    """作废一个账户的全部评分：不再计入平均分。"""
    result = db.execute(update(m.PlaceRating).where(m.PlaceRating.user_id == user_id).values(voided=True))
    db.commit()
    return VoidResponse(voided=result.rowcount or 0)

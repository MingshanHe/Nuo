"""应用入口。

启动：uvicorn app.main:app --reload
两个区域用同一套代码，分别部署，靠环境变量 NUO_REGION 区分。
"""
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.responses import JSONResponse

from app.api import agent as agent_api
from app.api import auth as auth_api
from app.api import data as data_api
from app.api import places as places_api
from app.api import subscriptions as subscriptions_api
from app.api import support as support_api
from app.api import system as system_api
from app.api.deps import AppState
from app.config import Settings, get_settings
from app.db.session import Database
from app.gateway.gateway import Gateway, seed_routes
from app.gateway.types import Adapter, BudgetExceeded, ModelError, QuotaExceeded, TaskUnavailable
from app.providers.app_store import PurchaseVerifier, app_store_verifier
from app.providers.apple_tokens import AppleTokenClient, apple_token_client
from app.providers.email import EmailSender, default_email_sender
from app.providers.google_places import PlacesClient, google_places_client
from app.providers.identity import IdentityVerifier, apple_verifier, google_verifier
from app.rules.catalog import get_catalog

log = logging.getLogger("nuo")


def create_app(
    settings: Settings | None = None,
    *,
    adapters: dict[str, Adapter] | None = None,
    apple: IdentityVerifier | None = None,
    google: IdentityVerifier | None = None,
    email: EmailSender | None = None,
    apple_tokens: AppleTokenClient | None = None,
    places: PlacesClient | None = None,
    purchases: PurchaseVerifier | None = None,
) -> FastAPI:
    """组装应用。测试时可以换掉模型、身份验证和发信。"""
    settings = settings or get_settings()
    # 生产环境缺少密钥时在启动阶段就报错，而不是等到第一次登录。
    settings.resolved_jwt_secret()
    state = AppState(
        settings=settings,
        database=Database(settings.database_url),
        gateway=Gateway(settings, adapters),
        catalog=get_catalog(),
        apple=apple or apple_verifier(settings.apple_audiences),
        google=google or google_verifier(settings.google_audiences),
        email=email if email is not None else default_email_sender(settings),
        apple_tokens=apple_tokens or apple_token_client(settings.apple_signin, settings.apple_audiences),
        places=places or google_places_client(settings.google_maps_key, settings.region),
        purchases=purchases or app_store_verifier(
            settings.iap_bundle_id or next(iter(settings.apple_audiences), ""), settings.apple_app_id,
            settings.iap_online_checks),
    )

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        state.database.migrate()
        with state.database.sessions() as db:
            seed_routes(db, state.gateway)
        if "mock" in state.gateway.adapters and len(state.gateway.adapters) == 1:
            log.warning("没有配置模型密钥，正在使用内置的演示模型。")
        yield

    app = FastAPI(title="Nuo 后端", version="0.1.0", lifespan=lifespan,
                  docs_url="/docs" if settings.environment == "dev" else None, redoc_url=None,
                  openapi_url="/openapi.json" if settings.environment == "dev" else None)
    app.state.nuo = state

    @app.exception_handler(BudgetExceeded)
    async def budget_exceeded(request, error):
        return JSONResponse({"detail": "今天的 AI 用量到了上限，明天再来", "code": "budget_exceeded"},
                            status_code=429)

    @app.exception_handler(QuotaExceeded)
    async def quota_exceeded(request, error):
        return JSONResponse({"detail": "今天的次数用完了，明天再来", "code": "quota_exceeded"}, status_code=429)

    @app.exception_handler(TaskUnavailable)
    async def task_unavailable(request, error):
        return JSONResponse({"detail": "这个功能暂时没有开放", "code": "task_unavailable"}, status_code=503)

    @app.exception_handler(ModelError)
    async def model_error(request, error):
        log.warning("模型调用失败：%s", error)
        return JSONResponse({"detail": "模型暂时没有响应，请稍后再试", "code": "model_unavailable"}, status_code=503)

    app.include_router(system_api.router)
    app.include_router(auth_api.router)
    app.include_router(data_api.router)
    app.include_router(agent_api.router)
    app.include_router(places_api.router)
    app.include_router(subscriptions_api.router)
    app.include_router(support_api.router)
    app.include_router(support_api.admin_router)
    app.include_router(system_api.admin)
    app.include_router(places_api.admin_router)
    return app


def _default_app() -> FastAPI:
    return create_app()


# uvicorn app.main:app
def __getattr__(name: str):
    if name == "app":
        application = _default_app()
        globals()["app"] = application
        return application
    raise AttributeError(name)

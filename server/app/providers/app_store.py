"""App Store 订阅：验证 App 发来的购买凭证和 App Store 发来的通知。

凭证是 App Store 签名的 JWS。这里用 Apple 官方的验证库，按随代码附带的
Apple 根证书（app/data/apple/AppleRootCA-G3.cer）验证证书链和签名，再取出订阅的到期时间。
TestFlight 和审核时的购买都在沙盒环境，正式上架后的购买在正式环境，两种都接受。
"""
import logging
import pathlib
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Protocol

log = logging.getLogger("nuo.appstore")

ROOT_CERTIFICATES = pathlib.Path(__file__).resolve().parent.parent / "data" / "apple"


class PurchaseError(Exception):
    """凭证没有通过验证：签名、证书链、包名或环境不对。"""


class PurchaseRetry(PurchaseError):
    """暂时没法验证（例如查询证书吊销状态时网络出错），稍后可以重试。"""


@dataclass
class VerifiedTransaction:
    original_transaction_id: str
    transaction_id: str
    product_id: str
    environment: str
    expires_at: datetime | None
    # 退款或家庭共享撤销后，Apple 会给出撤销时间。
    revoked: bool
    # App 购买时附带的账户编号（UUID 字符串），可能为空。
    app_account_token: str | None


@dataclass
class VerifiedNotification:
    type: str
    subtype: str | None
    transaction: VerifiedTransaction | None


class PurchaseVerifier(Protocol):
    def transaction(self, signed: str) -> VerifiedTransaction: ...

    def notification(self, signed: str) -> VerifiedNotification: ...


def _time(milliseconds: int | None) -> datetime | None:
    if milliseconds is None:
        return None
    return datetime.fromtimestamp(milliseconds / 1000, tz=timezone.utc)


def to_transaction(payload) -> VerifiedTransaction:
    """把验证库解出来的交易转成这里用的结构。"""
    if not payload.originalTransactionId or not payload.productId:
        raise PurchaseError("凭证里缺少交易编号或商品编号")
    environment = payload.rawEnvironment or (payload.environment.value if payload.environment else "")
    token = payload.appAccountToken
    return VerifiedTransaction(
        original_transaction_id=str(payload.originalTransactionId),
        transaction_id=str(payload.transactionId or payload.originalTransactionId),
        product_id=str(payload.productId),
        environment=str(environment),
        expires_at=_time(payload.expiresDate),
        revoked=payload.revocationDate is not None,
        app_account_token=str(token) if token else None,
    )


class AppStoreVerifier:
    def __init__(self, bundle_id: str, app_apple_id: int | None, online_checks: bool,
                 roots: list[bytes] | None = None):
        from appstoreserverlibrary.models.Environment import Environment
        from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier

        roots = roots if roots is not None else [path.read_bytes() for path in sorted(ROOT_CERTIFICATES.glob("*.cer"))]
        if not roots:
            raise RuntimeError("没有找到 Apple 根证书")
        # 正式环境要核对 App 的 Apple ID；还没有配置时只接受沙盒（TestFlight 和审核都在沙盒）。
        self._verifiers = []
        if app_apple_id:
            self._verifiers.append(SignedDataVerifier(roots, online_checks, Environment.PRODUCTION, bundle_id,
                                                      app_apple_id))
        self._verifiers.append(SignedDataVerifier(roots, online_checks, Environment.SANDBOX, bundle_id))

    def _try(self, decode):
        from appstoreserverlibrary.signed_data_verifier import VerificationException, VerificationStatus

        last: VerificationException | None = None
        for verifier in self._verifiers:
            try:
                return verifier, decode(verifier)
            except VerificationException as error:
                if error.status == VerificationStatus.RETRYABLE_VERIFICATION_FAILURE:
                    raise PurchaseRetry("暂时没法验证购买凭证") from error
                last = error
                # 环境不对时换下一个环境再试；其他错误直接算失败。
                if error.status != VerificationStatus.INVALID_ENVIRONMENT:
                    break
            except Exception as error:  # 格式不对的凭证会在解码时抛出各种错误
                raise PurchaseError("购买凭证的格式不对") from error
        status = last.status.name if last is not None else "unknown"
        log.warning("购买凭证没有通过验证：%s", status)
        raise PurchaseError(f"购买凭证没有通过验证（{status}）")

    def transaction(self, signed: str) -> VerifiedTransaction:
        _, payload = self._try(lambda verifier: verifier.verify_and_decode_transaction(signed))
        return to_transaction(payload)

    def notification(self, signed: str) -> VerifiedNotification:
        verifier, payload = self._try(lambda verifier: verifier.verify_and_decode_notification(signed))
        transaction = None
        data = payload.data
        if data is not None and data.signedTransactionInfo:
            try:
                transaction = to_transaction(verifier.verify_and_decode_transaction(data.signedTransactionInfo))
            except Exception as error:
                raise PurchaseError("通知里的交易没有通过验证") from error
        kind = payload.rawNotificationType or (payload.notificationType.value if payload.notificationType else "")
        subtype = payload.rawSubtype or (payload.subtype.value if payload.subtype else None)
        return VerifiedNotification(type=str(kind), subtype=subtype, transaction=transaction)


def app_store_verifier(bundle_id: str, app_apple_id: int, online_checks: bool) -> PurchaseVerifier | None:
    """没有包名时不开放订阅。"""
    if not bundle_id:
        return None
    return AppStoreVerifier(bundle_id, app_apple_id or None, online_checks)

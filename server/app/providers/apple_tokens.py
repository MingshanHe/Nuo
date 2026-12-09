"""通过 Apple 登录的令牌接口：登录时用授权码换刷新令牌，删除账户时撤销授权。

审核条款 5.1.1(v) 要求：用通过 Apple 登录建的账户被删除时，要调用 Apple 的接口撤销授权。
撤销需要刷新令牌，而刷新令牌只能在登录时用一次性的授权码换取，所以登录时就要换好存下。

需要在开发者账号里建一个“通过 Apple 登录”的密钥，配置见 Settings.apple_signin。
"""
import logging
import time
from typing import Protocol

import httpx
import jwt

APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token"
APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke"

log = logging.getLogger("nuo.apple")


class AppleTokenClient(Protocol):
    def exchange(self, authorization_code: str) -> str | None:
        """用授权码换刷新令牌。失败时返回 None，不影响登录。"""

    def revoke(self, refresh_token: str) -> bool:
        """撤销授权。失败时返回 False，不影响删除账户。"""


class AppleSignInClient:
    def __init__(self, team_id: str, key_id: str, private_key: str, client_id: str,
                 http: httpx.Client | None = None):
        self.team_id = team_id
        self.key_id = key_id
        # 从密钥管理里读出来的值可能把换行写成了 \\n。
        self.private_key = private_key.replace("\\n", "\n").strip()
        self.client_id = client_id
        self.http = http or httpx.Client(timeout=10)

    def client_secret(self) -> str:
        now = int(time.time())
        claims = {"iss": self.team_id, "iat": now, "exp": now + 300, "aud": "https://appleid.apple.com",
                  "sub": self.client_id}
        return jwt.encode(claims, self.private_key, algorithm="ES256", headers={"kid": self.key_id})

    def exchange(self, authorization_code: str) -> str | None:
        try:
            response = self.http.post(APPLE_TOKEN_URL, data={
                "client_id": self.client_id, "client_secret": self.client_secret(),
                "code": authorization_code, "grant_type": "authorization_code",
            })
        except httpx.HTTPError as error:
            log.warning("向 Apple 换取令牌失败：%s", type(error).__name__)
            return None
        if response.status_code != 200:
            # Apple 的错误回应只有错误类型，不含令牌。
            log.warning("向 Apple 换取令牌失败：%s %s", response.status_code, response.text[:200])
            return None
        token = response.json().get("refresh_token")
        return token if isinstance(token, str) and token else None

    def revoke(self, refresh_token: str) -> bool:
        try:
            response = self.http.post(APPLE_REVOKE_URL, data={
                "client_id": self.client_id, "client_secret": self.client_secret(),
                "token": refresh_token, "token_type_hint": "refresh_token",
            })
        except httpx.HTTPError as error:
            log.warning("向 Apple 撤销授权失败：%s", type(error).__name__)
            return False
        if response.status_code != 200:
            log.warning("向 Apple 撤销授权失败：%s %s", response.status_code, response.text[:200])
            return False
        return True


def apple_token_client(signin: dict[str, str], audiences: list[str]) -> AppleTokenClient | None:
    """配置齐全时返回客户端；缺任何一项时返回 None，登录和删除账户照常进行。"""
    team_id, key_id, private_key = signin.get("team_id"), signin.get("key_id"), signin.get("private_key")
    if not (team_id and key_id and private_key and audiences):
        return None
    return AppleSignInClient(team_id.strip(), key_id.strip(), private_key, audiences[0])

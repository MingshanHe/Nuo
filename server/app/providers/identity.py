"""验证 Apple 和 Google 的身份令牌。两个区域用同一套代码。"""
from dataclasses import dataclass
from typing import Protocol

import jwt
from jwt import PyJWKClient

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys"
GOOGLE_ISSUERS = ("https://accounts.google.com", "accounts.google.com")
GOOGLE_KEYS_URL = "https://www.googleapis.com/oauth2/v3/certs"


class IdentityError(Exception):
    """身份令牌无效。"""


@dataclass
class VerifiedIdentity:
    # 提供方内的用户标识。
    subject: str
    email: str | None


class IdentityVerifier(Protocol):
    def verify(self, token: str) -> VerifiedIdentity: ...


class JWKSVerifier:
    """用提供方公开的密钥验证签名，并核对签发者和受众。"""

    def __init__(self, keys_url: str, issuers: tuple[str, ...], audiences: list[str]):
        self.issuers = issuers
        self.audiences = audiences
        # 密钥会缓存，提供方轮换密钥时自动重新获取。
        self.keys = PyJWKClient(keys_url, cache_keys=True)

    def verify(self, token: str) -> VerifiedIdentity:
        if not self.audiences:
            raise IdentityError("服务端没有配置这种登录方式")
        try:
            key = self.keys.get_signing_key_from_jwt(token)
            claims = jwt.decode(token, key.key, algorithms=["RS256"], audience=self.audiences,
                                options={"require": ["exp", "iat", "sub", "iss", "aud"]})
        except jwt.PyJWTError as error:
            raise IdentityError(str(error)) from error
        if claims.get("iss") not in self.issuers:
            raise IdentityError("签发者不对")
        email = claims.get("email")
        verified = claims.get("email_verified")
        return VerifiedIdentity(subject=str(claims["sub"]),
                                email=email if email and verified in (True, "true") else None)


def apple_verifier(audiences: list[str]) -> IdentityVerifier:
    return JWKSVerifier(APPLE_KEYS_URL, (APPLE_ISSUER,), audiences)


def google_verifier(audiences: list[str]) -> IdentityVerifier:
    return JWKSVerifier(GOOGLE_KEYS_URL, GOOGLE_ISSUERS, audiences)

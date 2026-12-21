"""Password hashing and compact HMAC-signed access tokens."""
import base64
import hashlib
import hmac
import json
import secrets
import time
from typing import Any

PBKDF2_ITERATIONS = 310_000

class TokenError(ValueError):
    """Raised when an access token is invalid or expired."""

def _b64encode(value: bytes) -> str:
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode("ascii")

def _b64decode(value: str) -> bytes:
    return base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))

def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, PBKDF2_ITERATIONS)
    return "pbkdf2_sha256$" + str(PBKDF2_ITERATIONS) + "$" + _b64encode(salt) + "$" + _b64encode(digest)

def verify_password(password: str, encoded: str) -> bool:
    try:
        algorithm, iterations, salt, digest = encoded.split("$", 3)
        if algorithm != "pbkdf2_sha256":
            return False
        actual = hashlib.pbkdf2_hmac("sha256", password.encode(), _b64decode(salt), int(iterations))
        return hmac.compare_digest(actual, _b64decode(digest))
    except (ValueError, TypeError):
        return False

def create_access_token(subject: str, secret: str, ttl_minutes: int = 60) -> str:
    now = int(time.time())
    header = {"alg": "HS256", "typ": "JWT"}
    payload = {"sub": subject, "iat": now, "exp": now + ttl_minutes * 60}
    signing_input = (
        f"{_b64encode(json.dumps(header, separators=(',', ':')).encode())}."
        f"{_b64encode(json.dumps(payload, separators=(',', ':')).encode())}"
    )
    signature = hmac.new(secret.encode(), signing_input.encode("ascii"), hashlib.sha256).digest()
    return f"{signing_input}.{_b64encode(signature)}"

def decode_access_token(token: str, secret: str) -> dict[str, Any]:
    try:
        header_text, payload_text, signature_text = token.split(".")
        header = json.loads(_b64decode(header_text))
        payload = json.loads(_b64decode(payload_text))
        if not isinstance(header, dict) or header.get("alg") != "HS256":
            raise TokenError("Unsupported token algorithm")
        if not isinstance(payload, dict):
            raise TokenError("Invalid token payload")
        signing_input = f"{header_text}.{payload_text}"
        expected = hmac.new(secret.encode(), signing_input.encode("ascii"), hashlib.sha256).digest()
        if not hmac.compare_digest(expected, _b64decode(signature_text)):
            raise TokenError("Invalid token signature")
        if not isinstance(payload.get("sub"), str) or not payload["sub"]:
            raise TokenError("Invalid token subject")
        if not isinstance(payload.get("exp"), int) or payload["exp"] <= int(time.time()):
            raise TokenError("Access token expired")
        return payload
    except TokenError:
        raise
    except (ValueError, TypeError, KeyError, json.JSONDecodeError) as exc:
        raise TokenError("Malformed access token") from exc

def new_device_token() -> str:
    return secrets.token_urlsafe(36)

def hash_device_token(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()

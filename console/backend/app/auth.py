"""The session. The service holds the admin password; the browser never
does. Signing in proves the password against the station itself, so a
stale one is caught at the door, and the browser is given a signed
cookie it cannot read or forge.
"""

from __future__ import annotations

import hmac
import re
import secrets
import time
from typing import Annotated, Literal

import httpx
import pyotp
from pydantic import BaseModel, ConfigDict, Field
from fastapi import Depends, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from itsdangerous import BadSignature, SignatureExpired, URLSafeTimedSerializer

from .state import State
from .station import Station

COOKIE = "station_session"
MAX_AGE = 8 * 60 * 60  # eight hours


class Account(BaseModel):
    model_config = ConfigDict(extra="forbid", hide_input_in_errors=True)
    username: str = Field(min_length=1, max_length=100)
    password: str = Field(min_length=1)
    role: Literal["operator", "dj", "observer"]
    mounts: list[str] = Field(default_factory=list)
    totp: str = ""


class Auth:
    def __init__(self, station: Station, secret: str, username: str = "admin",
                 observer_username: str = "observer", observer_password: str = "", *,
                 state=None, accounts=(), admin_totp=""):
        if observer_password and (observer_username == username or observer_password == station.password):
            raise ValueError("Observer credentials must be distinct from operator credentials")
        self.state = state or State()
        self.accounts = {}
        users = [Account(username=username, password=station.password, role="operator", totp=admin_totp)]
        if observer_password:
            users.append(Account(username=observer_username, password=observer_password, role="observer"))
        users.extend(Account.model_validate(account) for account in accounts)
        for user in users:
            if user.username in self.accounts or any(u.password == user.password for u in self.accounts.values()):
                raise ValueError("Console accounts must have distinct usernames and passwords")
            if user.role == "dj" and (not user.mounts or any(
                    not re.fullmatch(r"/[a-z0-9-]{1,32}", m) for m in user.mounts)):
                raise ValueError("DJ accounts need explicit playlist mounts")
            if user.totp:
                pyotp.TOTP(user.totp).now()
            self.accounts[user.username] = user
        self._station = station
        self._username = username
        self._serializer = URLSafeTimedSerializer(secret, salt=COOKIE)
        # Bind each session to its own account settings. Changing another DJ's
        # assignments must not sign out operators during a broadcast.
        self._versions = self.state.account_generations({
            name: hmac.digest(secret.encode(), user.model_dump_json().encode(), "sha256")
            for name, user in self.accounts.items()
        })
        # Tokens signed out: a signed token is otherwise valid until it
        # expires, so signing out must refuse it here, not just clear
        # the browser's copy. Bounded, because entries outlive their
        # tokens by nothing: they are dropped once the token would have
        # expired anyway.
        self._revoked: set[str] = set()

    def revoke(self, token: str) -> None:
        data = self.identity(token)
        if data:
            self.state.revoke(data["id"], MAX_AGE)
            self._revoked.add(token)

    def forget_expired(self) -> None:
        """Drop the revoked tokens that could no longer be valid anyway.
        A token's age counts from when it was issued, not from when it
        was signed out: one revoked late in its life is still live for
        the rest of that life, and must stay refused until then. A token
        past its life is refused by its age, without the set. Called after
        each sign-out, so the set stays the size of a session's worth of
        sign-outs, not the process's lifetime of them."""
        self._revoked = {t for t in self._revoked if self._within_life(t)}

    def _within_life(self, token: str) -> bool:
        try:
            self._serializer.loads(token, max_age=MAX_AGE)
            return True
        except (BadSignature, SignatureExpired):
            return False

    async def sign(self, username: str, password: str, code: str = "") -> str | None:
        if not isinstance(username, str) or not isinstance(password, str):
            return None
        user = self.accounts.get(username)
        if not user or not hmac.compare_digest(user.password.encode(), password.encode()):
            return None
        if user.totp:
            instant = int(time.time())
            if not isinstance(code, str) or not re.fullmatch("[0-9]{6}", code):
                return None
            if not pyotp.TOTP(user.totp).verify(code, for_time=instant):
                return None
            if not self.state.consume(username, instant // 30):
                return None
        if user.role == "operator":
            response = await self._station.get("/playlists")
            if response.status_code != 200:
                return None
        return user.role

    def issue(self, role: str = "operator", username=None) -> str:
        name = username or self._username
        sid = secrets.token_urlsafe(24)
        return self._serializer.dumps({"role": role, "user": name, "id": sid, "version": self._versions[name]})

    def identity(self, token: str | None) -> dict | None:
        if not token or token in self._revoked:
            return None
        try:
            data = self._serializer.loads(token, max_age=MAX_AGE)
        except (BadSignature, SignatureExpired):
            return None
        if not isinstance(data, dict) or not data.get("id"):
            return None
        user = self.accounts.get(data.get("user"))
        if not user or user.role != data.get("role") or self.state.revoked(data["id"]):
            return None
        if self._versions[user.username] != data.get("version"):
            return None
        return data

    def role(self, token: str | None) -> str | None:
        data = self.identity(token)
        return data["role"] if data else None

    def verify(self, token: str | None) -> bool:
        return self.role(token) is not None


async def require_session(request: Request) -> None:
    """A route's dependency: 401 unless the request carries a valid cookie."""
    auth: Auth | None = request.app.state.auth
    data = auth.identity(request.cookies.get(COOKIE)) if auth else None
    if not data:
        raise HTTPException(status_code=401, detail="no session")
    user = auth.accounts[data["user"]]
    request.state.actor = user.username
    if user.role == "dj":
        if request.method == "GET" and request.url.path == "/api/dj":
            return
        mount = "/" + request.path_params.get("name", "")
        if (request.method != "POST" or request.scope["route"].path != "/api/playlists/{name}/skip"
                or mount not in user.mounts):
            raise HTTPException(status_code=403, detail="outside DJ assignment")
    if user.role == "observer" and (request.method != "GET" or request.url.path not in ("/api/network", "/api/network/history")):
        raise HTTPException(status_code=403, detail="network observer only")


Session = Annotated[None, Depends(require_session)]


def set_cookie(response: Response, token: str, secure: bool) -> None:
    response.set_cookie(
        key=COOKIE, value=token, max_age=MAX_AGE, httponly=True,
        samesite="lax", secure=secure, path="/",
    )


def clear_cookie(response: Response) -> None:
    response.delete_cookie(key=COOKIE, path="/")


def station_error(e: Exception) -> HTTPException:
    """What an unreachable station means to a browser."""
    if isinstance(e, (httpx.ConnectError, httpx.TimeoutException)):
        return JSONResponse(status_code=502, content={"error": "station_unreachable",
                                                     "message": "the station cannot be reached"})
    raise e

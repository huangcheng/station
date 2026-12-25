"""The session. The service holds the admin password; the browser never
does. Signing in proves the password against the station itself, so a
stale one is caught at the door, and the browser is given a signed
cookie it cannot read or forge.
"""

from __future__ import annotations

import hmac
from typing import Annotated

import httpx
from fastapi import Depends, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from itsdangerous import BadSignature, SignatureExpired, URLSafeTimedSerializer

from .station import Station

COOKIE = "station_session"
MAX_AGE = 8 * 60 * 60  # eight hours


class Auth:
    def __init__(self, station: Station, secret: str, username: str = "admin"):
        self._station = station
        self._username = username
        self._serializer = URLSafeTimedSerializer(secret, salt=COOKIE)
        # Tokens signed out: a signed token is otherwise valid until it
        # expires, so signing out must refuse it here, not just clear
        # the browser's copy. Bounded, because entries outlive their
        # tokens by nothing: they are dropped once the token would have
        # expired anyway.
        self._revoked: set[str] = set()

    def revoke(self, token: str) -> None:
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

    async def sign(self, username: str, password: str) -> bool:
        """True when the name and the password are the ones configured and
        the station accepts the password. Both halves are compared, in
        constant time, whatever the other half was: the answer must not
        say which one was wrong. The station is asked only once both
        match, so a wrong name or password never reaches it."""
        name_ok = hmac.compare_digest(username, self._username)
        password_ok = hmac.compare_digest(password, self._station.password)
        if not (name_ok and password_ok):
            return False
        r = await self._station.get("/playlists")
        return r.status_code == 200

    def issue(self) -> str:
        return self._serializer.dumps({"ok": True})

    def verify(self, token: str | None) -> bool:
        if not token or token in self._revoked:
            return False
        try:
            self._serializer.loads(token, max_age=MAX_AGE)
            return True
        except (BadSignature, SignatureExpired):
            return False


async def require_session(request: Request) -> None:
    """A route's dependency: 401 unless the request carries a valid cookie."""
    auth: Auth | None = request.app.state.auth
    if auth is None or not auth.verify(request.cookies.get(COOKIE)):
        raise HTTPException(status_code=401, detail="no session")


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

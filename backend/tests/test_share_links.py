"""Tests for the share-link token.

This is the part of the API worth testing hardest, because it is the only
endpoint that is reachable without a token from Entra ID. Everything else is
protected by the JWT authorizer before our code runs; this one protects itself.
"""

from __future__ import annotations

import json
import time

import pytest

from conftest import api_app as api

SHARE_KEY = b"test-key-not-the-real-one"
USER = "11111111-2222-3333-4444-555555555555"
PHOTO = "1730000000000-abcdef12"


@pytest.fixture(autouse=True)
def fixed_key(monkeypatch):
    """Pin the signing key so tokens are reproducible."""
    monkeypatch.setattr(api, "_get_share_key", lambda: SHARE_KEY)
    # The real function caches the key in a module global; clearing it stops a
    # value cached by one test leaking into the next.
    monkeypatch.setattr(api, "_share_key", None, raising=False)


class FakeTable:
    """Just enough of a DynamoDB Table for these tests."""

    def __init__(self, item=None):
        self.item = item

    def get_item(self, Key):  # noqa: N803 - matches the boto3 signature
        if self.item and Key == {"userId": USER, "photoId": PHOTO}:
            return {"Item": self.item}
        return {}


def make_token(user=USER, photo=PHOTO, expires_in=3600, key=SHARE_KEY):
    import hashlib
    import hmac

    payload = {"u": user, "p": photo, "e": int(time.time()) + expires_in}
    encoded = api._b64url_encode(json.dumps(payload, separators=(",", ":")).encode())
    signature = hmac.new(key, encoded.encode("ascii"), hashlib.sha256).digest()
    return f"{encoded}.{api._b64url_encode(signature)}"


def resolve(token):
    return api.resolve_share_link({"pathParameters": {"token": token}})


def test_a_valid_token_redirects_to_the_image(monkeypatch):
    monkeypatch.setattr(
        api, "_table", FakeTable({"originalKey": f"originals/{USER}/{PHOTO}.jpg"})
    )
    monkeypatch.setattr(api, "_presigned_get", lambda key, ttl=900: f"https://s3.invalid/{key}")

    response = resolve(make_token())

    assert response["statusCode"] == 302
    assert response["headers"]["location"].endswith(f"{PHOTO}.jpg")
    # A redirect to a time-limited URL must never be cached, or the cached copy
    # outlives the link.
    assert response["headers"]["cache-control"] == "no-store"


def test_a_token_signed_with_the_wrong_key_is_rejected(monkeypatch):
    monkeypatch.setattr(api, "_table", FakeTable({"originalKey": "originals/x/y.jpg"}))

    with pytest.raises(api.ApiError) as raised:
        resolve(make_token(key=b"a-different-key"))

    assert raised.value.status == 403


def test_tampering_with_the_payload_is_rejected(monkeypatch):
    """Changing the photo id must invalidate the signature.

    This is the attack the HMAC exists to stop: hold a valid link to your own
    photo, edit the id inside it, and try to read somebody else's.
    """
    monkeypatch.setattr(api, "_table", FakeTable({"originalKey": "originals/x/y.jpg"}))

    encoded, _, signature = make_token().partition(".")
    payload = json.loads(api._b64url_decode(encoded))
    payload["p"] = "1730000000000-ffffffff"
    forged = api._b64url_encode(json.dumps(payload, separators=(",", ":")).encode())

    with pytest.raises(api.ApiError) as raised:
        resolve(f"{forged}.{signature}")

    assert raised.value.status == 403


def test_an_expired_token_is_rejected(monkeypatch):
    monkeypatch.setattr(api, "_table", FakeTable({"originalKey": "originals/x/y.jpg"}))

    with pytest.raises(api.ApiError) as raised:
        resolve(make_token(expires_in=-60))

    assert raised.value.status == 410


def test_a_token_for_a_deleted_photo_is_not_found(monkeypatch):
    monkeypatch.setattr(api, "_table", FakeTable(None))

    with pytest.raises(api.ApiError) as raised:
        resolve(make_token())

    assert raised.value.status == 404


@pytest.mark.parametrize("token", ["", "no-dot-here", ".", "abc.", ".abc", "a.b"])
def test_malformed_tokens_do_not_crash(monkeypatch, token):
    monkeypatch.setattr(api, "_table", FakeTable(None))

    with pytest.raises(api.ApiError) as raised:
        resolve(token)

    # The point is that every one of these is a clean 4xx, not a 500 from an
    # unhandled decoding error.
    assert 400 <= raised.value.status < 500

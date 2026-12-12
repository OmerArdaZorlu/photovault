"""PhotoVault HTTP API.

One Lambda function behind an API Gateway HTTP API, handling every route.

Two things are worth knowing before reading further.

Identity never comes from the request body. API Gateway's JWT authorizer has
already verified the Entra ID token by the time this code runs, and it hands
the verified claims over in the request context. The user id used for every
read and write is the "oid" claim out of that context, so a client cannot ask
for somebody else's photos by changing a parameter - there is no parameter to
change.

There are no third-party dependencies on purpose. boto3 ships with the Lambda
Python runtime, and everything else here is standard library, so Terraform can
zip this directory as it is with no build step.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import time
from datetime import datetime, timezone
from decimal import Decimal
from typing import Any

import boto3
from botocore.config import Config

LOG = logging.getLogger()
LOG.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

TABLE_NAME = os.environ["TABLE_NAME"]
MEDIA_BUCKET = os.environ["MEDIA_BUCKET"]
ORIGINALS_PREFIX = os.environ.get("ORIGINALS_PREFIX", "originals/")
THUMBS_PREFIX = os.environ.get("THUMBS_PREFIX", "thumbs/")
SHARE_KEY_PARAM = os.environ["SHARE_KEY_PARAM"]
MEDIA_RETENTION_DAYS = int(os.environ.get("MEDIA_RETENTION_DAYS", "30"))
FRONTEND_URL = os.environ.get("FRONTEND_URL", "")

# Signature version 4 is required for presigned URLs to be accepted by buckets
# in regions created after 2014.
#
# The region and a regional endpoint are pinned explicitly. Left to default,
# botocore signs a presigned URL against the *global* s3.amazonaws.com host; a
# browser PUT to that host gets a 307 redirect to the regional endpoint, and
# the 307 carries no CORS headers, so the upload fails in the browser as an
# opaque "Failed to fetch". Pinning the regional virtual-hosted endpoint makes
# S3 answer the request directly, with CORS, and no redirect.
_AWS_REGION = os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION", "eu-central-1")
_s3 = boto3.client(
    "s3",
    region_name=_AWS_REGION,
    endpoint_url=f"https://s3.{_AWS_REGION}.amazonaws.com",
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)
_table = boto3.resource("dynamodb").Table(TABLE_NAME)
_ssm = boto3.client("ssm")

# Uploads are restricted to formats Pillow can actually open in the thumbnailer.
# Anything else would upload successfully and then fail asynchronously, which is
# a far worse experience than being refused up front.
ALLOWED_CONTENT_TYPES = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
    "image/gif": ".gif",
}

MAX_UPLOAD_BYTES = 10 * 1024 * 1024
UPLOAD_URL_TTL_SECONDS = 300
VIEW_URL_TTL_SECONDS = 900
DEFAULT_SHARE_TTL_SECONDS = 24 * 3600
MAX_SHARE_TTL_SECONDS = 7 * 24 * 3600

# A photo id is a 13-digit millisecond timestamp, a dash, and 8 random hex
# characters. Zero padding keeps it lexicographically sortable for the next few
# thousand years, which is what lets the listing be a plain descending query.
PHOTO_ID_RE = re.compile(r"^\d{13}-[0-9a-f]{8}$")
USER_ID_RE = re.compile(r"^[0-9a-zA-Z._\-|@]{1,128}$")


class ApiError(Exception):
    """An error with an HTTP status that is safe to show the caller."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------
class _DecimalEncoder(json.JSONEncoder):
    """DynamoDB returns numbers as Decimal, which json cannot serialise."""

    def default(self, o: Any) -> Any:
        if isinstance(o, Decimal):
            return int(o) if o == o.to_integral_value() else float(o)
        return super().default(o)


def _json(status: int, body: Any, extra_headers: dict[str, str] | None = None) -> dict:
    headers = {"content-type": "application/json"}
    if extra_headers:
        headers.update(extra_headers)
    return {
        "statusCode": status,
        "headers": headers,
        "body": json.dumps(body, cls=_DecimalEncoder),
    }


def _b64url_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _b64url_decode(text: str) -> bytes:
    padding = "=" * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + padding)


def _now_ms() -> int:
    return int(time.time() * 1000)


def _expires_at() -> int:
    """Unix seconds when this record should disappear.

    Deliberately the same horizon as the S3 lifecycle rule, so a row never
    outlives the object it describes.
    """
    return int(time.time()) + MEDIA_RETENTION_DAYS * 24 * 3600


_share_key: bytes | None = None


def _get_share_key() -> bytes:
    """Fetch the share-link signing key from Parameter Store, once.

    The value is cached in a module global, which survives for the lifetime of
    the execution environment. A warm container therefore does one SSM call per
    cold start rather than one per request: Parameter Store has a throughput
    limit and this endpoint is on the hot path.
    """
    global _share_key
    if _share_key is None:
        response = _ssm.get_parameter(Name=SHARE_KEY_PARAM, WithDecryption=True)
        _share_key = response["Parameter"]["Value"].encode("utf-8")
    return _share_key


def _claims(event: dict) -> dict:
    """Return the verified Entra claims attached by the JWT authorizer."""
    try:
        return event["requestContext"]["authorizer"]["jwt"]["claims"]
    except (KeyError, TypeError):
        # Reaching here means a protected route was wired up without the
        # authorizer. Fail closed rather than guessing an identity.
        raise ApiError(401, "No verified token on this request")


def _user_id(event: dict) -> str:
    """The stable, per-tenant object id of the signed-in user.

    "oid" is used rather than "sub" because "sub" is pairwise: Entra issues a
    different value for the same person per application, so it would break the
    moment a second client was registered. "oid" is the same user everywhere in
    the tenant.
    """
    claims = _claims(event)
    user_id = claims.get("oid") or claims.get("sub")
    if not user_id or not USER_ID_RE.match(user_id):
        raise ApiError(401, "Token carries no usable subject")
    return user_id


def _path_param(event: dict, name: str) -> str:
    value = (event.get("pathParameters") or {}).get(name)
    if not value:
        raise ApiError(400, f"Missing path parameter: {name}")
    return value


def _body(event: dict) -> dict:
    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        raw = _b64url_decode(raw).decode("utf-8")
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        raise ApiError(400, "Request body is not valid JSON")
    if not isinstance(parsed, dict):
        raise ApiError(400, "Request body must be a JSON object")
    return parsed


def _original_key(user_id: str, photo_id: str, extension: str) -> str:
    return f"{ORIGINALS_PREFIX}{user_id}/{photo_id}{extension}"


def _presigned_get(key: str, ttl: int = VIEW_URL_TTL_SECONDS) -> str:
    return _s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": MEDIA_BUCKET, "Key": key},
        ExpiresIn=ttl,
    )


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------
def list_photos(event: dict) -> dict:
    """Newest photos first.

    This is a Query and not a Scan. A Scan would read the whole table and then
    throw most of it away, which costs read units proportional to every other
    user's data. The Query touches exactly one partition.
    """
    from boto3.dynamodb.conditions import Key

    user_id = _user_id(event)
    result = _table.query(
        KeyConditionExpression=Key("userId").eq(user_id),
        ScanIndexForward=False,  # descending, and the sort key starts with a timestamp
        Limit=60,
    )

    photos = []
    for item in result.get("Items", []):
        photo = {
            "photoId": item["photoId"],
            "filename": item.get("filename"),
            "status": item.get("status", "PENDING"),
            "createdAt": item.get("createdAt"),
            "sizeBytes": item.get("sizeBytes"),
            "width": item.get("width"),
            "height": item.get("height"),
        }
        # URLs are minted per response rather than stored. A stored URL would
        # either expire in the database or have to be long-lived, and a
        # long-lived URL to a private object is a public object with extra
        # steps.
        if item.get("thumbKey"):
            photo["thumbUrl"] = _presigned_get(item["thumbKey"])
        if item.get("originalKey"):
            photo["originalUrl"] = _presigned_get(item["originalKey"])
        photos.append(photo)

    return _json(200, {"photos": photos, "count": len(photos)})


def create_photo(event: dict) -> dict:
    """Reserve a photo id and hand back a presigned PUT URL.

    The upload itself does not pass through this function. The browser PUTs
    straight to S3, which keeps a 10 MB image out of the Lambda payload limit
    and out of the function's billed duration entirely.
    """
    user_id = _user_id(event)
    body = _body(event)

    content_type = str(body.get("contentType", "")).lower().strip()
    extension = ALLOWED_CONTENT_TYPES.get(content_type)
    if extension is None:
        allowed = ", ".join(sorted(ALLOWED_CONTENT_TYPES))
        raise ApiError(415, f"Unsupported content type. Allowed: {allowed}")

    size_bytes = body.get("sizeBytes")
    if not isinstance(size_bytes, int) or size_bytes <= 0:
        raise ApiError(400, "sizeBytes must be a positive integer")
    if size_bytes > MAX_UPLOAD_BYTES:
        raise ApiError(413, f"File is larger than the {MAX_UPLOAD_BYTES // (1024 * 1024)} MB limit")

    filename = str(body.get("filename") or "upload")[:200]

    photo_id = f"{_now_ms():013d}-{secrets.token_hex(4)}"
    original_key = _original_key(user_id, photo_id, extension)

    # The row is written before the upload, not after, so an upload that never
    # completes leaves a visible PENDING record instead of a silent gap. The
    # TTL cleans those up.
    _table.put_item(
        Item={
            "userId": user_id,
            "photoId": photo_id,
            "status": "PENDING",
            "filename": filename,
            "contentType": content_type,
            "sizeBytes": size_bytes,
            "originalKey": original_key,
            "createdAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "expiresAt": _expires_at(),
        }
    )

    upload_url = _s3.generate_presigned_url(
        "put_object",
        Params={
            "Bucket": MEDIA_BUCKET,
            "Key": original_key,
            "ContentType": content_type,
        },
        ExpiresIn=UPLOAD_URL_TTL_SECONDS,
    )

    return _json(
        201,
        {
            "photoId": photo_id,
            "uploadUrl": upload_url,
            # The browser has to send exactly this header, because it is part of
            # what the URL was signed over.
            "requiredHeaders": {"Content-Type": content_type},
            "expiresIn": UPLOAD_URL_TTL_SECONDS,
        },
    )


def delete_photo(event: dict) -> dict:
    """Remove the record and both objects."""
    user_id = _user_id(event)
    photo_id = _path_param(event, "photoId")
    if not PHOTO_ID_RE.match(photo_id):
        raise ApiError(400, "Malformed photo id")

    existing = _table.get_item(Key={"userId": user_id, "photoId": photo_id}).get("Item")
    if existing is None:
        # Not found rather than forbidden: the query was scoped to this user's
        # partition, so there is no way to tell a photo that never existed from
        # one belonging to someone else, and saying so would leak that
        # difference.
        raise ApiError(404, "No such photo")

    keys = [k for k in (existing.get("originalKey"), existing.get("thumbKey")) if k]
    if keys:
        _s3.delete_objects(
            Bucket=MEDIA_BUCKET,
            Delete={"Objects": [{"Key": k} for k in keys], "Quiet": True},
        )

    _table.delete_item(Key={"userId": user_id, "photoId": photo_id})
    return _json(200, {"deleted": photo_id})


def create_share_link(event: dict) -> dict:
    """Mint a signed, expiring link that needs no account to open.

    The link is a bearer token in URL form. It carries the owner, the photo and
    an expiry, and an HMAC over all three computed with the key from Parameter
    Store. Nothing about it is looked up in the database, so a share link costs
    no storage and revoking it means deleting the photo.
    """
    user_id = _user_id(event)
    photo_id = _path_param(event, "photoId")
    if not PHOTO_ID_RE.match(photo_id):
        raise ApiError(400, "Malformed photo id")

    body = _body(event)
    ttl = body.get("expiresInSeconds", DEFAULT_SHARE_TTL_SECONDS)
    if not isinstance(ttl, int) or not (60 <= ttl <= MAX_SHARE_TTL_SECONDS):
        raise ApiError(400, f"expiresInSeconds must be between 60 and {MAX_SHARE_TTL_SECONDS}")

    existing = _table.get_item(Key={"userId": user_id, "photoId": photo_id}).get("Item")
    if existing is None:
        raise ApiError(404, "No such photo")
    if existing.get("status") != "READY":
        raise ApiError(409, "This photo is still being processed")

    payload = {"u": user_id, "p": photo_id, "e": int(time.time()) + ttl}
    encoded = _b64url_encode(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    signature = hmac.new(_get_share_key(), encoded.encode("ascii"), hashlib.sha256).digest()
    token = f"{encoded}.{_b64url_encode(signature)}"

    api_base = f"https://{event['requestContext']['domainName']}"
    return _json(
        201,
        {
            "shareUrl": f"{api_base}/share/{token}",
            "expiresAt": payload["e"],
            "expiresInSeconds": ttl,
        },
    )


def resolve_share_link(event: dict) -> dict:
    """Public endpoint. Verify a share token and redirect to the image.

    The response is a 302 to a presigned S3 URL that lives for fifteen minutes,
    so the bucket stays private and the recipient still just sees a picture.
    """
    token = _path_param(event, "token")

    encoded, _, signature_part = token.partition(".")
    if not encoded or not signature_part:
        raise ApiError(400, "Malformed share token")

    try:
        expected = hmac.new(_get_share_key(), encoded.encode("ascii"), hashlib.sha256).digest()
        provided = _b64url_decode(signature_part)
    except (binascii.Error, ValueError):
        raise ApiError(400, "Malformed share token")

    # compare_digest rather than == so the comparison takes the same time
    # whether the signature is wrong in the first byte or the last.
    if not hmac.compare_digest(expected, provided):
        raise ApiError(403, "This link is not valid")

    try:
        payload = json.loads(_b64url_decode(encoded))
        user_id = payload["u"]
        photo_id = payload["p"]
        expiry = int(payload["e"])
    except (binascii.Error, ValueError, KeyError, TypeError):
        raise ApiError(400, "Malformed share token")

    # Checked after the signature, so an expired-looking forgery is rejected as
    # a forgery.
    if expiry < int(time.time()):
        raise ApiError(410, "This link has expired")

    item = _table.get_item(Key={"userId": user_id, "photoId": photo_id}).get("Item")
    if item is None or not item.get("originalKey"):
        raise ApiError(404, "This photo no longer exists")

    return {
        "statusCode": 302,
        "headers": {
            "location": _presigned_get(item["originalKey"]),
            "cache-control": "no-store",
        },
        "body": "",
    }


def health(_event: dict) -> dict:
    return _json(200, {"status": "ok", "service": "photovault-api"})


# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------
# Keyed by API Gateway's routeKey, which is already the matched route rather
# than the raw path, so there is no routing logic to get wrong here. The keys
# must stay in step with local.protected_routes and local.public_routes in
# infra/aws/apigw.tf.
ROUTES = {
    "GET /health": health,
    "GET /photos": list_photos,
    "POST /photos": create_photo,
    "DELETE /photos/{photoId}": delete_photo,
    "POST /photos/{photoId}/share": create_share_link,
    "GET /share/{token}": resolve_share_link,
}


def handler(event: dict, _context: Any = None) -> dict:
    route_key = event.get("routeKey", "")
    route = ROUTES.get(route_key)

    if route is None:
        return _json(404, {"error": "No such route"})

    try:
        return route(event)
    except ApiError as exc:
        # Expected, and the message was written to be read by a caller.
        LOG.info("Rejected %s: %s", route_key, exc.message)
        return _json(exc.status, {"error": exc.message})
    except Exception:
        # Anything else is a bug. The details go to CloudWatch; the caller gets
        # nothing, because an exception message can carry bucket names, ARNs or
        # fragments of a signed URL.
        LOG.exception("Unhandled error in %s", route_key)
        return _json(500, {"error": "Internal error"})

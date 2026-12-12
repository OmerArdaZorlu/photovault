"""PhotoVault thumbnailer.

This is the event-driven function. Nothing calls it over HTTP: it runs because
an object appeared under the originals prefix in S3, and S3 invoked it.

Why the work is done here rather than in the API:

  - Resizing an image takes seconds and needs a lot of memory. Doing it inside
    a request would make the user wait, and would force the API function to be
    sized for the worst case on every single call.
  - If it fails, the upload is still safe. The original is already in S3 and the
    record says PENDING, so the work can be retried without the user
    re-uploading anything.

The function writes only under the thumbs prefix, and the S3 notification only
fires for the originals prefix, so it cannot trigger itself. That is enforced
by the IAM policy as well as by the filter, so neither one alone is a single
point of failure.
"""

from __future__ import annotations

import io
import logging
import os
import urllib.parse

import boto3
from PIL import Image, ImageOps, UnidentifiedImageError

LOG = logging.getLogger()
LOG.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

TABLE_NAME = os.environ["TABLE_NAME"]
MEDIA_BUCKET = os.environ["MEDIA_BUCKET"]
ORIGINALS_PREFIX = os.environ.get("ORIGINALS_PREFIX", "originals/")
THUMBS_PREFIX = os.environ.get("THUMBS_PREFIX", "thumbs/")
THUMB_MAX_PX = int(os.environ.get("THUMB_MAX_PX", "512"))

_s3 = boto3.client("s3")
_table = boto3.resource("dynamodb").Table(TABLE_NAME)

# A decompression bomb is a small file that expands into an enormous bitmap.
# Pillow warns above this many pixels and refuses above twice it, which turns a
# potential out-of-memory kill into an ordinary handled error.
Image.MAX_IMAGE_PIXELS = 50_000_000


class SkipRecord(Exception):
    """This record is not something to process, and that is not an error."""


def _parse_key(key: str) -> tuple[str, str]:
    """Split originals/<userId>/<photoId>.<ext> into its two identifiers.

    The key is the only thing the event carries, so it has to be the source of
    truth for who owns the object. That is safe because the API is what chose
    the key, and the API built it from a verified token claim.
    """
    if not key.startswith(ORIGINALS_PREFIX):
        raise SkipRecord(f"Key is outside the originals prefix: {key}")

    remainder = key[len(ORIGINALS_PREFIX):]
    parts = remainder.split("/")
    if len(parts) != 2 or not parts[0] or not parts[1]:
        raise SkipRecord(f"Key does not look like <userId>/<photoId>: {key}")

    user_id = parts[0]
    photo_id = parts[1].rsplit(".", 1)[0]
    return user_id, photo_id


def _make_thumbnail(raw: bytes) -> tuple[bytes, int, int, int, int]:
    """Return (jpeg bytes, thumb width, thumb height, original width, original height)."""
    with Image.open(io.BytesIO(raw)) as image:
        original_width, original_height = image.size

        # Phone cameras store the picture in sensor orientation plus an EXIF
        # tag saying how to rotate it. Stripping EXIF without applying it first
        # is what makes thumbnails come out sideways.
        image = ImageOps.exif_transpose(image)

        # JPEG has no alpha channel and no palette, so anything with
        # transparency is flattened onto white rather than failing to save.
        if image.mode in ("RGBA", "LA", "P"):
            image = image.convert("RGBA")
            background = Image.new("RGB", image.size, (255, 255, 255))
            background.paste(image, mask=image.split()[-1])
            image = background
        elif image.mode != "RGB":
            image = image.convert("RGB")

        # thumbnail() preserves the aspect ratio and never enlarges, so a photo
        # already smaller than the limit is just re-encoded.
        image.thumbnail((THUMB_MAX_PX, THUMB_MAX_PX), Image.Resampling.LANCZOS)
        thumb_width, thumb_height = image.size

        buffer = io.BytesIO()
        image.save(buffer, format="JPEG", quality=82, optimize=True, progressive=True)

    return buffer.getvalue(), thumb_width, thumb_height, original_width, original_height


def _mark_ready(user_id: str, photo_id: str, thumb_key: str, width: int, height: int, size_bytes: int) -> None:
    """Flip the record to READY and record what was measured.

    The condition means a photo the user deleted while the thumbnail was being
    generated does not come back to life as an orphan row.
    """
    _table.update_item(
        Key={"userId": user_id, "photoId": photo_id},
        UpdateExpression=(
            "SET #status = :ready, thumbKey = :thumb, width = :w, height = :h, sizeBytes = :size"
        ),
        ConditionExpression="attribute_exists(photoId)",
        ExpressionAttributeNames={"#status": "status"},
        ExpressionAttributeValues={
            ":ready": "READY",
            ":thumb": thumb_key,
            ":w": width,
            ":h": height,
            ":size": size_bytes,
        },
    )


def _mark_failed(user_id: str, photo_id: str, reason: str) -> None:
    """Record the failure on the row so the UI can say something true.

    A photo stuck on PENDING forever is indistinguishable from one still being
    processed, which is the worst of both worlds for whoever is looking at it.
    """
    try:
        _table.update_item(
            Key={"userId": user_id, "photoId": photo_id},
            UpdateExpression="SET #status = :failed, failureReason = :reason",
            ConditionExpression="attribute_exists(photoId)",
            ExpressionAttributeNames={"#status": "status"},
            ExpressionAttributeValues={":failed": "FAILED", ":reason": reason[:200]},
        )
    except Exception:
        LOG.exception("Could not record the failure for %s/%s", user_id, photo_id)


def _process(bucket: str, key: str) -> None:
    user_id, photo_id = _parse_key(key)
    LOG.info("Processing %s for user %s", photo_id, user_id)

    response = _s3.get_object(Bucket=bucket, Key=key)
    raw = response["Body"].read()

    try:
        jpeg, thumb_w, thumb_h, original_w, original_h = _make_thumbnail(raw)
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError) as exc:
        # The file passed the content-type check at upload time but is not
        # actually a readable image. That is the user's problem, not a bug, so
        # it is recorded rather than raised: raising would make Lambda retry a
        # file that will never succeed.
        LOG.warning("Could not decode %s: %s", key, exc)
        _mark_failed(user_id, photo_id, f"Not a readable image: {exc}")
        return

    thumb_key = f"{THUMBS_PREFIX}{user_id}/{photo_id}.jpg"
    _s3.put_object(
        Bucket=bucket,
        Key=thumb_key,
        Body=jpeg,
        ContentType="image/jpeg",
        # The content is immutable once written, so it can be cached hard. The
        # URL handed to the browser expires long before this does.
        CacheControl="public, max-age=31536000, immutable",
    )

    _mark_ready(
        user_id=user_id,
        photo_id=photo_id,
        thumb_key=thumb_key,
        width=original_w,
        height=original_h,
        size_bytes=len(raw),
    )
    LOG.info(
        "Thumbnailed %s: %sx%s original, %sx%s thumbnail, %s bytes to %s bytes",
        photo_id, original_w, original_h, thumb_w, thumb_h, len(raw), len(jpeg),
    )


def handler(event: dict, _context: object = None) -> dict:
    """S3 can batch several object notifications into one invocation."""
    processed = 0
    skipped = 0

    for record in event.get("Records", []):
        s3_info = record.get("s3", {})
        bucket = s3_info.get("bucket", {}).get("name", MEDIA_BUCKET)

        # S3 URL-encodes the key in the event, and uses "+" for spaces, so a
        # file called "my holiday.jpg" arrives as "my+holiday.jpg" and would
        # produce a NoSuchKey error if used as-is.
        key = urllib.parse.unquote_plus(s3_info.get("object", {}).get("key", ""))
        if not key:
            skipped += 1
            continue

        try:
            _process(bucket, key)
            processed += 1
        except SkipRecord as exc:
            LOG.info("Skipping record: %s", exc)
            skipped += 1
        except Exception:
            # Raising here is deliberate: an unexpected failure should be
            # retried by Lambda, unlike an undecodable image.
            LOG.exception("Failed to process %s", key)
            raise

    return {"processed": processed, "skipped": skipped}

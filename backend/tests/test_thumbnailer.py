"""Tests for the event-driven function.

The key parsing is tested because the object key is the only thing the S3 event
carries about ownership. If it were parsed wrongly the function would write a
thumbnail into another user's prefix, and no amount of IAM policy would catch
that, because the prefix would still be inside the thumbs path it is allowed to
write to.
"""

from __future__ import annotations

import io

import pytest
from PIL import Image

from conftest import thumbnailer_app as thumbnailer

USER = "11111111-2222-3333-4444-555555555555"
PHOTO = "1730000000000-abcdef12"


def test_a_well_formed_key_yields_the_user_and_photo():
    user, photo = thumbnailer._parse_key(f"originals/{USER}/{PHOTO}.jpg")
    assert user == USER
    assert photo == PHOTO


def test_the_extension_is_stripped_from_the_photo_id():
    _, photo = thumbnailer._parse_key(f"originals/{USER}/{PHOTO}.jpeg")
    assert photo == PHOTO


@pytest.mark.parametrize(
    "key",
    [
        "thumbs/user/photo.jpg",  # its own output - must never be processed
        "originals/photo.jpg",  # no user segment
        "originals/user/nested/photo.jpg",  # too deep
        "originals//photo.jpg",  # empty user
        "originals/user/",  # empty photo
        "something-else/user/photo.jpg",
    ],
)
def test_keys_that_are_not_uploads_are_skipped(key):
    with pytest.raises(thumbnailer.SkipRecord):
        thumbnailer._parse_key(key)


def _png(width, height, mode="RGB"):
    buffer = io.BytesIO()
    Image.new(mode, (width, height), (120, 60, 200)).save(buffer, format="PNG")
    return buffer.getvalue()


def test_a_large_image_is_scaled_down_within_the_limit():
    raw = _png(2000, 1000)
    jpeg, thumb_w, thumb_h, original_w, original_h = thumbnailer._make_thumbnail(raw)

    assert (original_w, original_h) == (2000, 1000)
    assert max(thumb_w, thumb_h) == thumbnailer.THUMB_MAX_PX
    # The aspect ratio has to survive, otherwise the gallery looks stretched.
    assert thumb_w / thumb_h == pytest.approx(2.0, abs=0.01)
    assert jpeg.startswith(b"\xff\xd8")  # JPEG magic number


def test_a_small_image_is_not_enlarged():
    jpeg, thumb_w, thumb_h, _, _ = thumbnailer._make_thumbnail(_png(80, 40))
    assert (thumb_w, thumb_h) == (80, 40)
    assert jpeg.startswith(b"\xff\xd8")


def test_transparency_is_flattened_rather_than_failing():
    """JPEG has no alpha channel, so a PNG with one has to be composited.

    Saving an RGBA image straight to JPEG raises OSError, which would show up
    as a failed upload for every screenshot with a transparent background.
    """
    buffer = io.BytesIO()
    Image.new("RGBA", (200, 200), (255, 0, 0, 0)).save(buffer, format="PNG")

    jpeg, _, _, _, _ = thumbnailer._make_thumbnail(buffer.getvalue())
    assert jpeg.startswith(b"\xff\xd8")


def test_something_that_is_not_an_image_raises():
    with pytest.raises(Exception):
        thumbnailer._make_thumbnail(b"this is not a picture")

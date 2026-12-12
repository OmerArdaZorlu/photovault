"""Test setup.

Both functions live in a file called app.py, so they cannot both be imported as
"app". They are loaded from their paths under distinct module names instead,
which also means the tests run against exactly the files that get deployed
rather than a copy.

The environment variables are set before importing, because both modules read
their configuration at import time. That is the right choice for Lambda - a
missing variable should break the cold start rather than the first request -
but it does mean the tests have to provide them.
"""

from __future__ import annotations

import importlib.util
import os
import sys
from pathlib import Path

BACKEND = Path(__file__).resolve().parent.parent

os.environ.setdefault("AWS_DEFAULT_REGION", "eu-central-1")
os.environ.setdefault("AWS_REGION", "eu-central-1")
os.environ.setdefault("TABLE_NAME", "photovault-photos-test")
os.environ.setdefault("MEDIA_BUCKET", "photovault-media-test")
os.environ.setdefault("SHARE_KEY_PARAM", "/photovault/share-link-key")
os.environ.setdefault("MEDIA_RETENTION_DAYS", "30")
os.environ.setdefault("FRONTEND_URL", "https://example.invalid")
os.environ.setdefault("THUMB_MAX_PX", "512")

# boto3 clients are constructed at import time but make no network call until
# they are used, so no credentials are needed here. A region is, which is why it
# is set above.
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")


def _load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


api_app = _load("photovault_api", BACKEND / "api" / "app.py")
thumbnailer_app = _load("photovault_thumbnailer", BACKEND / "thumbnailer" / "app.py")

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useIsAuthenticated, useMsal } from "@azure/msal-react";

import { createApi, getAccessToken } from "./api.js";
import { loginRequest } from "./authConfig.js";
import { Events, analyticsEnabled, trackEvent } from "./analytics.js";

/** How long to keep asking whether the thumbnailer has finished. */
const POLL_INTERVAL_MS = 2000;
const POLL_TIMEOUT_MS = 60000;

function formatBytes(bytes) {
  if (!bytes) return "";
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export default function App() {
  const { instance, accounts } = useMsal();
  const isAuthenticated = useIsAuthenticated();
  const account = accounts[0];

  const [photos, setPhotos] = useState([]);
  // Starts true and is only ever cleared after the first load resolves. Setting
  // it to true inside the effect instead would be a synchronous setState during
  // render, which cascades an extra render pass for no benefit.
  const [loading, setLoading] = useState(true);
  const [uploadState, setUploadState] = useState(null);
  const [notice, setNotice] = useState(null);
  const fileInputRef = useRef(null);

  // Rebuilt only when the account changes, so the api object is stable across
  // renders and the effects below do not re-run on every keystroke.
  const api = useMemo(
    () => createApi(() => getAccessToken(instance, account)),
    [instance, account],
  );

  const say = useCallback((kind, text) => setNotice({ kind, text }), []);

  const refresh = useCallback(async () => {
    try {
      const data = await api.listPhotos();
      setPhotos(data.photos);
      return data.photos;
    } catch (error) {
      say("error", `Could not load your photos: ${error.message}`);
      return [];
    }
  }, [api, say]);

  useEffect(() => {
    if (!isAuthenticated) return undefined;

    // Guards against a late response from a previous account writing itself
    // into the state of the current one, which is what happens if someone
    // signs out and back in as somebody else while a request is in flight.
    let cancelled = false;

    // react-hooks/set-state-in-effect flags this because it can see that
    // refresh eventually calls setState. The rule exists to catch a state
    // update that runs synchronously while the effect is executing, which
    // cascades an extra render. That is not what happens here: refresh is
    // async and its first statement is an await, so every update it makes
    // lands in a later task. Fetching on mount is the pattern this rule cannot
    // distinguish from the mistake it is looking for.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    refresh().finally(() => {
      if (!cancelled) setLoading(false);
    });

    return () => {
      cancelled = true;
    };
  }, [isAuthenticated, refresh]);

  // Derived rather than cleared in an effect. After a sign-out the stale list
  // must not be rendered, and deriving it means there is no window in which a
  // render could still see the previous user's photos.
  const visiblePhotos = isAuthenticated ? photos : [];

  /**
   * Wait for the event-driven function to finish.
   *
   * There is no push channel back to the browser, and adding one (WebSockets,
   * or polling a queue) would mean an always-on component, which is exactly
   * what this project is trying to avoid paying for. Polling a handful of
   * times after an upload is the honest trade: it costs a few DynamoDB queries
   * and nothing while the page is idle.
   */
  const waitForThumbnail = useCallback(
    async (photoId) => {
      const startedAt = Date.now();

      while (Date.now() - startedAt < POLL_TIMEOUT_MS) {
        await new Promise((resolve) => setTimeout(resolve, POLL_INTERVAL_MS));
        const current = await refresh();
        const photo = current.find((p) => p.photoId === photoId);

        if (photo?.status === "READY") {
          trackEvent(Events.PHOTO_READY, {
            seconds_waited: Math.round((Date.now() - startedAt) / 1000),
          });
          return "READY";
        }
        if (photo?.status === "FAILED") return "FAILED";
      }
      return "TIMEOUT";
    },
    [refresh],
  );

  const handleFile = async (file) => {
    if (!file) return;

    setNotice(null);
    setUploadState("reserving");

    try {
      const reservation = await api.uploadPhoto(file, {
        onProgress: (phase) => setUploadState(phase),
      });

      // Fired here, after S3 has accepted the bytes, so the event count means
      // successful uploads rather than attempts.
      trackEvent(Events.UPLOAD_PHOTO, {
        content_type: file.type,
        size_kb: Math.round(file.size / 1024),
      });

      await refresh();

      const outcome = await waitForThumbnail(reservation.photoId);
      if (outcome === "READY") say("ok", "Uploaded, and the thumbnail is ready.");
      else if (outcome === "FAILED") say("error", "That file could not be processed.");
      else say("warn", "Uploaded. The thumbnail is taking longer than usual.");
    } catch (error) {
      say("error", error.message);
    } finally {
      setUploadState(null);
      if (fileInputRef.current) fileInputRef.current.value = "";
    }
  };

  const handleShare = async (photoId) => {
    try {
      const { shareUrl } = await api.createShareLink(photoId, 24 * 3600);
      await navigator.clipboard.writeText(shareUrl).catch(() => {});
      trackEvent(Events.SHARE_PHOTO, { expires_in_hours: 24 });
      say("ok", "Share link copied. It works without signing in, for 24 hours.");
    } catch (error) {
      say("error", `Could not create a share link: ${error.message}`);
    }
  };

  const handleDelete = async (photoId) => {
    try {
      await api.deletePhoto(photoId);
      trackEvent(Events.DELETE_PHOTO);
      setPhotos((current) => current.filter((p) => p.photoId !== photoId));
      say("ok", "Deleted.");
    } catch (error) {
      say("error", `Could not delete: ${error.message}`);
    }
  };

  return (
    <div className="app">
      <header className="topbar">
        <div className="brand">
          <span className="logo" aria-hidden="true" />
          <div>
            <h1>PhotoVault</h1>
            <p className="tagline">
              Sign-in and hosting on <strong>Azure</strong>, API, storage and image
              processing on <strong>AWS</strong>.
            </p>
          </div>
        </div>

        <div className="session">
          {isAuthenticated ? (
            <>
              <span className="who" title={account?.username}>
                {account?.name || account?.username}
              </span>
              <button
                className="ghost"
                onClick={() => instance.logoutRedirect()}
              >
                Sign out
              </button>
            </>
          ) : (
            <button
              className="primary"
              onClick={() => instance.loginRedirect(loginRequest)}
            >
              Sign in with Microsoft
            </button>
          )}
        </div>
      </header>

      {notice && (
        <div className={`notice ${notice.kind}`} role="status">
          {notice.text}
          <button className="dismiss" onClick={() => setNotice(null)} aria-label="Dismiss">
            &times;
          </button>
        </div>
      )}

      {!isAuthenticated ? (
        <main className="landing">
          <h2>Your photos, on two clouds at once</h2>
          <p>
            Sign in with your Microsoft work or school account. Your pictures are
            uploaded straight into a private S3 bucket, a Lambda function wakes
            up when the file lands and generates a thumbnail, and the record is
            kept in DynamoDB. Nothing is public unless you create a share link.
          </p>
          <ol className="flow">
            <li>Entra ID issues a token</li>
            <li>API Gateway on AWS validates it</li>
            <li>The upload triggers a function</li>
            <li>The thumbnail appears here</li>
          </ol>
        </main>
      ) : (
        <main>
          <section className="uploader">
            <label className="dropzone">
              <input
                ref={fileInputRef}
                type="file"
                accept="image/jpeg,image/png,image/webp,image/gif"
                disabled={Boolean(uploadState)}
                onChange={(event) => handleFile(event.target.files?.[0])}
              />
              <span className="dropzone-label">
                {uploadState === "reserving" && "Asking the API for an upload URL..."}
                {uploadState === "uploading" && "Uploading straight to S3..."}
                {uploadState === "processing" && "Waiting for the thumbnailer..."}
                {!uploadState && "Choose a photo (JPEG, PNG, WebP or GIF, up to 10 MB)"}
              </span>
            </label>
            <button className="ghost" onClick={refresh} disabled={Boolean(uploadState)}>
              Refresh
            </button>
          </section>

          {loading && <p className="muted">Loading your gallery...</p>}

          {!loading && visiblePhotos.length === 0 && (
            <p className="muted">Nothing here yet. Upload your first photo.</p>
          )}

          <section className="grid">
            {visiblePhotos.map((photo) => (
              <article key={photo.photoId} className={`card ${photo.status.toLowerCase()}`}>
                <div className="thumb">
                  {photo.thumbUrl ? (
                    <a href={photo.originalUrl} target="_blank" rel="noreferrer">
                      <img src={photo.thumbUrl} alt={photo.filename || "Photo"} loading="lazy" />
                    </a>
                  ) : (
                    <div className="placeholder">
                      {photo.status === "FAILED" ? "Could not process" : "Processing..."}
                    </div>
                  )}
                </div>

                <div className="meta">
                  <span className="filename" title={photo.filename}>
                    {photo.filename}
                  </span>
                  <span className="muted small">
                    {photo.width ? `${photo.width}x${photo.height} - ` : ""}
                    {formatBytes(photo.sizeBytes)}
                  </span>
                </div>

                <div className="actions">
                  <button
                    className="ghost small"
                    disabled={photo.status !== "READY"}
                    onClick={() => handleShare(photo.photoId)}
                  >
                    Share
                  </button>
                  <button className="ghost small danger" onClick={() => handleDelete(photo.photoId)}>
                    Delete
                  </button>
                </div>
              </article>
            ))}
          </section>
        </main>
      )}

      <footer className="footer">
        <span>CSE415 multi-cloud project</span>
        <span className="muted small">
          {analyticsEnabled ? "GA4 active" : "GA4 not configured"}
        </span>
      </footer>
    </div>
  );
}

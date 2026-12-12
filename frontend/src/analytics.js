/**
 * Google Analytics 4.
 *
 * The tag is injected from JavaScript rather than hard-coded into index.html
 * for one practical reason: the measurement id is a build-time variable, and
 * when it is absent - which is the normal case in local development - no
 * script should be loaded at all. A hard-coded snippet would fire a request to
 * Google on every page load during development and pollute the property's data
 * with localhost traffic.
 */

const MEASUREMENT_ID = import.meta.env.VITE_GA4_MEASUREMENT_ID || "";

let ready = false;

/** gtag pushes arguments onto a queue; GA4 drains it once the tag has loaded. */
function gtag() {
  // arguments, not rest parameters: GA4 reads the pushed value as an
  // Arguments object and a real array behaves differently once the tag loads.
  window.dataLayer.push(arguments);
}

export function initAnalytics() {
  if (!MEASUREMENT_ID || ready) return;

  window.dataLayer = window.dataLayer || [];

  const script = document.createElement("script");
  script.async = true;
  script.src = `https://www.googletagmanager.com/gtag/js?id=${MEASUREMENT_ID}`;
  document.head.appendChild(script);

  gtag("js", new Date());
  gtag("config", MEASUREMENT_ID, {
    // Single-page app: there are no further page loads after the first one, so
    // the automatic page_view is enough and history-based tracking would only
    // double-count.
    send_page_view: true,
  });

  ready = true;
}

/**
 * Send a custom event.
 *
 * Deliberately never sends anything that identifies a person: no object id, no
 * email, no file name. GA4 is there to answer "is the upload path being used
 * and does it work", and that question is answerable from counts and sizes
 * alone. Sending user identifiers to a third party would also be the kind of
 * thing that needs a consent banner.
 */
export function trackEvent(name, params = {}) {
  if (!MEASUREMENT_ID) {
    // Useful during development: you can see what would have been sent.
    console.debug("[analytics disabled]", name, params);
    return;
  }
  if (!ready) initAnalytics();
  gtag("event", name, params);
}

export const analyticsEnabled = Boolean(MEASUREMENT_ID);

/**
 * The event names used by this app. Collected in one place so the GA4 custom
 * event definitions and the code cannot drift apart.
 *
 *   upload_photo  - the required custom event. Fired once an upload has
 *                   actually been accepted by S3, not when it was started, so
 *                   the count means successful uploads.
 *   share_photo   - a share link was created.
 *   delete_photo  - a photo was removed.
 *   photo_ready   - the event-driven thumbnailer finished, measured from the
 *                   browser. This is the one that shows the cross-cloud round
 *                   trip actually completing.
 */
export const Events = {
  UPLOAD_PHOTO: "upload_photo",
  SHARE_PHOTO: "share_photo",
  DELETE_PHOTO: "delete_photo",
  PHOTO_READY: "photo_ready",
};

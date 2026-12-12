import { createRoot } from "react-dom/client";
import { createStandardPublicClientApplication, EventType } from "@azure/msal-browser";
import { MsalProvider } from "@azure/msal-react";

import App from "./App.jsx";
import { msalConfig } from "./authConfig.js";
import { initAnalytics } from "./analytics.js";
import "./styles.css";

/**
 * Bootstrap.
 *
 * Wrapped in an async function rather than using a top-level await because
 * top-level await needs a build target that supports it, and this keeps the
 * bundle working on whatever Vite's default target happens to be.
 *
 * createStandardPublicClientApplication both constructs and initialises the
 * instance. Initialising matters: MSAL has to process the authorization code
 * that Entra appended to the URL before React renders, otherwise the first
 * render sees no account and shows a sign-in button to somebody who has in
 * fact just signed in.
 */
async function bootstrap() {
  const msalInstance = await createStandardPublicClientApplication(msalConfig);

  // After a page reload the session is still in sessionStorage, but MSAL does
  // not assume which account should be active when there are several.
  const accounts = msalInstance.getAllAccounts();
  if (accounts.length > 0 && !msalInstance.getActiveAccount()) {
    msalInstance.setActiveAccount(accounts[0]);
  }

  // And when a sign-in completes during this page's lifetime, make that
  // account the active one. Without this, acquireTokenSilent has no account to
  // work with and the first API call after signing in fails.
  msalInstance.addEventCallback((message) => {
    const isSignIn =
      message.eventType === EventType.LOGIN_SUCCESS ||
      message.eventType === EventType.ACQUIRE_TOKEN_SUCCESS;

    if (isSignIn && message.payload?.account) {
      msalInstance.setActiveAccount(message.payload.account);
    }
  });

  initAnalytics();

  createRoot(document.getElementById("root")).render(
    <MsalProvider instance={msalInstance}>
      <App />
    </MsalProvider>,
  );
}

bootstrap().catch((error) => {
  // A failure here means the app never starts, so it has to be visible rather
  // than only in the console.
  console.error("PhotoVault failed to start", error);
  document.getElementById("root").innerHTML =
    `<div class="fatal"><h1>PhotoVault could not start</h1><pre>${String(error)}</pre></div>`;
});

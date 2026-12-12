/**
 * Microsoft Entra ID configuration.
 *
 * Nothing secret lives here. This is a public client using the authorization
 * code flow with PKCE: the browser proves it is the same party that started
 * the flow by holding a one-time code verifier, which removes the need for a
 * client secret entirely. A client secret in a single-page app would be
 * readable by anyone who opened the developer tools, so the flow that needs
 * one is simply the wrong flow for this.
 */

const required = (name) => {
  const value = import.meta.env[name];
  if (!value) {
    // Failing loudly at startup beats a redirect loop or an opaque AADSTS
    // error ten minutes into debugging.
    throw new Error(
      `Missing ${name}. Copy .env.example to .env.local and fill it from ` +
        `"terraform output -json frontend_env" in infra/aws.`,
    );
  }
  return value;
};

export const tenantId = required("VITE_ENTRA_TENANT_ID");
export const clientId = required("VITE_ENTRA_CLIENT_ID");
export const apiScope = required("VITE_ENTRA_API_SCOPE");
export const apiBaseUrl = required("VITE_API_BASE_URL").replace(/\/$/, "");

export const msalConfig = {
  auth: {
    clientId,

    // The tenant-specific authority, not /common. /common would let accounts
    // from any Microsoft tenant start a sign-in, only to be rejected later by
    // the app registration's single-tenant audience. Being specific here makes
    // the failure happen at the right moment, with a sensible message.
    authority: `https://login.microsoftonline.com/${tenantId}`,

    redirectUri: import.meta.env.VITE_REDIRECT_URI || window.location.origin + "/",

    // After sign-out, come back to the app rather than to a Microsoft page.
    postLogoutRedirectUri: window.location.origin + "/",

    // MSAL clears the authorization code out of the address bar once the
    // redirect has been handled, so a reload cannot replay it.
    navigateToLoginRequestUrl: true,
  },

  cache: {
    // sessionStorage rather than localStorage: the tokens are gone when the
    // tab closes. localStorage would keep them across sessions and share them
    // with every tab on the origin, which is a larger window for an XSS to
    // steal one than this app needs.
    cacheLocation: "sessionStorage",
    storeAuthStateInCookie: false,
  },
};

/**
 * What to ask for at sign-in: the user's profile, and nothing else.
 *
 * The API scope is deliberately NOT requested here. Asking for it during
 * sign-in would bundle two consent decisions into one prompt, and more
 * importantly MSAL can mint an access token for it silently later from the
 * same session. Keeping them separate also means the ID token and the access
 * token have distinct audiences, which is what lets API Gateway reject an ID
 * token that someone tries to send as a bearer credential.
 */
export const loginRequest = {
  scopes: ["openid", "profile", "User.Read"],
};

/** What to ask for when calling our own API. */
export const apiTokenRequest = {
  scopes: [apiScope],
};

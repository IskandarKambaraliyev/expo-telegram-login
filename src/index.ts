import { requireNativeModule } from 'expo-modules-core';

export type TelegramLoginOptions = {
  /**
   * Your Telegram bot's client ID (numeric, provided by BotFather under Login Widget settings).
   */
  clientId: string;

  /**
   * The redirect URI registered in BotFather for the web fallback flow
   * (your backend callback URL that 302-redirects back to your app's custom scheme).
   */
  redirectUri: string;

  /**
   * The redirect URI to return in the resolved result — sent to your OIDC backend
   * for the code exchange. Typically the Telegram-generated domain URL
   * (e.g. https://app<id>-login.tg.dev/) registered in BotFather.
   * Defaults to `redirectUri` when omitted.
   */
  oidcRedirectUri?: string;

  /**
   * Your app's custom URL scheme (the part before "://").
   * Must match the `scheme` field in your `app.json`.
   * Used as the callback scheme for ASWebAuthenticationSession (iOS)
   * and as the deep link scheme for the crossapp flow.
   * Example: if your scheme is "myapp", the callback will be "myapp://tglogin".
   */
  callbackScheme: string;
};

export type TelegramLoginResult = {
  /** The PKCE authorization code returned by Telegram. */
  code: string;
  /** The PKCE code verifier — must be sent to your backend alongside the code. */
  codeVerifier: string;
  /**
   * The redirect URI that was used (equals `oidcRedirectUri` when the crossapp
   * flow succeeded, or `redirectUri` when the web fallback was used).
   * Pass this to your backend's OIDC token exchange endpoint.
   */
  redirectUri: string;
};

const TelegramLoginModule = requireNativeModule('TelegramLogin');

/**
 * Initiates the Telegram Login flow.
 *
 * Primary path: fetches a `tg://` deep link via Telegram's `/crossapp` endpoint
 * and opens the Telegram app directly. After the user approves, Telegram redirects
 * back to the app via `{callbackScheme}://tglogin`.
 *
 * Fallback path (Telegram not installed): opens an ASWebAuthenticationSession (iOS)
 * or Chrome Custom Tab (Android) pointing to `oauth.telegram.org/auth`.
 */
export function loginAsync(options: TelegramLoginOptions): Promise<TelegramLoginResult> {
  return TelegramLoginModule.login(options);
}

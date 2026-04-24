package expo.modules.telegramlogin

import android.content.Intent
import android.net.Uri
import android.util.Base64
import androidx.browser.customtabs.CustomTabsIntent
import expo.modules.kotlin.Promise
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors

class TelegramLoginModule : Module() {
  private var authInProgress = false

  override fun definition() = ModuleDefinition {
    Name("TelegramLogin")

    AsyncFunction("login") { options: Map<String, String>, promise: Promise ->
      val clientId = options["clientId"]?.takeIf { it.isNotEmpty() } ?: run {
        promise.reject("INVALID_CLIENT_ID", "clientId is required", null)
        return@AsyncFunction
      }
      val redirectUri = options["redirectUri"]?.takeIf { it.isNotEmpty() } ?: run {
        promise.reject("INVALID_REDIRECT", "redirectUri is required", null)
        return@AsyncFunction
      }
      val callbackScheme = options["callbackScheme"]?.takeIf { it.isNotEmpty() } ?: run {
        promise.reject("INVALID_CALLBACK_SCHEME", "callbackScheme is required", null)
        return@AsyncFunction
      }
      val oidcRedirectUri = options["oidcRedirectUri"]
      val nativeRedirectUri = "$callbackScheme://tglogin"

      val codeVerifier = generateCodeVerifier()
      val codeChallenge = generateCodeChallenge(codeVerifier)

      pendingPromise = promise
      pendingCodeVerifier = codeVerifier
      pendingOidcRedirectUri = oidcRedirectUri
      pendingNativeRedirectUri = nativeRedirectUri
      authInProgress = true

      val activity = appContext.activityProvider?.currentActivity ?: run {
        promise.reject("NO_ACTIVITY", "No current activity", null)
        clearPendingState()
        return@AsyncFunction
      }

      executor.execute {
        val crossappUrl = fetchCrossappUrl(clientId, nativeRedirectUri, SCOPE, codeChallenge)
        activity.runOnUiThread {
          if (crossappUrl != null && tryOpenTelegramApp(activity, crossappUrl)) {
            pendingRedirectUri = nativeRedirectUri
          } else {
            pendingRedirectUri = redirectUri
            launchCustomTabs(activity, clientId, redirectUri, SCOPE, codeChallenge)
          }
        }
      }
    }

    OnNewIntent { intent ->
      val uri = intent.data ?: return@OnNewIntent
      val nativeUri = pendingNativeRedirectUri ?: return@OnNewIntent
      val pending = pendingRedirectUri ?: return@OnNewIntent
      val matchesNativeScheme = uri.toString().startsWith(nativeUri)
      val matchesRedirect = uri.toString().startsWith(pending)
      if (matchesNativeScheme || matchesRedirect) {
        authInProgress = false
        handleRedirect(uri)
      }
    }

    OnActivityEntersForeground {
      if (authInProgress) {
        authInProgress = false
        pendingPromise?.reject("CANCELLED", "Login cancelled by user", null)
        clearPendingState()
      }
    }
  }

  private fun tryOpenTelegramApp(activity: android.app.Activity, tgUrl: String): Boolean {
    return try {
      val intent = Intent(Intent.ACTION_VIEW, Uri.parse(tgUrl))
      intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      activity.startActivity(intent)
      true
    } catch (_: Throwable) {
      false
    }
  }

  private fun launchCustomTabs(
    activity: android.app.Activity,
    clientId: String,
    redirectUri: String,
    scope: String,
    codeChallenge: String
  ) {
    val webAuthUrl = Uri.parse("https://oauth.telegram.org/auth").buildUpon()
      .appendQueryParameter("client_id", clientId)
      .appendQueryParameter("redirect_uri", redirectUri)
      .appendQueryParameter("response_type", "code")
      .appendQueryParameter("scope", scope)
      .appendQueryParameter("code_challenge", codeChallenge)
      .appendQueryParameter("code_challenge_method", "S256")
      .build()
      .toString()
    CustomTabsIntent.Builder()
      .setShowTitle(false)
      .build()
      .launchUrl(activity, Uri.parse(webAuthUrl))
  }

  private fun fetchCrossappUrl(
    clientId: String,
    redirectUri: String,
    scope: String,
    codeChallenge: String
  ): String? {
    val url = Uri.parse("https://oauth.telegram.org/crossapp").buildUpon()
      .appendQueryParameter("client_id", clientId)
      .appendQueryParameter("response_type", "code")
      .appendQueryParameter("scope", scope)
      .appendQueryParameter("redirect_uri", redirectUri)
      .appendQueryParameter("code_challenge", codeChallenge)
      .appendQueryParameter("code_challenge_method", "S256")
      .appendQueryParameter("android_sdk", "1")
      .build()
      .toString()

    var connection: HttpURLConnection? = null
    return try {
      connection = (URL(url).openConnection() as HttpURLConnection).apply {
        requestMethod = "GET"
        connectTimeout = 7000
        readTimeout = 7000
      }
      if (connection.responseCode !in 200..299) return null
      val body = connection.inputStream.bufferedReader().use { it.readText() }
      val json = JSONObject(body)
      json.optString("url").takeIf { it.isNotEmpty() }
        ?: json.optJSONObject("result")?.optString("url")?.takeIf { it.isNotEmpty() }
    } catch (_: Throwable) {
      null
    } finally {
      connection?.disconnect()
    }
  }

  companion object {
    private const val SCOPE = "openid profile phone"

    private val executor = Executors.newSingleThreadExecutor()
    private val secureRandom = SecureRandom()

    private var pendingPromise: Promise? = null
    private var pendingCodeVerifier: String? = null
    private var pendingRedirectUri: String? = null
    private var pendingOidcRedirectUri: String? = null
    private var pendingNativeRedirectUri: String? = null

    fun handleRedirect(uri: Uri) {
      val promise = pendingPromise ?: return
      val codeVerifier = pendingCodeVerifier
      val usedRedirectUri = pendingOidcRedirectUri ?: pendingRedirectUri ?: ""
      clearPendingState()

      val code = uri.fragment?.let { parseParam(it, "code") }
        ?: uri.getQueryParameter("code")

      if (code != null && codeVerifier != null) {
        promise.resolve(mapOf(
          "code" to code,
          "codeVerifier" to codeVerifier,
          "redirectUri" to usedRedirectUri,
        ))
      } else {
        promise.reject("PARSE_ERROR", "Could not parse authorization code from: $uri", null)
      }
    }

    fun clearPendingState() {
      pendingPromise = null
      pendingCodeVerifier = null
      pendingRedirectUri = null
      pendingOidcRedirectUri = null
      pendingNativeRedirectUri = null
    }

    private fun generateCodeVerifier(): String {
      val bytes = ByteArray(32)
      secureRandom.nextBytes(bytes)
      return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }

    private fun generateCodeChallenge(verifier: String): String {
      val digest = MessageDigest.getInstance("SHA-256")
      val hash = digest.digest(verifier.toByteArray(Charsets.UTF_8))
      return Base64.encodeToString(hash, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }

    private fun parseParam(fragment: String, key: String): String? =
      fragment.split("&")
        .mapNotNull { pair ->
          val kv = pair.split("=")
          if (kv.size == 2 && kv[0] == key) Uri.decode(kv[1]) else null
        }
        .firstOrNull()
  }
}

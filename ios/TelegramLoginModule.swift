import ExpoModulesCore
import AuthenticationServices
import CryptoKit
import UIKit

private class PresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
  weak var anchor: UIWindow?

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    return anchor ?? UIWindow()
  }
}

public class TelegramLoginModule: Module {
  private var pendingPromise: Promise?
  private var pendingCodeVerifier: String?
  private var pendingRedirectUri: String?
  private var pendingOidcRedirectUri: String?
  private var pendingNativeRedirectUri: String?
  private var authInProgress = false
  private var urlObserver: NSObjectProtocol?
  private var authSession: ASWebAuthenticationSession?
  private let contextProvider = PresentationContextProvider()

  private static let scope = "openid profile phone"

  public func definition() -> ModuleDefinition {
    Name("TelegramLogin")

    OnCreate {
      self.urlObserver = NotificationCenter.default.addObserver(
        forName: NSNotification.Name("RCTOpenURLNotification"),
        object: nil,
        queue: .main
      ) { [weak self] notif in
        guard
          let urlString = notif.userInfo?["url"] as? String,
          let url = URL(string: urlString)
        else { return }
        self?.handleIncomingURL(url)
      }
    }

    OnDestroy {
      if let observer = self.urlObserver {
        NotificationCenter.default.removeObserver(observer)
        self.urlObserver = nil
      }
    }

    OnAppEntersForeground {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        guard let self = self else { return }
        if self.authInProgress, self.authSession == nil, let promise = self.pendingPromise {
          promise.reject("CANCELLED", "Login cancelled by user")
          self.clearPendingState()
        }
      }
    }

    AsyncFunction("login") { (options: [String: String], promise: Promise) in
      guard let clientId = options["clientId"], !clientId.isEmpty else {
        promise.reject("INVALID_CLIENT_ID", "clientId is required")
        return
      }
      guard let redirectUri = options["redirectUri"], !redirectUri.isEmpty else {
        promise.reject("INVALID_REDIRECT", "redirectUri is required")
        return
      }
      guard let callbackScheme = options["callbackScheme"], !callbackScheme.isEmpty else {
        promise.reject("INVALID_CALLBACK_SCHEME", "callbackScheme is required")
        return
      }

      let nativeRedirectUri = "\(callbackScheme)://tglogin"
      let codeVerifier = Self.generateCodeVerifier()
      let codeChallenge = Self.generateCodeChallenge(from: codeVerifier)

      self.pendingPromise = promise
      self.pendingCodeVerifier = codeVerifier
      self.pendingOidcRedirectUri = options["oidcRedirectUri"]
      self.pendingNativeRedirectUri = nativeRedirectUri
      self.authInProgress = true

      self.fetchCrossappUrl(
        clientId: clientId,
        redirectUri: nativeRedirectUri,
        scope: Self.scope,
        codeChallenge: codeChallenge
      ) { [weak self] tgUrl in
        guard let self = self else { return }
        DispatchQueue.main.async {
          if let tgUrl = tgUrl {
            UIApplication.shared.open(tgUrl, options: [:]) { opened in
              if opened {
                self.pendingRedirectUri = nativeRedirectUri
              } else {
                self.pendingRedirectUri = redirectUri
                self.startWebAuth(
                  clientId: clientId,
                  redirectUri: redirectUri,
                  scope: Self.scope,
                  codeChallenge: codeChallenge,
                  codeVerifier: codeVerifier,
                  callbackScheme: callbackScheme
                )
              }
            }
          } else {
            self.pendingRedirectUri = redirectUri
            self.startWebAuth(
              clientId: clientId,
              redirectUri: redirectUri,
              scope: Self.scope,
              codeChallenge: codeChallenge,
              codeVerifier: codeVerifier,
              callbackScheme: callbackScheme
            )
          }
        }
      }
    }
  }

  private func fetchCrossappUrl(
    clientId: String,
    redirectUri: String,
    scope: String,
    codeChallenge: String,
    completion: @escaping (URL?) -> Void
  ) {
    var components = URLComponents(string: "https://oauth.telegram.org/crossapp")
    components?.queryItems = [
      URLQueryItem(name: "client_id", value: clientId),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "scope", value: scope),
      URLQueryItem(name: "redirect_uri", value: redirectUri),
      URLQueryItem(name: "code_challenge", value: codeChallenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "ios_sdk", value: "1"),
    ]
    guard let url = components?.url else { completion(nil); return }
    URLSession.shared.dataTask(with: url) { data, _, _ in
      guard
        let data = data,
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { completion(nil); return }
      let urlString = (json["url"] as? String)
        ?? ((json["result"] as? [String: Any])?["url"] as? String)
      guard let urlString = urlString, let url = URL(string: urlString) else {
        completion(nil); return
      }
      completion(url)
    }.resume()
  }

  private func startWebAuth(
    clientId: String,
    redirectUri: String,
    scope: String,
    codeChallenge: String,
    codeVerifier: String,
    callbackScheme: String
  ) {
    var components = URLComponents(string: "https://oauth.telegram.org/auth")
    components?.queryItems = [
      URLQueryItem(name: "client_id", value: clientId),
      URLQueryItem(name: "redirect_uri", value: redirectUri),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "scope", value: scope),
      URLQueryItem(name: "code_challenge", value: codeChallenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    guard let authUrl = components?.url else {
      pendingPromise?.reject("URL_ERROR", "Failed to build auth URL")
      clearPendingState()
      return
    }

    let session = ASWebAuthenticationSession(
      url: authUrl,
      callbackURLScheme: callbackScheme
    ) { [weak self] callbackURL, error in
      guard let self = self else { return }
      self.authSession = nil
      if let error = error {
        let nsError = error as NSError
        if nsError.domain == ASWebAuthenticationSessionErrorDomain,
           nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
          self.pendingPromise?.reject("CANCELLED", "Login cancelled by user")
        } else {
          self.pendingPromise?.reject("AUTH_ERROR", error.localizedDescription)
        }
        self.clearPendingState()
        return
      }
      if let callbackURL = callbackURL, let code = Self.parseCode(from: callbackURL) {
        self.pendingPromise?.resolve([
          "code": code,
          "codeVerifier": codeVerifier,
          "redirectUri": redirectUri,
        ])
      } else {
        self.pendingPromise?.reject("PARSE_ERROR", "No code in callback")
      }
      self.clearPendingState()
    }

    session.prefersEphemeralWebBrowserSession = false

    if let windowScene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }),
      let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first {
      contextProvider.anchor = window
    }
    session.presentationContextProvider = contextProvider
    authSession = session
    session.start()
  }

  private func handleIncomingURL(_ url: URL) {
    guard
      authInProgress,
      let nativeRedirectUri = pendingNativeRedirectUri,
      url.absoluteString.hasPrefix(nativeRedirectUri)
    else { return }

    let code = Self.parseCode(from: url)
    let verifier = pendingCodeVerifier
    let promise = pendingPromise
    let resolvedRedirectUri = pendingOidcRedirectUri ?? pendingRedirectUri ?? nativeRedirectUri

    clearPendingState()
    let sessionToCancel = authSession
    authSession = nil
    sessionToCancel?.cancel()

    if let code = code, let verifier = verifier {
      promise?.resolve([
        "code": code,
        "codeVerifier": verifier,
        "redirectUri": resolvedRedirectUri,
      ])
    } else {
      promise?.reject("PARSE_ERROR", "No code in callback: \(url.absoluteString)")
    }
  }

  private func clearPendingState() {
    pendingPromise = nil
    pendingCodeVerifier = nil
    pendingRedirectUri = nil
    pendingOidcRedirectUri = nil
    pendingNativeRedirectUri = nil
    authInProgress = false
  }

  private static func generateCodeVerifier() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func generateCodeChallenge(from verifier: String) -> String {
    let hash = SHA256.hash(data: Data(verifier.utf8))
    return Data(hash).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func parseCode(from url: URL) -> String? {
    if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
       let code = items.first(where: { $0.name == "code" })?.value {
      return code
    }
    if let fragment = url.fragment {
      var c = URLComponents()
      c.query = fragment
      return c.queryItems?.first(where: { $0.name == "code" })?.value
    }
    return nil
  }
}

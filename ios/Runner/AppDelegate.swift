import Flutter
import Security
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let deviceKeys = DeviceKeys()
  private let push = PushBridge()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Taps on notifications and notifications that arrive while the app is open.
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    push.tokenReceived(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("push: registering for remote notifications failed: \(error.localizedDescription)")
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    push.opened()
    completionHandler()
  }

  // With the UIScene life cycle (TN3187) there is no window yet at launch: the scene
  // creates it later, and Flutter calls this once its engine exists. Plugins and the
  // app's own channels register here, and only here: registering them in
  // didFinishLaunching as well registers each plugin twice, which asserts at launch.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "com.agentmux.agentmux_mobile/device_key",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      self?.deviceKeys.handle(call, result)
    }
    push.attach(engineBridge.applicationRegistrar.messenger())
    // A phone that already allowed notifications gets its token again at every
    // launch, and new ones when Apple replaces it.
    push.registerIfAuthorized()
  }
}

// Notifications on iOS: asks the person for permission, registers with Apple's
// push service and hands the token to Dart, and tells Dart when a notification
// was tapped. Pushes carry only a generic line and a sealed note: the words are
// read in the app. The aps-environment entitlement (Runner.entitlements) is
// what lets the registration succeed.
final class PushBridge {
  private var channel: FlutterMethodChannel?
  private var lastToken: String?
  // Set by every tap and cleared only when Dart asks (takeLaunchOpen): a tap
  // that arrives before Dart has a handler is not lost. A tap also goes to the
  // handler when there is one; Dart counts the two as one open.
  private var openedPending = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.agentmux.agentmux_mobile/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
    self.channel = channel
  }

  /// Registers with Apple's push service when the person already allowed
  /// notifications (the permission prompt only runs the first time).
  func registerIfAuthorized() {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional, .ephemeral:
        DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
      default:
        break
      }
    }
  }

  func tokenReceived(_ data: Data) {
    let hex = data.map { String(format: "%02x", $0) }.joined()
    lastToken = hex
    channel?.invokeMethod("token", arguments: hex)
  }

  func opened() {
    openedPending = true
    channel?.invokeMethod("opened", arguments: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "requestPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) {
        granted, _ in
        DispatchQueue.main.async {
          if granted { UIApplication.shared.registerForRemoteNotifications() }
          result(granted)
        }
      }
    case "permission":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let answer: String
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: answer = "granted"
        case .notDetermined: answer = "notAsked"
        default: answer = "denied"
        }
        DispatchQueue.main.async { result(answer) }
      }
    case "token":
      // No token yet (the launch registration has not answered): ask again; it
      // arrives as a "token" call to Dart.
      if lastToken == nil { registerIfAuthorized() }
      result(lastToken)
    case "takeLaunchOpen":
      let was = openedPending
      openedPending = false
      result(was)
    case "info":
      result(["name": UIDevice.current.name, "tz": TimeZone.current.identifier])
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

// The device key a paired computer checks a sent message with
// (SPEC_SEND_FROM_THE_PHONE 5.2.1): ECDSA on P-256, signing only, never
// exportable. In the Secure Enclave when the device has one; the Simulator has
// none, so there it is an ordinary keychain key. One key per pairing, named by
// the alias Dart gives it. No user authentication: Enter has to just send.
final class DeviceKeys {
  private func tag(_ alias: String) -> Data { Data(alias.utf8) }

  private func query(_ alias: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: tag(alias),
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
    ]
  }

  // The hardware model ("iPhone15,2"), for the name the computer lists this
  // phone under.
  private func model() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { bytes in
      String(decoding: bytes.prefix(while: { byte in byte != 0 }), as: UTF8.self)
    }
  }

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if call.method == "model" {
      result(model())
      return
    }
    guard let args = call.arguments as? [String: Any],
      let alias = args["alias"] as? String, !alias.isEmpty
    else {
      result(FlutterError(code: "bad_args", message: "no alias", details: nil))
      return
    }
    switch call.method {
    case "create":
      create(alias, result)
    case "sign":
      guard let data = args["data"] as? FlutterStandardTypedData else {
        result(FlutterError(code: "bad_args", message: "no data", details: nil))
        return
      }
      sign(alias, data.data, result)
    case "delete":
      SecItemDelete(query(alias) as CFDictionary)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func create(_ alias: String, _ result: FlutterResult) {
    SecItemDelete(query(alias) as CFDictionary)
    var key = makeKey(alias, secureEnclave: true)
    if key == nil { key = makeKey(alias, secureEnclave: false) }
    guard let privateKey = key,
      let publicKey = SecKeyCopyPublicKey(privateKey),
      let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?
    else {
      result(FlutterError(code: "key_store", message: "create", details: nil))
      return
    }
    // The 65-byte uncompressed point, 0x04 || X || Y.
    result(FlutterStandardTypedData(bytes: point))
  }

  private func makeKey(_ alias: String, secureEnclave: Bool) -> SecKey? {
    var attributes: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeySizeInBits as String: 256,
    ]
    var privateAttributes: [String: Any] = [
      kSecAttrIsPermanent as String: true,
      kSecAttrApplicationTag as String: tag(alias),
    ]
    if secureEnclave {
      guard
        let access = SecAccessControlCreateWithFlags(
          nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil)
      else { return nil }
      attributes[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
      privateAttributes[kSecAttrAccessControl as String] = access
    } else {
      privateAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }
    attributes[kSecPrivateKeyAttrs as String] = privateAttributes
    return SecKeyCreateRandomKey(attributes as CFDictionary, nil)
  }

  private func sign(_ alias: String, _ data: Data, _ result: FlutterResult) {
    var q = query(alias)
    q[kSecReturnRef as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    guard status == errSecSuccess, let found = item else {
      // "no_key" only when it is certain there is none: the app makes a new
      // key for it. A locked phone can't say.
      let none = status == errSecItemNotFound && UIApplication.shared.isProtectedDataAvailable
      result(FlutterError(code: none ? "no_key" : "key_store", message: "no key", details: nil))
      return
    }
    let key = found as! SecKey
    guard
      let signature = SecKeyCreateSignature(
        key, .ecdsaSignatureMessageX962SHA256, data as CFData, nil) as Data?
    else {
      result(FlutterError(code: "key_store", message: "sign", details: nil))
      return
    }
    // A DER (ASN.1) signature, as the computer checks.
    result(FlutterStandardTypedData(bytes: signature))
  }
}

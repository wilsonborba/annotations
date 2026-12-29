import Cocoa
import FlutterMacOS
import Security

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerSecureStorageChannel(messenger: flutterViewController.engine.binaryMessenger)
    registerFileOpen(messenger: flutterViewController.engine.binaryMessenger)
    registerCertificationsHandoff(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  private func registerFileOpen(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.asodya.annotations/open_file", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "openFile" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String,
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { result(false); return }
      let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
      let root = cache.appendingPathComponent("open_files", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
      guard file.path.hasPrefix(root.path + "/"),
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { result(false); return }
      result(NSWorkspace.shared.open(file))
    }
  }

  private func registerCertificationsHandoff(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.asodya.annotations/certifications_handoff", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "launchCertificationsStudy" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any], let raw = args["url"] as? String,
            let url = URLComponents(string: raw), url.scheme == "https",
            url.host == "certifications.asodya.com", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, url.query == nil, url.fragment == nil,
            url.percentEncodedPath == url.path,
            url.path.range(of: "^/v1/studies/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", options: .regularExpression) != nil,
            let target = URL(string: "asodya-certifications://open" + url.path),
            let receiver = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.asodya.certifications"),
            Bundle(url: receiver)?.bundleIdentifier == "com.asodya.certifications" else { result(false); return }
      NSWorkspace.shared.open([target], withApplicationAt: receiver, configuration: NSWorkspace.OpenConfiguration()) { app, error in
        DispatchQueue.main.async { result(app != nil && error == nil) }
      }
    }
  }

  private func registerSecureStorageChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.asodya.annotations/secure_storage",
      binaryMessenger: messenger
    )
    let service = "com.asodya.annotations.session"
    let account = "default"

    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "write":
        guard let args = call.arguments as? [String: Any],
              let sid = args["session_id"] as? String,
              let csrf = args["csrf_token"] as? String,
              let data = ((args["verified_user_uuid_id"] as? String).map { $0.isEmpty ? "\(sid)\n\(csrf)" : "\(sid)\n\(csrf)\n\($0)" } ?? "\(sid)\n\(csrf)").data(using: .utf8) else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing session_id or csrf_token", details: nil))
          return
        }
        let deleteQuery: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let addQuery: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: account,
          kSecValueData as String: data,
          kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
          result(nil)
        } else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemAdd failed: \(status)", details: nil))
        }

      case "read":
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: account,
          kSecReturnData as String: true,
          kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
          result(nil)
          return
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemCopyMatching failed: \(status)", details: nil))
          return
        }
        let parts = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count >= 2 {
          var session: [String: Any] = ["session_id": String(parts[0]), "csrf_token": String(parts[1])]
          if parts.count == 3 && !parts[2].isEmpty { session["verified_user_uuid_id"] = String(parts[2]) }
          result(session)
        } else {
          result(nil)
        }

      case "delete":
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
          result(nil)
        } else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemDelete failed: \(status)", details: nil))
        }

      case "writePending":
        guard let args = call.arguments as? [String: Any],
              let payload = args["payload"] as? String,
              let data = payload.data(using: .utf8) else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing payload", details: nil))
          return
        }
        let pendingAccount = "pending_handoff"
        let deleteQuery: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: pendingAccount,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let addQuery: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: pendingAccount,
          kSecValueData as String: data,
          kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
          result(nil)
        } else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemAdd failed: \(status)", details: nil))
        }

      case "readPending":
        let pendingAccount = "pending_handoff"
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: pendingAccount,
          kSecReturnData as String: true,
          kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
          result(nil)
          return
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemCopyMatching failed: \(status)", details: nil))
          return
        }
        result(text)

      case "deletePending":
        let pendingAccount = "pending_handoff"
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrAccount as String: pendingAccount,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
          result(nil)
        } else {
          result(FlutterError(code: "KEYCHAIN_ERROR", message: "SecItemDelete failed: \(status)", details: nil))
        }

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

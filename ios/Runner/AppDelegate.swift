import Flutter
import UIKit
import Foundation
import Darwin

/// Native services for the Reader, exposed on `com.fotoshare.reader/platform`:
///   discoverServer  - finds the booth PC by its Bonjour service and server id
///   shareFiles      - opens the share sheet (AirDrop) without publishing options
///   freeDiskBytes   - free space on the device, used to protect the video cache
///   setBoostBrightness - full brightness and an awake screen for QR codes
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, NetServiceBrowserDelegate, NetServiceDelegate {
  private var browser: NetServiceBrowser?
  private var discoveryResult: FlutterResult?
  private var expectedServerId: String?
  private var resolvingServices: [NetService] = []
  private var savedBrightness: CGFloat?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FotoshareReaderPlatform") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "com.fotoshare.reader/platform",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "appVersion":
      result(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    case "discoverServer":
      guard let serverId = arguments?["serverId"] as? String, !serverId.isEmpty else {
        result(nil)
        return
      }
      discoverServer(serverId: serverId, result: result)
    case "shareFiles":
      guard let paths = arguments?["paths"] as? [String], !paths.isEmpty else {
        result(FlutterError(code: "bad_arguments", message: "No files to share.", details: nil))
        return
      }
      shareFiles(paths: paths, result: result)
    case "freeDiskBytes":
      result(freeDiskBytes())
    case "setBoostBrightness":
      setBoostBrightness(enabled: arguments?["enabled"] as? Bool ?? false)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Server discovery (same method as the Saver app)

  private func discoverServer(serverId: String, result: @escaping FlutterResult) {
    guard discoveryResult == nil else {
      result(nil)
      return
    }
    expectedServerId = serverId
    discoveryResult = result
    let netBrowser = NetServiceBrowser()
    netBrowser.delegate = self
    browser = netBrowser
    netBrowser.searchForServices(ofType: "_fotoshare._tcp.", inDomain: "local.")
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak netBrowser] in
      guard let self, let netBrowser, self.browser === netBrowser else { return }
      self.finishDiscovery(nil)
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard self.browser === browser else { return }
    resolvingServices.append(service)
    service.delegate = self
    service.resolve(withTimeout: 4)
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard resolvingServices.contains(where: { $0 === sender }),
          let txt = sender.txtRecordData(),
          let id = NetService.dictionary(fromTXTRecord: txt)["id"],
          let expectedServerId, String(data: id, encoding: .utf8) == expectedServerId,
          let addresses = sender.addresses else { return }
    for address in addresses {
      let ip = address.withUnsafeBytes { raw -> String? in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(base, socklen_t(address.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return status == 0 ? String(cString: host) : nil
      }
      if let ip, !ip.contains(":"), sender.port > 0 {
        finishDiscovery("http://\(ip):\(sender.port)")
        return
      }
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    if self.browser === browser { finishDiscovery(nil) }
  }

  private func finishDiscovery(_ address: String?) {
    let result = discoveryResult
    discoveryResult = nil
    expectedServerId = nil
    let activeBrowser = browser
    browser = nil
    activeBrowser?.stop()
    for service in resolvingServices { service.stop() }
    resolvingServices.removeAll()
    result?(address)
  }

  // MARK: - Share sheet

  /// Activities that could publish, message or print a video by mistake are hidden.
  /// AirDrop, Save to Files and third-party apps remain available.
  private func shareFiles(paths: [String], result: @escaping FlutterResult) {
    guard let presenter = topViewController() else {
      result(FlutterError(code: "no_presenter", message: "The share sheet could not be opened.", details: nil))
      return
    }
    let items = paths.map { URL(fileURLWithPath: $0) }
    // The Help action is a custom activity. It shows in the action row, so staff can
    // open the AirDrop checklist from the share sheet itself.
    let controller = UIActivityViewController(
      activityItems: items,
      applicationActivities: [FotoshareHelpActivity()]
    )
    controller.excludedActivityTypes = [
      .postToFacebook,
      .postToTwitter,
      .postToFlickr,
      .postToVimeo,
      .postToWeibo,
      .postToTencentWeibo,
      .message,
      .mail,
      .print,
      .assignToContact,
      .addToReadingList,
      .copyToPasteboard,
      .saveToCameraRoll,
    ]
    controller.completionWithItemsHandler = { activityType, completed, _, _ in
      // Dart tells "help" apart from "sent" and "not sent" by the activity type.
      result([
        "completed": completed,
        "activity": activityType?.rawValue ?? "",
      ])
    }
    if let popover = controller.popoverPresentationController {
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
      popover.permittedArrowDirections = []
    }
    presenter.present(controller, animated: true)
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  // MARK: - Storage and screen

  private func freeDiskBytes() -> Int {
    do {
      let attributes = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      return (attributes[.systemFreeSize] as? NSNumber)?.intValue ?? -1
    } catch {
      return -1
    }
  }

  private func setBoostBrightness(enabled: Bool) {
    DispatchQueue.main.async {
      if enabled {
        if self.savedBrightness == nil {
          self.savedBrightness = UIScreen.main.brightness
        }
        UIScreen.main.brightness = 1.0
        UIApplication.shared.isIdleTimerDisabled = true
      } else {
        if let previous = self.savedBrightness {
          UIScreen.main.brightness = previous
        }
        self.savedBrightness = nil
        UIApplication.shared.isIdleTimerDisabled = false
      }
    }
  }
}

/// The "Help" action in the share sheet. Choosing it closes the sheet and reports
/// the activity type, and Dart then shows the AirDrop checklist.
final class FotoshareHelpActivity: UIActivity {
  static let typeName = "com.fotoshare.reader.help"

  override var activityType: UIActivity.ActivityType? {
    return UIActivity.ActivityType(rawValue: FotoshareHelpActivity.typeName)
  }

  override var activityTitle: String? {
    return "Help"
  }

  override var activityImage: UIImage? {
    return UIImage(systemName: "questionmark.circle")
  }

  override class var activityCategory: UIActivity.Category {
    return .action
  }

  override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
    return true
  }

  override func perform() {
    activityDidFinish(true)
  }
}

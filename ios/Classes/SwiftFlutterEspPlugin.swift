import Flutter
import UIKit
import CoreBluetooth
import ESPProvision

/// A FlutterResult that answers once: later calls are ignored. A call is
/// answered by its own callback, or failed when the BLE link drops. Use it on
/// the main thread only.
final class OnceResult {
    private var result: FlutterResult?

    init(_ result: @escaping FlutterResult) {
        self.result = result
    }

    func callAsFunction(_ value: Any?) {
        guard let result = result else { return }
        self.result = nil
        result(value)
    }
}

/// Watches the BLE link of one device. When the link drops, ESPProvision
/// leaves the requests in flight unanswered, so the plugin fails them here.
final class DeviceLinkObserver: ESPBLEDelegate {
    private weak var plugin: SwiftFlutterEspPlugin?
    private weak var device: ESPDevice?

    init(plugin: SwiftFlutterEspPlugin, device: ESPDevice) {
        self.plugin = plugin
        self.device = device
    }

    func peripheralConnected() {}

    func peripheralDisconnected(peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async { [weak plugin, weak device] in
            guard let device = device else { return }
            plugin?.linkDropped(for: device)
        }
    }

    // The connect callback already reports this one.
    func peripheralFailedToConnect(peripheral: CBPeripheral?, error: Error?) {}
}

public class SwiftFlutterEspPlugin: NSObject, FlutterPlugin, ESPDeviceConnectionDelegate {
    var espDevice: ESPDevice?
    /// Result of the pending connect call.
    var connectResult: OnceResult?
    /// Result of the pending startSession call.
    var sessionResult: OnceResult?
    /// Set when the device was created without a proof of possession: the
    /// library is waiting for one to start the session (see startSession).
    var popHandler: ((String) -> Void)?
    /// Other BLE calls in flight: networks, provision and custom data.
    var linkResults: [OnceResult] = []
    /// Set when the BLE link of the device dropped: ESPProvision would leave
    /// a later call unanswered, so it fails at once. Cleared by a new device,
    /// as on Android, where the library cannot reconnect the same one.
    var linkLost = false
    /// Set once the secure session started. A failed start leaves it unset,
    /// and the library asks for the pop only once per connection.
    var sessionReady = false
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "flutter_esp", binaryMessenger: registrar.messenger())
        let instance = SwiftFlutterEspPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }
    
    //  MARK: - Method switch
    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "createBluetoothDevice":
            if let args = call.arguments as? Dictionary<String, Any>,
               let name = args["name"] as? String,
               let secure = args["secure"] as? Bool
            {
                // Without a pop, connect stops before the session: see startSession.
                let pop = (args["pop"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                btCreate(result, name: name, pop: pop, secure: secure)
            }else{
                result(FlutterError(code: "BAD_ARGUMENTS", message: nil, details: nil))
            }
            break
        case "connectBluetoothDevice":
            btConnect(result)
            break
        case "disconnectBluetoothDevice":
            btDisconnect(result)
            break
        case "getAvailableNetworks":
            btGetNetworks(result)
            break
        case "provision":
            if let args = call.arguments as? Dictionary<String, Any>,
               let ssid = args["ssid"] as? String
            {
                btProvision(result, ssid:ssid, passPhrase: args["password"] as? String)
            } else {
                result(FlutterError(code: "BAD_ARGUMENTS", message: nil, details: nil))
            }
            break
        case "getDeviceCapabilities":
            btGetCapabilities(result)
            break
        case "getVersionInfo":
            btGetVersionInfo(result)
            break
        case "startSession":
            if let args = call.arguments as? Dictionary<String, Any>,
               let pop = args["pop"] as? String,
               !pop.isEmpty
            {
                btStartSession(result, pop: pop)
            } else {
                result(FlutterError(code: "BAD_ARGUMENTS", message: "pop is required", details: nil))
            }
            break
        case "sendCustomData":
            if let args = call.arguments as? Dictionary<String, Any>,
               let path = args["path"] as? String,
               !path.isEmpty,
               let data = args["data"] as? FlutterStandardTypedData
            {
                btSendCustomData(result, path: path, data: data.data)
            } else {
                result(FlutterError(code: "BAD_ARGUMENTS", message: nil, details: nil))
            }
            break
        default: result(FlutterMethodNotImplemented)
            break
            
        }
        
    }
    
    //  MARK: - Create
    private func btCreate(_ result: @escaping FlutterResult, name: String, pop: String?, secure: Bool = true){
        // A device still connected stops advertising, so a new one with the
        // same name would not be found: release it, and its calls, first.
        let previous = self.espDevice
        self.espDevice = nil
        failPending()
        sessionReady = false
        previous?.bleDelegate = nil
        previous?.disconnect()
        ESPProvisionManager.shared.createESPDevice(deviceName: name, transport: .ble, security: secure ? .secure : .unsecure, proofOfPossession: pop) {
            device, error in
            // The library may call back off the main thread.
            DispatchQueue.main.async {
                if(device == nil){
                    result(FlutterError(code: "CREATE_ERROR", message: "Device is nil" , details: nil))
                } else if(error != nil){
                    result(FlutterError(code: "CREATE_ERROR", message: error?.description, details: nil))
                }else{
                    self.espDevice = device
                    self.linkLost = false
                    result(nil)
                }
            }
        }
    }

    //  MARK: - Connect
    // A device created without a proof of possession connects and reads its
    // version info, then the library asks for the pop (getProofOfPossesion
    // below): connect resolves there, and startSession resumes the session.
    private func btConnect(_ result: @escaping FlutterResult) {
        if let device = self.espDevice{
            if linkLost {
                result(FlutterError(code: "DEVICE_DISCONNECTED", message: "Create the device again", details: nil))
                return
            }
            // Also answers a connect still waiting: this one replaces it.
            failPending()
            sessionReady = false
            connectResult = OnceResult(result)
            device.bleDelegate = DeviceLinkObserver(plugin: self, device: device)
            device.connect(delegate: self) {
                [weak self, weak device] status in
                DispatchQueue.main.async {
                    // A late callback of a previous connection changes nothing.
                    guard let self = self, let device = device, self.espDevice === device else { return }
                    self.finishConnect(status)
                }
            }
        }else{
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
        
    }

    /// Resolves whichever call is waiting for the session: connect, or
    /// startSession when the device was created without a pop.
    private func finishConnect(_ status: ESPSessionStatus) {
        if case .connected = status {
            sessionReady = true
        } else {
            sessionReady = false
        }
        guard let result = sessionResult ?? connectResult else { return }
        sessionResult = nil
        connectResult = nil
        switch status {
        case .connected:
            result(nil)
        case let .failedToConnect(error):
            switch error {
            case .securityMismatch, .versionInfoError:
                result(FlutterError(code: "FAILED_TO_CONNECT", message: error.description, details: nil))
            default:
                result(FlutterError(code: "FAILED_TO_CONNECT_WITH_THIS_POP", message: error.description, details: nil))
            }
        default:
            result(FlutterError(code: "DEVICE_DISCONNECTED", message: nil, details: nil ))
        }
    }

    //  MARK: - Session
    public func getProofOfPossesion(forDevice: ESPDevice, completionHandler: @escaping (String) -> Void) {
        DispatchQueue.main.async {
            guard forDevice === self.espDevice else { return }
            self.popHandler = completionHandler
            let result = self.connectResult
            self.connectResult = nil
            result?(nil)
        }
    }

    public func getUsername(forDevice: ESPDevice, completionHandler: @escaping (String?) -> Void) {
        completionHandler(nil)
    }

    private func btStartSession(_ result: @escaping FlutterResult, pop: String) {
        guard self.espDevice != nil else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
            return
        }
        if failIfLinkLost(result) { return }
        if sessionReady {
            // The session started on connect: nothing is waiting for a pop.
            result(nil)
            return
        }
        guard let handler = popHandler else {
            if sessionResult != nil {
                result(FlutterError(code: "SESSION_IN_PROGRESS", message: nil, details: nil))
            } else {
                // Not connected yet, or a start failed: connect again.
                result(FlutterError(code: "NO_SESSION_PENDING", message: "Connect to the device first", details: nil))
            }
            return
        }
        popHandler = nil
        sessionResult = OnceResult(result)
        handler(pop)
    }

    //  MARK: - Link
    /// The BLE link of [device] dropped: fails every call still waiting on it.
    func linkDropped(for device: ESPDevice) {
        guard device === espDevice else { return }
        linkLost = true
        sessionReady = false
        failPending()
    }

    /// Fails [result] with DEVICE_DISCONNECTED when the link already dropped.
    private func failIfLinkLost(_ result: @escaping FlutterResult) -> Bool {
        guard linkLost else { return false }
        result(FlutterError(code: "DEVICE_DISCONNECTED", message: nil, details: nil))
        return true
    }

    /// Fails every call still waiting on the device, so no Dart future hangs.
    private func failPending() {
        popHandler = nil
        let pending = [connectResult, sessionResult].compactMap { $0 } + linkResults
        connectResult = nil
        sessionResult = nil
        linkResults = []
        for result in pending {
            result(FlutterError(code: "DEVICE_DISCONNECTED", message: nil, details: nil))
        }
    }

    /// A BLE call that fails if the link drops before it is answered.
    private func track(_ result: @escaping FlutterResult) -> OnceResult {
        let once = OnceResult(result)
        linkResults.append(once)
        return once
    }

    /// Answers a tracked call, on the main thread.
    private func finish(_ once: OnceResult, _ value: Any?) {
        DispatchQueue.main.async {
            self.linkResults.removeAll { $0 === once }
            once(value)
        }
    }

    //  MARK: - Disconnect
    private func btDisconnect(_ result: @escaping FlutterResult) {
        let device = self.espDevice
        self.espDevice = nil
        linkLost = false
        sessionReady = false
        failPending()
        device?.bleDelegate = nil
        device?.disconnect()
        result(nil)
    }

    //  MARK: - Get Networks
    private func btGetNetworks(_ result: @escaping FlutterResult){
        if let device = self.espDevice{
            if failIfLinkLost(result) { return }
            let once = track(result)
            device.scanWifiList(){
                networks,error in
                self.finish(once, networks?.map{["ssid": $0.ssid, "rssi": $0.rssi, "auth": $0.auth.rawValue, "bssid": $0.bssid]})
            }
        }else{
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
    }
    //  MARK: - Provision
    // An open network goes through the same handler: the library calls it for
    // each step (configApplied, then the result), and Flutter takes one answer.
    private func btProvision(_ result: @escaping FlutterResult, ssid: String, passPhrase: String?){
        guard let device = self.espDevice else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
            return
        }
        if failIfLinkLost(result) { return }
        let once = track(result)
        device.provision(ssid: ssid, passPhrase: passPhrase ?? "") {
            status in
            switch status {
            case .success:
                self.finish(once, nil)
            case let .failure(error):
                switch error {
                case .wifiStatusAuthenticationError:
                    self.finish(once, FlutterError(code: "WIFI_AUTHENTICATION_FAILED", message: error.description, details: nil))
                default:
                    self.finish(once, FlutterError(code: "COULD_NOT_PROVISION", message: error.description, details: nil))
                }
            default:
                return
            }
        }
    }

    //  MARK: - Capabilities
    private func btGetCapabilities(_ result: @escaping FlutterResult) {
        if let device = self.espDevice {
            result(device.capabilities ?? [])
        } else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
    }

    //  MARK: - Version info
    // The raw version info JSON, read on connect before any session. Custom
    // app info (wifi_prov_mgr_set_app_info) lives under its own label in it.
    private func btGetVersionInfo(_ result: @escaping FlutterResult) {
        guard let device = self.espDevice else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
            return
        }
        guard let info = device.versionInfo,
              let data = try? JSONSerialization.data(withJSONObject: info),
              let json = String(data: data, encoding: .utf8)
        else {
            result(nil)
            return
        }
        result(json)
    }

    //  MARK: - Custom data
    // The data sent may be a secret: it is never logged.
    private func btSendCustomData(_ result: @escaping FlutterResult, path: String, data: Data) {
        if let device = self.espDevice {
            if failIfLinkLost(result) { return }
            let once = track(result)
            device.sendData(path: path, data: data) {
                response, error in
                if let error = error {
                    self.finish(once, FlutterError(code: "CUSTOM_DATA_FAILED", message: error.description, details: nil))
                } else {
                    self.finish(once, response.map { FlutterStandardTypedData(bytes: $0) })
                }
            }
        } else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
    }
}

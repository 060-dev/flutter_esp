import Flutter
import UIKit
import ESPProvision

public class SwiftFlutterEspPlugin: NSObject, FlutterPlugin, ESPDeviceConnectionDelegate {
    var espDevice: ESPDevice?
    /// Result of the pending connect call.
    var connectResult: FlutterResult?
    /// Result of the pending startSession call.
    var sessionResult: FlutterResult?
    /// Set when the device was created without a proof of possession: the
    /// library is waiting for one to start the session (see startSession).
    var popHandler: ((String) -> Void)?
    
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
        ESPProvisionManager.shared.createESPDevice(deviceName: name, transport: .ble, security: secure ? .secure : .unsecure, proofOfPossession: pop) {
            device, error in
            if(device == nil){
                result(FlutterError(code: "CREATE_ERROR", message: "Device is nil" , details: nil))
                return
            } else if(error != nil){
                result(FlutterError(code: "CREATE_ERROR", message: error?.description, details: nil))
                return
            }else{
                self.espDevice = device
                result(nil)
            }
        }
    }

    //  MARK: - Connect
    // A device created without a proof of possession connects and reads its
    // version info, then the library asks for the pop (getProofOfPossesion
    // below): connect resolves there, and startSession resumes the session.
    private func btConnect(_ result: @escaping FlutterResult) {
        if let device = self.espDevice{
            connectResult = result
            sessionResult = nil
            popHandler = nil
            device.connect(delegate: self) {
                status in
                DispatchQueue.main.async {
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
        guard let handler = popHandler else {
            // The session started on connect: nothing is waiting for a pop.
            result(nil)
            return
        }
        popHandler = nil
        sessionResult = result
        handler(pop)
    }

    //  MARK: - Disconnect
    private func btDisconnect(_ result: @escaping FlutterResult) {
        if let device = self.espDevice {
            device.disconnect()
            self.espDevice = nil
            self.popHandler = nil
            self.connectResult = nil
            self.sessionResult = nil
            result(nil)
        } else {
            result(nil)
        }
    }

    //  MARK: - Get Networks
    private func btGetNetworks(_ result: @escaping FlutterResult){
        if let device = self.espDevice{
            device.scanWifiList(){
                networks,error in
                result(networks?.map{["ssid": $0.ssid, "rssi": $0.rssi, "auth": $0.auth.rawValue, "bssid": $0.bssid]})
            }
        }else{
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
    }
    //  MARK: - Provision
    private func btProvision(_ result: @escaping FlutterResult, ssid: String, passPhrase: String?){
        if let device = self.espDevice {
            if(passPhrase != nil){
                device.provision(ssid: ssid, passPhrase: passPhrase!){
                    status in
                    switch status {
                    case .success:
                        result(nil)
                        return
                    case let .failure(error):
                        switch error {
                        case .wifiStatusAuthenticationError:
                            result(FlutterError(code: "WIFI_AUTHENTICATION_FAILED", message: error.description, details: nil))
                            return
                        default:
                            result(FlutterError(code: "COULD_NOT_PROVISION", message: error.description, details: nil))
                            return
                        }
                    default:
                        return
                    }
                }
            }else{
                device.provision(ssid: ssid){
                    status in
                    result(status)
                }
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
            device.sendData(path: path, data: data) {
                response, error in
                DispatchQueue.main.async {
                    if let error = error {
                        result(FlutterError(code: "CUSTOM_DATA_FAILED", message: error.description, details: nil))
                    } else {
                        result(response.map { FlutterStandardTypedData(bytes: $0) })
                    }
                }
            }
        } else {
            result(FlutterError(code: "DEVICE_NOT_FOUND", message: nil, details: nil))
        }
    }
}

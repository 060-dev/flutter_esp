import 'dart:convert';
import 'dart:typed_data';

import 'flutter_esp_platform_interface.dart';

/// Talks to an ESP device over BLE: [create], [connect], start the session,
/// then [getAvailableNetworks], [provision] and [sendCustomData].
///
/// When the BLE link drops, every call waiting on it fails with
/// `DEVICE_DISCONNECTED`, and so does every later one until the device is
/// created again with [create].
class FlutterEsp {
  /// Finds the device and makes it the current one. A device still connected
  /// is disconnected first, and its calls in flight fail.
  Future<void> create(CreateArguments args) {
    return FlutterEspPlatform.instance.createBluetoothDevice(args);
  }

  /// Connects to the device created by [create]. When it was created without
  /// a `pop`, the connection stops before the secure session: read
  /// [getVersionInfo], then call [startSession] with the proof of possession.
  /// A connect still waiting fails, replaced by this one.
  Future<void> connect() {
    return FlutterEspPlatform.instance.connectBluetoothDevice();
  }

  /// Disconnects the current device; its calls in flight fail. Call [create]
  /// again before the next [connect].
  Future<void> disconnect() {
    return FlutterEspPlatform.instance.disconnectBluetoothDevice();
  }

  /// Needs the secure session: call it after [connect] or [startSession].
  Future<List<GetNetworksResult>?> getAvailableNetworks() {
    return FlutterEspPlatform.instance.getAvailableNetworks();
  }

  /// Needs the secure session: call it after [connect] or [startSession].
  Future<void> provision(ProvisionArguments args) {
    return FlutterEspPlatform.instance.provision(args);
  }

  /// Capabilities the connected device advertises in its version info
  /// (`prov.cap`). Read it after [connect] to know which custom endpoints the
  /// firmware supports.
  Future<List<String>> getDeviceCapabilities() {
    return FlutterEspPlatform.instance.getDeviceCapabilities();
  }

  /// Sends [CustomDataArguments.data] to a custom Protocomm endpoint over the
  /// encrypted session, and returns the device's reply. Call it once the
  /// session started, after [connect] or [startSession]. It also works after
  /// [provision] while the firmware keeps the link, e.g. to read a status;
  /// a lost link fails it.
  Future<Uint8List?> sendCustomData(CustomDataArguments args) {
    return FlutterEspPlatform.instance.sendCustomData(args);
  }

  /// The version info JSON the connected device sent, read before any
  /// session. Custom app info set with `wifi_prov_mgr_set_app_info` sits under
  /// its own label, e.g. `{"prov": {...}, "caps": {"ver": "1", "cap": [...]}}`.
  /// Empty when the device sent none, or sent invalid JSON.
  Future<Map<String, dynamic>> getVersionInfo() async {
    final json = await FlutterEspPlatform.instance.getVersionInfo();
    if (json == null || json.isEmpty) return {};

    try {
      final decoded = jsonDecode(json);
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      // Firmware that sends invalid JSON advertises nothing.
      return {};
    }
  }

  /// Starts the secure session of a device connected without a `pop`. Fails
  /// with `FAILED_TO_CONNECT_WITH_THIS_POP` (iOS) or `CONNECTION_FAILED`
  /// (Android) when [pop] is wrong; try again after a new [connect]. Fails
  /// with `NO_SESSION_PENDING` when not connected or after a failed start,
  /// and `SESSION_IN_PROGRESS` while one is starting. Does nothing when the
  /// session already started.
  Future<void> startSession(String pop) {
    return FlutterEspPlatform.instance.startSession(pop);
  }
}

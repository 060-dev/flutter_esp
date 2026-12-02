import 'dart:typed_data';

import 'flutter_esp_platform_interface.dart';

class FlutterEsp {
  Future<void> create(CreateArguments args) {
    return FlutterEspPlatform.instance.createBluetoothDevice(args);
  }

  Future<void> connect() {
    return FlutterEspPlatform.instance.connectBluetoothDevice();
  }

  Future<void> disconnect() {
    return FlutterEspPlatform.instance.disconnectBluetoothDevice();
  }

  Future<List<GetNetworksResult>?> getAvailableNetworks() {
    return FlutterEspPlatform.instance.getAvailableNetworks();
  }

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
  /// encrypted provisioning session, and returns the device's reply. Call it
  /// after [connect] and before [provision]: the device closes the session once
  /// Wi-Fi is provisioned.
  Future<Uint8List?> sendCustomData(CustomDataArguments args) {
    return FlutterEspPlatform.instance.sendCustomData(args);
  }
}

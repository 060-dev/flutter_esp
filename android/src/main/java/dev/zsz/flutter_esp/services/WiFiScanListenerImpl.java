package dev.zsz.flutter_esp.services;

import static dev.zsz.flutter_esp.models.ErrorCodes.WIFI_SCAN_FAILED;

import android.util.Log;

import com.espressif.provisioning.WiFiAccessPoint;
import com.espressif.provisioning.listeners.WiFiScanListener;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.Map;

import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.MethodChannel;

/**
 * The library calls back on a background thread, maybe more than once: only
 * the first answer counts. The plugin passes a LinkResult, which replies on
 * the main thread.
 */
public class WiFiScanListenerImpl implements WiFiScanListener {
    private static final String TAG = WiFiScanListenerImpl.class.getSimpleName();
    private final AtomicBoolean isSubmitted = new AtomicBoolean(false);
    private final  MethodChannel.Result result;

    public WiFiScanListenerImpl(MethodChannel.Result result) {
        this.result = result;
    }

    @Override
    public void onWifiListReceived(ArrayList<WiFiAccessPoint> wifiList) {
        Log.d(TAG, "onWifiListReceived: " + wifiList.size());
        ArrayList<Map<String, Object>> networks = new ArrayList<>();
        for (WiFiAccessPoint accessPoint : wifiList) {
            Map<String, Object> network = new HashMap<>();
            network.put("ssid", accessPoint.getWifiName());
            network.put("rssi", accessPoint.getRssi());
            network.put("auth", accessPoint.getSecurity());
            networks.add(network);
        }
        if (isSubmitted.compareAndSet(false, true)) {
            result.success(networks);
        }
    }

    @Override
    public void onWiFiScanFailed(Exception e) {
        if (isSubmitted.compareAndSet(false, true)) {
            result.error(WIFI_SCAN_FAILED, e.getMessage(), null);
        }
    }
}

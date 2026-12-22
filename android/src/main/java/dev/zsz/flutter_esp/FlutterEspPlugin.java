package dev.zsz.flutter_esp;

import static dev.zsz.flutter_esp.models.ErrorCodes.BAD_ARGUMENTS;
import static dev.zsz.flutter_esp.models.ErrorCodes.BT_CREATE_FAILED;
import static dev.zsz.flutter_esp.models.ErrorCodes.CONNECTION_FAILED;
import static dev.zsz.flutter_esp.models.ErrorCodes.DEVICE_DISCONNECTED;
import static dev.zsz.flutter_esp.models.ErrorCodes.NO_DEVICE_SELECTED;
import static dev.zsz.flutter_esp.models.ErrorCodes.NO_SESSION_PENDING;
import static dev.zsz.flutter_esp.models.ErrorCodes.SESSION_IN_PROGRESS;

import android.util.Log;

import androidx.annotation.NonNull;

import com.espressif.provisioning.DeviceConnectionEvent;
import com.espressif.provisioning.ESPConstants;
import com.espressif.provisioning.ESPDevice;
import com.espressif.provisioning.ESPProvisionManager;

import org.greenrobot.eventbus.EventBus;
import org.greenrobot.eventbus.Subscribe;
import org.greenrobot.eventbus.ThreadMode;

import java.util.ArrayList;
import java.util.List;

import dev.zsz.flutter_esp.models.CustomDataArguments;
import dev.zsz.flutter_esp.models.DefineDeviceArguments;
import dev.zsz.flutter_esp.models.ProvisionArguments;
import dev.zsz.flutter_esp.services.CustomDataListenerImpl;
import dev.zsz.flutter_esp.services.LinkResult;
import dev.zsz.flutter_esp.services.ProvisionListenerImpl;
import dev.zsz.flutter_esp.services.ResponseListenerImpl;
import dev.zsz.flutter_esp.services.SearchForDeviceHandler;
import dev.zsz.flutter_esp.services.WiFiScanListenerImpl;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * FlutterEspPlugin
 */
public class FlutterEspPlugin implements FlutterPlugin, MethodCallHandler {

    private static final String TAG = FlutterEspPlugin.class.getSimpleName();

    /**
     * The MethodChannel that will the communication between Flutter and native Android.
     * <p>
     * This local reference serves to register the plugin with the Flutter Engine and unregister it
     * when the Flutter Engine is detached from the Activity.
     */
    private MethodChannel channel;
    /**
     * The ESP Provision Manager instance.
     * <p>
     * The provision manager stores the current ESPDevice and have all the methods necessary for
     * provisioning
     */
    private ESPProvisionManager provisionManager;
    /**
     * The Flutter Plugin callback for the connection method.
     * <p>
     * When running the connection method, the Flutter Plugin callback must be stored to be called
     * when the connection is established
     */
    private Result connectionResult = null;

    /** Where the BLE link of the current device is. */
    private enum LinkState { IDLE, CONNECTING, CONNECTED }

    /** Where the secure session of the current device is. */
    private enum SessionState {
        /** No session, and none can start without a new connection. */
        NONE,
        /** Connected without a proof of possession: startSession starts it. */
        AWAITING_POP,
        /** A session start is in flight. */
        STARTING,
        READY,
    }

    private LinkState linkState = LinkState.IDLE;
    private SessionState sessionState = SessionState.NONE;
    /**
     * True once the BLE link of the device dropped or was closed. A write in
     * flight then never gets its answer, and the library keeps its write lock
     * taken for good, so the device must be created again, as on iOS.
     */
    private boolean linkLost = false;
    /** BLE calls in flight, failed if the link drops. Main thread only. */
    private final List<LinkResult> pendingResults = new ArrayList<>();

    // Plugin lifecycle methods ---------------------------------------------------------------
    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding flutterPluginBinding) {
        channel = new MethodChannel(flutterPluginBinding.getBinaryMessenger(), "flutter_esp");
        channel.setMethodCallHandler(this);

        provisionManager = ESPProvisionManager.getInstance(flutterPluginBinding.getApplicationContext());

        EventBus.getDefault().register(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
    }

    // Method call handler --------------------------------------------------------------------
    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        switch (call.method) {
            case "createBluetoothDevice":
                DefineDeviceArguments defineDeviceArguments;
                try {
                    defineDeviceArguments = DefineDeviceArguments.fromMap(call.arguments);
                } catch (Exception e) {
                    result.error(BAD_ARGUMENTS, e.getMessage(), null);
                    return;
                }
                btCreate(result, defineDeviceArguments.name, defineDeviceArguments.pop, defineDeviceArguments.secure);
                break;
            case "connectBluetoothDevice":
                btConnect(result);
                break;
            case "disconnectBluetoothDevice":
                btDisconnect(result);
                break;
            case "getAvailableNetworks":
                getAvailableNetworks(result);
                break;
            case "provision":
                ProvisionArguments provisionArguments;
                try {
                    provisionArguments = ProvisionArguments.fromMap(call.arguments);
                } catch (Exception e) {
                    result.error(BAD_ARGUMENTS, e.getMessage(), null);
                    return;
                }
                provision(result, provisionArguments.ssid, provisionArguments.password);
                break;
            case "getDeviceCapabilities":
                getDeviceCapabilities(result);
                break;
            case "getVersionInfo":
                getVersionInfo(result);
                break;
            case "startSession":
                final String pop = call.argument("pop");
                if (pop == null || pop.isEmpty()) {
                    result.error(BAD_ARGUMENTS, "pop is required", null);
                    return;
                }
                startSession(result, pop);
                break;
            case "sendCustomData":
                CustomDataArguments customDataArguments;
                try {
                    customDataArguments = CustomDataArguments.fromMap(call.arguments);
                } catch (Exception e) {
                    result.error(BAD_ARGUMENTS, e.getMessage(), null);
                    return;
                }
                sendCustomData(result, customDataArguments.path, customDataArguments.data);
                break;
            default:
                result.notImplemented();
                break;
        }
    }


    private void btCreate(Result result, String name, String pop, Boolean secure) {
        // A device still connected stops advertising, so a new one with the
        // same name would not be found: release it, and its calls, first.
        // Also after a drop, which leaves the old GATT client open: Android
        // has few of them. The library skips a device never connected.
        final ESPDevice previous = provisionManager.getEspDevice();
        if (previous != null) {
            previous.disconnectDevice();
        }
        failConnect(DEVICE_DISCONNECTED);
        failPending();
        linkState = LinkState.IDLE;
        sessionState = SessionState.NONE;
        linkLost = false;
        try {
            final ESPConstants.SecurityType security = secure != Boolean.TRUE ? ESPConstants.SecurityType.SECURITY_0 : ESPConstants.SecurityType.SECURITY_1;
            final ESPDevice device = provisionManager.createESPDevice(ESPConstants.TransportType.TRANSPORT_BLE, security);
            device.setDeviceName(name);
            device.setProofOfPossession(pop);

            SearchForDeviceHandler searchForDeviceHandler = new SearchForDeviceHandler(provisionManager);
            searchForDeviceHandler.startSearch(result, device);

        } catch (Exception e) {
            result.error(BT_CREATE_FAILED, e.getMessage(), null);
        }
    }

    private void btConnect(Result result) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device == null) {
            result.error(NO_DEVICE_SELECTED, null, null);
            return;
        }
        if (linkLost) {
            // Reconnecting this device would block on the write lock the
            // library kept when the link dropped: create the device again.
            result.error(DEVICE_DISCONNECTED, "Create the device again", null);
            return;
        }
        // A second connect replaces the first, which must still be answered.
        failConnect(CONNECTION_FAILED);
        sessionState = SessionState.NONE;
        linkState = LinkState.CONNECTING;
        connectionResult = result;

        device.connectBLEDevice(device.getBluetoothDevice(), device.getPrimaryServiceUuid());
    }

    private void btDisconnect(Result result) {
        // Its disconnect event comes later and is ignored: the link is idle.
        // The library closes the GATT client, so a write in flight keeps its
        // lock: the device must be created again before a new connect.
        linkState = LinkState.IDLE;
        sessionState = SessionState.NONE;
        linkLost = true;
        failConnect(DEVICE_DISCONNECTED);
        failPending();
        final ESPDevice device = provisionManager.getEspDevice();
        if (device != null) {
            try {
                device.disconnectDevice();
                result.success(null);
            } catch (Exception e) {
                result.error("DISCONNECT_FAILED", "Failed to disconnect device", e.getMessage());
            }
        } else {
            result.success(null);
        }
    }

    private void getAvailableNetworks(Result result) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device == null) {
            result.error(NO_DEVICE_SELECTED, null, null);
        } else if (!failIfLinkLost(result)) {
            device.scanNetworks(new WiFiScanListenerImpl(track(result)));
        }
    }

    private void provision(Result result, String ssid, String password) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device == null) {
            result.error(NO_DEVICE_SELECTED, null, null);
        } else if (!failIfLinkLost(result)) {
            device.provision(ssid, password, new ProvisionListenerImpl(track(result)));
        }
    }

    private void getDeviceCapabilities(Result result) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device != null) {
            ArrayList<String> capabilities = device.getDeviceCapabilities();
            result.success(capabilities != null ? capabilities : new ArrayList<String>());
        } else {
            result.error(NO_DEVICE_SELECTED, null, null);
        }
    }

    /**
     * The raw version info JSON the device sent on connect, read before any
     * session is established. Custom app info (wifi_prov_mgr_set_app_info)
     * lives under its own label in it, next to "prov".
     */
    private void getVersionInfo(Result result) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device != null) {
            result.success(device.getVersionInfo());
        } else {
            result.error(NO_DEVICE_SELECTED, null, null);
        }
    }

    /**
     * Starts the secure session of a device that was connected without a
     * proof of possession, once the app knows which one to use. A failed
     * start needs a new connection, as on iOS, where the library asks for
     * the pop only once per connection.
     */
    private void startSession(Result result, String pop) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device == null) {
            result.error(NO_DEVICE_SELECTED, null, null);
            return;
        }
        if (failIfLinkLost(result)) return;
        switch (sessionState) {
            case READY:
                // The session started on connect, as on iOS: nothing to do.
                result.success(null);
                return;
            case AWAITING_POP:
                device.setProofOfPossession(pop);
                startSessionOf(device, result);
                return;
            case STARTING:
                result.error(SESSION_IN_PROGRESS, null, null);
                return;
            default:
                result.error(NO_SESSION_PENDING, "Connect to the device first", null);
        }
    }

    /** Starts the session of [device], which answers [result] and sets [sessionState]. */
    private void startSessionOf(ESPDevice device, Result result) {
        sessionState = SessionState.STARTING;
        final LinkResult session = new LinkResult(result, (answered, succeeded) -> {
            pendingResults.remove(answered);
            if (sessionState == SessionState.STARTING) {
                sessionState = succeeded ? SessionState.READY : SessionState.NONE;
            }
        });
        pendingResults.add(session);
        device.initSession(new ResponseListenerImpl(session));
    }

    private void sendCustomData(Result result, String path, byte[] data) {
        final ESPDevice device = provisionManager.getEspDevice();
        if (device == null) {
            result.error(NO_DEVICE_SELECTED, null, null);
        } else if (!failIfLinkLost(result)) {
            device.sendDataToCustomEndPoint(path, data, new CustomDataListenerImpl(track(result)));
        }
    }

    /** A result answered once on the main thread, failed if the link drops. */
    private LinkResult track(Result result) {
        final LinkResult tracked = new LinkResult(result, (answered, succeeded) -> pendingResults.remove(answered));
        pendingResults.add(tracked);
        return tracked;
    }

    /** Fails [result] with DEVICE_DISCONNECTED when the link already dropped. */
    private boolean failIfLinkLost(Result result) {
        if (!linkLost) return false;
        result.error(DEVICE_DISCONNECTED, null, null);
        return true;
    }

    /** Fails every BLE call still waiting, so no Dart future hangs. */
    private void failPending() {
        final List<LinkResult> pending = new ArrayList<>(pendingResults);
        pendingResults.clear();
        for (LinkResult result : pending) {
            result.error(DEVICE_DISCONNECTED, null, null);
        }
    }

    /** Fails the connect still waiting, if any, with [code]. */
    private void failConnect(String code) {
        final Result result = connectionResult;
        connectionResult = null;
        if (result != null) {
            result.error(code, null, null);
        }
    }

    /** The link dropped: the library answers nothing in flight and keeps its write lock. */
    private void linkDropped() {
        linkState = LinkState.IDLE;
        sessionState = SessionState.NONE;
        linkLost = true;
        failConnect(DEVICE_DISCONNECTED);
        failPending();
    }

    // The library does not say which device an event is for: events while the
    // link is idle belong to a device already released, and are ignored.
    @Subscribe(threadMode = ThreadMode.MAIN)
    public void onEvent(DeviceConnectionEvent event) {
        final ESPDevice device = provisionManager.getEspDevice();

        switch (event.getEventType()) {
            case ESPConstants.EVENT_DEVICE_CONNECTED:
                Log.d(TAG, "Device Connected Event Received");
                if (linkState != LinkState.CONNECTING || device == null) {
                    return;
                }
                linkState = LinkState.CONNECTED;
                final Result result = connectionResult;
                connectionResult = null;
                if (result == null) {
                    return;
                }

                ArrayList<String> deviceCaps = device.getDeviceCapabilities();
                if (deviceCaps != null && !deviceCaps.contains("no_pop") && device.getSecurityType() == ESPConstants.SecurityType.SECURITY_1) {
                    if (device.getProofOfPossession() != null && !device.getProofOfPossession().isEmpty()) {
                        startSessionOf(device, result);
                    } else {
                        // Created without a proof of possession: stay connected
                        // without a session, so the app can read the version
                        // info and then call startSession with the right one.
                        sessionState = SessionState.AWAITING_POP;
                        result.success(null);
                    }
                } else {
                    startSessionOf(device, result);
                }
                return;

            case ESPConstants.EVENT_DEVICE_DISCONNECTED:
                Log.d(TAG, "Device disconnected");
                if (linkState != LinkState.IDLE) {
                    linkDropped();
                }
                return;

            case ESPConstants.EVENT_DEVICE_CONNECTION_FAILED:
                Log.e(TAG, "Failed to connect with device");
                if (linkState == LinkState.CONNECTING) {
                    linkState = LinkState.IDLE;
                    failConnect(CONNECTION_FAILED);
                } else if (linkState == LinkState.CONNECTED) {
                    // A drop with GATT status 133 or 257 comes as a failure.
                    linkDropped();
                }
        }
    }
}

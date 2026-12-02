package dev.zsz.flutter_esp.services;

import static dev.zsz.flutter_esp.models.ErrorCodes.CUSTOM_DATA_FAILED;

import android.os.Handler;
import android.os.Looper;

import com.espressif.provisioning.listeners.ResponseListener;

import io.flutter.plugin.common.MethodChannel;

/**
 * Returns the device's reply from a custom endpoint. The library calls back on a
 * background thread, so the result is posted to the main thread for Flutter.
 * The data sent may be a secret: it is never logged.
 */
public class CustomDataListenerImpl implements ResponseListener {
    private final MethodChannel.Result result;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    public CustomDataListenerImpl(MethodChannel.Result result) {
        this.result = result;
    }

    @Override
    public void onSuccess(byte[] returnData) {
        mainHandler.post(() -> result.success(returnData));
    }

    @Override
    public void onFailure(Exception e) {
        mainHandler.post(() -> result.error(CUSTOM_DATA_FAILED, e.getMessage(), null));
    }
}

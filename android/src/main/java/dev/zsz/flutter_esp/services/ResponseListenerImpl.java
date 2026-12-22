package dev.zsz.flutter_esp.services;

import static dev.zsz.flutter_esp.models.ErrorCodes.CONNECTION_FAILED;

import android.os.Handler;
import android.os.Looper;

import com.espressif.provisioning.listeners.ResponseListener;

import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.MethodChannel;

/**
 * Resolves a session start. The library calls back on a background thread, so
 * the result is posted to the main thread for Flutter, and only once.
 */
public class ResponseListenerImpl implements ResponseListener {
    private final MethodChannel.Result result;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final AtomicBoolean isSubmitted = new AtomicBoolean(false);

    public ResponseListenerImpl(MethodChannel.Result result) {
        this.result = result;
    }

    @Override
    public void onSuccess(byte[] returnData) {
        if (isSubmitted.compareAndSet(false, true)) {
            mainHandler.post(() -> result.success(null));
        }
    }

    @Override
    public void onFailure(Exception e) {
        if (isSubmitted.compareAndSet(false, true)) {
            mainHandler.post(() -> result.error(CONNECTION_FAILED, e.getMessage(), null));
        }
    }
}

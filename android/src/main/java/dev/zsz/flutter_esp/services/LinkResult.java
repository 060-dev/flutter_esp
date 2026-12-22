package dev.zsz.flutter_esp.services;

import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.MethodChannel;

/**
 * A Flutter result for a call that waits on the BLE link. The library answers
 * on a background thread and, when the link drops, not at all: this result
 * answers once, on the main thread, and the plugin fails it when the link
 * drops.
 */
public class LinkResult implements MethodChannel.Result {
    /** Told on the main thread when the call is answered, and whether it succeeded. */
    public interface OnAnswered {
        void onAnswered(LinkResult result, boolean succeeded);
    }

    private final MethodChannel.Result result;
    private final OnAnswered onAnswered;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final AtomicBoolean isAnswered = new AtomicBoolean(false);

    public LinkResult(MethodChannel.Result result, OnAnswered onAnswered) {
        this.result = result;
        this.onAnswered = onAnswered;
    }

    @Override
    public void success(@Nullable Object value) {
        answer(true, () -> result.success(value));
    }

    @Override
    public void error(@NonNull String code, @Nullable String message, @Nullable Object details) {
        answer(false, () -> result.error(code, message, details));
    }

    @Override
    public void notImplemented() {
        answer(false, result::notImplemented);
    }

    private void answer(boolean succeeded, Runnable reply) {
        if (!isAnswered.compareAndSet(false, true)) return;
        mainHandler.post(() -> {
            onAnswered.onAnswered(this, succeeded);
            reply.run();
        });
    }
}

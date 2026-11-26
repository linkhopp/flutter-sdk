package com.linkhopp.flutter;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;

import com.android.installreferrer.api.InstallReferrerClient;
import com.android.installreferrer.api.InstallReferrerStateListener;
import com.android.installreferrer.api.ReferrerDetails;

import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * Android part of the LinkHopp SDK: reads the Play Install Referrer.
 *
 * Channel "com.linkhopp/install_referrer", method "getInstallReferrer".
 * Reply: the referrer string (may be empty) or a PlatformException with a
 * clear code (FEATURE_NOT_SUPPORTED, SERVICE_UNAVAILABLE,
 * SERVICE_DISCONNECTED, REFERRER_ERROR_n, REFERRER_EXCEPTION).
 *
 * Plain Java code: the plugin therefore needs no Kotlin Gradle plugin and is
 * independent of the app's Kotlin version.
 */
public class LinkhoppPlugin implements FlutterPlugin, MethodCallHandler {
    private static final String CHANNEL = "com.linkhopp/install_referrer";

    private MethodChannel channel;
    private Context context;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL);
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        if (channel != null) {
            channel.setMethodCallHandler(null);
            channel = null;
        }
        context = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        if ("getInstallReferrer".equals(call.method)) {
            readInstallReferrer(result);
        } else {
            result.notImplemented();
        }
    }

    private void readInstallReferrer(final Result result) {
        final Context ctx = context;
        if (ctx == null) {
            result.error("REFERRER_EXCEPTION", "Plugin is not attached to an engine.", null);
            return;
        }

        final AtomicBoolean replied = new AtomicBoolean(false);
        final InstallReferrerClient client = InstallReferrerClient.newBuilder(ctx).build();

        try {
            client.startConnection(new InstallReferrerStateListener() {
                @Override
                public void onInstallReferrerSetupFinished(final int responseCode) {
                    String referrer = null;
                    String errorCode = null;
                    String errorMessage = null;

                    switch (responseCode) {
                        case InstallReferrerClient.InstallReferrerResponse.OK:
                            try {
                                ReferrerDetails details = client.getInstallReferrer();
                                referrer = details.getInstallReferrer();
                                if (referrer == null) {
                                    referrer = "";
                                }
                            } catch (Exception e) {
                                errorCode = "REFERRER_EXCEPTION";
                                errorMessage = String.valueOf(e.getMessage());
                            }
                            break;
                        case InstallReferrerClient.InstallReferrerResponse.FEATURE_NOT_SUPPORTED:
                            errorCode = "FEATURE_NOT_SUPPORTED";
                            errorMessage = "Install Referrer is not supported by this Play Store.";
                            break;
                        case InstallReferrerClient.InstallReferrerResponse.SERVICE_UNAVAILABLE:
                            errorCode = "SERVICE_UNAVAILABLE";
                            errorMessage = "Play service not reachable.";
                            break;
                        default:
                            errorCode = "REFERRER_ERROR_" + responseCode;
                            errorMessage = "Unerwartete Antwort der Install Referrer Library.";
                            break;
                    }

                    final String finalReferrer = referrer;
                    final String finalCode = errorCode;
                    final String finalMessage = errorMessage;
                    reply(replied, client, new Runnable() {
                        @Override
                        public void run() {
                            if (finalCode != null) {
                                result.error(finalCode, finalMessage, null);
                            } else {
                                result.success(finalReferrer);
                            }
                        }
                    });
                }

                @Override
                public void onInstallReferrerServiceDisconnected() {
                    reply(replied, client, new Runnable() {
                        @Override
                        public void run() {
                            result.error("SERVICE_DISCONNECTED",
                                    "Connection to the Play service was interrupted.", null);
                        }
                    });
                }
            });
        } catch (Exception e) {
            reply(replied, client, new Runnable() {
                @Override
                public void run() {
                    result.error("REFERRER_EXCEPTION",
                            "Could not connect to the Play service.", null);
                }
            });
        }
    }

    /** Replies exactly once, on the main thread, and closes the connection. */
    private void reply(AtomicBoolean replied, final InstallReferrerClient client, final Runnable answer) {
        if (!replied.compareAndSet(false, true)) {
            return;
        }
        mainHandler.post(new Runnable() {
            @Override
            public void run() {
                try {
                    client.endConnection();
                } catch (Exception ignored) {
                    // Connection was never open or is already closed.
                }
                answer.run();
            }
        });
    }
}

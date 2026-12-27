package com.scrcpy.remote.companion;

import android.app.Activity;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;

import com.fengkaobanli.scrcpycam.companion.CompanionRemoteCamController;
import com.fengkaobanli.scrcpycam.stream.RemoteCamForegroundService;

/**
 * Invisible zero-UI trampoline Activity used ONLY when an OEM restricts direct
 * `am start-foreground-service` from ADB shell or background FGS promotion on Android 12-16.
 *
 * Security contract:
 * - Default (no extra or `LAUNCH_MODE_COMPANION`): preserves 100% legacy behavior by starting
 *   `CompanionService` (root-free) and finishing immediately.
 * - `LAUNCH_MODE_REMOTE_CAM`: STRICTLY requires a single-use, high-entropy in-process token
 *   issued by `CompanionRemoteCamController`. External `am start` or third-party apps forging
 *   this extra without a valid in-process token are rejected immediately without touching
 *   `RemoteCamForegroundService` or `su`.
 */
public final class CompanionLaunchActivity extends Activity {

    private static final String TAG = "ScrcpyLink-Trampoline";

    public static final String EXTRA_LAUNCH_MODE = "com.fengkaobanli.scrcpylink.extra.LAUNCH_MODE";
    public static final String EXTRA_INTERNAL_TOKEN = "com.fengkaobanli.scrcpylink.extra.INTERNAL_TOKEN";

    public static final String LAUNCH_MODE_COMPANION = "companion";
    public static final String LAUNCH_MODE_REMOTE_CAM = "remote_cam";

    public enum LaunchTarget {
        COMPANION_SERVICE,
        REMOTE_CAM_SERVICE,
        REJECTED
    }

    public static LaunchTarget resolveLaunchTarget(String mode, String token) {
        if (mode == null || mode.isEmpty() || LAUNCH_MODE_COMPANION.equals(mode)) {
            return LaunchTarget.COMPANION_SERVICE;
        }
        if (LAUNCH_MODE_REMOTE_CAM.equals(mode)) {
            if (CompanionRemoteCamController.consumeInternalLaunchToken(token)) {
                return LaunchTarget.REMOTE_CAM_SERVICE;
            }
            return LaunchTarget.REJECTED;
        }
        return LaunchTarget.REJECTED;
    }

    @Override
    @SuppressWarnings("deprecation")
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        try {
            Intent incoming = getIntent();
            String mode = incoming != null ? incoming.getStringExtra(EXTRA_LAUNCH_MODE) : null;
            String token = incoming != null ? incoming.getStringExtra(EXTRA_INTERNAL_TOKEN) : null;
            LaunchTarget target = resolveLaunchTarget(mode, token);

            if (target == LaunchTarget.COMPANION_SERVICE) {
                Intent svc = new Intent(this, CompanionService.class);
                if (Build.VERSION.SDK_INT >= 26) {
                    startForegroundService(svc);
                } else {
                    startService(svc);
                }
            } else if (target == LaunchTarget.REMOTE_CAM_SERVICE) {
                RemoteCamForegroundService.Companion.start(this);
            } else {
                Log.w(TAG, "Rejected unauthorized launch_mode=" + mode + " (missing or invalid in-process token)");
            }
        } catch (Throwable t) {
            Log.w(TAG, "Trampoline launch failed: " + t.getMessage());
        }
        finish();
        overridePendingTransition(0, 0);
    }
}

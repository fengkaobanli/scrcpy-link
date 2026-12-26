package com.fengkaobanli.scrcpycam.device

import android.content.Context
import android.provider.Settings

/**
 * Read-only state of Android USB / Wireless Debugging switches from `Settings.Global`.
 */
enum class AdbDebugState {
    USB_AND_WIRELESS_ENABLED,
    WIRELESS_ENABLED,
    USB_ONLY_ENABLED,
    DISABLED,
    UNKNOWN,
}

/**
 * Safely reads `adb_enabled` and `adb_wifi_enabled` from `Settings.Global` without requiring Root
 * or WRITE_SECURE_SETTINGS, falling back gracefully on OEM restrictions.
 */
object AdbDebugStatusReader {
    const val KEY_ADB_ENABLED = "adb_enabled"
    const val KEY_ADB_WIFI_ENABLED = "adb_wifi_enabled"

    fun resolve(adbEnabled: Int?, adbWifiEnabled: Int?): AdbDebugState {
        val usbOn = adbEnabled == 1
        val wifiOn = adbWifiEnabled == 1
        return when {
            usbOn && wifiOn -> AdbDebugState.USB_AND_WIRELESS_ENABLED
            wifiOn -> AdbDebugState.WIRELESS_ENABLED
            usbOn -> AdbDebugState.USB_ONLY_ENABLED
            adbEnabled == 0 || adbWifiEnabled == 0 -> AdbDebugState.DISABLED
            else -> AdbDebugState.UNKNOWN
        }
    }

    fun readFromSystem(context: Context): AdbDebugState {
        val resolver = runCatching { context.contentResolver }.getOrNull() ?: return AdbDebugState.UNKNOWN
        val adbEnabled = runCatching {
            Settings.Global.getInt(resolver, KEY_ADB_ENABLED)
        }.getOrNull()
        val adbWifiEnabled = runCatching {
            Settings.Global.getInt(resolver, KEY_ADB_WIFI_ENABLED)
        }.getOrNull()
        return resolve(adbEnabled, adbWifiEnabled)
    }

    fun isWirelessReady(state: AdbDebugState): Boolean =
        state == AdbDebugState.WIRELESS_ENABLED || state == AdbDebugState.USB_AND_WIRELESS_ENABLED

    fun diagnosticsLabel(state: AdbDebugState): String = when (state) {
        AdbDebugState.USB_AND_WIRELESS_ENABLED -> "无线调试与 USB 调试均已开启"
        AdbDebugState.WIRELESS_ENABLED -> "无线调试已开启"
        AdbDebugState.USB_ONLY_ENABLED -> "仅 USB 调试已开启"
        AdbDebugState.DISABLED -> "未开启"
        AdbDebugState.UNKNOWN -> "未知（系统受限）"
    }
}

package com.fengkaobanli.scrcpycam.companion

import android.content.Context
import android.content.Intent
import android.provider.Settings
import com.scrcpy.remote.companion.CompanionLaunchActivity
import com.scrcpy.remote.companion.CompanionNotificationListener
import com.scrcpy.remote.companion.CompanionService

/**
 * Unified Android Companion contract constants and lightweight UI/lifecycle helpers
 * for `com.fengkaobanli.scrcpylink` (Scrcpy Link Companion).
 */
object CompanionBridge {
    const val PACKAGE_NAME = "com.fengkaobanli.scrcpylink"
    const val SOCKET_NAME = CompanionService.SOCKET_NAME
    const val ABSTRACT_SOCKET_ADDRESS = "localabstract:${CompanionService.SOCKET_NAME}"
    const val PROTOCOL_VERSION = CompanionService.PROTOCOL_VERSION

    const val ACTION_START = CompanionService.ACTION_START
    const val ACTION_STOP = CompanionService.ACTION_STOP
    const val LEGACY_ACTION_START = CompanionService.LEGACY_ACTION_START
    const val LEGACY_ACTION_STOP = CompanionService.LEGACY_ACTION_STOP

    val SERVICE_CLASS_NAME: String = CompanionService::class.java.name
    val NOTIFICATION_LISTENER_CLASS_NAME: String = CompanionNotificationListener::class.java.name
    val LAUNCH_ACTIVITY_CLASS_NAME: String = CompanionLaunchActivity::class.java.name

    val SERVICE_COMPONENT: String = "$PACKAGE_NAME/$SERVICE_CLASS_NAME"
    val NOTIFICATION_LISTENER_COMPONENT: String = "$PACKAGE_NAME/$NOTIFICATION_LISTENER_CLASS_NAME"
    val LAUNCH_ACTIVITY_COMPONENT: String = "$PACKAGE_NAME/$LAUNCH_ACTIVITY_CLASS_NAME"

    fun isServiceRunning(): Boolean = CompanionService.isRunning()

    fun getConnectionState(): CompanionService.ConnectionState =
        CompanionService.getConnectionStateSnapshot()

    fun isNotificationAccessGranted(context: Context): Boolean =
        CompanionNotificationListener.isNotificationAccessEnabled(context)

    fun startService(context: Context) {
        CompanionService.start(context)
    }

    fun stopService(context: Context) {
        CompanionService.stop(context)
    }

    fun addRunningStateListener(listener: CompanionService.RunningStateListener) {
        CompanionService.addRunningStateListener(listener)
    }

    fun removeRunningStateListener(listener: CompanionService.RunningStateListener) {
        CompanionService.removeRunningStateListener(listener)
    }

    fun addConnectionStateListener(listener: CompanionService.ConnectionStateListener) {
        CompanionService.addConnectionStateListener(listener)
    }

    fun removeConnectionStateListener(listener: CompanionService.ConnectionStateListener) {
        CompanionService.removeConnectionStateListener(listener)
    }

    fun buildNotificationListenerSettingsIntent(): Intent =
        Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)

    fun readRemoteCamStatus(context: Context?): RemoteCamStatusSnapshot =
        CompanionRemoteCamController.readStatusSnapshot(context)

    fun startRemoteCamControlled(context: Context?): RemoteCamCommandResult =
        CompanionRemoteCamController.handleStartRemoteCam(context)

    fun stopRemoteCamControlled(context: Context?): RemoteCamCommandResult =
        CompanionRemoteCamController.handleStopRemoteCam(context)
}

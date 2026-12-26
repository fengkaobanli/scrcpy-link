package com.fengkaobanli.scrcpycam.ui

import com.fengkaobanli.scrcpycam.stream.VirtualCamEngine

/**
 * Engine-adaptive UI policy for the Root Enhance tab:
 * - In [VirtualCamEngine.LSPOSED] mode: disable & dim "Sync Haptics to iPhone" switch
 *   (only system-level ReCam supports EVT_HAPTIC), and show the live preview card.
 * - In [VirtualCamEngine.SYSTEM_RECAM] mode: enable haptic sync switch, and collapse/hide
 *   the 216dp black preview box unless a real local preview frame is available.
 */
data class EngineUiPolicy(
    val hapticSwitchEnabled: Boolean,
    val hapticOnlyRecamHintVisible: Boolean,
    val previewCardVisible: Boolean,
)

object VirtualCamUiPolicy {
    fun resolve(
        engine: VirtualCamEngine,
        hasLivePreviewFrame: Boolean = false,
    ): EngineUiPolicy = when (engine) {
        VirtualCamEngine.SYSTEM_RECAM -> EngineUiPolicy(
            hapticSwitchEnabled = true,
            hapticOnlyRecamHintVisible = false,
            previewCardVisible = hasLivePreviewFrame,
        )

        VirtualCamEngine.LSPOSED -> EngineUiPolicy(
            hapticSwitchEnabled = false,
            hapticOnlyRecamHintVisible = true,
            previewCardVisible = true,
        )
    }
}

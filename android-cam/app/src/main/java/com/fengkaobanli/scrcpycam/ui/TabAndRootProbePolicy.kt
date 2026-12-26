package com.fengkaobanli.scrcpycam.ui

/**
 * Bottom navigation tabs of Scrcpy Link Companion.
 * Cold start ALWAYS lands on [COMPANION] (root-free).
 */
enum class MainTab {
    COMPANION,
    ROOT_ENHANCE,
}

/**
 * Pure state machine enforcing strict on-demand Root (`su`) / ReCam probing:
 * - Cold start and staying on [MainTab.COMPANION] NEVER trigger `su` probing.
 * - Probing is triggered only when:
 *   1. User enters [MainTab.ROOT_ENHANCE] for the first time;
 *   2. User clicks "Detect Environment" or toolbar "Refresh" while on [MainTab.ROOT_ENHANCE];
 *   3. Activity resumes (`onResume`) while on [MainTab.ROOT_ENHANCE].
 */
class TabAndRootProbePolicy(
    initialTab: MainTab = MainTab.COMPANION,
) {
    var currentTab: MainTab = initialTab
        private set

    var rootProbed: Boolean = false
        private set

    var rootProbeInFlight: Boolean = false
        private set

    /** Cold start always defaults to Companion and never probes Root. */
    fun onColdStart(): Boolean {
        currentTab = MainTab.COMPANION
        return false
    }

    /** Called when user selects a tab; returns true iff Root/ReCam probe should start now. */
    fun onSelectTab(tab: MainTab, virtualCamRunning: Boolean = false): Boolean {
        currentTab = tab
        if (tab != MainTab.ROOT_ENHANCE) return false
        if (rootProbed || rootProbeInFlight || virtualCamRunning) return false
        return true
    }

    /** Called on Activity.onResume; probes Root ONLY when currently on [MainTab.ROOT_ENHANCE]. */
    fun onResume(virtualCamRunning: Boolean = false): Boolean {
        if (currentTab != MainTab.ROOT_ENHANCE) return false
        if (rootProbeInFlight || virtualCamRunning) return false
        return true
    }

    /** Called when user taps toolbar Refresh; probes Root ONLY on [MainTab.ROOT_ENHANCE]. */
    fun onExplicitRefresh(virtualCamRunning: Boolean = false): Boolean {
        if (currentTab != MainTab.ROOT_ENHANCE) return false
        if (rootProbeInFlight || virtualCamRunning) return false
        return true
    }

    /** Called when user taps "Detect Environment" inside [MainTab.ROOT_ENHANCE]. */
    fun onDetectEnvironmentClicked(): Boolean {
        if (currentTab != MainTab.ROOT_ENHANCE) return false
        if (rootProbeInFlight) return false
        return true
    }

    fun markProbeStarted() {
        rootProbeInFlight = true
    }

    fun markProbeCompleted() {
        rootProbeInFlight = false
        rootProbed = true
    }
}

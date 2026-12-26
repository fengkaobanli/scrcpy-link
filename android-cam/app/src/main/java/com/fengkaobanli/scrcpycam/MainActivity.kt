package com.fengkaobanli.scrcpycam

import android.Manifest
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.util.TypedValue
import android.view.LayoutInflater
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.AttrRes
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.fengkaobanli.scrcpycam.companion.CompanionBridge
import com.fengkaobanli.scrcpycam.databinding.ActivityMainBinding
import com.fengkaobanli.scrcpycam.device.AdbDebugState
import com.fengkaobanli.scrcpycam.device.AdbDebugStatusReader
import com.fengkaobanli.scrcpycam.device.ConnectedPeerCardModel
import com.fengkaobanli.scrcpycam.device.DeviceCardPresentation
import com.fengkaobanli.scrcpycam.device.DeviceIdentityResolver
import com.fengkaobanli.scrcpycam.device.DeviceInfo
import com.fengkaobanli.scrcpycam.device.StatusTone
import com.fengkaobanli.scrcpycam.hook.ModuleStatus
import com.fengkaobanli.scrcpycam.stream.LensFilterMode
import com.fengkaobanli.scrcpycam.stream.LocalEndpointInfo
import com.fengkaobanli.scrcpycam.stream.NetworkUtils
import com.fengkaobanli.scrcpycam.stream.RecamEngineManager
import com.fengkaobanli.scrcpycam.stream.RecamRuntimeStatus
import com.fengkaobanli.scrcpycam.stream.RemoteCamForegroundService
import com.fengkaobanli.scrcpycam.stream.ServiceStateBus
import com.fengkaobanli.scrcpycam.stream.StreamStatusSnapshot
import com.fengkaobanli.scrcpycam.stream.VirtualCamConfig
import com.fengkaobanli.scrcpycam.stream.VirtualCamEngine
import com.fengkaobanli.scrcpycam.ui.MainTab
import com.fengkaobanli.scrcpycam.ui.TabAndRootProbePolicy
import com.fengkaobanli.scrcpycam.ui.VirtualCamUiPolicy
import com.google.android.material.button.MaterialButton
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.scrcpy.remote.companion.CompanionService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : AppCompatActivity() {

    private lateinit var binding: ActivityMainBinding
    private lateinit var localDeviceInfo: DeviceInfo

    private val tabProbePolicy = TabAndRootProbePolicy(MainTab.COMPANION)

    private var suppressControlCallbacks = false
    private var currentConfig = VirtualCamConfig()
    private var serviceRunning = false
    private var probedRecamStatus = RecamRuntimeStatus()
    private var lastSnapshot = StreamStatusSnapshot()
    private var lastCompanionState = CompanionService.getConnectionStateSnapshot()
    private var cachedEndpoints: List<LocalEndpointInfo> = emptyList()
    private var cachedAdbDebugState: AdbDebugState = AdbDebugState.UNKNOWN
    private var lastRenderedPeers: List<ConnectedPeerCardModel>? = null
    private var hasLivePreviewFrame = false
    private var companionDiagnosticsExpanded = false
    private var rootDiagnosticsExpanded = false
    private var hasPromptedNotifPermissionOnce = false

    private val companionConnectionListener = CompanionService.ConnectionStateListener { state ->
        runOnUiThread {
            if (!isDestroyed && !isFinishing) {
                lastCompanionState = state
                renderCompanionHero(state)
                renderDiagnosticsIfExpanded()
            }
        }
    }

    private val requestNotifPermissionAndStartCompanion = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        hasPromptedNotifPermissionOnce = true
        refreshCompanionChecklist()
        if (!granted && !isNotificationPermissionGranted()) {
            showNotificationSettingsFallbackDialog(
                onContinueStart = { startCompanionServiceNow() },
            )
            return@registerForActivityResult
        }
        startCompanionServiceNow()
    }

    private val requestNotifPermissionAndStartVirtualCam = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        hasPromptedNotifPermissionOnce = true
        refreshCompanionChecklist()
        if (!granted && !isNotificationPermissionGranted()) {
            showNotificationSettingsFallbackDialog(
                onContinueStart = { RemoteCamForegroundService.start(this) },
            )
            return@registerForActivityResult
        }
        RemoteCamForegroundService.start(this)
    }

    private val requestNotifPermissionOnly = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        hasPromptedNotifPermissionOnce = true
        refreshCompanionChecklist()
        renderDiagnosticsIfExpanded()
        if (!granted && !isNotificationPermissionGranted()) {
            openAppNotificationSettings()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setupEdgeToEdge()

        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)
        applyWindowInsets()

        localDeviceInfo = DeviceIdentityResolver.resolve(this)
        currentConfig = ServiceStateBus.loadConfig(this)

        // Cold start ALWAYS defaults to Page 1 (Companion, root-free) and NEVER probes Root.
        tabProbePolicy.onColdStart()

        renderLocalDeviceCard()
        bindConfigToUi(currentConfig)
        setupListeners()
        selectTab(MainTab.COMPANION, syncBottomNav = true)

        refreshCompanionHero()
        refreshCompanionChecklist()
        refreshLocalEndpoints()
        renderRootEnvironmentCard()
        renderStatus(lastSnapshot.copy(config = currentConfig, listenPort = currentConfig.listenPort))
        observeServiceFlows()
    }

    override fun onStart() {
        super.onStart()
        ServiceStateBus.setUiForeground(true)
        updatePreviewVisibilityFlag()
        CompanionBridge.addConnectionStateListener(companionConnectionListener)
        refreshCompanionHero()
        refreshCompanionChecklist()
        refreshLocalEndpoints()
        renderRootEnvironmentCard()
    }

    override fun onResume() {
        super.onResume()
        refreshCompanionHero()
        refreshCompanionChecklist()
        if (tabProbePolicy.onResume(virtualCamRunning = ServiceStateBus.status.value.serviceRunning)) {
            probeRecamStatusAsync()
        } else {
            renderRootEnvironmentCard()
        }
        renderDiagnosticsIfExpanded()
    }

    override fun onStop() {
        CompanionBridge.removeConnectionStateListener(companionConnectionListener)
        ServiceStateBus.setUiForeground(false)
        super.onStop()
    }

    private fun setupEdgeToEdge() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val nightMode = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !nightMode
        controller.isAppearanceLightNavigationBars = !nightMode
    }

    private fun applyWindowInsets() {
        val baseCompanionBottom = binding.pageCompanionContent.paddingBottom
        val baseRootBottom = binding.pageRootContent.paddingBottom
        ViewCompat.setOnApplyWindowInsetsListener(binding.rootContainer) { _, insets ->
            val systemBars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            binding.appBarLayout.updatePadding(top = systemBars.top)
            binding.bottomNavigation.updatePadding(bottom = systemBars.bottom)
            val imeExtra = (ime.bottom - systemBars.bottom).coerceAtLeast(0)
            binding.pageCompanionContent.updatePadding(bottom = baseCompanionBottom + imeExtra)
            binding.pageRootContent.updatePadding(bottom = baseRootBottom + imeExtra)
            insets
        }
    }

    private fun selectTab(tab: MainTab, syncBottomNav: Boolean) {
        val shouldProbeRoot = tabProbePolicy.onSelectTab(
            tab = tab,
            virtualCamRunning = ServiceStateBus.status.value.serviceRunning,
        )

        val isCompanion = tab == MainTab.COMPANION
        binding.scrollPageCompanion.visibility = if (isCompanion) View.VISIBLE else View.GONE
        binding.scrollPageRoot.visibility = if (isCompanion) View.GONE else View.VISIBLE

        if (syncBottomNav) {
            val targetItemId = if (isCompanion) R.id.nav_companion else R.id.nav_root_enhance
            if (binding.bottomNavigation.selectedItemId != targetItemId) {
                binding.bottomNavigation.selectedItemId = targetItemId
            }
        }

        updateToolbarSubtitle()
        updatePreviewVisibilityFlag()

        if (isCompanion) {
            refreshCompanionHero()
            refreshCompanionChecklist()
        } else {
            refreshLocalEndpoints()
            applyEngineAdaptiveUi(currentConfig.engine)
            renderRootEnvironmentCard()
            if (shouldProbeRoot) {
                probeRecamStatusAsync()
            }
        }
        renderDiagnosticsIfExpanded()
    }

    private fun updateToolbarSubtitle() {
        if (tabProbePolicy.currentTab == MainTab.COMPANION) {
            binding.tvToolbarSubtitle.setText(R.string.toolbar_subtitle_companion)
        } else {
            val engineShort = getString(
                if (currentConfig.engine == VirtualCamEngine.SYSTEM_RECAM) R.string.engine_short_recam
                else R.string.engine_short_lsposed,
            )
            val effectivePort = if (serviceRunning) lastSnapshot.listenPort else currentConfig.listenPort
            binding.tvToolbarSubtitle.text = getString(R.string.toolbar_subtitle_format, engineShort, effectivePort)
        }
    }

    private fun probeRecamStatusAsync() {
        if (tabProbePolicy.rootProbeInFlight) return
        tabProbePolicy.markProbeStarted()
        renderRootEnvironmentCard()

        lifecycleScope.launch {
            val probed = withContext(Dispatchers.IO) {
                RecamEngineManager.queryStatus()
            }
            probedRecamStatus = probed
            tabProbePolicy.markProbeCompleted()

            if (currentConfig.engine == VirtualCamEngine.SYSTEM_RECAM &&
                !serviceRunning &&
                probed.active &&
                probed.hooksInstalled > 0 &&
                probed.feederRunning
            ) {
                // Re-attach foreground service to a detached uid=0 ReCam daemon surviving background cleanups.
                RemoteCamForegroundService.start(this@MainActivity)
            }
            renderRootEnvironmentCard()
            renderEngineBanner(lastSnapshot)
            renderDiagnosticsIfExpanded()
        }
    }

    // =========================================================================
    // Page 1: Companion Hero & 4-Item Root-Free Checklist & Local Device Card
    // =========================================================================

    private fun refreshCompanionHero() {
        lastCompanionState = CompanionBridge.getConnectionState()
        renderCompanionHero(lastCompanionState)
    }

    private fun renderCompanionHero(state: CompanionService.ConnectionState) {
        if (!state.running) {
            setCompanionHeroPill(getString(R.string.companion_pill_stopped), StatusTone.NEUTRAL)
            binding.tvCompanionStatusHeadline.setText(R.string.companion_status_stopped)
            binding.tvCompanionHeroSubtitle.setText(R.string.companion_subtitle_stopped)
            styleHeroActionButton(
                button = binding.btnToggleCompanionService,
                running = false,
                startTextRes = R.string.btn_start_companion,
                stopTextRes = R.string.btn_stop_companion,
            )
            return
        }

        styleHeroActionButton(
            button = binding.btnToggleCompanionService,
            running = true,
            startTextRes = R.string.btn_start_companion,
            stopTextRes = R.string.btn_stop_companion,
        )

        when {
            state.activeSubscriberCount > 0 -> {
                setCompanionHeroPill(getString(R.string.companion_pill_connected), StatusTone.ACTIVE)
                binding.tvCompanionStatusHeadline.text = getString(
                    R.string.companion_status_connected_subscribers,
                    state.activeSubscriberCount,
                )
                binding.tvCompanionHeroSubtitle.text = getString(
                    R.string.companion_subtitle_connected,
                    maxOf(state.activeClientCount, state.activeSubscriberCount),
                    state.activeSubscriberCount,
                )
            }

            state.activeClientCount > 0 -> {
                setCompanionHeroPill(getString(R.string.companion_pill_connected), StatusTone.ACTIVE)
                binding.tvCompanionStatusHeadline.text = getString(
                    R.string.companion_status_connected_clients,
                    state.activeClientCount,
                )
                binding.tvCompanionHeroSubtitle.text = getString(
                    R.string.companion_subtitle_connected,
                    state.activeClientCount,
                    state.activeSubscriberCount,
                )
            }

            else -> {
                setCompanionHeroPill(getString(R.string.companion_pill_running), StatusTone.WAITING)
                binding.tvCompanionStatusHeadline.setText(R.string.companion_status_waiting)
                binding.tvCompanionHeroSubtitle.setText(R.string.companion_subtitle_waiting)
            }
        }
    }

    private fun setCompanionHeroPill(label: String, tone: StatusTone) {
        val (bgRes, fgRes) = statusColors(tone)
        val bgColor = ContextCompat.getColor(this, bgRes)
        val fgColor = ContextCompat.getColor(this, fgRes)
        binding.companionHeroStatusPill.backgroundTintList = ColorStateList.valueOf(bgColor)
        binding.companionHeroStatusDot.backgroundTintList = ColorStateList.valueOf(fgColor)
        binding.tvCompanionHeroStatusPill.text = label
        binding.tvCompanionHeroStatusPill.setTextColor(fgColor)
    }

    private fun startCompanionWithPermissionCheck() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !isNotificationPermissionGranted()) {
            val shouldExplain = ActivityCompat.shouldShowRequestPermissionRationale(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            )
            if (hasPromptedNotifPermissionOnce && !shouldExplain) {
                showNotificationSettingsFallbackDialog(
                    onContinueStart = { startCompanionServiceNow() },
                )
                return
            }
            MaterialAlertDialogBuilder(this)
                .setTitle(R.string.notif_permission_title)
                .setMessage(R.string.companion_notif_permission_message)
                .setPositiveButton(R.string.notif_permission_allow) { _, _ ->
                    requestNotifPermissionAndStartCompanion.launch(Manifest.permission.POST_NOTIFICATIONS)
                }
                .setNegativeButton(R.string.notif_permission_later) { _, _ ->
                    startCompanionServiceNow()
                }
                .show()
            return
        }
        startCompanionServiceNow()
    }

    private fun startCompanionServiceNow() {
        CompanionBridge.startService(this)
        Toast.makeText(this, R.string.companion_started_toast, Toast.LENGTH_SHORT).show()
        refreshCompanionHero()
        renderDiagnosticsIfExpanded()
    }

    private fun showNotificationSettingsFallbackDialog(onContinueStart: () -> Unit) {
        MaterialAlertDialogBuilder(this)
            .setTitle(R.string.notif_permission_title)
            .setMessage(R.string.notif_permission_denied_settings_message)
            .setPositiveButton(R.string.notif_permission_open_settings) { _, _ ->
                openAppNotificationSettings()
            }
            .setNegativeButton(R.string.notif_permission_later) { _, _ ->
                onContinueStart()
            }
            .show()
    }

    private fun refreshCompanionChecklist() {
        var readyCount = 0

        // 1. Foreground notification permission
        val notifReady = isNotificationPermissionGranted()
        if (notifReady) readyCount++
        binding.tvCheckNotifDesc.setText(
            if (notifReady) R.string.check_notif_desc_ready else R.string.check_notif_desc_pending,
        )
        binding.tvCheckNotifBadge.setText(
            if (notifReady) R.string.checklist_badge_ready else R.string.checklist_badge_pending,
        )
        applyPillColors(
            binding.tvCheckNotifBadge,
            if (notifReady) StatusTone.ACTIVE else StatusTone.WAITING,
        )

        // 2. Notification access
        val listenerReady = CompanionBridge.isNotificationAccessGranted(this)
        if (listenerReady) readyCount++
        binding.tvCheckListenerDesc.setText(
            if (listenerReady) R.string.check_listener_desc_ready else R.string.check_listener_desc_pending,
        )
        binding.tvCheckListenerBadge.setText(
            if (listenerReady) R.string.checklist_badge_ready else R.string.checklist_badge_pending,
        )
        applyPillColors(
            binding.tvCheckListenerBadge,
            if (listenerReady) StatusTone.ACTIVE else StatusTone.NEUTRAL,
        )

        // 3. Battery optimization whitelist
        val batteryReady = isIgnoringBatteryOptimizations()
        if (batteryReady) readyCount++
        binding.tvCheckBatteryDesc.setText(
            if (batteryReady) R.string.check_battery_desc_ready else R.string.check_battery_desc_pending,
        )
        binding.tvCheckBatteryBadge.setText(
            if (batteryReady) R.string.checklist_badge_ready else R.string.checklist_badge_pending,
        )
        applyPillColors(
            binding.tvCheckBatteryBadge,
            if (batteryReady) StatusTone.ACTIVE else StatusTone.NEUTRAL,
        )

        // 4. Read-only Wireless Debugging / ADB status
        val adbState = AdbDebugStatusReader.readFromSystem(this)
        cachedAdbDebugState = adbState
        if (AdbDebugStatusReader.isWirelessReady(adbState)) readyCount++
        when (adbState) {
            AdbDebugState.USB_AND_WIRELESS_ENABLED -> {
                binding.tvCheckAdbDesc.setText(R.string.check_adb_desc_both)
                binding.tvCheckAdbBadge.setText(R.string.checklist_badge_ready)
                applyPillColors(binding.tvCheckAdbBadge, StatusTone.ACTIVE)
            }

            AdbDebugState.WIRELESS_ENABLED -> {
                binding.tvCheckAdbDesc.setText(R.string.check_adb_desc_wireless)
                binding.tvCheckAdbBadge.setText(R.string.checklist_badge_ready)
                applyPillColors(binding.tvCheckAdbBadge, StatusTone.ACTIVE)
            }

            AdbDebugState.USB_ONLY_ENABLED -> {
                binding.tvCheckAdbDesc.setText(R.string.check_adb_desc_usb_only)
                binding.tvCheckAdbBadge.setText(R.string.checklist_badge_usb_only)
                applyPillColors(binding.tvCheckAdbBadge, StatusTone.WAITING)
            }

            AdbDebugState.DISABLED -> {
                binding.tvCheckAdbDesc.setText(R.string.check_adb_desc_disabled)
                binding.tvCheckAdbBadge.setText(R.string.checklist_badge_off)
                applyPillColors(binding.tvCheckAdbBadge, StatusTone.NEUTRAL)
            }

            AdbDebugState.UNKNOWN -> {
                binding.tvCheckAdbDesc.setText(R.string.check_adb_desc_unknown)
                binding.tvCheckAdbBadge.setText(R.string.checklist_badge_check)
                applyPillColors(binding.tvCheckAdbBadge, StatusTone.NEUTRAL)
            }
        }

        if (readyCount >= 4) {
            binding.tvChecklistSummaryPill.setText(R.string.checklist_summary_ready)
            applyPillColors(binding.tvChecklistSummaryPill, StatusTone.ACTIVE)
        } else {
            binding.tvChecklistSummaryPill.text = getString(R.string.checklist_summary_pending, readyCount)
            applyPillColors(binding.tvChecklistSummaryPill, StatusTone.NEUTRAL)
        }
    }

    private fun renderLocalDeviceCard() {
        val info = localDeviceInfo
        binding.tvLocalDeviceName.text = info.deviceName
        binding.tvDeviceAndroidVersion.text = if (Build.VERSION.RELEASE.isNullOrBlank()) {
            info.androidVersionLabel
        } else {
            "Android ${Build.VERSION.RELEASE}"
        }

        val vendor = info.brand.canonicalName
        val model = info.displayModel
        binding.tvLocalDeviceVendorModel.text = when {
            model.isBlank() -> vendor
            model.startsWith(vendor, ignoreCase = true) -> model
            else -> getString(R.string.local_device_vendor_model_format, vendor, model)
        }

        binding.tvLocalAppIdentity.text = getString(
            R.string.local_device_app_identity_format,
            BuildConfig.APPLICATION_ID,
            BuildConfig.VERSION_NAME,
            BuildConfig.VERSION_CODE,
        )

        binding.tvBrandMonogram.text = info.brand.monogram
        val (badgeBgRes, badgeFgRes) = brandBadgeColors(info.brand.brandKey)
        binding.tvBrandMonogram.backgroundTintList =
            ColorStateList.valueOf(ContextCompat.getColor(this, badgeBgRes))
        binding.tvBrandMonogram.setTextColor(ContextCompat.getColor(this, badgeFgRes))

        val container = binding.containerDeviceMetaTags
        container.removeAllViews()
        val tags = DeviceCardPresentation.buildLocalDeviceMetaTags(info)
        val tagBg = resolveThemeColor(com.google.android.material.R.attr.colorSurfaceContainerHigh)
        val tagFg = resolveThemeColor(com.google.android.material.R.attr.colorOnSurfaceVariant)
        val padH = dp(10)
        val padV = dp(4)
        val gap = dp(6)

        tags.forEachIndexed { index, label ->
            val tv = TextView(this).apply {
                text = label
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                setTextColor(tagFg)
                setBackgroundResource(R.drawable.bg_m3_pill)
                backgroundTintList = ColorStateList.valueOf(tagBg)
                setPadding(padH, padV, padH, padV)
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply {
                    if (index > 0) marginStart = gap
                }
            }
            container.addView(tv)
        }
    }

    private fun brandBadgeColors(brandKey: String): Pair<Int, Int> = when (brandKey) {
        "oppo" -> R.color.brand_oppo_bg to R.color.brand_oppo_fg
        "oneplus" -> R.color.brand_oneplus_bg to R.color.brand_oneplus_fg
        "xiaomi", "redmi", "poco" -> R.color.brand_xiaomi_bg to R.color.brand_xiaomi_fg
        "vivo", "iqoo" -> R.color.brand_vivo_bg to R.color.brand_vivo_fg
        "samsung" -> R.color.brand_samsung_bg to R.color.brand_samsung_fg
        "google" -> R.color.brand_google_bg to R.color.brand_google_fg
        "huawei" -> R.color.brand_huawei_bg to R.color.brand_huawei_fg
        "honor" -> R.color.brand_honor_bg to R.color.brand_honor_fg
        "realme" -> R.color.brand_realme_bg to R.color.brand_realme_fg
        else -> R.color.brand_default_bg to R.color.brand_default_fg
    }

    // =========================================================================
    // Page 2: Gentle Root Environment Card, Virtual Cam Hero & Engine Controls
    // =========================================================================

    private fun renderRootEnvironmentCard() {
        val probing = tabProbePolicy.rootProbeInFlight
        val probed = tabProbePolicy.rootProbed || serviceRunning
        val recam = if (serviceRunning) lastSnapshot.recamStatus else probedRecamStatus
        val lsposedActive = ModuleStatus.isModuleActive()

        binding.btnDetectRootEnv.isEnabled = !probing
        binding.btnDetectRootEnv.setText(if (probing) R.string.env_detecting else R.string.btn_detect_env)

        // LSPosed badge (pure in-process check, zero su cost)
        binding.tvEnvLsposedBadge.setText(
            if (lsposedActive) R.string.env_lsposed_active else R.string.env_lsposed_inactive,
        )
        applyPillColors(
            binding.tvEnvLsposedBadge,
            if (lsposedActive) StatusTone.ACTIVE else StatusTone.NEUTRAL,
        )

        if (probing) {
            binding.tvEnvRootBadge.setText(R.string.env_detecting)
            applyPillColors(binding.tvEnvRootBadge, StatusTone.WAITING)
            binding.tvEnvRecamBadge.setText(R.string.env_detecting)
            applyPillColors(binding.tvEnvRecamBadge, StatusTone.WAITING)
            binding.tvRootGentleGuide.setText(R.string.env_gentle_guide_probing)
            binding.tvRootGentleGuide.visibility = View.VISIBLE
            return
        }

        if (!probed) {
            binding.tvEnvRootBadge.setText(R.string.env_not_probed)
            applyPillColors(binding.tvEnvRootBadge, StatusTone.NEUTRAL)
            binding.tvEnvRecamBadge.setText(R.string.env_not_probed)
            applyPillColors(binding.tvEnvRecamBadge, StatusTone.NEUTRAL)
            binding.tvRootGentleGuide.visibility = View.GONE
            return
        }

        // Root status
        val rootOk = recam.rootAvailable
        binding.tvEnvRootBadge.setText(if (rootOk) R.string.env_root_ok else R.string.env_root_missing)
        applyPillColors(
            binding.tvEnvRootBadge,
            if (rootOk) StatusTone.ACTIVE else StatusTone.NEUTRAL,
        )

        // ReCam injection status
        when {
            !recam.errorMessage.isNullOrBlank() -> {
                binding.tvEnvRecamBadge.setText(R.string.env_recam_error)
                applyPillColors(binding.tvEnvRecamBadge, StatusTone.WAITING)
            }

            recam.active && recam.hooksInstalled > 0 && recam.feederRunning -> {
                binding.tvEnvRecamBadge.text = getString(R.string.env_recam_running, recam.hooksInstalled)
                applyPillColors(binding.tvEnvRecamBadge, StatusTone.ACTIVE)
            }

            rootOk -> {
                binding.tvEnvRecamBadge.setText(R.string.env_recam_ready)
                applyPillColors(binding.tvEnvRecamBadge, StatusTone.WAITING)
            }

            else -> {
                binding.tvEnvRecamBadge.setText(R.string.env_recam_need_root)
                applyPillColors(binding.tvEnvRecamBadge, StatusTone.NEUTRAL)
            }
        }

        // Gentle guidance card when neither Root nor LSPosed is available (neutral tone, never red alarm)
        if (!rootOk && !lsposedActive) {
            binding.tvRootGentleGuide.setText(R.string.env_gentle_guide_no_root_no_lsposed)
            binding.tvRootGentleGuide.visibility = View.VISIBLE
        } else {
            binding.tvRootGentleGuide.visibility = View.GONE
        }
    }

    private fun bindConfigToUi(cfg: VirtualCamConfig) {
        suppressControlCallbacks = true
        try {
            binding.toggleGroupEngine.check(
                if (cfg.engine == VirtualCamEngine.SYSTEM_RECAM) {
                    R.id.btnEngineRecam
                } else {
                    R.id.btnEngineLsposed
                },
            )
            binding.tvEngineDesc.setText(
                if (cfg.engine == VirtualCamEngine.SYSTEM_RECAM) {
                    R.string.desc_engine_recam
                } else {
                    R.string.desc_engine_lsposed
                },
            )

            val lensBtnId = when (cfg.lensFilter) {
                LensFilterMode.ALL -> R.id.btnLensAll
                LensFilterMode.FRONT_ONLY -> R.id.btnLensFront
                LensFilterMode.BACK_ONLY -> R.id.btnLensBack
            }
            binding.toggleGroupLensFilter.check(lensBtnId)

            binding.switchVirtualCamEnabled.isChecked = cfg.enabled
            binding.switchHapticSyncEnabled.isChecked = cfg.hapticSyncEnabled
            binding.switchMirror.isChecked = cfg.mirrorHorizontal
            binding.etPort.setText(cfg.listenPort.toString())

            val rotBtnId = when (cfg.rotationOverrideDegrees) {
                0 -> R.id.btnRot0
                90 -> R.id.btnRot90
                180 -> R.id.btnRot180
                270 -> R.id.btnRot270
                else -> R.id.btnRotAuto
            }
            binding.toggleGroupRotation.check(rotBtnId)

            updateHeaderAndBadges(cfg)
            applyEngineAdaptiveUi(cfg.engine)
        } finally {
            suppressControlCallbacks = false
        }
    }

    private fun applyEngineAdaptiveUi(engine: VirtualCamEngine) {
        val policy = VirtualCamUiPolicy.resolve(
            engine = engine,
            hasLivePreviewFrame = hasLivePreviewFrame,
        )

        // 1. Haptic sync switch: disabled & dimmed in LSPosed mode
        binding.switchHapticSyncEnabled.isEnabled = policy.hapticSwitchEnabled
        binding.rowHapticSync.alpha = if (policy.hapticSwitchEnabled) 1.0f else 0.52f
        binding.tvHapticSyncDesc.setText(
            if (policy.hapticOnlyRecamHintVisible) {
                R.string.desc_haptic_sync_recam_only
            } else {
                R.string.desc_haptic_sync_enabled
            },
        )
        updateHapticStatusPill(
            enabled = currentConfig.hapticSyncEnabled,
            supportedByEngine = policy.hapticSwitchEnabled,
        )

        // 2. Live preview card: collapse/hide in ReCam mode unless a real local preview frame exists
        binding.cardLivePreview.visibility = if (policy.previewCardVisible) View.VISIBLE else View.GONE
        updatePreviewVisibilityFlag()
    }

    private fun updatePreviewVisibilityFlag() {
        val onRootTab = tabProbePolicy.currentTab == MainTab.ROOT_ENHANCE
        val policy = VirtualCamUiPolicy.resolve(
            engine = currentConfig.engine,
            hasLivePreviewFrame = hasLivePreviewFrame,
        )
        ServiceStateBus.previewVisible = ServiceStateBus.uiForeground && onRootTab && policy.previewCardVisible
    }

    private fun updateHeaderAndBadges(cfg: VirtualCamConfig) {
        val engineShort = getString(
            if (cfg.engine == VirtualCamEngine.SYSTEM_RECAM) R.string.engine_short_recam
            else R.string.engine_short_lsposed,
        )
        updateToolbarSubtitle()
        binding.tvHeroEngineChip.text = engineShort
        binding.tvHeroEngineChip.backgroundTintList = ColorStateList.valueOf(
            resolveThemeColor(com.google.android.material.R.attr.colorSecondaryContainer),
        )
        binding.tvHeroPortChip.text = getString(R.string.hero_port_badge, cfg.listenPort)
        binding.tvHeroPortChip.backgroundTintList = ColorStateList.valueOf(
            resolveThemeColor(com.google.android.material.R.attr.colorSurfaceContainerHigh),
        )
    }

    private fun updateHapticStatusPill(enabled: Boolean, supportedByEngine: Boolean) {
        if (!supportedByEngine) {
            binding.tvHapticStatusPill.setText(R.string.haptic_state_recam_only)
            applyPillColors(binding.tvHapticStatusPill, StatusTone.NEUTRAL)
            return
        }
        binding.tvHapticStatusPill.setText(
            if (enabled) R.string.haptic_state_on else R.string.haptic_state_off,
        )
        applyPillColors(
            binding.tvHapticStatusPill,
            if (enabled) StatusTone.ACTIVE else StatusTone.NEUTRAL,
        )
    }

    private fun setupListeners() {
        // Bottom navigation tabs
        binding.bottomNavigation.setOnItemSelectedListener { item ->
            when (item.itemId) {
                R.id.nav_companion -> {
                    selectTab(MainTab.COMPANION, syncBottomNav = false)
                    true
                }

                R.id.nav_root_enhance -> {
                    selectTab(MainTab.ROOT_ENHANCE, syncBottomNav = false)
                    true
                }

                else -> false
            }
        }

        // Shared toolbar Refresh button (respects strict Root-free guarantee on Page 1!)
        binding.btnToolbarRefresh.setOnClickListener {
            refreshCompanionHero()
            refreshCompanionChecklist()
            if (tabProbePolicy.currentTab == MainTab.ROOT_ENHANCE) {
                refreshLocalEndpoints()
                if (tabProbePolicy.onExplicitRefresh(virtualCamRunning = serviceRunning)) {
                    probeRecamStatusAsync()
                } else {
                    renderRootEnvironmentCard()
                }
            }
            renderDiagnosticsIfExpanded()
        }

        // Page 1: Companion service toggle
        binding.btnToggleCompanionService.setOnClickListener {
            if (CompanionBridge.isServiceRunning()) {
                CompanionBridge.stopService(this)
                Toast.makeText(this, R.string.companion_stopped_toast, Toast.LENGTH_SHORT).show()
                refreshCompanionHero()
                renderDiagnosticsIfExpanded()
            } else {
                startCompanionWithPermissionCheck()
            }
        }

        // Page 1: 4-item root-free permission & environment checklist clicks
        binding.rowCheckNotif.setOnClickListener {
            onChecklistNotificationRowClicked()
        }

        binding.rowCheckListener.setOnClickListener {
            openNotificationListenerSettings()
        }

        binding.rowCheckBattery.setOnClickListener {
            openBatteryOptimizationWhitelist()
        }

        binding.rowCheckAdb.setOnClickListener {
            openDeveloperOptionsSettings()
        }

        // Page 1: Collapsible guide & full diagnostics
        binding.rowToggleCompanionDiag.setOnClickListener {
            companionDiagnosticsExpanded = !companionDiagnosticsExpanded
            binding.panelCompanionDiag.visibility = if (companionDiagnosticsExpanded) View.VISIBLE else View.GONE
            binding.tvToggleCompanionDiag.setText(
                if (companionDiagnosticsExpanded) {
                    R.string.collapse_companion_guide_and_diag
                } else {
                    R.string.expand_companion_guide_and_diag
                },
            )
            binding.ivExpandCompanionDiag.animate()
                .rotation(if (companionDiagnosticsExpanded) 180f else 0f)
                .setDuration(180L)
                .start()
            renderDiagnosticsIfExpanded()
        }

        binding.btnCopyCompanionDiagnostics.setOnClickListener {
            copyDiagnosticsToClipboard()
        }

        // Page 2: Detect Environment button
        binding.btnDetectRootEnv.setOnClickListener {
            if (tabProbePolicy.onDetectEnvironmentClicked()) {
                probeRecamStatusAsync()
            }
        }

        // Page 2: Virtual camera receiver toggle
        binding.btnToggleService.setOnClickListener {
            if (serviceRunning) {
                RemoteCamForegroundService.stop(this)
            } else {
                startReceiverWithPermissionCheck()
            }
        }

        binding.btnRefreshIps.setOnClickListener {
            refreshLocalEndpoints()
            if (tabProbePolicy.onExplicitRefresh(virtualCamRunning = serviceRunning)) {
                probeRecamStatusAsync()
            }
        }

        binding.toggleGroupEngine.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (suppressControlCallbacks || !isChecked) return@addOnButtonCheckedListener
            val engine = if (checkedId == R.id.btnEngineLsposed) {
                VirtualCamEngine.LSPOSED
            } else {
                VirtualCamEngine.SYSTEM_RECAM
            }
            if (engine == currentConfig.engine) return@addOnButtonCheckedListener

            binding.tvEngineDesc.setText(
                if (engine == VirtualCamEngine.SYSTEM_RECAM) {
                    R.string.desc_engine_recam
                } else {
                    R.string.desc_engine_lsposed
                },
            )

            updateConfig(currentConfig.copy(engine = engine))
            updateHeaderAndBadges(currentConfig)
            applyEngineAdaptiveUi(engine)
            renderEngineBanner(lastSnapshot.copy(config = currentConfig))
            renderRootEnvironmentCard()
            renderDiagnosticsIfExpanded()

            if (serviceRunning) {
                RemoteCamForegroundService.restart(this)
                val label = getString(
                    if (engine == VirtualCamEngine.SYSTEM_RECAM) R.string.engine_short_recam
                    else R.string.engine_short_lsposed,
                )
                Toast.makeText(
                    this,
                    getString(R.string.engine_switched_restarting_toast, label),
                    Toast.LENGTH_SHORT,
                ).show()
            } else if (engine == VirtualCamEngine.SYSTEM_RECAM && tabProbePolicy.onDetectEnvironmentClicked()) {
                probeRecamStatusAsync()
            }
        }

        binding.toggleGroupLensFilter.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (suppressControlCallbacks || !isChecked) return@addOnButtonCheckedListener
            val filter = when (checkedId) {
                R.id.btnLensFront -> LensFilterMode.FRONT_ONLY
                R.id.btnLensBack -> LensFilterMode.BACK_ONLY
                else -> LensFilterMode.ALL
            }
            if (filter == currentConfig.lensFilter) return@addOnButtonCheckedListener

            updateConfig(currentConfig.copy(lensFilter = filter))
            renderDiagnosticsIfExpanded()
            if (serviceRunning) {
                Toast.makeText(
                    this,
                    getString(R.string.lens_filter_applied_toast, localizedLensName(filter)),
                    Toast.LENGTH_SHORT,
                ).show()
            }
        }

        binding.switchVirtualCamEnabled.setOnCheckedChangeListener { _, isChecked ->
            if (suppressControlCallbacks) return@setOnCheckedChangeListener
            updateConfig(currentConfig.copy(enabled = isChecked))
            renderDiagnosticsIfExpanded()
        }

        binding.switchHapticSyncEnabled.setOnCheckedChangeListener { _, isChecked ->
            if (suppressControlCallbacks) return@setOnCheckedChangeListener
            if (currentConfig.engine != VirtualCamEngine.SYSTEM_RECAM) return@setOnCheckedChangeListener
            updateConfig(currentConfig.copy(hapticSyncEnabled = isChecked))
            updateHapticStatusPill(enabled = isChecked, supportedByEngine = true)
            renderDiagnosticsIfExpanded()
            if (serviceRunning) {
                Toast.makeText(
                    this,
                    if (isChecked) R.string.haptic_sync_enabled_toast else R.string.haptic_sync_disabled_toast,
                    Toast.LENGTH_SHORT,
                ).show()
            }
        }

        binding.switchMirror.setOnCheckedChangeListener { _, isChecked ->
            if (suppressControlCallbacks) return@setOnCheckedChangeListener
            updateConfig(currentConfig.copy(mirrorHorizontal = isChecked))
        }

        binding.toggleGroupRotation.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (suppressControlCallbacks || !isChecked) return@addOnButtonCheckedListener
            val rot = when (checkedId) {
                R.id.btnRot0 -> 0
                R.id.btnRot90 -> 90
                R.id.btnRot180 -> 180
                R.id.btnRot270 -> 270
                else -> VirtualCamConfig.ROTATION_AUTO
            }
            if (rot == currentConfig.rotationOverrideDegrees) return@addOnButtonCheckedListener
            updateConfig(currentConfig.copy(rotationOverrideDegrees = rot))
        }

        binding.btnApplyPort.setOnClickListener {
            val parsed = binding.etPort.text?.toString()?.trim()?.toIntOrNull()
            if (parsed == null || parsed !in 1024..65535) {
                Toast.makeText(this, R.string.invalid_port_toast, Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            val changed = parsed != currentConfig.listenPort
            updateConfig(currentConfig.copy(listenPort = parsed))
            updateHeaderAndBadges(currentConfig)
            refreshLocalEndpoints()
            renderConnectedDevices(lastSnapshot.copy(listenPort = parsed, config = currentConfig))
            renderDiagnosticsIfExpanded()
            if (changed && serviceRunning) {
                RemoteCamForegroundService.restart(this)
                Toast.makeText(this, getString(R.string.port_restarted_toast, parsed), Toast.LENGTH_SHORT).show()
            } else {
                Toast.makeText(this, getString(R.string.port_applied_toast, parsed), Toast.LENGTH_SHORT).show()
            }
        }

        // Page 2: Collapsible guide & full diagnostics
        binding.rowToggleRootDiag.setOnClickListener {
            rootDiagnosticsExpanded = !rootDiagnosticsExpanded
            binding.panelRootDiag.visibility = if (rootDiagnosticsExpanded) View.VISIBLE else View.GONE
            binding.tvToggleRootDiag.setText(
                if (rootDiagnosticsExpanded) {
                    R.string.collapse_root_guide_and_diag
                } else {
                    R.string.expand_root_guide_and_diag
                },
            )
            binding.ivExpandRootDiag.animate()
                .rotation(if (rootDiagnosticsExpanded) 180f else 0f)
                .setDuration(180L)
                .start()
            renderDiagnosticsIfExpanded()
        }

        binding.btnCopyRootDiagnostics.setOnClickListener {
            copyDiagnosticsToClipboard()
        }
    }

    // =========================================================================
    // Permissions & System Settings Navigation (Safe Fallbacks)
    // =========================================================================

    private fun onChecklistNotificationRowClicked() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !isNotificationPermissionGranted()) {
            val shouldExplain = ActivityCompat.shouldShowRequestPermissionRationale(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            )
            if (!hasPromptedNotifPermissionOnce || shouldExplain) {
                requestNotifPermissionOnly.launch(Manifest.permission.POST_NOTIFICATIONS)
                return
            }
        }
        openAppNotificationSettings()
    }

    private fun openAppNotificationSettings() {
        val primary = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        }
        val launched = runCatching {
            startActivity(primary)
            true
        }.getOrDefault(false) || runCatching {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
            )
            true
        }.getOrDefault(false)

        if (!launched) {
            Toast.makeText(this, R.string.notif_settings_unavailable_toast, Toast.LENGTH_SHORT).show()
        }
    }

    @SuppressLint("BatteryLife")
    private fun openBatteryOptimizationWhitelist() {
        val launched = if (!isIgnoringBatteryOptimizations()) {
            runCatching {
                val requestIntent = Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName"),
                )
                startActivity(requestIntent)
                true
            }.getOrDefault(false) || launchBatterySettingsListFallback()
        } else {
            launchBatterySettingsListFallback()
        }
        if (!launched) {
            Toast.makeText(this, R.string.battery_settings_unavailable_toast, Toast.LENGTH_SHORT).show()
        }
    }

    private fun launchBatterySettingsListFallback(): Boolean {
        return runCatching {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            true
        }.getOrDefault(false) || runCatching {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
            )
            true
        }.getOrDefault(false)
    }

    private fun openNotificationListenerSettings() {
        val launched = runCatching {
            startActivity(CompanionBridge.buildNotificationListenerSettingsIntent())
            true
        }.getOrDefault(false) || runCatching {
            startActivity(Intent(Settings.ACTION_SETTINGS))
            true
        }.getOrDefault(false)
        if (!launched) {
            Toast.makeText(this, R.string.notif_listener_settings_unavailable_toast, Toast.LENGTH_SHORT).show()
        }
    }

    private fun openDeveloperOptionsSettings() {
        val launched = runCatching {
            startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS))
            true
        }.getOrDefault(false) || runCatching {
            startActivity(Intent(Settings.ACTION_SETTINGS))
            true
        }.getOrDefault(false)
        if (!launched) {
            Toast.makeText(this, R.string.dev_settings_unavailable_toast, Toast.LENGTH_SHORT).show()
        }
    }

    private fun startReceiverWithPermissionCheck() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !isNotificationPermissionGranted()) {
            val shouldExplain = ActivityCompat.shouldShowRequestPermissionRationale(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            )
            if (hasPromptedNotifPermissionOnce && !shouldExplain) {
                showNotificationSettingsFallbackDialog(
                    onContinueStart = { RemoteCamForegroundService.start(this) },
                )
                return
            }
            MaterialAlertDialogBuilder(this)
                .setTitle(R.string.notif_permission_title)
                .setMessage(R.string.notif_permission_message)
                .setPositiveButton(R.string.notif_permission_allow) { _, _ ->
                    requestNotifPermissionAndStartVirtualCam.launch(Manifest.permission.POST_NOTIFICATIONS)
                }
                .setNegativeButton(R.string.notif_permission_later) { _, _ ->
                    RemoteCamForegroundService.start(this)
                }
                .show()
            return
        }
        RemoteCamForegroundService.start(this)
    }

    private fun isNotificationPermissionGranted(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            runCatching {
                NotificationManagerCompat.from(this).areNotificationsEnabled()
            }.getOrDefault(true)
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        return runCatching {
            val pm = getSystemService(PowerManager::class.java)
            pm?.isIgnoringBatteryOptimizations(packageName) == true
        }.getOrDefault(false)
    }

    private fun updateConfig(newConfig: VirtualCamConfig) {
        currentConfig = newConfig
        ServiceStateBus.saveConfig(this, newConfig)
    }

    private fun observeServiceFlows() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                launch {
                    ServiceStateBus.status.collect { snap ->
                        lastSnapshot = snap
                        renderStatus(snap)
                    }
                }
                launch {
                    ServiceStateBus.previewBitmap.collect { bmp ->
                        val live = bmp != null && !bmp.isRecycled
                        hasLivePreviewFrame = live
                        if (live) {
                            binding.ivPreview.setImageBitmap(bmp)
                            binding.tvPreviewPlaceholder.visibility = View.GONE
                        } else {
                            binding.ivPreview.setImageDrawable(null)
                            binding.tvPreviewPlaceholder.visibility = View.VISIBLE
                        }
                        applyEngineAdaptiveUi(currentConfig.engine)
                    }
                }
            }
        }
    }

    private fun localizedCodecName(rawCodecName: String): String = when (rawCodecName) {
        "CONNECTED" -> getString(R.string.codec_connected)
        "NONE" -> getString(R.string.codec_none)
        "H.265" -> getString(R.string.codec_h265)
        else -> rawCodecName
    }

    private fun localizedLensName(mode: LensFilterMode): String = when (mode) {
        LensFilterMode.ALL -> getString(R.string.lens_all)
        LensFilterMode.FRONT_ONLY -> getString(R.string.lens_front)
        LensFilterMode.BACK_ONLY -> getString(R.string.lens_back)
    }

    private fun renderEngineBanner(snap: StreamStatusSnapshot) {
        val cfg = currentConfig
        if (cfg.engine == VirtualCamEngine.LSPOSED) {
            val active = ModuleStatus.isModuleActive()
            if (active) {
                setBannerStyle(getString(R.string.status_module_active), StatusTone.ACTIVE)
                binding.tvModuleStatus.visibility = View.VISIBLE
            } else {
                // Gentle neutral hint rather than alarming red banner
                setBannerStyle(getString(R.string.status_module_inactive), StatusTone.NEUTRAL)
                binding.tvModuleStatus.visibility = View.VISIBLE
            }
            binding.tvJpegWarning.visibility = View.GONE
            return
        }

        val recam = if (snap.serviceRunning) snap.recamStatus else probedRecamStatus
        if (snap.serviceRunning && recam.jpegFallbackWarning) {
            binding.tvJpegWarning.visibility = View.VISIBLE
            binding.tvJpegWarning.backgroundTintList =
                ColorStateList.valueOf(ContextCompat.getColor(this, R.color.status_waiting_bg))
            binding.tvJpegWarning.setTextColor(ContextCompat.getColor(this, R.color.status_waiting))
        } else {
            binding.tvJpegWarning.visibility = View.GONE
        }

        if (!snap.serviceRunning && !tabProbePolicy.rootProbed) {
            binding.tvModuleStatus.visibility = View.GONE
            return
        }

        binding.tvModuleStatus.visibility = View.VISIBLE
        when {
            !recam.errorMessage.isNullOrBlank() -> {
                setBannerStyle(
                    getString(R.string.status_recam_error, recam.errorMessage),
                    StatusTone.WAITING,
                )
            }

            snap.serviceRunning && recam.active && recam.hooksInstalled > 0 && recam.feederRunning -> {
                setBannerStyle(
                    getString(
                        R.string.status_recam_running,
                        recam.hooksInstalled,
                        localizedLensName(cfg.lensFilter),
                    ),
                    StatusTone.ACTIVE,
                )
            }

            snap.serviceRunning && !recam.rootAvailable && probedRecamStatus.rootAvailable -> {
                setBannerStyle(getString(R.string.status_recam_starting), StatusTone.WAITING)
            }

            !recam.rootAvailable -> {
                // Gentle neutral tone when Root is not granted (avoid alarming full red banner)
                setBannerStyle(getString(R.string.status_recam_no_root), StatusTone.NEUTRAL)
            }

            !snap.serviceRunning -> {
                setBannerStyle(getString(R.string.status_recam_ready_stopped), StatusTone.WAITING)
            }

            else -> {
                val yes = getString(R.string.state_yes)
                val no = getString(R.string.state_no)
                setBannerStyle(
                    getString(
                        R.string.status_recam_partial,
                        if (recam.rootAvailable) yes else no,
                        if (recam.active) yes else no,
                        recam.hooksInstalled,
                        if (recam.feederRunning) yes else no,
                    ),
                    StatusTone.WAITING,
                )
            }
        }
    }

    private fun setBannerStyle(text: String, tone: StatusTone) {
        val (bgRes, fgRes) = statusColors(tone)
        binding.tvModuleStatus.text = text
        binding.tvModuleStatus.setTextColor(ContextCompat.getColor(this, fgRes))
        binding.tvModuleStatus.backgroundTintList =
            ColorStateList.valueOf(ContextCompat.getColor(this, bgRes))
    }

    private fun renderStatus(snap: StreamStatusSnapshot) {
        serviceRunning = snap.serviceRunning
        val effectivePort = if (snap.serviceRunning) snap.listenPort else currentConfig.listenPort
        updateHeaderAndBadges(currentConfig.copy(listenPort = effectivePort))
        renderRootEnvironmentCard()
        renderEngineBanner(snap)
        renderConnectedDevices(snap)
        renderDiagnosticsIfExpanded()

        if (!snap.serviceRunning) {
            setHeroPill(getString(R.string.hero_pill_stopped), StatusTone.NEUTRAL)
            binding.tvServiceStatus.text = getString(R.string.status_service_stopped)
            binding.tvHeroSubtitle.text = getString(R.string.hero_subtitle_stopped)
            styleHeroActionButton(
                button = binding.btnToggleService,
                running = false,
                startTextRes = R.string.btn_start_service,
                stopTextRes = R.string.btn_stop_service,
            )
            binding.tvStreamMetrics.visibility = View.GONE
            binding.tvCodecBadge.visibility = View.GONE
            binding.tvPreviewOverlay.visibility = View.GONE
            binding.tvPreviewPlaceholder.setText(R.string.preview_placeholder)
            return
        }

        styleHeroActionButton(
            button = binding.btnToggleService,
            running = true,
            startTextRes = R.string.btn_start_service,
            stopTextRes = R.string.btn_stop_service,
        )
        if (snap.streamActive) {
            val codecLabel = localizedCodecName(snap.codecName)
            val peer = snap.clientAddress ?: "iPhone"
            setHeroPill(getString(R.string.hero_pill_streaming), StatusTone.ACTIVE)
            binding.tvServiceStatus.text = getString(R.string.status_service_streaming, peer)
            binding.tvHeroSubtitle.text = getString(R.string.hero_subtitle_streaming, peer)

            val bitrateText = snap.formattedBitrate()
            val metricsText = if (bitrateText != null) {
                getString(
                    R.string.stream_metrics_with_bitrate_format,
                    codecLabel,
                    snap.width,
                    snap.height,
                    snap.fps,
                    bitrateText,
                )
            } else {
                getString(
                    R.string.stream_metrics_format,
                    codecLabel,
                    snap.width,
                    snap.height,
                    snap.fps,
                )
            }
            binding.tvStreamMetrics.text = metricsText
            binding.tvStreamMetrics.backgroundTintList = ColorStateList.valueOf(
                resolveThemeColor(com.google.android.material.R.attr.colorPrimaryContainer),
            )
            binding.tvStreamMetrics.visibility = View.VISIBLE

            binding.tvCodecBadge.text = codecLabel
            applyPillColors(binding.tvCodecBadge, StatusTone.ACTIVE)
            binding.tvCodecBadge.visibility = View.VISIBLE

            binding.tvPreviewOverlay.text = metricsText
            binding.tvPreviewOverlay.visibility = View.VISIBLE
            if (snap.config.engine == VirtualCamEngine.SYSTEM_RECAM) {
                val placeholderRes = if (snap.codecName == "RAW NV12") {
                    R.string.preview_placeholder_recam_raw_streaming
                } else {
                    R.string.preview_placeholder_recam_streaming
                }
                binding.tvPreviewPlaceholder.setText(placeholderRes)
            }
        } else if (snap.clientConnected && !snap.config.enabled) {
            val peer = snap.clientAddress ?: "iPhone"
            setHeroPill(getString(R.string.hero_pill_connected_bypass), StatusTone.WAITING)
            binding.tvServiceStatus.text = getString(R.string.status_service_bypassed, peer)
            binding.tvHeroSubtitle.text = getString(R.string.hero_subtitle_bypassed, peer)
            binding.tvStreamMetrics.visibility = View.GONE
            binding.tvCodecBadge.visibility = View.GONE
            binding.tvPreviewOverlay.visibility = View.GONE
            binding.tvPreviewPlaceholder.setText(R.string.preview_placeholder)
        } else {
            val hasEngineError = snap.config.engine == VirtualCamEngine.SYSTEM_RECAM &&
                !snap.recamStatus.errorMessage.isNullOrBlank()
            setHeroPill(
                getString(if (hasEngineError) R.string.hero_pill_attention else R.string.hero_pill_listening),
                StatusTone.WAITING,
            )
            binding.tvServiceStatus.text = getString(R.string.status_service_waiting, effectivePort)
            binding.tvHeroSubtitle.text = getString(R.string.hero_subtitle_listening, effectivePort)
            binding.tvStreamMetrics.visibility = View.GONE
            binding.tvCodecBadge.visibility = View.GONE
            binding.tvPreviewOverlay.visibility = View.GONE
            binding.tvPreviewPlaceholder.setText(R.string.preview_placeholder)
        }
    }

    private fun setHeroPill(label: String, tone: StatusTone) {
        val (bgRes, fgRes) = statusColors(tone)
        val bgColor = ContextCompat.getColor(this, bgRes)
        val fgColor = ContextCompat.getColor(this, fgRes)
        binding.heroStatusPill.backgroundTintList = ColorStateList.valueOf(bgColor)
        binding.heroStatusDot.backgroundTintList = ColorStateList.valueOf(fgColor)
        binding.tvHeroStatusPill.text = label
        binding.tvHeroStatusPill.setTextColor(fgColor)
    }

    private fun styleHeroActionButton(
        button: MaterialButton,
        running: Boolean,
        startTextRes: Int,
        stopTextRes: Int,
    ) {
        if (running) {
            val bg = resolveThemeColor(com.google.android.material.R.attr.colorErrorContainer)
            val fg = resolveThemeColor(com.google.android.material.R.attr.colorOnErrorContainer)
            button.setText(stopTextRes)
            button.setIconResource(R.drawable.ic_m3_stop)
            button.backgroundTintList = ColorStateList.valueOf(bg)
            button.setTextColor(fg)
            button.iconTint = ColorStateList.valueOf(fg)
        } else {
            val bg = resolveThemeColor(androidx.appcompat.R.attr.colorPrimary)
            val fg = resolveThemeColor(com.google.android.material.R.attr.colorOnPrimary)
            button.setText(startTextRes)
            button.setIconResource(R.drawable.ic_m3_play)
            button.backgroundTintList = ColorStateList.valueOf(bg)
            button.setTextColor(fg)
            button.iconTint = ColorStateList.valueOf(fg)
        }
    }

    private fun renderConnectedDevices(snap: StreamStatusSnapshot) {
        val peers = DeviceCardPresentation.buildConnectedPeers(snap)
        val effectivePort = if (snap.serviceRunning) snap.listenPort else currentConfig.listenPort

        if (peers.isEmpty()) {
            binding.tvConnectedCountBadge.setText(R.string.connected_count_empty)
            applyPillColors(binding.tvConnectedCountBadge, StatusTone.NEUTRAL)
            binding.containerConnectedDevices.visibility = View.GONE
            binding.cardEmptyDevices.visibility = View.VISIBLE
            if (snap.serviceRunning) {
                binding.tvEmptyDevicesTitle.setText(R.string.empty_devices_running_title)
                binding.tvEmptyDevicesDesc.setText(R.string.empty_devices_running_desc)
            } else {
                binding.tvEmptyDevicesTitle.setText(R.string.empty_devices_stopped_title)
                binding.tvEmptyDevicesDesc.text = getString(R.string.empty_devices_stopped_desc, effectivePort)
            }
            if (lastRenderedPeers != emptyList<ConnectedPeerCardModel>()) {
                binding.containerConnectedDevices.removeAllViews()
                lastRenderedPeers = emptyList()
            }
            return
        }

        binding.tvConnectedCountBadge.text = getString(R.string.connected_count_format, peers.size)
        applyPillColors(binding.tvConnectedCountBadge, StatusTone.ACTIVE)
        binding.cardEmptyDevices.visibility = View.GONE
        binding.containerConnectedDevices.visibility = View.VISIBLE

        if (lastRenderedPeers == peers) return
        lastRenderedPeers = peers

        val container = binding.containerConnectedDevices
        container.removeAllViews()
        val inflater = LayoutInflater.from(this)
        val secondaryBg = resolveThemeColor(com.google.android.material.R.attr.colorSecondaryContainer)
        val neutralBg = resolveThemeColor(com.google.android.material.R.attr.colorSurfaceContainerHigh)
        val primaryContainer = resolveThemeColor(com.google.android.material.R.attr.colorPrimaryContainer)

        for (peer in peers) {
            val row = inflater.inflate(R.layout.item_connected_device, container, false)
            row.findViewById<View>(R.id.peerIconContainer).backgroundTintList =
                ColorStateList.valueOf(primaryContainer)
            row.findViewById<TextView>(R.id.tvPeerTitle).text = peer.title
            row.findViewById<TextView>(R.id.tvPeerAddress).text = peer.addressLabel
            val vendorModelTv = row.findViewById<TextView>(R.id.tvPeerVendorModel)
            val vendorModelParts = listOfNotNull(
                peer.manufacturer?.takeIf { it.isNotBlank() },
                peer.model?.takeIf { it.isNotBlank() },
            )
            if (vendorModelParts.isNotEmpty()) {
                vendorModelTv.visibility = View.VISIBLE
                vendorModelTv.text = vendorModelParts.joinToString(" · ")
            } else {
                vendorModelTv.visibility = View.GONE
            }
            row.findViewById<TextView>(R.id.tvPeerRole).text = peer.sessionRoleLabel

            val statusBadge = row.findViewById<TextView>(R.id.tvPeerStatusBadge)
            statusBadge.text = peer.statusBadge
            applyPillColors(statusBadge, peer.statusTone)

            val metricsRow = row.findViewById<View>(R.id.containerPeerMetrics)
            val streamTv = row.findViewById<TextView>(R.id.tvPeerStreamMetrics)
            val hapticTv = row.findViewById<TextView>(R.id.tvPeerHapticBadge)

            val hasStream = !peer.streamSummary.isNullOrBlank()
            val hasHaptic = !peer.hapticBadge.isNullOrBlank()
            metricsRow.visibility = if (hasStream || hasHaptic) View.VISIBLE else View.GONE

            if (hasStream) {
                streamTv.visibility = View.VISIBLE
                streamTv.text = peer.streamSummary
                streamTv.backgroundTintList = ColorStateList.valueOf(secondaryBg)
            } else {
                streamTv.visibility = View.GONE
            }

            if (hasHaptic) {
                hapticTv.visibility = View.VISIBLE
                hapticTv.text = peer.hapticBadge
                hapticTv.backgroundTintList = ColorStateList.valueOf(neutralBg)
                (hapticTv.layoutParams as? LinearLayout.LayoutParams)?.topMargin =
                    if (hasStream) dp(6) else 0
            } else {
                hapticTv.visibility = View.GONE
            }

            container.addView(row)
        }
    }

    private fun refreshLocalEndpoints() {
        val container = binding.containerEndpoints
        container.removeAllViews()
        val endpoints = NetworkUtils.listLocalIpv4Endpoints()
        cachedEndpoints = endpoints
        val port = currentConfig.listenPort

        if (endpoints.isEmpty()) {
            val emptyTv = TextView(this).apply {
                text = getString(R.string.no_ip_detected)
                setTextColor(resolveThemeColor(com.google.android.material.R.attr.colorOnSurfaceVariant))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                setPadding(0, dp(8), 0, dp(4))
            }
            container.addView(emptyTv)
            renderDiagnosticsIfExpanded()
            return
        }

        val inflater = LayoutInflater.from(this)
        for (ep in endpoints) {
            val row = inflater.inflate(R.layout.item_endpoint_row, container, false)
            val addrStr = "${ep.ipAddress}:$port"
            row.findViewById<TextView>(R.id.tvEndpointAddress).text = addrStr
            row.findViewById<TextView>(R.id.tvEndpointLabel).text = "${ep.label} · ${ep.interfaceName}"
            row.findViewById<MaterialButton>(R.id.btnCopyEndpoint).setOnClickListener {
                val cm = getSystemService(ClipboardManager::class.java)
                cm?.setPrimaryClip(ClipData.newPlainText(getString(R.string.clipboard_label_endpoint), addrStr))
                Toast.makeText(this, getString(R.string.copied_toast, addrStr), Toast.LENGTH_SHORT).show()
            }
            container.addView(row)
        }
        renderDiagnosticsIfExpanded()
    }

    private fun copyDiagnosticsToClipboard() {
        val diag = buildDiagnosticsText()
        val cm = getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText(getString(R.string.clipboard_label_diagnostics), diag))
        Toast.makeText(this, R.string.diagnostics_copied_toast, Toast.LENGTH_SHORT).show()
    }

    private fun renderDiagnosticsIfExpanded() {
        if (!companionDiagnosticsExpanded && !rootDiagnosticsExpanded) return
        val diag = buildDiagnosticsText()
        if (companionDiagnosticsExpanded) {
            binding.tvCompanionDiagnosticsContent.text = diag
        }
        if (rootDiagnosticsExpanded) {
            binding.tvRootDiagnosticsContent.text = diag
        }
    }

    private fun buildDiagnosticsText(): String {
        val companionState = CompanionBridge.getConnectionState()
        return DeviceCardPresentation.buildDiagnosticsSummary(
            deviceInfo = localDeviceInfo,
            snapshot = lastSnapshot.copy(config = currentConfig),
            probedRecam = probedRecamStatus,
            endpoints = cachedEndpoints,
            notificationsGranted = isNotificationPermissionGranted(),
            ignoringBatteryOptimizations = isIgnoringBatteryOptimizations(),
            companionRunning = companionState.running,
            notificationListenerGranted = CompanionBridge.isNotificationAccessGranted(this),
            appPackageName = BuildConfig.APPLICATION_ID,
            appVersionLabel = "v${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            companionActiveClients = companionState.activeClientCount,
            companionActiveSubscribers = companionState.activeSubscriberCount,
            adbDebugState = cachedAdbDebugState,
            rootProbed = tabProbePolicy.rootProbed,
            lsposedActive = ModuleStatus.isModuleActive(),
        )
    }

    private fun applyPillColors(view: TextView, tone: StatusTone) {
        val (bgRes, fgRes) = statusColors(tone)
        view.backgroundTintList = ColorStateList.valueOf(ContextCompat.getColor(this, bgRes))
        view.setTextColor(ContextCompat.getColor(this, fgRes))
    }

    private fun statusColors(tone: StatusTone): Pair<Int, Int> = when (tone) {
        StatusTone.ACTIVE -> R.color.status_active_bg to R.color.status_active
        StatusTone.WAITING -> R.color.status_waiting_bg to R.color.status_waiting
        StatusTone.INACTIVE -> R.color.status_inactive_bg to R.color.status_inactive
        StatusTone.NEUTRAL -> R.color.status_neutral_bg to R.color.status_neutral
    }

    private fun resolveThemeColor(@AttrRes attrRes: Int): Int {
        val tv = TypedValue()
        theme.resolveAttribute(attrRes, tv, true)
        return if (tv.resourceId != 0) {
            ContextCompat.getColor(this, tv.resourceId)
        } else {
            tv.data
        }
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value.toFloat(), resources.displayMetrics).toInt()
}

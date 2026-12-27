//
//  NativeMultiWindowVirtualAppTests.swift
//  Scrcpy Remote Tests
//
//  Comprehensive physical-device unit tests for the SDL-free Native Multi-Window
//  Virtual App Engine & iPadOS Drag-to-Create Window experience:
//  1. ADB local daemon socket protocol encoding & status parsing.
//  2. scrcpy v4.0 server launch command builder & virtual display ID log extraction.
//  3. scrcpy v4.0 stream protocol header parsing (64B device meta, 4B codec id,
//     12B session packet with MSB=1, 12B media packet with config/keyframe/PTS).
//  4. Exact scrcpy v4.0 control message binary serialization (`control_msg.c` parity):
//     INJECT_KEYCODE, INJECT_TEXT, INJECT_TOUCH_EVENT, INJECT_SCROLL_EVENT,
//     BACK_OR_SCREEN_ON, SET_CLIPBOARD, ROTATE_DEVICE, START_APP, RESET_VIDEO, RESIZE_DISPLAY.
//  5. Annex-B -> AVCC/HVCC NAL extraction, length-prefixed packing, real H.264
//     `CMVideoFormatDescription` creation, and low-latency `CMSampleBuffer` assembly.
//  6. Multi-instance `scid` & port isolation allocator (zero collisions across concurrent windows).
//  7. `VirtualAppWindowPayload` + `NSUserActivity` drag-and-drop serialization & `Info.plist` checks.
//  8. Multi-touch viewport coordinate mapping & debounced resize threshold checks.
//

import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Scrcpy_Remote

@Suite(.serialized)
struct NativeMultiWindowVirtualAppTests {

    // MARK: - 1. ADB Local Daemon Protocol

    @Test func adbSocketProtocol_encodesHexLengthPrefixCorrectly() {
        let cmd = "host:transport:192.168.1.50:5555"
        let encoded = ADBSocketProtocol.encodeCommand(cmd)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text == "0020host:transport:192.168.1.50:5555")
    }

    @Test func adbSocketProtocol_parsesOkayAndFailStatuses() {
        #expect(ADBSocketProtocol.parseStatus(from: Data("OKAY".utf8)) == .okay)

        let failPayload = Data("FAIL0010device not found".utf8)
        #expect(ADBSocketProtocol.parseStatus(from: failPayload) == .fail("device not found"))

        #expect(ADBSocketProtocol.parseStatus(from: Data("OK".utf8)) == nil)
    }

    // MARK: - 2. scrcpy v5.2 Server Command Builder & Display ID Log Parser

    @Test func serverCommandBuilder_buildsSafeConcurrentV52Command() {
        let spec = VirtualDisplaySpec(width: 1120, height: 1488, dpi: 220)
        let config = ScrcpyV4ServerLaunchConfig(
            scid: 0x0A1B2C3D,
            displaySpec: spec,
            videoCodec: .h265,
            videoBitRate: 8_000_000,
            maxFPS: 60,
            vdDestroyContent: false,
            keepActive: true
        )

        let cmd = config.buildShellCommand()
        #expect(cmd.contains("CLASSPATH=/data/local/tmp/scrcpy-server-v52.jar"))
        #expect(cmd.contains("com.genymobile.scrcpy.Server 5.2"))
        #expect(cmd.contains("scid=0a1b2c3d"))
        #expect(cmd.contains("video=true"))
        #expect(cmd.contains("audio=false"))
        #expect(cmd.contains("control=true"))
        #expect(cmd.contains("tunnel_forward=true"))
        #expect(cmd.contains("new_display=1120x1488/220"))
        #expect(cmd.contains("flex_display=true"))
        #expect(cmd.contains("display_ime_policy=hide"))
        #expect(cmd.contains("vd_destroy_content=false"))
        #expect(cmd.contains("vd_system_decorations=false"))
        #expect(!cmd.contains("vd_desktop_mode=true"))
        #expect(cmd.contains("vd_name=scrcpy_0a1b2c3d"))
        #expect(cmd.contains("power_on=false"))
        #expect(cmd.contains("cleanup=false"))
        #expect(cmd.contains("video_codec=h265"))
        #expect(cmd.contains("video_bit_rate=8000000"))
        #expect(cmd.contains("max_fps=60"))
        #expect(cmd.contains("keep_active=true"))
    }

    @Test func serverCommandBuilder_enforcesV52CompatFlagsAndDesktopModeGuard() {
        let spec = VirtualDisplaySpec(width: 960, height: 1280, dpi: 220)

        // 1. Desktop mode MUST be suppressed when vd_system_decorations is false (v5.2 assertion guard)
        let guarded = ScrcpyV4ServerLaunchConfig(
            scid: 0x0000_0042,
            displaySpec: spec,
            vdDestroyContent: true,
            vdSystemDecorations: false,
            vdDesktopMode: true,
            flexDisplay: false,
            ignoreVideoEncoderConstraints: true,
            vdName: "Win Alpha$1"
        )
        let guardedCmd = guarded.buildShellCommand()
        #expect(guardedCmd.contains("vd_destroy_content=true"))
        #expect(guardedCmd.contains("vd_system_decorations=false"))
        #expect(!guardedCmd.contains("vd_desktop_mode=true"))
        #expect(!guardedCmd.contains("flex_display=true"))
        #expect(guardedCmd.contains("ignore_video_encoder_constraints=true"))
        #expect(guardedCmd.contains("vd_name=WinAlpha1"))

        // 2. Desktop mode IS emitted when vd_system_decorations is explicitly true
        let desktop = ScrcpyV4ServerLaunchConfig(
            scid: 0x0000_0043,
            displaySpec: spec,
            vdSystemDecorations: true,
            vdDesktopMode: true,
            vdName: "scrcpy_desk-01"
        )
        let desktopCmd = desktop.buildShellCommand()
        #expect(desktopCmd.contains("vd_system_decorations=true"))
        #expect(desktopCmd.contains("vd_desktop_mode=true"))
        #expect(desktopCmd.contains("vd_name=scrcpy_desk-01"))

        // 3. Both v5.2 and legacy v4.0 server binaries are bundled cleanly
        #expect(Bundle.main.path(forResource: ScrcpyV4ServerLaunchConfig.bundledResourceName, ofType: "") != nil)
        #expect(Bundle.main.path(forResource: ScrcpyV4ServerLaunchConfig.legacyBundledResourceName, ofType: "") != nil)
    }

    @Test func serverLogParser_extractsVirtualDisplayId() {
        let logLine = "[server] INFO: New display: 1200x1600/220 (id=7)"
        #expect(ScrcpyV4ServerLaunchConfig.parseVirtualDisplayId(fromServerLogLine: logLine) == "7")
        #expect(ScrcpyV4ServerLaunchConfig.parseVirtualDisplayId(fromServerLogLine: "[server] INFO: Device: OnePlus 13T") == nil)
    }

    // MARK: - 3. scrcpy v4.0 Video Stream Framing Parser

    @Test func streamParser_decodesDeviceNameMeta() {
        var meta = Data(repeating: 0, count: 64)
        let nameBytes = Array("OnePlus 13T".utf8)
        meta.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        #expect(ScrcpyV4StreamParser.parseDeviceName(from: meta) == "OnePlus 13T")
        #expect(ScrcpyV4StreamParser.parseDeviceName(from: Data(repeating: 0, count: 16)) == nil)
    }

    @Test func streamParser_decodesCodecIdentifiers() {
        #expect(ScrcpyV4StreamParser.parseCodecId(from: Data([0x68, 0x32, 0x36, 0x34])) == .h264)
        #expect(ScrcpyV4StreamParser.parseCodecId(from: Data([0x68, 0x32, 0x36, 0x35])) == .h265)
        #expect(ScrcpyV4StreamParser.parseCodecId(from: Data([0x00, 0x61, 0x76, 0x31])) == .av1)
        #expect(ScrcpyV4StreamParser.parseCodecId(from: Data([0x00, 0x00, 0x00, 0x00])) == .disabled)
        #expect(ScrcpyV4StreamParser.parseCodecId(from: Data([0x00, 0x00, 0x00, 0x01])) == .configError)
    }

    @Test func streamParser_decodesV4SessionPacketHeader() {
        // MSB=1, client_resized=1, width=1280 (0x00000500), height=960 (0x000003C0)
        let header = Data([
            0x80, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x05, 0x00,
            0x00, 0x00, 0x03, 0xC0
        ])
        let parsed = ScrcpyV4StreamParser.parsePacketHeader(from: header)
        #expect(parsed == .session(width: 1280, height: 960, isClientResized: true))
    }

    @Test func streamParser_decodesV4ConfigAndKeyFrameMediaHeaders() {
        // Config packet: bit 62 set (0x40), packet size = 42 (0x2A)
        let configHeader = Data([
            0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x2A
        ])
        #expect(
            ScrcpyV4StreamParser.parsePacketHeader(from: configHeader)
                == .media(ptsUs: 0, isConfig: true, isKeyFrame: false, packetSize: 42)
        )

        // Keyframe media packet: bit 61 set (0x20), PTS = 0x0000_0000_0001_86A0 (100_000 us), size = 4096 (0x1000)
        let keyFrameHeader = Data([
            0x20, 0x00, 0x00, 0x00, 0x00, 0x01, 0x86, 0xA0,
            0x00, 0x00, 0x10, 0x00
        ])
        #expect(
            ScrcpyV4StreamParser.parsePacketHeader(from: keyFrameHeader)
                == .media(ptsUs: 100_000, isConfig: false, isKeyFrame: true, packetSize: 4096)
        )
    }

    // MARK: - 4. scrcpy v4.0 Control Message Binary Serialization (exact `control_msg.c` parity)

    @Test func controlEncoder_injectKeycodeExactBytes() {
        let data = ScrcpyV4ControlMessageEncoder.injectKeycode(
            action: .down,
            keycode: AndroidKeycode.home.rawValue,
            repeatCount: 0,
            metaState: 0
        )
        #expect(data.count == 14)
        #expect([UInt8](data) == [
            0x00, // SC_CONTROL_MSG_TYPE_INJECT_KEYCODE
            0x00, // ACTION_DOWN
            0x00, 0x00, 0x00, 0x03, // KEYCODE_HOME = 3
            0x00, 0x00, 0x00, 0x00, // repeat = 0
            0x00, 0x00, 0x00, 0x00  // metastate = 0
        ])
    }

    @Test func controlEncoder_injectTouchExact32Bytes() {
        let data = ScrcpyV4ControlMessageEncoder.injectTouch(
            action: .down,
            pointerId: 7,
            x: 540,
            y: 960,
            screenWidth: 1080,
            screenHeight: 1920,
            pressure: 1.0,
            actionButton: 0,
            buttons: 0
        )
        #expect(data.count == 32)
        #expect([UInt8](data) == [
            0x02, // SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
            0x00, // ACTION_DOWN
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07, // pointerId = 7
            0x00, 0x00, 0x02, 0x1C, // x = 540
            0x00, 0x00, 0x03, 0xC0, // y = 960
            0x04, 0x38,             // width = 1080
            0x07, 0x80,             // height = 1920
            0xFF, 0xFF,             // pressure = 1.0 -> u16fp 0xFFFF
            0x00, 0x00, 0x00, 0x00, // actionButton = 0
            0x00, 0x00, 0x00, 0x00  // buttons = 0
        ])
    }

    @Test func controlEncoder_injectScrollExact21Bytes() {
        let data = ScrcpyV4ControlMessageEncoder.injectScroll(
            x: 300,
            y: 400,
            screenWidth: 1200,
            screenHeight: 1600,
            hScroll: 0.0,
            vScroll: 16.0,
            buttons: 0
        )
        #expect(data.count == 21)
        #expect([UInt8](data) == [
            0x03,                   // SC_CONTROL_MSG_TYPE_INJECT_SCROLL_EVENT
            0x00, 0x00, 0x01, 0x2C, // x = 300
            0x00, 0x00, 0x01, 0x90, // y = 400
            0x04, 0xB0,             // width = 1200
            0x06, 0x40,             // height = 1600
            0x00, 0x00,             // hscroll = 0
            0x7F, 0xFF,             // vscroll = +16 -> norm +1.0 -> i16fp 0x7FFF
            0x00, 0x00, 0x00, 0x00  // buttons = 0
        ])
    }

    @Test func controlEncoder_resizeDisplayStartAppAndRotateExactBytes() {
        // RESIZE_DISPLAY = type 21 (0x15), 5 bytes total
        let resize = ScrcpyV4ControlMessageEncoder.resizeDisplay(width: 1280, height: 800)
        #expect([UInt8](resize) == [0x15, 0x05, 0x00, 0x03, 0x20])

        // START_APP = type 16 (0x10), 1-byte tiny length prefix + UTF-8 bytes
        let startApp = ScrcpyV4ControlMessageEncoder.startApp(name: "+com.tencent.mm")
        #expect(startApp[0] == 16)
        #expect(startApp[1] == 15)
        #expect(String(decoding: startApp.dropFirst(2), as: UTF8.self) == "+com.tencent.mm")

        // ROTATE_DEVICE = type 11 (0x0B), 1 byte
        #expect([UInt8](ScrcpyV4ControlMessageEncoder.rotateDevice()) == [0x0B])

        // RESET_VIDEO = type 17 (0x11), 1 byte
        #expect([UInt8](ScrcpyV4ControlMessageEncoder.resetVideo()) == [0x11])

        // BACK_OR_SCREEN_ON = type 4 (0x04), 2 bytes
        #expect([UInt8](ScrcpyV4ControlMessageEncoder.backOrScreenOn(action: .down)) == [0x04, 0x00])
    }

    @Test func controlEncoder_truncatesUTF8SafelyWithoutSplittingMultibyteChars() {
        // Each Chinese character is 3 UTF-8 bytes; truncating to 5 bytes should cleanly yield 1 char (3 bytes)
        let truncated = ScrcpyV4ControlMessageEncoder.truncatedUTF8("你好世界", maxBytes: 5)
        #expect(truncated.count == 3)
        #expect(String(data: truncated, encoding: .utf8) == "你")
    }

    // MARK: - 5. Annex-B -> AVCC Conversion & Real CMVideoFormatDescription / CMSampleBuffer

    @Test func annexBAssembler_extractsMixed3And4ByteStartCodesAndPacksAVCC() {
        let annexB = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E,
            0x00, 0x00, 0x01, 0x68, 0xCE, 0x38, 0x80
        ])
        let units = NativeAnnexBVideoAssembler.extractAnnexBNALUnits(from: annexB)
        #expect(units.count == 2)
        #expect([UInt8](units[0]) == [0x67, 0x42, 0x00, 0x1E])
        #expect([UInt8](units[1]) == [0x68, 0xCE, 0x38, 0x80])

        let avcc = NativeAnnexBVideoAssembler.packLengthPrefixedNALUnits(units)
        #expect([UInt8](avcc) == [
            0x00, 0x00, 0x00, 0x04, 0x67, 0x42, 0x00, 0x1E,
            0x00, 0x00, 0x00, 0x04, 0x68, 0xCE, 0x38, 0x80
        ])
    }

    @Test func annexBAssembler_createsValidH264FormatDescriptionAndSampleBuffer() {
        let assembler = NativeAnnexBVideoAssembler(codec: .h264)

        // Valid minimal H.264 Baseline Profile SPS (16x16) + PPS
        let validSPS: [UInt8] = [
            0x67, 0x42, 0xC0, 0x0A, 0xDA, 0x0F, 0x0A, 0x68, 0x40, 0x00, 0x00, 0x03, 0x00, 0x40, 0x00, 0x00, 0x0C, 0x83, 0xC4, 0x89, 0x65, 0x80
        ]
        let validPPS: [UInt8] = [0x68, 0xCE, 0x3C, 0x80]

        var configPacket = Data([0x00, 0x00, 0x00, 0x01])
        configPacket.append(contentsOf: validSPS)
        configPacket.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        configPacket.append(contentsOf: validPPS)

        let configResult = assembler.ingestPacket(configPacket, ptsUs: 0, isConfig: true, isKeyFrame: false)
        #expect(configResult == nil)
        #expect(assembler.formatDescription != nil)

        if let desc = assembler.formatDescription {
            #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_H264)
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            #expect(dims.width > 0 && dims.height > 0)
        }

        // Feed an IDR slice packet and verify CMSampleBuffer output with DisplayImmediately = true
        let idrPacket = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x00, 0x33])
        let sample = assembler.ingestPacket(idrPacket, ptsUs: 33_333, isConfig: false, isKeyFrame: true)
        #expect(sample != nil)

        if let sample {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            #expect(pts.value == 33_333 && pts.timescale == 1_000_000)

            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let displayImmediately = attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool
            #expect(displayImmediately == true)
            #expect(notSync == nil || notSync == false)
        }

        // Feed a non-IDR P-frame and verify NotSync attachment is marked true
        let pFramePacket = Data([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x22, 0x11])
        let pSample = assembler.ingestPacket(pFramePacket, ptsUs: 66_666, isConfig: false, isKeyFrame: false)
        #expect(pSample != nil)
        if let pSample {
            let attachments = CMSampleBufferGetSampleAttachmentsArray(pSample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool
            #expect(notSync == true)
        }
    }

    // MARK: - 6. Multi-Instance SCID & Port Isolation Allocator

    @Test func resourceAllocator_isolatesConcurrentSCIDsAndPorts() {
        let allocator = NativeVirtualAppResourceAllocator(portRange: 29100...29105)

        var scids = Set<UInt32>()
        for _ in 0..<24 {
            let id = allocator.allocateSCID()
            #expect(id > 0 && id <= 0x7FFF_FFFE)
            #expect(!scids.contains(id))
            scids.insert(id)
        }
        #expect(allocator.activeSCIDCount() == 24)

        let sockName = NativeVirtualAppResourceAllocator.socketName(forSCID: 0x000012AB)
        #expect(sockName == "scrcpy_000012ab")

        for id in scids {
            allocator.releaseSCID(id)
        }
        #expect(allocator.activeSCIDCount() == 0)

        // Port pool exhaustion & clean release/reuse
        var ports: [UInt16] = []
        while let p = allocator.allocatePort() {
            ports.append(p)
        }
        #expect(ports.count == 6)
        #expect(Set(ports).count == 6)
        #expect(allocator.allocatePort() == nil)

        allocator.releasePort(ports[2])
        #expect(allocator.allocatePort() == ports[2])
    }

    // MARK: - 7. Drag-to-Create Window Payload & NSUserActivity Round-Trip

    @Test func windowPayload_roundTripsThroughNSUserActivityAndPreservesUniqueness() {
        let sessionID = UUID()
        let original = VirtualAppWindowPayload(
            sessionID: sessionID,
            host: "192.168.1.88",
            port: "5555",
            packageName: "com.tencent.mm",
            appLabel: "WeChat · 微信",
            deviceDisplayName: "OnePlus 13T",
            useTailscale: false,
            forceStopBeforeStart: true
        )

        let activity = original.toUserActivity()
        #expect(activity.activityType == VirtualAppWindowPayload.activityType)
        #expect(activity.title == "WeChat · 微信 · OnePlus 13T")
        #expect(activity.targetContentIdentifier == original.targetContentIdentifier)

        let decoded = VirtualAppWindowPayload(userActivity: activity)
        #expect(decoded == original)

        // Fresh window instance produces distinct targetContentIdentifier so iPadOS spawns a separate window
        let secondWindow = original.withFreshWindowInstance()
        #expect(secondWindow.windowInstanceID != original.windowInstanceID)
        #expect(secondWindow.targetContentIdentifier != original.targetContentIdentifier)
        #expect(secondWindow.packageName == original.packageName)

        let itemProvider = original.toItemProvider()
        #expect(itemProvider.suggestedName == "WeChat · 微信")
        #expect(itemProvider.canLoadObject(ofClass: NSUserActivity.self))
    }

    // MARK: - 8. Coordinate Mapping, Resize Calculation & Info.plist Multi-Scene Verification

    @Test func multiWindowViewport_mapsCoordinatesAndResizesIndependently() {
        // Window A: narrow portrait iPad Stage Manager window running WeChat
        let specA = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 460, height: 780),
            scale: 2.0,
            dpiMode: .autoTablet,
            isPad: true
        )
        #expect(specA.width % 16 == 0 && specA.height % 16 == 0)
        #expect(specA.height > specA.width)

        // Window B: wide landscape iPad Stage Manager window running Bilibili
        let specB = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 900, height: 560),
            scale: 2.0,
            dpiMode: .autoTablet,
            isPad: true
        )
        #expect(specB.width % 16 == 0 && specB.height % 16 == 0)
        #expect(specB.width > specB.height)

        // Center touch in Window B maps accurately to center of remote frame
        let mapped = IPadWindowViewportCalculator.mapWindowPointToRemoteFrame(
            point: CGPoint(x: 450, y: 280),
            windowBounds: CGRect(x: 0, y: 0, width: 900, height: 560),
            remoteFrameSize: CGSize(width: specB.width, height: specB.height)
        )
        #expect(mapped != nil)
        if let mapped {
            #expect(abs(mapped.x - CGFloat(specB.width) / 2.0) <= 2.0)
            #expect(abs(mapped.y - CGFloat(specB.height) / 2.0) <= 2.0)
        }
    }

    @Test func infoPlist_declaresMultipleScenesAndVirtualAppUserActivityType() {
        let manifest = Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any]
        let supportsMultiple = manifest?["UIApplicationSupportsMultipleScenes"] as? Bool
        #expect(supportsMultiple == true)

        let activityTypes = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String] ?? []
        #expect(activityTypes.contains(VirtualAppWindowPayload.activityType))
    }

    // MARK: - 9. Multi-User / Cloned Apps, Real APK Icon Parser & Customizable Floating Controls

    @Test func multiUserParser_detectsClonedAppsAndDistinctIDs() {
        let pmUsers = """
        Users:
            UserInfo{0:机主:c13} running
            UserInfo{999:MultiApp:4000010} running
            UserInfo{10:Work profile:1030} running
        """
        let users = RemoteAppListParser.parseUsers(pmListUsersOutput: pmUsers)
        #expect(users.count == 3)
        #expect(users[0].userId == 0 && users[0].isPrimaryUser)
        #expect(users[1].userId == 10 && !users[1].isPrimaryUser)
        #expect(users[2].userId == 999 && !users[2].isPrimaryUser)

        let scrcpyLabelsOut = """
         * 微信                            com.tencent.mm
         * 哔哩哔哩                        tv.danmaku.bili
         - 设置                            com.android.settings
        """
        let labels = RemoteAppListParser.parseScrcpyListAppsLabels(scrcpyLabelsOut)
        #expect(labels["com.tencent.mm"] == "微信")
        #expect(labels["tv.danmaku.bili"] == "哔哩哔哩")
        #expect(labels["com.android.settings"] == "设置")

        let primaryApps = RemoteAppListParser.parse(
            launcherActivitiesOutput: "  com.tencent.mm/.ui.LauncherUI\n",
            thirdPartyPackagesOutput: "package:com.tencent.mm\n",
            userId: 0,
            userLabel: nil,
            localizedLabels: labels
        )
        let clonedApps = RemoteAppListParser.parse(
            launcherActivitiesOutput: "  com.tencent.mm/.ui.LauncherUI\n",
            thirdPartyPackagesOutput: "package:com.tencent.mm\n",
            userId: 999,
            userLabel: users[2].localizedBadgeName,
            localizedLabels: labels
        )

        #expect(primaryApps.count == 1 && clonedApps.count == 1)
        #expect(primaryApps[0].id == "com.tencent.mm")
        #expect(clonedApps[0].id == "com.tencent.mm#u999")
        #expect(clonedApps[0].isClonedProfile)
        #expect(clonedApps[0].displayName == "微信")
        #expect(clonedApps[0].launcherActivity == ".ui.LauncherUI")

        // Verify ColorOS clone_app_list & custom cloned-app alias parsing (e.g. "微信 大号")
        let cloneList = RemoteAppListParser.parseCloneAppListSetting("com.tencent.mm;com.tencent.mobileqq")
        #expect(cloneList == Set(["com.tencent.mm", "com.tencent.mobileqq"]))

        let customAliases = RemoteAppListParser.parseClonedAppCustomNames(from: """
        oplus_multiapp_rename_map={"com.tencent.mm":"微信 大号","com.xingin.xhs":"小红书 小号"}
        """)
        #expect(customAliases["com.tencent.mm"] == "微信 大号")
        #expect(customAliases["com.xingin.xhs"] == "小红书 小号")

        let renamedClone = RemoteAppListParser.parse(
            launcherActivitiesOutput: "",
            thirdPartyPackagesOutput: "",
            userId: 999,
            userLabel: "分身",
            localizedLabels: labels,
            extraKnownPackages: cloneList,
            clonedCustomNames: customAliases
        )
        let wechatClone = renamedClone.first { $0.packageName == "com.tencent.mm" }
        #expect(wechatClone?.displayName == "微信 大号")
        #expect(wechatClone?.userId == 999)

        // Verify search matches both custom clone name ("大号") and generic clone keyword ("分身")
        let searchDaHao = RemoteAppListParser.filter(apps: renamedClone, query: "大号", includeSystemApps: false, recentPackageNames: [])
        #expect(searchDaHao.count == 1 && searchDaHao[0].packageName == "com.tencent.mm")

        // Filter toggle can hide or show cloned user apps cleanly
        let combined = primaryApps + clonedApps
        let withClones = RemoteAppListParser.filter(apps: combined, query: "", includeSystemApps: false, recentPackageNames: [], includeClonedUsers: true)
        let withoutClones = RemoteAppListParser.filter(apps: combined, query: "", includeSystemApps: false, recentPackageNames: [], includeClonedUsers: false)
        #expect(withClones.count == 2)
        #expect(withoutClones.count == 1 && withoutClones[0].userId == 0)
    }

    @Test func clonedAppPayloadAndAMLaunchCommand_targetsExactUserAndVirtualDisplay() {
        let payload = VirtualAppWindowPayload(
            sessionID: UUID(),
            host: "192.168.1.50",
            port: "5555",
            packageName: "com.tencent.mm",
            appLabel: "微信",
            deviceDisplayName: "OnePlus 13T",
            useTailscale: false,
            forceStopBeforeStart: true,
            userId: 999,
            userLabel: "分身",
            launcherActivity: ".ui.LauncherUI"
        )

        #expect(payload.isClonedProfile)
        #expect(payload.windowTitle == "微信 (分身) · OnePlus 13T")

        let decoded = VirtualAppWindowPayload(userActivity: payload.toUserActivity())
        #expect(decoded == payload)

        let amCmd = NativeVirtualAppSession.buildClonedAppLaunchShellCommand(
            packageName: "com.tencent.mm",
            userId: 999,
            launcherActivity: ".ui.LauncherUI",
            displayId: "14",
            forceStop: true
        )
        #expect(amCmd.contains("am force-stop --user 999 com.tencent.mm"))
        #expect(amCmd.contains("am start --user 999 --display 14"))
        #expect(amCmd.contains("com.tencent.mm/.ui.LauncherUI"))
    }

    @Test func apkZipParserAndIconSelector_ranksHighestDensityLauncherIconAndExtractsStoredEntry() {
        // Test heuristic scoring prioritizes mipmap-xxxhdpi ic_launcher over hdpi / background / notif
        let entries: [APKZIPEntry] = [
            APKZIPEntry(name: "res/drawable-xxxhdpi/ic_notification.png", compressionMethod: 0, compressedSize: 4000, uncompressedSize: 4000, localHeaderOffset: 0),
            APKZIPEntry(name: "res/mipmap-xxxhdpi-v4/ic_launcher_background.png", compressionMethod: 0, compressedSize: 5000, uncompressedSize: 5000, localHeaderOffset: 100),
            APKZIPEntry(name: "res/mipmap-hdpi-v4/ic_launcher.png", compressionMethod: 0, compressedSize: 3200, uncompressedSize: 3200, localHeaderOffset: 200),
            APKZIPEntry(name: "res/mipmap-xxxhdpi-v4/ic_launcher_round.png", compressionMethod: 0, compressedSize: 9600, uncompressedSize: 9600, localHeaderOffset: 300),
            APKZIPEntry(name: "res/mipmap-xxhdpi-v4/ic_launcher.png", compressionMethod: 0, compressedSize: 7100, uncompressedSize: 7100, localHeaderOffset: 400),
        ]

        let ranked = APKIconSelector.selectBestHeuristicIconEntries(from: entries, limit: 3)
        #expect(ranked.count == 3)
        #expect(ranked[0].name == "res/mipmap-xxxhdpi-v4/ic_launcher_round.png")
        #expect(ranked[1].name == "res/mipmap-xxhdpi-v4/ic_launcher.png")
        #expect(ranked[2].name == "res/mipmap-hdpi-v4/ic_launcher.png")

        // Build a minimal real in-memory ZIP with 1 stored entry and verify EOCD + CD + payload extraction
        let fileName = Data("res/mipmap-xxxhdpi/ic_launcher.png".utf8)
        let payloadBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x04])

        var localHeader = Data()
        localHeader.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]) // signature
        localHeader.append(contentsOf: [0x14, 0x00, 0x00, 0x00, 0x00, 0x00]) // ver, flags, method=0
        localHeader.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // time/date
        localHeader.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // crc
        localHeader.append(contentsOf: [UInt8(payloadBytes.count), 0, 0, 0]) // compSize
        localHeader.append(contentsOf: [UInt8(payloadBytes.count), 0, 0, 0]) // uncompSize
        localHeader.append(contentsOf: [UInt8(fileName.count), 0]) // nameLen
        localHeader.append(contentsOf: [0, 0]) // extraLen
        localHeader.append(fileName)
        localHeader.append(payloadBytes)

        let cdOffset = UInt32(localHeader.count)
        var cd = Data()
        cd.append(contentsOf: [0x50, 0x4B, 0x01, 0x02]) // CD signature
        cd.append(contentsOf: [0x14, 0x00, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00]) // ver, flags, method=0
        cd.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // time/date/crc
        cd.append(contentsOf: [UInt8(payloadBytes.count), 0, 0, 0]) // compSize
        cd.append(contentsOf: [UInt8(payloadBytes.count), 0, 0, 0]) // uncompSize
        cd.append(contentsOf: [UInt8(fileName.count), 0, 0, 0, 0, 0]) // name/extra/comment len
        cd.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0]) // disk/attrs
        cd.append(contentsOf: [0, 0, 0, 0]) // localHeaderOffset = 0
        cd.append(fileName)

        var eocd = Data()
        eocd.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        eocd.append(contentsOf: [0, 0, 0, 0, 1, 0, 1, 0]) // 1 entry
        eocd.append(contentsOf: [UInt8(cd.count), 0, 0, 0])
        eocd.append(contentsOf: [UInt8(cdOffset & 0xFF), UInt8((cdOffset >> 8) & 0xFF), 0, 0])
        eocd.append(contentsOf: [0, 0])

        var fullZip = Data()
        fullZip.append(localHeader)
        fullZip.append(cd)
        fullZip.append(eocd)

        let parsedEOCD = APKZIPParser.parseEOCD(from: fullZip)
        #expect(parsedEOCD?.entryCount == 1)
        #expect(parsedEOCD?.centralDirectoryOffset == cdOffset)

        let parsedCD = APKZIPParser.parseCentralDirectory(from: cd)
        #expect(parsedCD.count == 1)
        #expect(parsedCD[0].name == "res/mipmap-xxxhdpi/ic_launcher.png")

        let extracted = APKZIPParser.extractEntryPayload(fromLocalHeaderSlice: localHeader, entry: parsedCD[0])
        #expect(extracted == payloadBytes)

        // Verify `pm list packages -f` APK path parser
        let pathsOut = "package:/data/app/~~abc==/com.tencent.mm-123==/base.apk=com.tencent.mm\n"
        let pathMap = RemoteAppListParser.parsePackageAPKPaths(pathsOut)
        #expect(pathMap["com.tencent.mm"] == "/data/app/~~abc==/com.tencent.mm-123==/base.apk")
    }

    @Test func multiWindowPreferencesStore_persistsLauncherArrangementVerticalFloatingAndLevelSplit() {
        let suiteName = "com.scrcpy.remote.tests.mwprefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MultiWindowPreferencesStore(userDefaults: defaults)
        store.launcherLayoutStyle = .list
        store.launcherGridDensity = .large
        store.launcherSortOrder = .nameAscending
        store.showClonedUsers = true
        store.floatingExpandDirection = .vertical

        // Customize Level-1 controls and verify Level-2 is exact complement without duplicates
        store.setPrimary(.screenshot, enabled: true)
        store.setPrimary(.rotate, enabled: false)

        let primarySet = Set(store.primaryFloatingControls)
        let secondarySet = Set(store.secondaryFloatingControls)
        #expect(primarySet.contains(.screenshot))
        #expect(!primarySet.contains(.rotate))
        #expect(secondarySet.contains(.rotate))
        #expect(primarySet.isDisjoint(with: secondarySet))
        #expect(primarySet.union(secondarySet) == Set(FloatingControlItem.allCases))

        // Reload from same UserDefaults and confirm persistence
        let reloaded = MultiWindowPreferencesStore(userDefaults: defaults)
        #expect(reloaded.launcherLayoutStyle == .list)
        #expect(reloaded.launcherGridDensity == .large)
        #expect(reloaded.launcherSortOrder == .nameAscending)
        #expect(reloaded.floatingExpandDirection == .vertical)
        #expect(reloaded.primaryFloatingControls == store.primaryFloatingControls)

        // Reset restores defaults cleanly
        reloaded.resetFloatingControlsToDefault()
        #expect(reloaded.floatingExpandDirection == .horizontal)
        #expect(reloaded.primaryFloatingControls == FloatingControlItem.defaultPrimaryItems)

        // Verify icon source mode and custom app alias persistence
        reloaded.iconSourceMode = .customIconPack
        reloaded.selectedIconPackPackage = "com.pure.iconpack"
        reloaded.setCustomAlias("微信 大号", forAppID: "com.tencent.mm#u999")
        let reloaded2 = MultiWindowPreferencesStore(userDefaults: defaults)
        #expect(reloaded2.iconSourceMode == .customIconPack)
        #expect(reloaded2.selectedIconPackPackage == "com.pure.iconpack")
        #expect(reloaded2.customAlias(forAppID: "com.tencent.mm#u999") == "微信 大号")
    }

    @Test func iconPackParserAndJavaMapCloneAliasesAndHardwarePixelBufferWrapper() {
        // 1. Third-party Android icon pack `appfilter.xml` parsing & drawable matching
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <resources>
            <item component="ComponentInfo{com.tencent.mm/com.tencent.mm.ui.LauncherUI}" drawable="wechat_themed" />
            <item drawable="bilibili_themed" component="ComponentInfo{tv.danmaku.bili/tv.danmaku.bili.MainActivityV2}" />
            <item package="com.xingin.xhs" drawable="xiaohongshu_themed" />
        </resources>
        """
        let (pkgMap, compMap) = IconPackAppFilterParser.parsePlainAppFilterXML(xml)
        #expect(pkgMap["com.tencent.mm"] == "wechat_themed")
        #expect(pkgMap["tv.danmaku.bili"] == "bilibili_themed")
        #expect(pkgMap["com.xingin.xhs"] == "xiaohongshu_themed")

        let packEntries = [
            APKZIPEntry(name: "res/drawable-hdpi-v4/wechat_themed.png", compressionMethod: 0, compressedSize: 2000, uncompressedSize: 2000, localHeaderOffset: 0),
            APKZIPEntry(name: "res/drawable-nodpi-v4/wechat_themed.png", compressionMethod: 0, compressedSize: 9000, uncompressedSize: 9000, localHeaderOffset: 100),
            APKZIPEntry(name: "res/drawable-nodpi-v4/xiaohongshu_themed.webp", compressionMethod: 0, compressedSize: 8000, uncompressedSize: 8000, localHeaderOffset: 200),
        ]
        let drawableIdx = IconPackAppFilterParser.buildDrawableEntryIndex(from: packEntries)
        let packIndex = ParsedIconPackIndex(
            packageName: "com.demo.iconpack",
            apkPath: "/data/app/demo/base.apk",
            packageToDrawable: pkgMap,
            componentToDrawable: compMap,
            drawableNameToEntry: drawableIdx
        )
        let matched = packIndex.iconEntry(forPackage: "com.tencent.mm", activity: ".ui.LauncherUI")
        #expect(matched?.name == "res/drawable-nodpi-v4/wechat_themed.png")
        #expect(packIndex.iconEntry(forPackage: "com.xingin.xhs", activity: nil)?.name == "res/drawable-nodpi-v4/xiaohongshu_themed.webp")

        // 2. Java HashMap.toString() custom clone name parsing from ColorOS dumpsys
        let javaMapDump = "mMultiAppAliasMap={com.tencent.mm=微信 大号, com.tencent.mobileqq=QQ 工作}"
        let parsedMap = RemoteAppListParser.parseClonedAppCustomNames(from: javaMapDump)
        #expect(parsedMap["com.tencent.mm"] == "微信 大号")
        #expect(parsedMap["com.tencent.mobileqq"] == "QQ 工作")

        // 3. Low-latency server command includes i-frame-interval=2 and max-bframes=0
        let launchCmd = ScrcpyV4ServerLaunchConfig(
            scid: 0x1234,
            displaySpec: VirtualDisplaySpec(width: 960, height: 1280, dpi: 220)
        ).buildShellCommand()
        #expect(launchCmd.contains("video_codec_options=i-frame-interval=2,max-bframes=0"))
        #expect(launchCmd.contains("video_bit_rate=4000000"))

        // 4. Uncompressed VideoRange CVPixelBuffer sample wrapper attaches DisplayImmediately + invalid PTS
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            nil,
            &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        if let pixelBuffer {
            let sample = NativeHardwareVideoDecoder.wrapPixelBufferForImmediateDisplay(pixelBuffer)
            #expect(sample != nil)
            if let sample {
                #expect(CMSampleBufferGetPresentationTimeStamp(sample) == .invalid)
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
                #expect((attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool) == true)
            }
        }
    }

    @Test func androidAppHelperDEXProtocol_parsesMultiUserCustomAliasesPacksAndIcons() {
        let wechatB64 = Data("微信".utf8).base64EncodedString()
        let cloneAliasB64 = Data("微信 大号".utf8).base64EncodedString()
        let packLabelB64 = Data("Pure 轻雨图标包".utf8).base64EncodedString()
        let fakePng = Data(repeating: 0x89, count: 64)
        let fakePngB64 = fakePng.base64EncodedString()

        let listOut = """
        HELPER_OK\t1
        USER\t0\tOwner
        USER\t999\tMultiApp
        PACK\tcom.pure.iconpack\t\(packLabelB64)\t1
        APP\t0\tcom.tencent.mm\t0\tcom.tencent.mm/.ui.LauncherUI\t\(wechatB64)\t
        APP\t999\tcom.tencent.mm\t0\tcom.tencent.mm/.ui.LauncherUI\t\(wechatB64)\t\(cloneAliasB64)
        HELPER_END
        """

        let parsed = AndroidAppHelperProtocolParser.parseListOutput(listOut)
        #expect(parsed != nil)
        if let parsed {
            #expect(parsed.users.count == 2)
            #expect(parsed.users[1].userId == 999)
            #expect(parsed.iconPacks.count == 1)
            #expect(parsed.activeIconPack?.packageName == "com.pure.iconpack")
            #expect(parsed.activeIconPack?.displayName == "Pure 轻雨图标包")
            #expect(parsed.apps.count == 2)

            let primaryWeChat = parsed.apps.first { $0.userId == 0 && $0.packageName == "com.tencent.mm" }
            let clonedWeChat = parsed.apps.first { $0.userId == 999 && $0.packageName == "com.tencent.mm" }
            #expect(primaryWeChat?.displayName == "微信")
            #expect(clonedWeChat?.displayName == "微信 大号")
            #expect(clonedWeChat?.isClonedProfile == true)
        }

        let begin = AndroidAppHelperProtocolParser.parseIconsBeginLine("HELPER_ICONS_BEGIN\tcom.pure.iconpack\t\(packLabelB64)")
        #expect(begin?.packPackage == "com.pure.iconpack")
        #expect(begin?.packLabel == "Pure 轻雨图标包")

        let iconEvent = AndroidAppHelperProtocolParser.parseIconLine("ICON\t999\tcom.tencent.mm\t\(fakePngB64)")
        #expect(iconEvent?.userId == 999)
        #expect(iconEvent?.packageName == "com.tencent.mm")
        #expect(iconEvent?.pngData == fakePng)

        // Verify the compiled companion DEX & signed Companion APK are both bundled inside the host app
        let bundledJar = Bundle.main.path(forResource: "scrcpy-app-helper", ofType: "")
            ?? Bundle.main.path(forResource: "scrcpy-app-helper", ofType: "jar")
        #expect(bundledJar != nil)

        let bundledAPK = Bundle.main.path(forResource: AndroidCompanionProtocol.bundledResourceName, ofType: "")
            ?? Bundle.main.path(forResource: AndroidCompanionProtocol.bundledResourceName, ofType: "apk")
        #expect(bundledAPK != nil)

        // Companion socket protocol framing tests (Scrcpy Link Companion v1.2.0+ contract)
        #expect(AndroidCompanionProtocol.unifiedPackageName == "com.fengkaobanli.scrcpylink")
        #expect(AndroidCompanionProtocol.unifiedExpectedVersionCode == 3)
        #expect(AndroidCompanionProtocol.unifiedExpectedVersionName == "1.2.0")
        #expect(AndroidCompanionProtocol.expectedVersionCode == 3)
        #expect(AndroidCompanionProtocol.legacyCamPackageName == "com.fengkaobanli.scrcpycam")
        #expect(AndroidCompanionProtocol.legacyCamExpectedVersionCode == 2)
        #expect(AndroidCompanionProtocol.expectedProtocolVersion == 3)
        #expect(AndroidCompanionProtocol.buildListRequest(extraClones: ["com.tencent.mm", "bad pkg"]) == "LIST extra_clones=com.tencent.mm\n")
        #expect(AndroidCompanionProtocol.buildIconsRequest(mode: "auto", iconSize: 112, includeSystemApps: false, extraClones: ["com.tencent.mm"]) == "ICONS mode=auto size=112 system=0 extra_clones=com.tencent.mm\n")
        let pong = AndroidCompanionProtocol.parsePongLine("PONG\t3\tOnePlus\t36\n")
        #expect(pong == AndroidCompanionProtocol.PongInfo(protocolVersion: 3, brand: "OnePlus", sdkInt: 36))

        // Concise clone badges (user 999 / user 998 / Profile N) & deduplicated fullDisplayName
        let p999 = AndroidUserProfile(userId: 999, name: "MultiApp")
        let p998 = AndroidUserProfile(userId: 998, name: "Profile 998")
        let p10 = AndroidUserProfile(userId: 10, name: "Profile 10")
        #expect(!p999.localizedBadgeName.contains("Profile"))
        #expect(!p998.localizedBadgeName.contains("Profile"))
        #expect(p10.localizedBadgeName == "U10")

        let appWithBadgeAlready = RemoteAndroidApp(
            packageName: "com.tencent.mm",
            displayName: "微信 (\(p999.localizedBadgeName))",
            isSystemApp: false,
            userId: 999,
            userLabel: p999.localizedBadgeName
        )
        #expect(appWithBadgeAlready.fullDisplayName == "微信 (\(p999.localizedBadgeName))")

        // Preview icon cache injection & lookup
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
        let testImg = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let testPkg = "com.unit.test.previewicon.\(UUID().uuidString.prefix(8))"
        AndroidAppIconCache.shared.injectPreviewIcon(testImg, forPackage: testPkg, userId: 0)
        #expect(AndroidAppIconCache.shared.cachedIcon(forPackage: testPkg, userId: 0) != nil)
        #expect(AndroidAppIconCache.shared.cachedIcon(forPackage: testPkg, userId: 999) != nil)
    }

    @Test func virtualDisplayDPI_audioProtocol_andCompanionHubV3Parser() {
        // 1. Per-app DPI memory & global default priority
        let suiteName = "com.scrcpy.test.dpi.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let store = MultiWindowPreferencesStore(userDefaults: ud)

        #expect(store.resolvedPreferredDPI(forPackage: "com.tencent.mm", userId: 0) == nil)
        store.setGlobalDefaultDPI(240)
        #expect(store.resolvedPreferredDPI(forPackage: "com.tencent.mm", userId: 0) == 240)
        store.setCustomDPI(180, forPackage: "com.tencent.mm", userId: 999)
        #expect(store.resolvedPreferredDPI(forPackage: "com.tencent.mm", userId: 999) == 180)
        #expect(store.resolvedPreferredDPI(forPackage: "com.tencent.mm", userId: 0) == 240)
        store.setCustomDPI(nil, forPackage: "com.tencent.mm", userId: 999)
        #expect(store.resolvedPreferredDPI(forPackage: "com.tencent.mm", userId: 999) == 240)

        // 2. Shell wm density -d & am force-stop builders
        let densityCmd = VirtualDisplayShellControlBuilder.buildSetDensityCommand(dpi: 280, displayId: "12")
        #expect(densityCmd.contains("wm density 280 -d 12"))
        #expect(VirtualDisplayShellControlBuilder.didDensityCommandSucceed(output: "Physical density: 220\nOverride density: 280\n", expectedDPI: 280) == true)
        #expect(VirtualDisplayShellControlBuilder.didDensityCommandSucceed(output: "SecurityException: Permission denial", expectedDPI: 280) == false)

        let forceStop0 = VirtualDisplayShellControlBuilder.buildForceStopCommand(packageName: "com.tencent.mm", userId: 0)
        #expect(forceStop0.contains("am force-stop com.tencent.mm"))
        let forceStop999 = VirtualDisplayShellControlBuilder.buildForceStopCommand(packageName: "com.tencent.mm", userId: 999)
        #expect(forceStop999.contains("am force-stop --user 999 com.tencent.mm"))

        // 3. On-demand raw PCM audio protocol & LE16 -> Float32 conversion (v5.2 uses send_stream_meta)
        let audioCmd = ScrcpyRawAudioProtocol.buildAudioServerCommand(scid: 0x0012_3456)
        #expect(audioCmd.contains("CLASSPATH=/data/local/tmp/scrcpy-server-v52.jar"))
        #expect(audioCmd.contains("com.genymobile.scrcpy.Server 5.2"))
        #expect(audioCmd.contains("video=false"))
        #expect(audioCmd.contains("audio=true"))
        #expect(audioCmd.contains("audio_codec=raw"))
        #expect(audioCmd.contains("control=false"))
        #expect(audioCmd.contains("send_stream_meta=true"))
        #expect(!audioCmd.contains("send_codec_meta"))

        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        // 1 stereo frame: Left = +16384 (~0.5), Right = -16384 (~-0.5) in little-endian Int16
        let pcmBytes = Data([0x00, 0x40, 0x00, 0xC0])
        let buf = ScrcpyRawAudioProtocol.makeFloat32PCMBuffer(fromLE16Interleaved: pcmBytes, format: fmt)
        #expect(buf != nil)
        if let buf, let ch = buf.floatChannelData {
            #expect(buf.frameLength == 1)
            #expect(abs(ch[0][0] - 0.5) < 0.001)
            #expect(abs(ch[1][0] + 0.5) < 0.001)
        }

        // 4. Companion v3 JSON-Lines event parsing (telemetry, notifications, media, permissions) & CMD framing
        let telJSON = """
        {"type":"telemetry","battery":{"percentage":82,"charging":true,"plugged":2,"temperature":32.5,"voltage":4.2,"current_ma":900,"battery_saver":false},"states":{"wifi":true,"wifi_name":"Home5G","bluetooth":true,"airplane":false,"mute":false,"rotation_lock":false,"screen_on":true},"volumes":[{"stream":"music","current":9,"max":15}]}
        """
        if case let .telemetry(snap)? = CompanionHubProtocolParser.parseEventLine(telJSON) {
            #expect(snap.battery.percentage == 82)
            #expect(snap.battery.charging == true)
            #expect(snap.states.wifiName == "Home5G")
            #expect(snap.volumes.first?.stream == "music")
            #expect(snap.volumes.first?.current == 9)
        } else {
            Issue.record("Failed to parse telemetry JSON")
        }

        let notifJSON = """
        {"type":"notifications","enabled":true,"items":[{"key":"0|com.tencent.mm|1|null|100","package":"com.tencent.mm","app_name":"微信","title":"Alice","text":"晚上吃啥","post_time":1700000000000,"ongoing":false,"clearable":true}]}
        """
        if case let .notifications(enabled, items)? = CompanionHubProtocolParser.parseEventLine(notifJSON) {
            #expect(enabled == true)
            #expect(items.count == 1)
            #expect(items[0].packageName == "com.tencent.mm")
            #expect(items[0].title == "Alice")
        } else {
            Issue.record("Failed to parse notifications JSON")
        }

        let mediaJSON = """
        {"type":"media","active":true,"package":"com.netease.cloudmusic","app_name":"网易云音乐","title":"晴天","artist":"周杰伦","album":"叶惠美","playing":true,"position_ms":45000,"duration_ms":269000,"artwork_b64":""}
        """
        if case let .media(media)? = CompanionHubProtocolParser.parseEventLine(mediaJSON) {
            #expect(media.active == true)
            #expect(media.title == "晴天")
            #expect(media.isPlaying == true)
        } else {
            Issue.record("Failed to parse media JSON")
        }

        let permsJSON = """
        {"type":"permissions","notification_listener":true,"post_notifications":true,"companion_version":3}
        """
        if case let .permissions(perms)? = CompanionHubProtocolParser.parseEventLine(permsJSON) {
            #expect(perms.notificationListenerEnabled == true)
            #expect(perms.companionVersion == 3)
        } else {
            Issue.record("Failed to parse permissions JSON")
        }

        #expect(CompanionHubProtocolParser.notificationListenerComponent == "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener")
        #expect(CompanionHubProtocolParser.buildAllowNotificationListenerShellCommand() == "cmd notification allow_listener com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener 2>&1")
        #expect(CompanionHubProtocolParser.buildAllowNotificationListenerShellCommand(for: .legacyCam) == "cmd notification allow_listener com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener 2>&1")
        let cmdLine = CompanionHubProtocolParser.buildCommandLine(action: "set_volume", extras: ["stream": "music", "value": 10])
        #expect(cmdLine.hasPrefix("CMD {") && cmdLine.contains("set_volume") && cmdLine.hasSuffix("\n"))
    }

    @Test func unifiedScrcpyCam_contractCommandsStatusAndBackwardCompatibility() {
        // 1. Exact 3-generation Android contract constants:
        //    Gen 1 (Primary):    `com.fengkaobanli.scrcpylink` (v1.2.0 / versionCode >= 3)
        //    Gen 2 (Legacy Cam): `com.fengkaobanli.scrcpycam`  (v1.1.0 / versionCode >= 2)
        //    Gen 3 (Legacy App): `com.scrcpy.remote.companion`
        #expect(AndroidCompanionProtocol.unifiedPackageName == "com.fengkaobanli.scrcpylink")
        #expect(AndroidCompanionProtocol.unifiedServiceComponent == "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService")
        #expect(AndroidCompanionProtocol.unifiedStartAction == "com.fengkaobanli.scrcpylink.action.COMPANION_START")
        #expect(AndroidCompanionProtocol.unifiedStopAction == "com.fengkaobanli.scrcpylink.action.COMPANION_STOP")
        #expect(AndroidCompanionProtocol.unifiedNotificationListenerComponent == "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener")
        #expect(AndroidCompanionProtocol.unifiedLaunchActivityComponent == "com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity")

        #expect(AndroidCompanionProtocol.legacyCamPackageName == "com.fengkaobanli.scrcpycam")
        #expect(AndroidCompanionProtocol.legacyCamServiceComponent == "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService")
        #expect(AndroidCompanionProtocol.legacyCamStartAction == "com.fengkaobanli.scrcpycam.action.COMPANION_START")
        #expect(AndroidCompanionProtocol.legacyCamNotificationListenerComponent == "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener")
        #expect(AndroidCompanionProtocol.legacyCamLaunchActivityComponent == "com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionLaunchActivity")

        // Verify v4-B CompanionCardIcon asset is bundled in main app bundle
        #expect(UIImage(named: "CompanionCardIcon") != nil)

        // 2. 3-generation preferred target resolution + launch / grant / uninstall shell commands
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 3, legacyCamVersionCode: 0, legacyVersionCode: 0) == .unified)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 3, legacyCamVersionCode: 2, legacyVersionCode: 3) == .unified)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 2, legacyCamVersionCode: 2, legacyVersionCode: 3) == .legacyCam)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 2, legacyVersionCode: 3) == .legacyCam)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 2, legacyVersionCode: 0) == .legacyCam)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 1, legacyVersionCode: 3) == .legacy)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 1, legacyVersionCode: 0) == .none)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 0, legacyVersionCode: 3) == .legacy)
        #expect(AndroidCompanionProtocol.resolvePreferredTarget(unifiedVersionCode: 0, legacyCamVersionCode: 0, legacyVersionCode: 0) == .none)

        let unifiedStartCmd = AndroidCompanionProtocol.buildStartServiceShellCommand(for: .unified)
        #expect(unifiedStartCmd.contains("am start-foreground-service -n com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService"))
        #expect(unifiedStartCmd.contains("am startservice -n com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService"))
        let unifiedFgsCmd = AndroidCompanionProtocol.buildStartForegroundServiceShellCommand(for: .unified)
        #expect(unifiedFgsCmd == "am start-foreground-service --user 0 -a com.fengkaobanli.scrcpylink.action.COMPANION_START -n com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService 2>&1")
        let unifiedBgCmd = AndroidCompanionProtocol.buildStartBackgroundServiceShellCommand(for: .unified)
        #expect(unifiedBgCmd == "am startservice --user 0 -a com.fengkaobanli.scrcpylink.action.COMPANION_START -n com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService 2>&1")
        let unifiedLaunchCmd = AndroidCompanionProtocol.buildLaunchTrampolineShellCommand(for: .unified)
        #expect(unifiedLaunchCmd == "am start --user 0 -f 0x10000000 -n com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionLaunchActivity 2>&1")
        let unifiedGrantCmd = AndroidCompanionProtocol.buildAllowNotificationListenerShellCommand(for: .unified)
        #expect(unifiedGrantCmd == "cmd notification allow_listener com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener 2>&1")

        let legacyCamFgsCmd = AndroidCompanionProtocol.buildStartForegroundServiceShellCommand(for: .legacyCam)
        #expect(legacyCamFgsCmd == "am start-foreground-service --user 0 -a com.fengkaobanli.scrcpycam.action.COMPANION_START -n com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService 2>&1")
        let legacyCamBgCmd = AndroidCompanionProtocol.buildStartBackgroundServiceShellCommand(for: .legacyCam)
        #expect(legacyCamBgCmd == "am startservice --user 0 -a com.fengkaobanli.scrcpycam.action.COMPANION_START -n com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionService 2>&1")
        let legacyCamLaunchCmd = AndroidCompanionProtocol.buildLaunchTrampolineShellCommand(for: .legacyCam)
        #expect(legacyCamLaunchCmd == "am start --user 0 -f 0x10000000 -n com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionLaunchActivity 2>&1")
        let legacyCamGrantCmd = AndroidCompanionProtocol.buildAllowNotificationListenerShellCommand(for: .legacyCam)
        #expect(legacyCamGrantCmd == "cmd notification allow_listener com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener 2>&1")

        let legacyStartCmd = AndroidCompanionProtocol.buildStartServiceShellCommand(for: .legacy)
        #expect(legacyStartCmd.contains("com.scrcpy.remote.companion/.CompanionService"))
        let legacyLaunchCmd = AndroidCompanionProtocol.buildLaunchTrampolineShellCommand(for: .legacy)
        #expect(legacyLaunchCmd == "am start --user 0 -f 0x10000000 -n com.scrcpy.remote.companion/.CompanionLaunchActivity 2>&1")
        let legacyGrantCmd = AndroidCompanionProtocol.buildAllowNotificationListenerShellCommand(for: .legacy)
        #expect(legacyGrantCmd == "cmd notification allow_listener com.scrcpy.remote.companion/.CompanionNotificationListener 2>&1")
        #expect(AndroidCompanionProtocol.buildUninstallPackageCommand(AndroidCompanionProtocol.legacyCamPackageName) == "pm uninstall com.fengkaobanli.scrcpycam 2>&1")
        #expect(AndroidCompanionProtocol.buildStopPackageCommand(AndroidCompanionProtocol.legacyCamPackageName) == "am force-stop com.fengkaobanli.scrcpycam 2>&1")
        #expect(AndroidCompanionProtocol.buildUninstallLegacyCompanionCommand() == "pm uninstall com.scrcpy.remote.companion 2>&1")
        #expect(AndroidCompanionProtocol.buildStopLegacyCompanionCommand() == "am force-stop com.scrcpy.remote.companion 2>&1")

        // 3. `enabled_notification_listeners` 3-generation parsing without cross-package false positives + safe merge
        let unifiedOnlyListeners = "com.android.systemui/.NotificationListener:com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener"
        let unifiedParsed = AndroidCompanionProtocol.parseNotificationListenerAccess(fromEnabledListenersOutput: unifiedOnlyListeners)
        #expect(unifiedParsed.unifiedGranted == true)
        #expect(unifiedParsed.legacyCamGranted == false)
        #expect(unifiedParsed.legacyGranted == false)

        let legacyCamOnlyListeners = "com.android.systemui/.NotificationListener:com.fengkaobanli.scrcpycam/com.scrcpy.remote.companion.CompanionNotificationListener"
        let legacyCamParsed = AndroidCompanionProtocol.parseNotificationListenerAccess(fromEnabledListenersOutput: legacyCamOnlyListeners)
        #expect(legacyCamParsed.unifiedGranted == false)
        #expect(legacyCamParsed.legacyCamGranted == true)
        #expect(legacyCamParsed.legacyGranted == false)

        let legacyOnlyListeners = "com.android.systemui/.NotificationListener:com.scrcpy.remote.companion/.CompanionNotificationListener"
        let legacyParsed = AndroidCompanionProtocol.parseNotificationListenerAccess(fromEnabledListenersOutput: legacyOnlyListeners)
        #expect(legacyParsed.unifiedGranted == false)
        #expect(legacyParsed.legacyCamGranted == false)
        #expect(legacyParsed.legacyGranted == true)

        let emptyParsed = AndroidCompanionProtocol.parseNotificationListenerAccess(fromEnabledListenersOutput: "null\n")
        #expect(emptyParsed.unifiedGranted == false)
        #expect(emptyParsed.legacyCamGranted == false)
        #expect(emptyParsed.legacyGranted == false)

        let mergedOnce = AndroidCompanionProtocol.buildMergedEnabledListenersValue(
            existingOutput: "com.android.systemui/.NotificationListener\n",
            adding: AndroidCompanionProtocol.unifiedNotificationListenerComponent
        )
        #expect(mergedOnce == "com.android.systemui/.NotificationListener:com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionNotificationListener")
        let mergedTwice = AndroidCompanionProtocol.buildMergedEnabledListenersValue(
            existingOutput: mergedOnce,
            adding: AndroidCompanionProtocol.unifiedNotificationListenerComponent
        )
        #expect(mergedTwice == mergedOnce)
        #expect(AndroidCompanionProtocol.buildMergedEnabledListenersValue(existingOutput: "null", adding: AndroidCompanionProtocol.unifiedNotificationListenerComponent) == AndroidCompanionProtocol.unifiedNotificationListenerComponent)

        // 4. Primary v1.2.0+ (`com.fengkaobanli.scrcpylink`, versionCode >= 3), clean install (zero residue)
        let unifiedDumpV3 = "    versionCode=3 minSdk=26 targetSdk=35\n    versionName=1.2.0\n"
        let pongV3 = AndroidCompanionProtocol.PongInfo(protocolVersion: 3, brand: "OPPO", sdkInt: 35)
        let cleanUnifiedReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: unifiedDumpV3,
            legacyCamDumpsysOutput: "",
            legacyDumpsysOutput: "",
            enabledListenersOutput: unifiedOnlyListeners,
            pong: pongV3,
            camPortReachable: true
        )
        #expect(cleanUnifiedReport.isUnifiedApp == true)
        #expect(cleanUnifiedReport.needsUnifiedUpgrade == false)
        #expect(cleanUnifiedReport.installState == .unifiedReady)
        #expect(cleanUnifiedReport.preferredLaunchTarget == .unified)
        #expect(cleanUnifiedReport.activePackageName == "com.fengkaobanli.scrcpylink")
        #expect(cleanUnifiedReport.hasLegacyResidue == false)
        #expect(cleanUnifiedReport.hasLegacyCamResidue == false)
        #expect(cleanUnifiedReport.hasLegacyStandaloneResidue == false)
        #expect(cleanUnifiedReport.legacyResiduePackages.isEmpty)
        #expect(cleanUnifiedReport.isUsingLegacyCompanionFallback == false)
        #expect(cleanUnifiedReport.notificationAccessGranted == true)
        #expect(cleanUnifiedReport.companionService.isRunning == true)
        #expect(cleanUnifiedReport.companionService.protocolVersion == 3)
        #expect(cleanUnifiedReport.remoteCamService.isPortReachable == true)

        // 5. Legacy unified Scrcpy Cam v1.1.0 (versionCode == 2) only -> seamless Gen-2 compatibility mode
        let legacyCamDumpV2 = "    versionCode=2 minSdk=26 targetSdk=35\n    versionName=1.1.0\n"
        let legacyCamOnlyReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: "",
            legacyCamDumpsysOutput: legacyCamDumpV2,
            legacyDumpsysOutput: "",
            enabledListenersOutput: legacyCamOnlyListeners,
            pong: pongV3,
            camPortReachable: true
        )
        #expect(legacyCamOnlyReport.isUnifiedApp == false)
        #expect(legacyCamOnlyReport.needsUnifiedUpgrade == false)
        #expect(legacyCamOnlyReport.installState == .legacyCamCompatibilityMode)
        #expect(legacyCamOnlyReport.preferredLaunchTarget == .legacyCam)
        #expect(legacyCamOnlyReport.activePackageName == "com.fengkaobanli.scrcpycam")
        #expect(legacyCamOnlyReport.isUsingLegacyCompanionFallback == true)
        #expect(legacyCamOnlyReport.hasRemoteCamCapableApp == true)
        #expect(legacyCamOnlyReport.hasLegacyResidue == false)
        #expect(legacyCamOnlyReport.notificationAccessGranted == true)

        // 6. Outdated Scrcpy Cam v1.0.0 (versionCode == 1) -> prompts upgrade to v1.2.0+
        let legacyCamDumpV1 = "    versionCode=1 minSdk=26 targetSdk=35\n    versionName=1.0.0\n"
        let outdatedCamReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: "",
            legacyCamDumpsysOutput: legacyCamDumpV1,
            legacyDumpsysOutput: "",
            enabledListenersOutput: "",
            pong: nil,
            camPortReachable: false
        )
        #expect(outdatedCamReport.isUnifiedApp == false)
        #expect(outdatedCamReport.needsUnifiedUpgrade == true)
        #expect(outdatedCamReport.installState == .unifiedNeedsUpgrade)
        #expect(outdatedCamReport.preferredLaunchTarget == .none)
        #expect(outdatedCamReport.hasLegacyResidue == false)

        // 7. Deprecated standalone Companion only -> Gen-3 backward compatibility mode
        let legacyDumpV3 = "    versionCode=3 minSdk=24 targetSdk=34\n    versionName=1.2.0\n"
        let legacyOnlyReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: "",
            legacyCamDumpsysOutput: "",
            legacyDumpsysOutput: legacyDumpV3,
            enabledListenersOutput: legacyOnlyListeners,
            pong: pongV3,
            camPortReachable: false
        )
        #expect(legacyOnlyReport.isUnifiedApp == false)
        #expect(legacyOnlyReport.needsUnifiedUpgrade == false)
        #expect(legacyOnlyReport.installState == .legacyCompatibilityMode)
        #expect(legacyOnlyReport.isUsingLegacyCompanionFallback == true)
        #expect(legacyOnlyReport.preferredLaunchTarget == .legacy)
        #expect(legacyOnlyReport.activePackageName == "com.scrcpy.remote.companion")
        #expect(legacyOnlyReport.hasLegacyResidue == false)
        #expect(legacyOnlyReport.notificationAccessGranted == true)

        // 8. Primary v1.2.0+ alongside legacy `com.fengkaobanli.scrcpycam` -> single residue warning + strict listener check
        let singleCamResidueReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: unifiedDumpV3,
            legacyCamDumpsysOutput: legacyCamDumpV2,
            legacyDumpsysOutput: "",
            enabledListenersOutput: legacyCamOnlyListeners,
            pong: pongV3,
            camPortReachable: true
        )
        #expect(singleCamResidueReport.isUnifiedApp == true)
        #expect(singleCamResidueReport.installState == .unifiedReady)
        #expect(singleCamResidueReport.preferredLaunchTarget == .unified)
        #expect(singleCamResidueReport.hasLegacyResidue == true)
        #expect(singleCamResidueReport.hasLegacyCamResidue == true)
        #expect(singleCamResidueReport.hasLegacyStandaloneResidue == false)
        #expect(singleCamResidueReport.legacyResiduePackages.map(\.packageName) == ["com.fengkaobanli.scrcpycam"])
        // Legacy notification permission must NOT mask missing primary permission!
        #expect(singleCamResidueReport.notificationAccessGranted == false)

        // 9. Primary v1.2.0+ alongside BOTH legacy packages -> dual residue list for one-tap batch uninstall
        let dualResidueReport = AndroidEcosystemStatusReport.build(
            serial: "192.168.1.88:5555",
            unifiedDumpsysOutput: unifiedDumpV3,
            legacyCamDumpsysOutput: legacyCamDumpV2,
            legacyDumpsysOutput: legacyDumpV3,
            enabledListenersOutput: unifiedOnlyListeners,
            pong: pongV3,
            camPortReachable: true
        )
        #expect(dualResidueReport.isUnifiedApp == true)
        #expect(dualResidueReport.hasLegacyResidue == true)
        #expect(dualResidueReport.hasLegacyCamResidue == true)
        #expect(dualResidueReport.hasLegacyStandaloneResidue == true)
        #expect(dualResidueReport.legacyResiduePackages.map(\.packageName) == [
            "com.fengkaobanli.scrcpycam",
            "com.scrcpy.remote.companion"
        ])
        #expect(dualResidueReport.notificationAccessGranted == true)

        // 10. LegacyCleanupResult state semantics
        let fullClean = AndroidCompanionBridge.LegacyCleanupResult(
            removedPackages: ["com.fengkaobanli.scrcpycam", "com.scrcpy.remote.companion"],
            failedPackages: [],
            output: "com.fengkaobanli.scrcpycam: Success | com.scrcpy.remote.companion: Success"
        )
        #expect(fullClean.succeeded == true)
        let partialClean = AndroidCompanionBridge.LegacyCleanupResult(
            removedPackages: ["com.fengkaobanli.scrcpycam"],
            failedPackages: ["com.scrcpy.remote.companion"],
            output: "partial"
        )
        #expect(partialClean.succeeded == false)
    }

    @Test func companionLaunchDiagnostics_andHubStreamStateRecovery() {
        // 1. Launch shell output error detection (handles `am` returning exit code 0 on AMS rejection)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("Starting service: Intent { cmp=com.fengkaobanli.scrcpylink/com.scrcpy.remote.companion.CompanionService }") == false)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("") == false)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("Error: Not allowed to start service Intent { ... }: app is in background") == true)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("java.lang.IllegalStateException: ForegroundServiceStartNotAllowedException") == true)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("Error: Activity class {com.fengkaobanli.scrcpylink/...} does not exist.") == true)
        #expect(AndroidCompanionProtocol.shellOutputIndicatesLaunchError("SecurityException: Permission Denial") == true)

        // 2. Actionable failure summarization for Android 15/ColorOS FGS limits, missing components, and legacy residue
        let fgsSummary = AndroidCompanionProtocol.summarizeLaunchFailure(
            target: .unified,
            shellOutputs: ["fgs: Error: Not allowed to start service: app is in background"],
            hasLegacyResidue: false
        )
        #expect(!fgsSummary.userMessage.isEmpty)
        #expect(fgsSummary.technicalDetail.contains("app is in background"))

        let missingSummary = AndroidCompanionProtocol.summarizeLaunchFailure(
            target: .unified,
            shellOutputs: ["act: Error: Activity class does not exist"],
            hasLegacyResidue: false
        )
        #expect(missingSummary.userMessage != fgsSummary.userMessage)
        #expect(missingSummary.technicalDetail.contains("does not exist"))

        let residueSummary = AndroidCompanionProtocol.summarizeLaunchFailure(
            target: .unified,
            shellOutputs: ["fgs: Starting service: Intent { ... }"],
            hasLegacyResidue: true
        )
        #expect(residueSummary.userMessage != missingSummary.userMessage)
        #expect(!residueSummary.userMessage.isEmpty)

        // 3. Regression test: CompanionHubStreamStateBox MUST clear `running` when a loop exits
        // after maxConsecutiveFailures so subsequent foreground/reconnect attempts never deadlock.
        let box = CompanionHubStreamStateBox()
        #expect(box.isRunning == false)
        guard let gen1 = box.startNewGeneration() else {
            Issue.record("Expected gen1 to start")
            return
        }
        #expect(box.isRunning == true)
        #expect(box.isActive(generation: gen1) == true)
        #expect(box.startNewGeneration() == nil)

        // Simulate loop exiting on maxConsecutiveFailures via `defer { box.markLoopExited(generation:) }`
        box.markLoopExited(generation: gen1)
        #expect(box.isRunning == false)
        #expect(box.isActive(generation: gen1) == false)

        // Next start/reconnect MUST succeed cleanly
        guard let gen2 = box.startNewGeneration() else {
            Issue.record("Expected gen2 to start after gen1 exited")
            return
        }
        #expect(gen2 != gen1)
        #expect(box.isRunning == true)
        // Stale gen1 exit call must NOT clobber active gen2
        box.markLoopExited(generation: gen1)
        #expect(box.isRunning == true)
        #expect(box.isActive(generation: gen2) == true)

        _ = box.stopAndTakeSocket()
        #expect(box.isRunning == false)

        // 4. Connection state convenience accessors
        #expect(CompanionHubConnectionState.idle.isConnected == false)
        #expect(CompanionHubConnectionState.connecting.isConnecting == true)
        #expect(CompanionHubConnectionState.connected.isConnected == true)
        #expect(CompanionHubConnectionState.failed("timeout").failureReason == "timeout")
    }

    @Test func adbClient_localDaemonLivenessAndRecoveryKeepsADBDevicesWorking() {
        let adb = ADBClient.shared()
        #expect(adb.ensureADBLaunched() == true)
        #expect(adb.listenPort >= 25037)
        #expect(adb.isLocalADBDaemonAlive() == true)
        #expect(adb.recoverLocalADBDaemonIfNeeded() == true)

        var rc: Int32 = -1
        let out = adb.executeADBCommand(["devices"], returnCode: &rc)
        #expect(rc == 0)
        #expect(out.contains("List of devices attached"))
    }

    // MARK: Stability & Teardown Regression Tests

    @Test func sessionManager_asyncSnapshotPersistenceIsConsistentAndNonBlocking() {
        let manager = SessionManager.shared
        let testSession = ScrcpySessionModel(
            host: "adb://192.0.2.99",
            port: "5555",
            sessionName: "StabilityTestDevice"
        )
        let beforeIds = Set(manager.loadSessions().map(\.id))
        let start = CFAbsoluteTimeGetCurrent()
        manager.saveSession(testSession)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        #expect(elapsedMs < 200.0)
        #expect(manager.getSession(id: testSession.id)?.sessionName == "StabilityTestDevice")
        manager.recordConnectionTimestamp(for: testSession.id, date: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(manager.getSession(id: testSession.id)?.lastConnectedAt == Date(timeIntervalSince1970: 1_700_000_000))
        manager.deleteSession(id: testSession.id)
        #expect(manager.getSession(id: testSession.id) == nil)
        #expect(Set(manager.loadSessions().map(\.id)) == beforeIds)
        #expect(manager.flushPersistenceForTesting(timeout: 5.0))
    }

    @Test func companionBridge_failureCircuitBreakerUsesEscalatingCooldowns() {
        #expect(AndroidCompanionBridge.cooldownSeconds(forFailureCount: 0) == 0)
        #expect(AndroidCompanionBridge.cooldownSeconds(forFailureCount: 1) == 15)
        #expect(AndroidCompanionBridge.cooldownSeconds(forFailureCount: 2) == 45)
        #expect(AndroidCompanionBridge.cooldownSeconds(forFailureCount: 3) == 120)
        #expect(AndroidCompanionBridge.cooldownSeconds(forFailureCount: 8) == 300)
    }

    @Test @MainActor func windowTracker_handlesSceneDisconnectAndForceClose() {
        let tracker = NativeVirtualAppWindowTracker.shared
        let existingIDs = Set(tracker.windowRecords.keys)

        let payloadA = VirtualAppWindowPayload(
            sessionID: UUID(),
            host: "192.0.2.10",
            port: "5555",
            packageName: "com.example.a",
            appLabel: "App A",
            deviceDisplayName: "Phone"
        )
        let payloadB = VirtualAppWindowPayload(
            sessionID: UUID(),
            host: "192.0.2.10",
            port: "5555",
            packageName: "com.example.b",
            appLabel: "App B",
            deviceDisplayName: "Phone"
        )
        let sessionA = NativeVirtualAppSession(payload: payloadA)
        let sessionB = NativeVirtualAppSession(payload: payloadB)

        tracker.registerSession(sessionA, scid: 0x00112233, serial: "192.0.2.10:5555", sceneSessionID: "scene-A")
        tracker.registerSession(sessionB, scid: 0x00445566, serial: "192.0.2.10:5555", sceneSessionID: "scene-B")
        tracker.updateWindow(windowInstanceID: sessionA.id, virtualDisplayId: "7", state: .streaming, isAudioActive: true, isBackgrounded: true)

        #expect(tracker.windowRecords[sessionA.id]?.scidHex == "00112233")
        #expect(tracker.windowRecords[sessionA.id]?.virtualDisplayId == "7")
        #expect(tracker.windowRecords[sessionA.id]?.isAudioActive == true)
        #expect(tracker.windowRecords[sessionA.id]?.isBackgrounded == true)

        // Disconnecting scene-A only closes sessionA, leaving sessionB intact
        tracker.handleSceneDisconnected(persistentID: "scene-A")
        #expect(tracker.windowRecords[sessionA.id] == nil)
        #expect(tracker.windowRecords[sessionB.id] != nil)

        tracker.forceClose(windowInstanceID: sessionB.id, destroySceneSession: false)
        #expect(tracker.windowRecords[sessionB.id] == nil)
        #expect(Set(tracker.windowRecords.keys) == existingIDs)
    }

    @Test func adbPosixSocket_enforcesBoundedTimeoutOnClosedPort() {
        let start = CFAbsoluteTimeGetCurrent()
        var threw = false
        do {
            let sock = try ADBPOSIXSocket.connectLocalADB(port: 1, timeoutSeconds: 0.6)
            sock.close()
        } catch {
            threw = true
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(threw)
        #expect(elapsed < 2.0)
    }

    // MARK: - OpenDeX Hand-Back, Compat Preferences & Decoder Self-Healing Tests

    @Test func openDexHelpers_parseDensityTaskIDAndBuildSafeHandBackCommands() {
        // 1. Physical density parser honors plausible phone override (320...700) and ignores leaked VD DPI
        #expect(VirtualDisplayShellControlBuilder.parsePhysicalDensity(fromWmDensityOutput: "Physical density: 520\nOverride density: 480\n") == 480)
        #expect(VirtualDisplayShellControlBuilder.parsePhysicalDensity(fromWmDensityOutput: "Physical density: 520\nOverride density: 180\n") == 520)
        #expect(VirtualDisplayShellControlBuilder.parsePhysicalDensity(fromWmDensityOutput: "Physical density: 440\n") == 440)
        #expect(VirtualDisplayShellControlBuilder.parsePhysicalDensity(fromWmDensityOutput: "no density here") == nil)

        // 2. Strict display-scoped task ID extraction (must NOT leak across displays)
        let sampleDump = """
        Display #0 (activities from top to bottom):
          * Task{a1b2c3 #100 type=standard A=10123:com.tencent.mm}
            ActivityRecord{1111 u0 com.tencent.mm/.ui.LauncherUI t100}
        Display: mDisplayId=7
          * Task{d4e5f6 #208 type=standard A=10123:com.tencent.mobileqq}
            ActivityRecord{2222 u0 com.tencent.mobileqq/.activity.SplashActivity t208}
        """
        #expect(VirtualDisplayShellControlBuilder.parseTaskID(forPackage: "com.tencent.mm", displayId: "0", fromActivitiesDump: sampleDump) == "100")
        #expect(VirtualDisplayShellControlBuilder.parseTaskID(forPackage: "com.tencent.mm", displayId: "7", fromActivitiesDump: sampleDump) == nil)
        #expect(VirtualDisplayShellControlBuilder.parseTaskID(forPackage: "com.tencent.mobileqq", displayId: "7", fromActivitiesDump: sampleDump) == "208")
        #expect(VirtualDisplayShellControlBuilder.parseTaskID(forPackage: "com.tencent.mobileqq", displayId: "0", fromActivitiesDump: sampleDump) == nil)

        // Task header fallback when ActivityRecord line is absent
        let taskOnlyDump = """
        Display #9 (activities from top to bottom):
          * Task{77ab #305 type=standard I=com.example.reader/.MainActivity}
        """
        #expect(VirtualDisplayShellControlBuilder.parseTaskID(forPackage: "com.example.reader", displayId: "9", fromActivitiesDump: taskOnlyDump) == "305")

        // 3. Hand-back move-stack, explicit component quoting (`$InnerClass`), and cached-process cleanup
        #expect(VirtualDisplayShellControlBuilder.buildMoveTaskToDisplayCommand(taskId: "208", displayId: "0") == "am display move-stack 208 0 2>&1")

        let quotedCmd = VirtualDisplayShellControlBuilder.buildHandBackStartCommand(
            packageName: "com.example.app",
            userId: 999,
            component: "com.example.app/.Main$InnerActivity"
        )
        #expect(quotedCmd.contains("--user 999"))
        #expect(quotedCmd.contains("--display 0"))
        #expect(quotedCmd.contains("-f 0x10020000 --activity-reorder-to-front"))
        #expect(quotedCmd.contains("'com.example.app/.Main$InnerActivity'"))

        let fallbackCmd = VirtualDisplayShellControlBuilder.buildHandBackStartCommand(
            packageName: "com.example.app",
            userId: 0,
            component: nil
        )
        #expect(fallbackCmd.contains("cmd package resolve-activity --brief com.example.app"))
        #expect(fallbackCmd.contains("--display 0"))

        #expect(VirtualDisplayShellControlBuilder.buildKillCachedProcessCommand(packageName: "com.tencent.mm", userId: 0) == "am kill com.tencent.mm 2>&1")
        #expect(VirtualDisplayShellControlBuilder.buildKillCachedProcessCommand(packageName: "com.tencent.mm", userId: 999).contains("am kill --user 999 com.tencent.mm"))
    }

    @Test func multiWindowPreferences_v52CompatDefaultsAndDesktopModeAutoClear() {
        let suiteName = "com.scrcpy.test.v52compat.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let store = MultiWindowPreferencesStore(userDefaults: ud)

        #expect(store.vdSystemDecorations == false)
        #expect(store.vdDesktopMode == false)
        #expect(store.vdFlexDisplayEnabled == true)
        #expect(store.vdIgnoreEncoderConstraints == false)
        #expect(store.vdDestroyContentOnClose == true)
        #expect(FloatingControlItem.allCases.contains(.handBack))

        store.vdSystemDecorations = true
        store.vdDesktopMode = true
        store.vdFlexDisplayEnabled = false
        store.vdIgnoreEncoderConstraints = true
        store.vdDestroyContentOnClose = false

        // Turning off system decorations automatically clears desktop mode
        store.vdSystemDecorations = false
        #expect(store.vdDesktopMode == false)

        store.resetVirtualDisplayCompatToDefault()
        #expect(store.vdSystemDecorations == false)
        #expect(store.vdDesktopMode == false)
        #expect(store.vdFlexDisplayEnabled == true)
        #expect(store.vdIgnoreEncoderConstraints == false)
        #expect(store.vdDestroyContentOnClose == true)
    }

    @Test func hardwareVideoDecoder_suspendForBackgroundIsIdempotent() {
        let decoder = NativeHardwareVideoDecoder()
        var resetCallbacks = 0
        decoder.onDecodeErrorNeedsReset = { resetCallbacks += 1 }
        decoder.suspendForBackground()
        decoder.suspendForBackground()
        decoder.invalidate()
        #expect(resetCallbacks == 0)
    }

    @Test func hotDPIWatchdog_validatesVirtualDisplayIdAndDetectsStalledFrames() {
        #expect(VirtualDisplayShellControlBuilder.isValidVirtualDisplayId(nil) == false)
        #expect(VirtualDisplayShellControlBuilder.isValidVirtualDisplayId("") == false)
        #expect(VirtualDisplayShellControlBuilder.isValidVirtualDisplayId("0") == false)
        #expect(VirtualDisplayShellControlBuilder.isValidVirtualDisplayId("7") == true)
        #expect(VirtualDisplayShellControlBuilder.isValidVirtualDisplayId("id=12") == true)

        #expect(VirtualDisplayShellControlBuilder.shouldRecoverAfterHotDPI(framesBefore: 100, framesAfter: 100) == true)
        #expect(VirtualDisplayShellControlBuilder.shouldRecoverAfterHotDPI(framesBefore: 100, framesAfter: 101) == true)
        #expect(VirtualDisplayShellControlBuilder.shouldRecoverAfterHotDPI(framesBefore: 100, framesAfter: 102) == false)
        #expect(VirtualDisplayShellControlBuilder.shouldRecoverAfterHotDPI(framesBefore: 100, framesAfter: 150) == false)
    }

    @Test func virtualDisplayResolutionCap_supportsNativeIPadProM4FullResolution() {
        // iPad Pro 11-inch M4 full-screen (~1210x834pt @2x -> 2416x1664 native aligned)
        let pad11Native = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 1210, height: 834),
            scale: 2.0,
            dpiMode: .autoTablet,
            maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
            isPad: true
        )
        #expect(pad11Native.width == 2416)
        #expect(pad11Native.height == 1664)
        #expect(pad11Native.dpi >= 360 && pad11Native.dpi <= 420)
        let swDp = Double(min(pad11Native.width, pad11Native.height)) * 160.0 / Double(pad11Native.dpi)
        #expect(swDp >= 600.0)

        // iPad Pro 13-inch M4 (~1376x1032pt @2x -> 2752x2064 native aligned)
        let pad13Native = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 1376, height: 1032),
            scale: 2.0,
            dpiMode: .autoTablet,
            maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
            isPad: true
        )
        #expect(pad13Native.width == 2752)
        #expect(pad13Native.height == 2064)

        // Smooth 1280 cap keeps previous 1280x880 behavior
        let capped1280 = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 1210, height: 834),
            scale: 2.0,
            dpiMode: .autoTablet,
            maxLongEdge: VirtualDisplayResolutionCap.balanced1280.maxLongEdge,
            isPad: true
        )
        #expect(capped1280.width == 1280)
        #expect(capped1280.height == 880)

        // Recommended minimum bit rate scales up cleanly for 2K / Native
        #expect(VirtualDisplayResolutionCap.recommendedMinimumBitRate(forLongEdge: 1280) == 4_000_000)
        #expect(VirtualDisplayResolutionCap.recommendedMinimumBitRate(forLongEdge: 1920) == 8_000_000)
        #expect(VirtualDisplayResolutionCap.recommendedMinimumBitRate(forLongEdge: 2416) == 12_000_000)
    }

    @Test func telemetryFormatter_bitratePresets_companionVersionParser_andAppListDiskCache() throws {
        // 1. Live telemetry formatters
        #expect(VirtualStreamTelemetryFormatter.formatBitrateShort(kbps: 640) == "640K")
        #expect(VirtualStreamTelemetryFormatter.formatBitrateShort(kbps: 8460) == "8.5M")
        #expect(VirtualStreamTelemetryFormatter.formatBitrateLong(kbps: 12300) == "12.3 Mbps")
        #expect(VirtualStreamTelemetryFormatter.formatCompactHandleMetrics(bitrateKbps: 8400, rttMs: 11.4) == "8.4M · 11ms")

        // 2. Nonlinear bit rate slider steps (never sends 0 to MediaCodec)
        #expect(ADBVideoBitRatePresets.steps.last?.isUnlimited == true)
        #expect(ADBVideoBitRatePresets.steps.last?.valueString == "100M")
        #expect(ADBVideoBitRatePresets.nearestStepIndex(for: "4000K") == 2)
        #expect(ADBVideoBitRatePresets.nearestStepIndex(for: "12M") == 5)
        #expect(ADBVideoBitRatePresets.nearestStepIndex(for: "100M") == ADBVideoBitRatePresets.steps.count - 1)

        // 3. Companion & Cam dumpsys version parser
        let dump = """
            versionCode=3 minSdk=24 targetSdk=34
            versionName=1.2.0
        """
        let parsedVer = AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: dump)
        #expect(parsedVer?.versionCode == 3)
        #expect(parsedVer?.versionName == "1.2.0")
        #expect(AndroidCompanionProtocol.parsePackageVersionInfo(fromDumpsysOutput: "") == nil)

        // 4. Persistent app list disk cache round-trip & TTL freshness
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("AppListCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cache = RemoteAppListCacheStore(cacheDirectory: tmpDir)
        let sampleApps = [RemoteAndroidApp(packageName: "com.tencent.mm", displayName: "微信", isSystemApp: false)]
        let sampleUsers = [AndroidUserProfile(userId: 0, name: "Owner")]
        let now = Date()
        cache.save(apps: sampleApps, users: sampleUsers, forKey: "serial:test123", date: now)

        // Give async disk write a moment to flush
        Thread.sleep(forTimeInterval: 0.1)
        let freshCache = RemoteAppListCacheStore(cacheDirectory: tmpDir)
        let loaded = freshCache.load(forKey: "serial:test123")
        #expect(loaded?.apps == sampleApps)
        #expect(loaded?.users == sampleUsers)
        if let loaded {
            #expect(freshCache.isFresh(loaded, ttl: 300, now: now.addingTimeInterval(60)) == true)
            #expect(freshCache.isFresh(loaded, ttl: 300, now: now.addingTimeInterval(360)) == false)
        }
    }

    @Test func mainStreamTelemetry_encoderProbeHelpers_andDesktopModeAppLaunchFallback() {
        // 1. Main stream (SDL3) floating bar telemetry formatting
        #expect(ScrcpyMainStreamTelemetryBridge.formatCompactText(
            fps: 60.0, bitrateKbps: 8460.0, rttMs: 11.2, decodeLatencyMs: 3.1
        ) == "60fps · 8.5M · 11ms")
        #expect(ScrcpyMainStreamTelemetryBridge.formatCompactText(
            fps: 30.0, bitrateKbps: 0, rttMs: 0, decodeLatencyMs: 4.2
        ) == "30fps · 4.2ms")
        #expect(ScrcpyMainStreamTelemetryBridge.formatHeaderPrimary(
            width: 1080, height: 2400, fps: 60.0, bitrateKbps: 12000.0, droppedFrames: 0
        ) == "1080×2400 · 60fps · 12.0 Mbps")

        // 2. Encoder probe endpoint normalization & validation
        #expect(ADBMediaEncoderProbeService.normalizeHost("adb://192.168.1.50") == "192.168.1.50")
        #expect(ADBMediaEncoderProbeService.normalizeHost("ADB://192.168.1.50/extra") == "192.168.1.50")
        #expect(ADBMediaEncoderProbeService.normalizeHost("vnc://[fe80::1]") == "fe80::1")
        #expect(ADBMediaEncoderProbeService.formatSerial(host: "adb://192.168.1.50", port: 41234) == "192.168.1.50:41234")
        #expect(ADBMediaEncoderProbeService.formatSerial(host: "fe80::1", port: 5555) == "[fe80::1]:5555")
        #expect(ADBMediaEncoderProbeService.parseValidPort("5555") == 5555)
        #expect(ADBMediaEncoderProbeService.parseValidPort("0") == nil)
        #expect(ADBMediaEncoderProbeService.parseValidPort("70000") == nil)
        #expect(ADBMediaEncoderProbeService.parseValidPort("999999999999") == nil)
        #expect(ADBMediaEncoderProbeService.connectOutputIndicatesFailure("failed to connect to '192.168.1.50:5555': Connection refused") == true)
        #expect(ADBMediaEncoderProbeService.connectOutputIndicatesFailure("connected to 192.168.1.50:5555") == false)
        #expect(ADBMediaEncoderProbeService.connectOutputIndicatesFailure("already connected to 192.168.1.50:5555") == false)

        // 3. Desktop mode app-launch shell quoting, displayId guard, and fallback detection
        let quotedCmd = NativeVirtualAppSession.buildClonedAppLaunchShellCommand(
            packageName: "com.example.app",
            userId: 999,
            launcherActivity: "com.example.app/.Main$InnerActivity",
            displayId: "7",
            forceStop: false
        )
        #expect(quotedCmd.contains("-n 'com.example.app/.Main$InnerActivity'"))
        #expect(quotedCmd.contains("2>&1"))
        #expect(NativeVirtualAppSession.buildClonedAppLaunchShellCommand(
            packageName: "com.example.app",
            userId: 0,
            launcherActivity: nil,
            displayId: "",
            forceStop: false
        ).isEmpty)
        #expect(NativeVirtualAppSession.buildClonedAppLaunchShellCommand(
            packageName: "com.example.app",
            userId: 0,
            launcherActivity: nil,
            displayId: "0",
            forceStop: false
        ).isEmpty)

        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("java.lang.SecurityException: Permission Denial via SafeActivityOptions") == true)
        // Generic reflection logs without launch context must NOT false-positive as app launch failure
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("Could not invoke method") == false)
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("Could not invoke method setClipboard") == false)
        // Reflection logs WITH explicit activity/app-launch context MUST still trigger detection
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("Could not invoke method startActivityAsUser on ActivityManager") == true)
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("Could not invoke method for start_app on display 7") == true)
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("No known display id for start_app") == true)
        #expect(NativeVirtualAppSession.serverLogIndicatesAppLaunchFailure("New display: 1920x1080/240 (id=7)") == false)

        // Android < 17 server log warning suppresses desktop mode false alarms
        #expect(NativeVirtualAppSession.serverLogIndicatesDesktopModeUnsupported("[server] WARN: Virtual display desktop mode is not supported before Android 17, ignored") == true)
        #expect(NativeVirtualAppSession.serverLogIndicatesDesktopModeUnsupported("[server] WARN: desktop mode not supported and ignored") == true)
        #expect(NativeVirtualAppSession.serverLogIndicatesDesktopModeUnsupported("[server] INFO: New display: 1920x1080/240 (id=7)") == false)

        #expect(NativeVirtualAppSession.shellOutputIndicatesAMStartFailure("Error type 3\nError: Activity class does not exist.") == true)
        #expect(NativeVirtualAppSession.shellOutputIndicatesAMStartFailure("Warning: Activity not started, intent has been delivered to currently running top-most instance.") == false)

        #expect(NativeVirtualAppSession.shouldFallbackFromDesktopMode(
            desktopModeActive: true, hasTargetPackage: true, launchErrorObserved: true, taskVisibleOnVirtualDisplay: false
        ) == true)
        #expect(NativeVirtualAppSession.shouldFallbackFromDesktopMode(
            desktopModeActive: true, hasTargetPackage: true, launchErrorObserved: false, taskVisibleOnVirtualDisplay: true
        ) == false)
        #expect(NativeVirtualAppSession.shouldFallbackFromDesktopMode(
            desktopModeActive: false, hasTargetPackage: true, launchErrorObserved: true, taskVisibleOnVirtualDisplay: false
        ) == false)
    }

    // MARK: - Android 17+ Desktop Mode Advisor, Persistence & Fallback Logic Tests

    @Test func desktopModeCompatibilityAdvisor_parsesOSVersionsAndEvaluatesAllLevels() {
        // 1. OS version parsing across common getprop / beta / API strings
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "14") == 14)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "15") == 15)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "16") == 16)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "17") == 17)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "17.0") == 17)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "17 Beta") == 17)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "Android 17 Beta 2") == 17)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "API 37") == 17)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: nil) == nil)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "") == nil)
        #expect(DesktopModeCompatibilityAdvisor.parseAndroidMajorVersion(from: "unknown") == nil)

        // 2. Android < 17 -> unsupportedOS (even if a stale blocked record existed)
        let staleBlocked = DesktopModeBlockedRecord(blockedAt: Date(), reason: "SafeActivityOptions")
        let android15ColorOS = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "15",
            manufacturer: "OnePlus",
            model: "PKX110",
            marketName: "OnePlus 13T",
            blockedRecord: staleBlocked
        )
        #expect(android15ColorOS.level == .unsupportedOS)
        #expect(android15ColorOS.androidMajorVersion == 15)
        #expect(android15ColorOS.oemFamily == .colorOS)
        #expect(android15ColorOS.shouldSkipDesktopModeAtRuntime == true)
        #expect(!android15ColorOS.impacts.isEmpty)

        let android16Pixel = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "16",
            manufacturer: "Google",
            model: "Pixel 9 Pro",
            blockedRecord: nil
        )
        #expect(android16Pixel.level == .unsupportedOS)
        #expect(android16Pixel.shouldSkipDesktopModeAtRuntime == true)

        // 3. Android 17+ on restrictive Chinese OEM ROMs -> cautionOEM
        let android17ColorOS = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17",
            manufacturer: "OPPO",
            model: "Find X9",
            blockedRecord: nil
        )
        #expect(android17ColorOS.level == .cautionOEM)
        #expect(android17ColorOS.oemFamily == .colorOS)
        #expect(android17ColorOS.shouldSkipDesktopModeAtRuntime == false)

        let android17HyperOS = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17 Beta",
            manufacturer: "Xiaomi",
            model: "25010PN30C",
            marketName: "Xiaomi 15 Ultra",
            blockedRecord: nil
        )
        #expect(android17HyperOS.level == .cautionOEM)
        #expect(android17HyperOS.oemFamily == .hyperOS)

        let android17OriginOS = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17.0",
            manufacturer: "vivo",
            model: "iQOO 13",
            blockedRecord: nil
        )
        #expect(android17OriginOS.level == .cautionOEM)
        #expect(android17OriginOS.oemFamily == .originOS)

        let android17MagicOS = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17",
            manufacturer: "HONOR",
            model: "Magic7 Pro",
            blockedRecord: nil
        )
        #expect(android17MagicOS.level == .cautionOEM)
        #expect(android17MagicOS.oemFamily == .magicOS)

        // 4. Android 17+ on Pixel / AOSP -> recommended
        let android17Pixel = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17",
            manufacturer: "Google",
            model: "Pixel 10 Pro",
            blockedRecord: nil
        )
        #expect(android17Pixel.level == .recommended)
        #expect(android17Pixel.oemFamily == .aospPixel)
        #expect(android17Pixel.shouldSkipDesktopModeAtRuntime == false)
        #expect(android17Pixel.impacts.contains { $0.isPositive })

        // 5. Previously blocked on Android 17+ (or unknown OS) -> blockedOnDevice
        let android17Blocked = DesktopModeCompatibilityAdvisor.evaluate(
            osVersion: "17",
            manufacturer: "OnePlus",
            model: "OnePlus 13T",
            blockedRecord: staleBlocked
        )
        #expect(android17Blocked.level == .blockedOnDevice)
        #expect(android17Blocked.isBlockedRecordActive == true)
        #expect(android17Blocked.shouldSkipDesktopModeAtRuntime == true)

        // 6. Unknown OS version & not blocked -> unknownOS
        let unknownDevice = DesktopModeCompatibilityAdvisor.evaluate(
            identity: nil,
            blockedRecord: nil
        )
        #expect(unknownDevice.level == .unknownOS)
        #expect(unknownDevice.androidMajorVersion == nil)
        #expect(unknownDevice.shouldSkipDesktopModeAtRuntime == false)
    }

    @Test func desktopModeLaunchFlags_blocklistPersistence_andSecondaryDecorationsFallback() {
        // 1. Android < 17 strictly skips vd_desktop_mode=true even when user enabled the toggle
        let below17 = NativeVirtualAppSession.resolveVirtualDisplayCompatFlags(
            requestedSystemDecorations: true,
            requestedDesktopMode: true,
            forceDisableDesktopModeForSession: false,
            knownAndroidMajorVersion: 16,
            isDevicePreviouslyBlocked: false
        )
        #expect(below17.sendSystemDecorations == true)
        #expect(below17.sendDesktopMode == false)
        #expect(below17.skipReason == "android_below_17")

        // 2. Previously blocked device silently launches in compatible mode
        let blocked = NativeVirtualAppSession.resolveVirtualDisplayCompatFlags(
            requestedSystemDecorations: true,
            requestedDesktopMode: true,
            forceDisableDesktopModeForSession: false,
            knownAndroidMajorVersion: 17,
            isDevicePreviouslyBlocked: true
        )
        #expect(blocked.sendSystemDecorations == true)
        #expect(blocked.sendDesktopMode == false)
        #expect(blocked.skipReason == "device_previously_blocked")

        // 3. Android 17+ clean device sends both flags
        let clean17 = NativeVirtualAppSession.resolveVirtualDisplayCompatFlags(
            requestedSystemDecorations: true,
            requestedDesktopMode: true,
            forceDisableDesktopModeForSession: false,
            knownAndroidMajorVersion: 17,
            isDevicePreviouslyBlocked: false
        )
        #expect(clean17.sendSystemDecorations == true)
        #expect(clean17.sendDesktopMode == true)
        #expect(clean17.skipReason == nil)

        // 4. Secondary fallback disables vd_system_decorations too when OEM ROM blocks decorated display
        let secondaryDecision = NativeVirtualAppSession.resolveVirtualDisplayCompatFlags(
            requestedSystemDecorations: true,
            requestedDesktopMode: true,
            forceDisableDesktopModeForSession: true,
            forceDisableSystemDecorationsForSession: true,
            knownAndroidMajorVersion: 17,
            isDevicePreviouslyBlocked: true
        )
        #expect(secondaryDecision.sendSystemDecorations == false)
        #expect(secondaryDecision.sendDesktopMode == false)

        #expect(NativeVirtualAppSession.shouldFallbackFromSystemDecorations(
            desktopModeFallbackAlreadyTriggered: true,
            systemDecorationsActive: true,
            decorationsFallbackAlreadyTriggered: false,
            hasTargetPackage: true
        ) == true)
        #expect(NativeVirtualAppSession.shouldFallbackFromSystemDecorations(
            desktopModeFallbackAlreadyTriggered: false,
            systemDecorationsActive: true,
            decorationsFallbackAlreadyTriggered: false,
            hasTargetPackage: true
        ) == false)
        #expect(NativeVirtualAppSession.shouldFallbackFromSystemDecorations(
            desktopModeFallbackAlreadyTriggered: true,
            systemDecorationsActive: true,
            decorationsFallbackAlreadyTriggered: true,
            hasTargetPackage: true
        ) == false)

        // 5. Slow cold-start activity visibility helper recognizes mResumedActivity on the target display
        let resumedDump = """
        Display #11 (activities from top to bottom):
          mResumedActivity: ActivityRecord{abc123 u0 com.tencent.mm/.ui.LauncherUI}
        """
        #expect(VirtualDisplayShellControlBuilder.hasVisibleActivity(forPackage: "com.tencent.mm", displayId: "11", fromActivitiesDump: resumedDump) == true)
        #expect(VirtualDisplayShellControlBuilder.hasVisibleActivity(forPackage: "com.tencent.mm", displayId: "7", fromActivitiesDump: resumedDump) == false)

        // 6. Per-device blocklist persistence, clear, and auto-reset on toggling vdDesktopMode back ON
        let suiteName = "com.scrcpy.test.desktopblock.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let store = MultiWindowPreferencesStore(userDefaults: ud)
        let keyA = MultiWindowPreferencesStore.normalizedDesktopModeDeviceKey(canonicalDeviceKey: "serial:ABC123", sessionID: nil, host: nil)
        let keyB = MultiWindowPreferencesStore.normalizedDesktopModeDeviceKey(canonicalDeviceKey: nil, sessionID: UUID(), host: "192.168.1.50")
        #expect(keyA == "serial:abc123")
        #expect(keyB?.hasPrefix("session:") == true)

        store.recordDesktopModeBlocked(forDeviceKey: keyA, reason: "SafeActivityOptions blocked", osVersion: "17")
        store.recordDesktopModeBlocked(forDeviceKey: keyB, reason: "SecurityException", osVersion: "17")
        #expect(store.isDesktopModeBlocked(forDeviceKey: keyA) == true)
        #expect(store.isDesktopModeBlocked(forDeviceKey: keyB) == true)

        // Verify disk persistence across fresh store instance
        let reloaded = MultiWindowPreferencesStore(userDefaults: ud)
        #expect(reloaded.isDesktopModeBlocked(forDeviceKey: keyA) == true)
        #expect(reloaded.desktopModeBlockedRecord(forDeviceKey: keyA)?.reason == "SafeActivityOptions blocked")

        // Single-device clear only clears keyA
        reloaded.clearDesktopModeBlocked(forDeviceKey: keyA)
        #expect(reloaded.isDesktopModeBlocked(forDeviceKey: keyA) == false)
        #expect(reloaded.isDesktopModeBlocked(forDeviceKey: keyB) == true)

        // Toggling vdDesktopMode OFF -> ON automatically clears remaining block records for fresh retry
        reloaded.vdSystemDecorations = true
        reloaded.vdDesktopMode = false
        reloaded.vdDesktopMode = true
        #expect(reloaded.isDesktopModeBlocked(forDeviceKey: keyB) == false)
        #expect(reloaded.desktopModeBlockedDevices.isEmpty)
    }

    // MARK: - Multi-App Shared Audio & Pre-Launch Lockscreen Unlock Tests

    @Test func multiAppAudioProtocol_sourceFallbackFlagsTimeoutAndBufferDeadlockGuard() {
        // 1. Capture source chain: Android 13+ or unknown tries playback first, then output; Android <13 uses output directly
        let chain15 = ScrcpyRawAudioProtocol.preferredCaptureSources(knownAndroidMajorVersion: 15, duplicateToPhone: true)
        #expect(chain15 == [.playback(duplicateToPhone: true), .output])
        let chainUnknown = ScrcpyRawAudioProtocol.preferredCaptureSources(knownAndroidMajorVersion: nil, duplicateToPhone: false)
        #expect(chainUnknown == [.playback(duplicateToPhone: false), .output])
        let chain12 = ScrcpyRawAudioProtocol.preferredCaptureSources(knownAndroidMajorVersion: 12, duplicateToPhone: true)
        #expect(chain12 == [.output])

        // 2. Command builder for playback(audio_dup=false/true) vs output
        let playbackMutedPhoneCmd = ScrcpyRawAudioProtocol.buildAudioServerCommand(
            scid: 0x00AA_BBCC,
            source: .playback(duplicateToPhone: false)
        )
        #expect(playbackMutedPhoneCmd.contains("audio_source=playback"))
        #expect(playbackMutedPhoneCmd.contains("audio_dup=false"))
        #expect(playbackMutedPhoneCmd.contains("send_dummy_byte=true"))
        #expect(playbackMutedPhoneCmd.contains("power_on=false"))
        #expect(playbackMutedPhoneCmd.contains("audio_codec=raw"))

        let playbackDupCmd = ScrcpyRawAudioProtocol.buildAudioServerCommand(
            scid: 0x00AA_BBCC,
            source: .playback(duplicateToPhone: true)
        )
        #expect(playbackDupCmd.contains("audio_source=playback"))
        #expect(playbackDupCmd.contains("audio_dup=true"))

        let outputCmd = ScrcpyRawAudioProtocol.buildAudioServerCommand(
            scid: 0x00AA_BBCC,
            source: .output
        )
        #expect(outputCmd.contains("audio_source=output"))
        #expect(!outputCmd.contains("audio_dup="))

        // 3. Fallback classifier & friendly error summary
        #expect(ScrcpyRawAudioProtocol.shouldFallbackFromPlaybackToOutput(
            codecID: ScrcpyRawAudioProtocol.disabledCodecID,
            serverLogs: []
        ) == true)
        #expect(ScrcpyRawAudioProtocol.shouldFallbackFromPlaybackToOutput(
            codecID: nil,
            serverLogs: ["[server] ERROR: Could not capture audio playback"]
        ) == true)
        let summary = ScrcpyRawAudioProtocol.summarizeServerAudioError(
            codecID: ScrcpyRawAudioProtocol.disabledCodecID,
            serverLogs: ["[server] WARN: Audio disabled: it is not supported before Android 11"],
            fallbackError: "raw error"
        )
        #expect(!summary.isEmpty && summary != "raw error")

        // 4. Exact scrcpy v5.2 packet flag masks (config = 1 << 62, session = 1 << 63)
        let sessionFlag: UInt64 = UInt64(1) << 63
        let configFlag: UInt64 = UInt64(1) << 62
        let mediaPts: UInt64 = 123_456
        #expect(ScrcpyRawAudioProtocol.isSessionPacket(ptsAndFlags: sessionFlag) == true)
        #expect(ScrcpyRawAudioProtocol.isConfigPacket(ptsAndFlags: sessionFlag) == false)
        #expect(ScrcpyRawAudioProtocol.isConfigPacket(ptsAndFlags: configFlag) == true)
        #expect(ScrcpyRawAudioProtocol.isSessionPacket(ptsAndFlags: configFlag) == false)
        #expect(ScrcpyRawAudioProtocol.isConfigPacket(ptsAndFlags: mediaPts) == false)

        // 5. Regression assertion: streaming loop MUST clear SO_RCVTIMEO to 0 (infinite wait during silence)
        #expect(ScrcpyRawAudioProtocol.streamingReadTimeoutSeconds == 0.0)
        #expect(ScrcpyRawAudioProtocol.handshakeReadTimeoutSeconds >= 6.0)

        // 6. AudioBufferQueueTracker prevents permanent deadlock when engine stops
        let tracker = AudioBufferQueueTracker(maxQueuedBuffers: 3)
        #expect(tracker.tryReserveSlot(engineRunning: false) == false)
        #expect(tracker.currentQueuedCount == 0)
        #expect(tracker.tryReserveSlot(engineRunning: true) == true)
        #expect(tracker.tryReserveSlot(engineRunning: true) == true)
        #expect(tracker.tryReserveSlot(engineRunning: true) == true)
        #expect(tracker.tryReserveSlot(engineRunning: true) == false)
        #expect(tracker.currentQueuedCount == 3)
        tracker.markBufferCompleted()
        #expect(tracker.currentQueuedCount == 2)
        tracker.reset()
        #expect(tracker.currentQueuedCount == 0)
        #expect(tracker.tryReserveSlot(engineRunning: true) == true)
    }

    @Test @MainActor func multiAppAudioCoordinator_sharesSingleInstancePerDeviceAndReleasesOnLastWindowClose() {
        let suiteName = "com.scrcpy.test.audiocoord.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let prefs = MultiWindowPreferencesStore(userDefaults: ud)

        var createdPlayers = 0
        var isMainOccupied = false
        let coordinator = NativeVirtualAppAudioCoordinator(
            playerFactory: {
                createdPlayers += 1
                return NativeVirtualAppAudioPlayer()
            },
            listenPortProvider: { 0 }, // No real ADB port needed for state coordination verification
            mainScreenOccupancyChecker: { _ in isMainOccupied }
        )

        let winA = UUID()
        let winB = UUID()
        var statesA: [VirtualAppAudioState] = []
        var statesB: [VirtualAppAudioState] = []

        coordinator.attachWindow(windowID: winA, serial: "192.0.2.55:5555", knownAndroidMajorVersion: 15) { st in
            statesA.append(st)
        }
        coordinator.attachWindow(windowID: winB, serial: "192.0.2.55:5555", knownAndroidMajorVersion: 15) { st in
            statesB.append(st)
        }

        #expect(coordinator.attachedWindowCount(forSerial: "192.0.2.55:5555") == 2)
        #expect(statesA.last == .muted)
        #expect(statesB.last == .muted)

        // When main screen audio is occupying the same device, toggleAudio must NOT spawn a competing player
        isMainOccupied = true
        coordinator.toggleAudio(forWindowID: winA, serial: "192.0.2.55:5555", inWindow: nil, prefs: prefs)
        #expect(createdPlayers == 0)
        #expect(coordinator.currentState(forSerial: "192.0.2.55:5555") == .muted)

        // When unblocked, toggling from winA broadcasts state to BOTH winA and winB
        isMainOccupied = false
        coordinator.toggleAudio(forWindowID: winA, serial: "192.0.2.55:5555", inWindow: nil, prefs: prefs)
        #expect(statesA.last?.errorMessage != nil)
        #expect(statesB.last?.errorMessage != nil)

        // Detaching winA keeps device channel alive for winB; detaching winB releases it completely
        coordinator.detachWindow(windowID: winA)
        #expect(coordinator.attachedWindowCount(forSerial: "192.0.2.55:5555") == 1)
        coordinator.detachWindow(windowID: winB)
        #expect(coordinator.attachedWindowCount(forSerial: "192.0.2.55:5555") == 0)
        #expect(coordinator.activeChannelCount == 0)
    }

    @Test func androidLockStateProbe_parsesUnlockedAsleepLockedMultiUserAndUnknownAcrossROMs() {
        // 1. AOSP / Pixel unlocked & awake
        let aospUnlocked = """
          mDreamingLockscreen=false
          isStatusBarKeyguard=false
        ---TRUST---
          User "Owner" (id=0): deviceLocked=0 locked=false
        ---POWER---
          mWakefulness=Awake
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: aospUnlocked) == .unlocked)

        // 2. Asleep but NO lockscreen security (should silently wake without mini-window)
        let asleepNoLock = """
          mDreamingLockscreen=false
          isStatusBarKeyguard=false
        ---TRUST---
          user=0 deviceLocked=0
        ---POWER---
          mWakefulness=Asleep
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: asleepNoLock) == .asleepNoLock)

        // 3. ColorOS / OnePlus locked (mDreamingLockscreen=true)
        let colorOSLocked = """
          mDreamingLockscreen=true
          mShowingLockscreen=true
        ---TRUST---
          User 0: deviceLocked=1
        ---POWER---
          mWakefulness=Awake
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: colorOSLocked) == .locked)

        // 4. HyperOS / Xiaomi locked via isStatusBarKeyguard=true
        let hyperOSLocked = """
          isStatusBarKeyguard=true
        ---TRUST---
        ---POWER---
          mWakefulness=Dozing
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: hyperOSLocked) == .locked)

        // 5. One UI locked via mShowingKeyguard=true in trust dump
        let oneUILocked = """
        ---TRUST---
          mShowingKeyguard=true
        ---POWER---
          Display Power: state=ON
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: oneUILocked) == .locked)

        // 6. Cloned user 999 / work profile 10 locked must NOT falsely mark primary user 0 locked
        let cloneLockedPrimaryUnlocked = """
          mDreamingLockscreen=false
        ---TRUST---
          user=0 deviceLocked=0 locked=false
          user=999 deviceLocked=1 locked=true
        ---POWER---
          mWakefulness=Awake
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: cloneLockedPrimaryUnlocked) == .unlocked)

        // 7. Empty / unrecognizable output conservatively returns .unknown (never blocks launch)
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: "") == .unknown)
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: "Permission denied") == .unknown)
    }

    @Test func serverLaunchConfig_mainDisplayUnlockModeBuildsCleanDisplayZeroCommand() {
        let cfg = ScrcpyV4ServerLaunchConfig.mainDisplayUnlockConfig(
            scid: 0x0033_4455,
            maxSize: 960,
            videoBitRate: 2_000_000,
            maxFPS: 30
        )
        let cmd = cfg.buildShellCommand()

        #expect(cmd.contains("CLASSPATH=/data/local/tmp/scrcpy-server-v52.jar"))
        #expect(cmd.contains("com.genymobile.scrcpy.Server 5.2"))
        #expect(cmd.contains("scid=00334455"))
        #expect(cmd.contains("display_id=0"))
        #expect(cmd.contains("max_size=960"))
        #expect(cmd.contains("video=true"))
        #expect(cmd.contains("audio=false"))
        #expect(cmd.contains("control=true"))
        #expect(cmd.contains("power_on=true"))
        #expect(cmd.contains("stay_awake=false"))
        #expect(cmd.contains("cleanup=false"))
        #expect(cmd.contains("video_bit_rate=2000000"))
        #expect(cmd.contains("max_fps=30"))
        #expect(!cmd.contains("new_display="))
        #expect(!cmd.contains("flex_display="))
        #expect(!cmd.contains("vd_system_decorations="))
        #expect(!cmd.contains("vd_desktop_mode="))
        #expect(!cmd.contains("vd_name="))
    }

    @Test @MainActor func deviceUnlockCoordinator_deduplicatesBySerialHonorsSkipAndBypassToggle() async {
        let suiteName = "com.scrcpy.test.unlockcoord.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let prefs = MultiWindowPreferencesStore(userDefaults: ud)

        // 1. Toggle OFF bypasses probe and proceeds synchronously
        prefs.checkDeviceUnlockBeforeLaunch = false
        var probeCallCount = 0
        var launchedApps: [String] = []
        let offCoord = DeviceUnlockCoordinator(
            prefs: prefs,
            probeLockState: { _ in
                await MainActor.run { probeCallCount += 1 }
                return .locked
            },
            wakeScreen: { _ in },
            encoderReleaseGraceNanoseconds: 0
        )
        offCoord.requestLaunch(serial: "192.0.2.88:5555", deviceDisplayName: "Phone", appTitle: "WeChat") {
            launchedApps.append("WeChat")
        }
        #expect(launchedApps == ["WeChat"])
        #expect(probeCallCount == 0)

        // 2. Toggle ON + locked device: deduplicates 2 launches on the same serial into ONE mini-window,
        //    then runs both in order once unlocked.
        prefs.checkDeviceUnlockBeforeLaunch = true
        launchedApps.removeAll()
        let lockedCoord = DeviceUnlockCoordinator(
            prefs: prefs,
            probeLockState: { _ in .locked },
            wakeScreen: { _ in },
            encoderReleaseGraceNanoseconds: 0
        )
        lockedCoord.requestLaunch(serial: "192.0.2.88:5555", deviceDisplayName: "Phone", appTitle: "WeChat") {
            launchedApps.append("WeChat")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(lockedCoord.activeSheetRequest != nil)
        #expect(lockedCoord.pendingLaunchCount(forSerial: "192.0.2.88:5555") == 1)

        // Second concurrent launch on same serial queues behind the same active sheet request
        lockedCoord.requestLaunch(serial: "192.0.2.88:5555", deviceDisplayName: "Phone", appTitle: "Bilibili") {
            launchedApps.append("Bilibili")
        }
        #expect(lockedCoord.pendingLaunchCount(forSerial: "192.0.2.88:5555") == 2)
        #expect(lockedCoord.activeSheetRequest?.pendingAppTitles == ["WeChat", "Bilibili"])
        #expect(launchedApps.isEmpty)

        // Complete unlock -> closes sheet and runs both queued launches in order
        let deviceKey = DeviceUnlockCoordinator.normalizedDeviceKey(forSerial: "192.0.2.88:5555")
        lockedCoord.completeUnlock(forDeviceKey: deviceKey)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(lockedCoord.activeSheetRequest == nil)
        #expect(launchedApps == ["WeChat", "Bilibili"])

        // 3. Skip & Open proceeds immediately; Cancel clears queue without running
        launchedApps.removeAll()
        lockedCoord.requestLaunch(serial: "192.0.2.90:5555", deviceDisplayName: "Phone2", appTitle: "Settings") {
            launchedApps.append("Settings")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let key2 = DeviceUnlockCoordinator.normalizedDeviceKey(forSerial: "192.0.2.90:5555")
        lockedCoord.skipAndProceed(forDeviceKey: key2)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(launchedApps == ["Settings"])

        launchedApps.removeAll()
        lockedCoord.requestLaunch(serial: "192.0.2.91:5555", deviceDisplayName: "Phone3", appTitle: "Maps") {
            launchedApps.append("Maps")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let key3 = DeviceUnlockCoordinator.normalizedDeviceKey(forSerial: "192.0.2.91:5555")
        lockedCoord.cancelUnlock(forDeviceKey: key3)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(lockedCoord.activeSheetRequest == nil)
        #expect(launchedApps.isEmpty)

        // 4. Silent wake path for .asleepNoLock -> wakes screen and proceeds without showing unlock sheet
        var wakeCalled = false
        var asleepStage = 0
        let wakeCoord = DeviceUnlockCoordinator(
            prefs: prefs,
            probeLockState: { _ in
                let cur = await MainActor.run { () -> Int in
                    let v = asleepStage
                    asleepStage += 1
                    return v
                }
                return cur == 0 ? .asleepNoLock : .unlocked
            },
            wakeScreen: { _ in
                await MainActor.run { wakeCalled = true }
            },
            encoderReleaseGraceNanoseconds: 0
        )
        launchedApps.removeAll()
        wakeCoord.requestLaunch(serial: "192.0.2.92:5555", deviceDisplayName: "Phone4", appTitle: "Notes") {
            launchedApps.append("Notes")
        }
        try? await Task.sleep(nanoseconds: 320_000_000)
        #expect(wakeCalled == true)
        #expect(wakeCoord.activeSheetRequest == nil)
        #expect(launchedApps == ["Notes"])
    }

    @Test func multiWindowPreferences_audioAndUnlockDefaultsAndPersistence() {
        let suiteName = "com.scrcpy.test.audiounlockprefs.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let store = MultiWindowPreferencesStore(userDefaults: ud)
        #expect(store.autoEnableMultiWindowAudio == true)
        #expect(store.multiWindowAudioDuplicateToPhone == false)
        #expect(store.checkDeviceUnlockBeforeLaunch == true)

        store.autoEnableMultiWindowAudio = false
        store.multiWindowAudioDuplicateToPhone = true
        store.checkDeviceUnlockBeforeLaunch = false

        let reloaded = MultiWindowPreferencesStore(userDefaults: ud)
        #expect(reloaded.autoEnableMultiWindowAudio == false)
        #expect(reloaded.multiWindowAudioDuplicateToPhone == true)
        #expect(reloaded.checkDeviceUnlockBeforeLaunch == false)

        // Also verify payload bypassPreLaunchUnlockGate defaults false and round-trips through Codable & NSUserActivity
        let payload = VirtualAppWindowPayload(
            sessionID: UUID(),
            host: "192.0.2.10",
            port: "5555",
            packageName: "com.tencent.mm",
            appLabel: "WeChat",
            deviceDisplayName: "Phone"
        )
        #expect(payload.bypassPreLaunchUnlockGate == false)
        let bypassed = payload.withBypassPreLaunchUnlockGate(true)
        #expect(bypassed.bypassPreLaunchUnlockGate == true)
        let restored = VirtualAppWindowPayload(userActivity: bypassed.toUserActivity())
        #expect(restored?.bypassPreLaunchUnlockGate == true)
    }

    // MARK: - First-Open Multi-Window Viewport Sizing & iPhone Black-Bar Prevention Tests

    @Test func virtualDisplayCalculator_iPhoneFullScreenAndSafeAreaMinimizeAspectErrorAndPreservePhoneDPI() {
        let phoneCases: [(name: String, size: CGSize, scale: CGFloat, cap: VirtualDisplayResolutionCap)] = [
            ("iPhone 16 Pro Full Native", CGSize(width: 402, height: 874), 3.0, .native),
            ("iPhone 16 Pro Full 1920", CGSize(width: 402, height: 874), 3.0, .hd1920),
            ("iPhone 16 Pro Full 1280", CGSize(width: 402, height: 874), 3.0, .balanced1280),
            ("iPhone 16 Pro SafeArea Native", CGSize(width: 402, height: 778), 3.0, .native),
            ("iPhone 16 Pro Max Full Native", CGSize(width: 440, height: 956), 3.0, .native),
            ("iPhone 15/14 Full Native", CGSize(width: 390, height: 844), 3.0, .native),
        ]

        for item in phoneCases {
            let spec = VirtualDisplayResolutionCalculator.calculateSpec(
                forWindowSize: item.size,
                scale: item.scale,
                dpiMode: .autoTablet,
                maxLongEdge: item.cap.maxLongEdge,
                isPad: false
            )
            // Strictly 16px encoder aligned and within cap
            #expect(spec.width % 16 == 0)
            #expect(spec.height % 16 == 0)
            #expect(max(spec.width, spec.height) <= item.cap.maxLongEdge)

            // Aspect ratio closely matches the iPhone container (< 1.0% error -> visually zero black bars)
            let targetAspect = Double(item.size.width / item.size.height)
            let actualAspect = Double(spec.width) / Double(spec.height)
            let relativeAspectError = abs(actualAspect - targetAspect) / targetAspect
            #expect(relativeAspectError < 0.01)

            // Aspect-fit video rect covers >= 99% of both container width and height without cropping
            let containerBounds = CGRect(origin: .zero, size: item.size)
            let fitted = IPadWindowViewportCalculator.aspectFitVideoRect(
                videoSize: CGSize(width: spec.width, height: spec.height),
                inWindowBounds: containerBounds
            )
            #expect(fitted.width / item.size.width >= 0.99)
            #expect(fitted.height / item.size.height >= 0.99)
            #expect(fitted.width <= item.size.width + 0.01)
            #expect(fitted.height <= item.size.height + 0.01)

            // Phone Auto DPI keeps smallestWidthDp in comfortable phone range (~350-450dp, never tablet >= 600dp)
            let swDp = Double(min(spec.width, spec.height)) * 160.0 / Double(spec.dpi)
            #expect(swDp >= 350.0 && swDp <= 460.0)
        }

        // Verify iPhone 16 Pro native exact optimal 16px match: 1200x2608 (0.037% aspect error)
        let iphone16Pro = VirtualDisplayResolutionCalculator.calculateSpec(
            forWindowSize: CGSize(width: 402, height: 874),
            scale: 3.0,
            dpiMode: .autoTablet,
            maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
            isPad: false
        )
        #expect(iphone16Pro.width == 1200)
        #expect(iphone16Pro.height == 2608)
        #expect(iphone16Pro.dpi == 480)
    }

    @Test func virtualDisplayCalculator_iPadMultiWindowOrientationsAndNarrowSplitPreserveAspect() {
        let padCases: [(size: CGSize, scale: CGFloat, expectPortrait: Bool)] = [
            (CGSize(width: 1210, height: 834), 2.0, false),   // iPad Pro 11" landscape full
            (CGSize(width: 834, height: 1210), 2.0, true),    // iPad Pro 11" portrait full
            (CGSize(width: 600, height: 834), 2.0, true),     // iPad 50/50 split
            (CGSize(width: 320, height: 834), 2.0, true),     // iPad narrow Slide Over
            (CGSize(width: 780, height: 620), 2.0, false),    // Stage Manager freeform window
        ]

        for item in padCases {
            let spec = VirtualDisplayResolutionCalculator.calculateSpec(
                forWindowSize: item.size,
                scale: item.scale,
                dpiMode: .autoTablet,
                maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
                isPad: true
            )
            #expect(spec.width % 16 == 0)
            #expect(spec.height % 16 == 0)
            #expect((spec.height > spec.width) == item.expectPortrait)

            let targetAspect = Double(item.size.width / item.size.height)
            let actualAspect = Double(spec.width) / Double(spec.height)
            let relativeAspectError = abs(actualAspect - targetAspect) / targetAspect
            #expect(relativeAspectError < 0.015)
        }
    }

    @Test @MainActor func initialViewportCoordinator_ignoresZeroStabilizesTransitionsAndPreservesFullBoundsAcrossUnlock() async {
        // 1. Safe-area reconstruction helper restores exact iPhone 16 Pro edge-to-edge full size
        let reconstructed = VirtualWindowInitialViewportCoordinator.fullContainerSize(
            geometrySize: CGSize(width: 402, height: 778),
            topInset: 62,
            bottomInset: 34,
            leadingInset: 0,
            trailingInset: 0
        )
        #expect(reconstructed == CGSize(width: 402, height: 874))

        // 2. Zero or sub-minimum bounds NEVER trigger premature launch
        let coord = VirtualWindowInitialViewportCoordinator(
            stabilizationDelay: 0.05,
            maxWaitAfterFirstValid: 0.20
        )
        var committedStarts: [(CGSize, CGFloat)] = []
        coord.recordMeasuredViewport(size: .zero, scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        coord.recordMeasuredViewport(size: CGSize(width: 0, height: 874), scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        coord.recordMeasuredViewport(size: CGSize(width: 100, height: 100), scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(committedStarts.isEmpty)
        #expect(coord.hasCommittedInitialLaunch == false)
        #expect(coord.latestValidViewport == nil)

        // 3. Transient layout size followed by real full screen settles to the final size and commits ONCE
        coord.recordMeasuredViewport(size: CGSize(width: 402, height: 778), scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        coord.recordMeasuredViewport(size: CGSize(width: 402, height: 874), scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        try? await Task.sleep(nanoseconds: 90_000_000)
        #expect(committedStarts.count == 1)
        #expect(committedStarts.first?.0 == CGSize(width: 402, height: 874))
        #expect(committedStarts.first?.1 == 3.0)
        #expect(coord.hasCommittedInitialLaunch == true)

        // 4. Subsequent resize updates latestValidViewport without double-launching
        coord.recordMeasuredViewport(size: CGSize(width: 874, height: 402), scale: 3.0) { s, sc in
            committedStarts.append((s, sc))
        }
        #expect(committedStarts.count == 1)
        #expect(coord.latestValidViewport?.size == CGSize(width: 874, height: 402))

        // 5. Post-unlock resume on iPad uses the target window's FULL bounds, never the 440x760 unlock mini-window size
        let unlockCoord = VirtualWindowInitialViewportCoordinator(
            stabilizationDelay: 0.0,
            maxWaitAfterFirstValid: 0.05
        )
        var initialPadLaunch: CGSize? = nil
        unlockCoord.recordMeasuredViewport(size: CGSize(width: 1180, height: 820), scale: 2.0) { s, _ in
            initialPadLaunch = s
        }
        #expect(initialPadLaunch == CGSize(width: 1180, height: 820))

        // Even if the user resized the target window while the compact unlock mini-window was overlaid,
        // resuming after unlock picks the target window's latest full bounds (never 440x760).
        unlockCoord.recordMeasuredViewport(size: CGSize(width: 1210, height: 834), scale: 2.0) { _, _ in }
        let resumed = unlockCoord.resolvedViewportForResumeOrReconnect(
            fallbackWindowSize: CGSize(width: 440, height: 760),
            fallbackScale: 2.0
        )
        #expect(resumed?.size == CGSize(width: 1210, height: 834))
        #expect(resumed?.scale == 2.0)

        // Unlock mirror session itself ignores viewport resize notifications and never sends RESIZE_DISPLAY
        let unlockMirror = NativeMainDisplayUnlockSession()
        unlockMirror.handleViewportSizeChanged(CGSize(width: 440, height: 760), scale: 2.0)
        #expect(unlockMirror.videoSize == .zero)
    }

    @Test @MainActor func nativeSession_preservesConnectingViewportUpdatesAndReconcilesMismatchedInitialStream() {
        let payload = VirtualAppWindowPayload(
            sessionID: UUID(),
            host: "192.0.2.77",
            port: "5555",
            packageName: "com.tencent.mm",
            appLabel: "WeChat",
            deviceDisplayName: "Phone"
        )
        let session = NativeVirtualAppSession(payload: payload)

        // Viewport updates arriving before streaming starts must be preserved (not silently dropped)
        session.handleViewportSizeChanged(.zero, scale: 3.0)
        #expect(session.trackedViewportSizePoints == .zero)
        #expect(session.hasPendingPostConnectViewportSync == false)

        session.handleViewportSizeChanged(CGSize(width: 402, height: 874), scale: 3.0)
        #expect(session.trackedViewportSizePoints == CGSize(width: 402, height: 874))
        #expect(session.hasPendingPostConnectViewportSync == true)

        // Reconciliation detects safe-area mismatch (1200x2320 vs full 402x874 @3x -> 1200x2608)
        let reconcileNeeded = NativeVirtualAppSession.targetSpecForViewportReconciliation(
            currentVideoSize: CGSize(width: 1200, height: 2320),
            latestViewportPoints: CGSize(width: 402, height: 874),
            scale: 3.0,
            dpiMode: .autoTablet,
            customDPI: nil,
            maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
            isPad: false
        )
        #expect(reconcileNeeded?.width == 1200)
        #expect(reconcileNeeded?.height == 2608)

        // Once already aligned to 1200x2608, reconciliation returns nil (no redundant RESIZE_DISPLAY)
        let alreadyAligned = NativeVirtualAppSession.targetSpecForViewportReconciliation(
            currentVideoSize: CGSize(width: 1200, height: 2608),
            latestViewportPoints: CGSize(width: 402, height: 874),
            scale: 3.0,
            dpiMode: .autoTablet,
            customDPI: nil,
            maxLongEdge: VirtualDisplayResolutionCap.native.maxLongEdge,
            isPad: false
        )
        #expect(alreadyAligned == nil)
    }

    // MARK: - Unlock Mini-Window Touch Isolation & Non-Draggable Modal Presentation Tests

    @Test @MainActor func nativeDisplayView_blocksExternalPanAndSwipeGesturesWhilePreservingTrackpadScroll() {
        let ancestorContainer = UIView(frame: CGRect(x: 0, y: 0, width: 440, height: 760))
        let displayView = NativeVirtualAppDisplayUIView(frame: CGRect(x: 20, y: 80, width: 260, height: 560))
        ancestorContainer.addSubview(displayView)

        #expect(displayView.isUserInteractionEnabled == true)
        #expect(displayView.isMultipleTouchEnabled == true)

        // 1. Own indirect trackpad/mouse scroll-wheel pan gesture remains allowed and never steals finger touches
        let ownTrackpadScroll = displayView.trackpadScrollGesture
        #expect(ownTrackpadScroll != nil)
        if let ownTrackpadScroll {
            #expect(ownTrackpadScroll.maximumNumberOfTouches == 0)
            #expect(ownTrackpadScroll.cancelsTouchesInView == false)
            #expect(displayView.gestureRecognizerShouldBegin(ownTrackpadScroll) == true)
            #expect(NativeVirtualAppDisplayUIView.shouldBlockExternalGestureRecognizer(ownTrackpadScroll, for: displayView) == false)
        }

        // 2. External ancestor pan / screen-edge pan / swipe gestures (e.g. sheet dismiss, ScrollView, nav pop) MUST be blocked
        let sheetLikePan = UIPanGestureRecognizer()
        ancestorContainer.addGestureRecognizer(sheetLikePan)
        #expect(NativeVirtualAppDisplayUIView.shouldBlockExternalGestureRecognizer(sheetLikePan, for: displayView) == true)
        #expect(displayView.gestureRecognizerShouldBegin(sheetLikePan) == false)

        let edgePan = UIScreenEdgePanGestureRecognizer()
        ancestorContainer.addGestureRecognizer(edgePan)
        #expect(NativeVirtualAppDisplayUIView.shouldBlockExternalGestureRecognizer(edgePan, for: displayView) == true)
        #expect(displayView.gestureRecognizerShouldBegin(edgePan) == false)

        let ancestorSwipe = UISwipeGestureRecognizer()
        ancestorContainer.addGestureRecognizer(ancestorSwipe)
        #expect(NativeVirtualAppDisplayUIView.shouldBlockExternalGestureRecognizer(ancestorSwipe, for: displayView) == true)
        #expect(displayView.gestureRecognizerShouldBegin(ancestorSwipe) == false)

        let unattachedPan = UIPanGestureRecognizer()
        #expect(displayView.gestureRecognizerShouldBegin(unattachedPan) == false)

        // 3. Non-pan/swipe external gestures are not falsely classified as drag-stealing gestures
        let ancestorTap = UITapGestureRecognizer()
        ancestorContainer.addGestureRecognizer(ancestorTap)
        #expect(NativeVirtualAppDisplayUIView.shouldBlockExternalGestureRecognizer(ancestorTap, for: displayView) == false)
    }

    @Test @MainActor func deviceUnlockModalPolicy_configuresNonDraggableOverFullScreenWithoutSheetController() {
        let content = DeviceUnlockModalOverlayContainerView(
            serial: "192.0.2.55:5555",
            deviceDisplayName: "Android Phone",
            targetAppTitle: "WeChat",
            onUnlocked: {},
            onSkipAndProceed: {},
            onCancel: {}
        )
        let hostingController = UIHostingController(rootView: content)
        DeviceUnlockModalPresentationPolicy.configureNonDraggableModalController(hostingController)

        // Must completely bypass UISheetPresentationController so iPadOS never drags/rubber-bands the modal card
        #expect(hostingController.modalPresentationStyle == .overFullScreen)
        #expect(hostingController.modalTransitionStyle == .crossDissolve)
        #expect(hostingController.isModalInPresentation == true)
        #expect(hostingController.sheetPresentationController == nil)
        #expect(hostingController.view.backgroundColor == .clear)
    }

    @Test func unlockMiniWindow_directTouchCoordinateMappingMatchesPortraitPhoneScreen() {
        let previewBounds = CGRect(x: 0, y: 0, width: 270, height: 585)
        let phoneResolution = CGSize(width: 1080, height: 2340)

        // Exact center tap
        let center = IPadWindowViewportCalculator.mapWindowPointToRemoteFrame(
            point: CGPoint(x: 135, y: 292.5),
            windowBounds: previewBounds,
            remoteFrameSize: phoneResolution
        )
        #expect(center == CGPoint(x: 540, y: 1170))

        // Bottom-to-top unlock swipe start & end points map cleanly without distortion
        let swipeStart = IPadWindowViewportCalculator.mapWindowPointToRemoteFrame(
            point: CGPoint(x: 135, y: 526.5),
            windowBounds: previewBounds,
            remoteFrameSize: phoneResolution
        )
        let swipeEnd = IPadWindowViewportCalculator.mapWindowPointToRemoteFrame(
            point: CGPoint(x: 135, y: 117.0),
            windowBounds: previewBounds,
            remoteFrameSize: phoneResolution
        )
        #expect(swipeStart == CGPoint(x: 540, y: 2106))
        #expect(swipeEnd == CGPoint(x: 540, y: 468))
    }

    @Test func adbClientConnect_fastRejectsUnreachableBlackholeIPWithoutStallingCommandLock() async {
        // 1. Verify target parser covers IPv4, bracketed IPv6, hostname, and implicit 5555 port
        var parsedHost: NSString? = nil
        var parsedPort: Int32 = 0
        #expect(ADBClient.parseConnectTarget("192.168.1.217:5555", host: &parsedHost, port: &parsedPort) == true)
        #expect(parsedHost == "192.168.1.217" && parsedPort == 5555)

        parsedHost = nil; parsedPort = 0
        #expect(ADBClient.parseConnectTarget("[fd9a:9db2:368b::1]:37123", host: &parsedHost, port: &parsedPort) == true)
        #expect(parsedHost == "fd9a:9db2:368b::1" && parsedPort == 37123)

        parsedHost = nil; parsedPort = 0
        #expect(ADBClient.parseConnectTarget("redmi-k90.local", host: &parsedHost, port: &parsedPort) == true)
        #expect(parsedHost == "redmi-k90.local" && parsedPort == 5555)

        // 2. Pick a guaranteed non-loopback unreachable target that local VPN/TUN proxies will NOT
        // synthesize a fake TCP ACK for: prefer this device's own non-loopback LAN IPv4 on port 1
        // (immediate kernel ECONNREFUSED on-interface), falling back to an unresolvable `.invalid` host.
        let unreachableTarget: String = {
            var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
            if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
                defer { freeifaddrs(first) }
                var ptr: UnsafeMutablePointer<ifaddrs>? = first
                while let cur = ptr {
                    defer { ptr = cur.pointee.ifa_next }
                    let flags = Int32(cur.pointee.ifa_flags)
                    let isUp = (flags & IFF_UP) != 0
                    let isLoopback = (flags & IFF_LOOPBACK) != 0
                    guard isUp, !isLoopback, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                        continue
                    }
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostBuf)
                        if !ip.isEmpty && !ip.hasPrefix("127.") {
                            return "\(ip):1"
                        }
                    }
                }
            }
            return "unreachable-adb-target.invalid:5555"
        }()

        // 3. Direct lock-free pre-probe rejects unreachable target promptly and allows loopback
        var probeErr: Int32 = 0
        #expect(ADBClient.preProbeTCPReachable(forTarget: unreachableTarget, timeoutMs: 800, errorCode: &probeErr) == false)
        #expect(probeErr != 0)
        #expect(ADBClient.preProbeTCPReachable(forTarget: "127.0.0.1:5555", timeoutMs: 200, errorCode: nil) == true)

        // 4. `executeADBCommand(["connect", unreachableTarget])` fast-rejects BEFORE taking `commandLock`
        //    and never stalls a concurrent `adb devices` call.
        let adb = ADBClient.shared()
        _ = adb.ensureADBLaunched()

        let start = CFAbsoluteTimeGetCurrent()
        async let connectOutcome: (output: String, elapsed: Double) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let t0 = CFAbsoluteTimeGetCurrent()
                var rc: Int32 = -1
                let out = adb.executeADBCommand(["connect", unreachableTarget], returnCode: &rc) ?? ""
                let dt = CFAbsoluteTimeGetCurrent() - t0
                continuation.resume(returning: (out, dt))
            }
        }

        let devicesElapsed: Double = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let t0 = CFAbsoluteTimeGetCurrent()
                var rc: Int32 = -1
                _ = adb.executeADBCommand(["devices"], returnCode: &rc)
                continuation.resume(returning: CFAbsoluteTimeGetCurrent() - t0)
            }
        }

        let result = await connectOutcome
        let totalElapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(result.output.lowercased().contains("unable to connect"))
        #expect(result.output.lowercased().contains("pre-probe"))
        #expect(result.elapsed < 3.0)
        #expect(totalElapsed < 3.5)
        #expect(devicesElapsed < 0.8)
    }

    @Test @MainActor func deviceUnlockCoordinator_hardTimeoutFailsOpenAndResetsCheckingState() async {
        let suiteName = "com.scrcpy.test.unlocktimeout.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        let prefs = MultiWindowPreferencesStore(userDefaults: ud)
        prefs.checkDeviceUnlockBeforeLaunch = true

        let stalledCoord = DeviceUnlockCoordinator(
            prefs: prefs,
            probeLockState: { _ in
                // Simulate a non-cooperative 10s stall inside lock probe
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .locked
            },
            wakeScreen: { _ in },
            encoderReleaseGraceNanoseconds: 0,
            probeHardTimeoutSeconds: 0.25
        )

        var proceeded = false
        let start = CFAbsoluteTimeGetCurrent()
        stalledCoord.requestLaunch(
            serial: "192.0.2.254:5555",
            deviceDisplayName: "REDMI K90 Ultra",
            appTitle: "WeChat"
        ) {
            proceeded = true
        }

        // Checking state flips true immediately while probe is in flight
        #expect(stalledCoord.isCheckingLockState == true)

        // Wait up to 1.2s for the 0.25s hard timeout to fire and fail open
        let deadline = CFAbsoluteTimeGetCurrent() + 1.2
        while !proceeded && CFAbsoluteTimeGetCurrent() < deadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(proceeded == true)
        #expect(elapsed < 1.0)
        #expect(stalledCoord.isCheckingLockState == false)
        #expect(stalledCoord.activeSheetRequest == nil)
    }

    @Test func androidLockStateProbe_usesLightweightWindowPolicyCommandAndParsesHyperOSOutputs() {
        let cmd = AndroidLockStateProbe.combinedProbeShellCommand
        #expect(cmd.contains("dumpsys window policy 2>/dev/null"))
        #expect(!cmd.contains("dumpsys window 2>/dev/null"))
        #expect(cmd.contains("dumpsys trust 2>/dev/null"))
        #expect(cmd.contains("dumpsys power 2>/dev/null"))

        // HyperOS Android 17 window policy output (locked while awake)
        let hyperOSPolicyLocked = """
            mShowingLockscreen=true mDreamingLockscreen=false
            isStatusBarKeyguard=true
        ---TRUST---
            User "Owner" (id=0): deviceLocked=1
        ---POWER---
            mWakefulness=Awake
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: hyperOSPolicyLocked) == .locked)

        // HyperOS Android 17 window policy output (unlocked)
        let hyperOSPolicyUnlocked = """
            mShowingLockscreen=false mDreamingLockscreen=false
            isStatusBarKeyguard=false
        ---TRUST---
            User "Owner" (id=0): deviceLocked=0
        ---POWER---
            mWakefulness=Awake
        """
        #expect(AndroidLockStateProbe.parseLockState(fromCombinedOutput: hyperOSPolicyUnlocked) == .unlocked)
    }

    @Test func deviceAppLauncherSerialPolicy_doesNotLeakUnverifiedStalePrimaryIP() {
        // Offline stale primary IP must NOT seed `resolvedSerial` or activate `DeviceControlCenterBar`
        let offlineInitial = DeviceAppLauncherSerialPolicy.initialCachedSerial(
            host: "192.168.1.217",
            port: "5555",
            isTransportOnline: { _ in false }
        )
        #expect(offlineInitial.isEmpty)
        #expect(
            DeviceAppLauncherSerialPolicy.shouldReuseCachedSerial(
                "192.168.1.217:5555",
                isTransportOnline: { _ in false }
            ) == false
        )

        // Only an already-verified online local ADB transport is seeded/reused immediately
        let onlineInitial = DeviceAppLauncherSerialPolicy.initialCachedSerial(
            host: "192.168.1.128",
            port: "5555",
            isTransportOnline: { $0 == "192.168.1.128:5555" }
        )
        #expect(onlineInitial == "192.168.1.128:5555")
        #expect(
            DeviceAppLauncherSerialPolicy.shouldReuseCachedSerial(
                "192.168.1.128:5555",
                isTransportOnline: { $0 == "192.168.1.128:5555" }
            ) == true
        )
        #expect(
            DeviceAppLauncherSerialPolicy.shouldReuseCachedSerial(
                "",
                isTransportOnline: { _ in true }
            ) == false
        )
    }

    @Test func adbDiscovery_matchesAltdbServiceNameAcrossDHCPIPChanges() {
        // Saved REDMI K90 Ultra card whose primary host is stale DHCP IP 192.168.1.217:5555,
        // with persisted `altdb-*` mDNS service name.
        let session = ScrcpySessionModel(host: "adb://192.168.1.217", port: "5555", sessionName: "REDMI K90 Ultra")
        session.discoveryServiceName = "altdb-636ae8595e4f674b46adb0a4f7e64bd3"
        session.deviceCanonicalKey = "serial:83f20d22"

        // Device later renews DHCP to a brand-new IP 192.168.1.199:5555 with empty TXT record.
        let rotatedAltdb = DiscoveredADBService(
            kind: .tlsConnect,
            serviceName: "altdb-636ae8595e4f674b46adb0a4f7e64bd3",
            host: "192.168.1.199",
            port: 5555,
            txtRecord: [:],
            discoveredAt: Date()
        )
        // Unrelated other phone with conflicting canonical serial must NOT match.
        let otherPhone = DiscoveredADBService(
            kind: .tlsConnect,
            serviceName: "adb-64482d3d-PoDkSR",
            host: "192.168.1.223",
            port: 34191,
            txtRecord: ["serial": "64482d3d"],
            discoveredAt: Date()
        )

        let matched = ADBDiscoveryService.matchDiscoveredEndpoints(
            for: session,
            services: [otherPhone, rotatedAltdb]
        )
        #expect(matched.count == 1)
        #expect(matched.first?.formattedSerial == "192.168.1.199:5555")
        #expect(matched.first?.source == .mdnsTLS)
    }

    // MARK: - 14. Multi-Window Direct Keyboard, Focus Probe & Clipboard Echo Suppression

    @Test func serverCommandBuilder_supportsHideAndLocalDisplayImePolicies() {
        let spec = VirtualDisplaySpec(width: 1080, height: 1440, dpi: 220)

        let defaultHide = ScrcpyV4ServerLaunchConfig(scid: 0x0000_0101, displaySpec: spec)
        #expect(defaultHide.displayImePolicy == .hide)
        #expect(defaultHide.buildShellCommand().contains("display_ime_policy=hide"))

        let explicitLocal = ScrcpyV4ServerLaunchConfig(
            scid: 0x0000_0102,
            displaySpec: spec,
            displayImePolicy: .local
        )
        #expect(explicitLocal.displayImePolicy == .local)
        #expect(explicitLocal.buildShellCommand().contains("display_ime_policy=local"))
    }

    @Test func inputFocusProbe_parsesCrossROMOutputsAndEnforcesDisplayIsolation() {
        // 1. AOSP / Android 15 with display_ime_policy=hide (mInputShown=false, inputType!=0 on display 7)
        let aospHiddenEditable = """
          mCurDisplayId=7
          mCurFocusedWindow=Window{3a1b9c u0 com.tencent.mm/.ui.LauncherUI}
          mCurFocusedWindowClient=ClientState{1122334 uid=10234 pid=9182 displayId=7}
          mCurEditorInfo=EditorInfo{inputType=0x20001 imeOptions=0x40000004 packageName=com.tencent.mm}
          mInputShown=false
          mImeHiddenByDisplayPolicy=true
        """
        let r1 = AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: aospHiddenEditable, expectedDisplayId: 7)
        #expect(
            r1 == .focusedEditable(
                AndroidInputFocusState(
                    isEditing: true,
                    displayId: 7,
                    inputType: 0x20001,
                    isPassword: false,
                    keyboardKind: .standard,
                    isInputShown: false,
                    isHiddenByDisplayPolicy: true
                )
            )
        )

        // Same dump queried from sibling window display 9 MUST NOT trigger popup!
        let r1Other = AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: aospHiddenEditable, expectedDisplayId: 9)
        #expect(r1Other == .otherDisplay(displayId: 7))

        // 2. HyperOS / Android 16 multi-user UserData dump with numeric password field on display 12
        let hyperOSPassword = """
          mCurClient=ClientState{aaa uid=1000 pid=2001 displayId=0}
          mCurFocusedWindow=null
          mCurEditorInfo=EditorInfo{inputType=0x0}
          mInputShown=false
          mCurClient=ClientState{bbb uid=10301 pid=8844 displayId=12}
          mCurFocusedWindow=Window{99ff u0 com.eg.android.AlipayGphone/.PayActivity}
          mCurEditorInfo=EditorInfo{inputType=0x12 packageName=com.eg.android.AlipayGphone}
          mInputShown=false
          mImeHiddenByDisplayPolicy=true
        """
        let r2 = AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: hyperOSPassword, expectedDisplayId: 12)
        if case .focusedEditable(let state) = r2 {
            #expect(state.displayId == 12)
            #expect(state.isPassword == true)
            #expect(state.keyboardKind == .number)
        } else {
            Issue.record("Expected focusedEditable for numeric password field, got \(r2)")
        }

        // 3. ColorOS / legacy `mCurAttribute` with web password (0xe1) and phone pad (0x3)
        let colorOSWebPassword = """
          mCurFocusedWindowClient=ClientState{7788 displayId=5}
          mCurAttribute=EditorInfo{inputType=0xe1}
          mInputShown=false
        """
        let r3 = AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: colorOSWebPassword, expectedDisplayId: 5)
        if case .focusedEditable(let state) = r3 {
            #expect(state.isPassword == true)
            #expect(state.keyboardKind == .standard)
        } else {
            Issue.record("Expected focusedEditable for web password, got \(r3)")
        }

        let phoneInput = """
          mCurDisplayId=6
          mCurEditorInfo=EditorInfo{inputType=3}
          mInputShown=false
        """
        let r4 = AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: phoneInput, expectedDisplayId: 6)
        if case .focusedEditable(let state) = r4 {
            #expect(state.isPassword == false)
            #expect(state.keyboardKind == .phone)
        } else {
            Issue.record("Expected focusedEditable for phone input, got \(r4)")
        }

        // 4. Non-editable tap on same virtual display -> focusedNonEditable (allows auto-dismiss)
        let nonEditable = """
          mCurDisplayId=7
          mCurFocusedWindow=Window{4455 u0 com.tencent.mm/.ui.LauncherUI}
          mCurEditorInfo=EditorInfo{inputType=0x0}
          mInputShown=false
        """
        #expect(AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: nonEditable, expectedDisplayId: 7) == .focusedNonEditable(displayId: 7))

        // 5. Empty or Display 0 invalid expectedDisplayId -> unknown (unlock mini-window guard)
        #expect(AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: "", expectedDisplayId: 7) == .unknown)
        #expect(AndroidInputFocusProbe.parseFocusResult(fromDumpsysOutput: aospHiddenEditable, expectedDisplayId: 0) == .unknown)
    }

    @Test @MainActor func directKeyboardProxy_gatesMarkedTextHandlesSentinelBackspaceAndRoutesUnicode() {
        // 1. Pure router checks: ASCII -> INJECT_TEXT, CJK/Emoji -> SET_CLIPBOARD(paste: true), Enter -> KEYCODE_ENTER
        #expect(VirtualAppDirectKeyboardRouter.routeCommittedText("\u{200B}Hello 123!") == [.injectASCII("Hello 123!")])
        #expect(VirtualAppDirectKeyboardRouter.routeCommittedText("\u{200B}你好世界") == [.pasteUnicode("你好世界")])
        #expect(VirtualAppDirectKeyboardRouter.routeCommittedText("\u{200B}\n") == [.tapKeycode(AndroidKeycode.enter.rawValue)])
        #expect(
            VirtualAppDirectKeyboardRouter.routeCommittedText("发送消息\n")
                == [.pasteUnicode("发送消息"), .tapKeycode(AndroidKeycode.enter.rawValue)]
        )
        #expect(VirtualAppDirectKeyboardRouter.routeCommittedText("\u{200B}") == [])

        // 2. Proxy sentinel Backspace emits exactly ONE KEYCODE_DEL without double-firing
        let proxy = VirtualAppDirectKeyboardProxyView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), textContainer: nil)
        var emitted: [VirtualAppDirectKeyboardAction] = []
        var markedHistory: [String?] = []
        proxy.onEmitAction = { emitted.append($0) }
        proxy.onMarkedTextChanged = { markedHistory.append($0) }

        proxy.deleteBackward()
        #expect(emitted == [.tapKeycode(AndroidKeycode.del.rawValue)])
        #expect(proxy.text == VirtualAppDirectKeyboardRouter.sentinel)

        // 3. Marked text (Pinyin composition) MUST NOT emit raw letters to Android
        emitted.removeAll()
        proxy.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        proxy.textViewDidChange(proxy)
        #expect(emitted.isEmpty)
        #expect(markedHistory.last == "nihao")

        // Backspace during composition deletes local Pinyin only, zero KEYCODE_DEL sent
        proxy.deleteBackward()
        #expect(emitted.isEmpty)

        // Committing CJK clears markedText and emits pasteUnicode once
        proxy.unmarkText()
        proxy.text = VirtualAppDirectKeyboardRouter.sentinel + "你好"
        proxy.textViewDidChange(proxy)
        #expect(emitted == [.pasteUnicode("你好")])
        #expect(proxy.text == VirtualAppDirectKeyboardRouter.sentinel)

        // 4. Focus state adapts keyboard traits & off-window deactivateSafely never crashes
        proxy.applyFocusState(
            AndroidInputFocusState(
                isEditing: true,
                displayId: 7,
                inputType: 0x12,
                isPassword: true,
                keyboardKind: .number,
                isInputShown: false,
                isHiddenByDisplayPolicy: true
            )
        )
        #expect(proxy.keyboardType == .numberPad)
        #expect(proxy.autocorrectionType == .no)
        proxy.deactivateSafely()
        #expect(proxy.text == VirtualAppDirectKeyboardRouter.sentinel)
    }

    @Test func clipboardCoordinator_suppressesDirectPasteEchoAndDeduplicatesMultiWindowInbound() {
        var now: TimeInterval = 100.0
        let coord = VirtualAppClipboardCoordinator(
            echoSuppressionWindow: 1.2,
            inboundDedupWindow: 1.5,
            nowProvider: { now }
        )

        // Direct Chinese paste registers echo suppression
        coord.recordDirectPasteEcho(text: "测试中文直输")

        // Echo within 1.2s from sibling virtual window is suppressed
        now = 100.8
        #expect(coord.shouldApplyInboundAndroidClipboard(text: "测试中文直输") == false)

        // Genuine different copy on Android passes through once, then dedups duplicate sibling broadcasts
        #expect(coord.shouldApplyInboundAndroidClipboard(text: "Android copied text") == true)
        now = 101.0
        #expect(coord.shouldApplyInboundAndroidClipboard(text: "Android copied text") == false)

        // After echo window (> 1.2s), copying the same string explicitly on Android is allowed again
        now = 102.5
        #expect(coord.shouldApplyInboundAndroidClipboard(text: "测试中文直输") == true)
    }

    @Test func multiWindowPreferences_keyboardDefaultsAndTextInputPrimaryMigration() {
        let suiteName = "test.multiwindow.keyboard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh defaults
        let fresh = MultiWindowPreferencesStore(userDefaults: defaults)
        #expect(fresh.hideAndroidSoftKeyboard == true)
        #expect(fresh.autoShowLocalKeyboard == true)
        #expect(fresh.primaryFloatingControls.contains(.textInput))
        #expect(FloatingControlItem.textInput.supportsLongPress == true)

        fresh.hideAndroidSoftKeyboard = false
        fresh.autoShowLocalKeyboard = false
        let reloaded = MultiWindowPreferencesStore(userDefaults: defaults)
        #expect(reloaded.hideAndroidSoftKeyboard == false)
        #expect(reloaded.autoShowLocalKeyboard == false)

        // Legacy persisted primary bar without `.textInput` migrates once cleanly
        let legacySuite = "test.multiwindow.keyboard.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(["back", "home", "recents", "rotate"], forKey: "settings.multiwindow.floating.primary_items")

        let migrated = MultiWindowPreferencesStore(userDefaults: legacyDefaults)
        #expect(migrated.primaryFloatingControls.contains(.textInput))

        // User can still customize `.textInput` back to Level 2 without it being forced back
        migrated.setPrimary(.textInput, enabled: false)
        let afterUserRemoval = MultiWindowPreferencesStore(userDefaults: legacyDefaults)
        #expect(!afterUserRemoval.primaryFloatingControls.contains(.textInput))
    }
}

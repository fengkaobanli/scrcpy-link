#!/usr/bin/env python3
"""
Scrcpy Link App Icon Generator (Single Source of Truth — v4-B Flat Arc Pierce)

Generates all vector source files, iOS 18–27 (Default / Dark / Tinted + Live Activity
+ Launch Screen) assets, and Android 8–17 (Adaptive Foreground / Monochrome / Background
color + Legacy mdpi..xxxhdpi square & round) icon assets from one mathematical geometry.

Usage:
    python3 scripts/generate_app_icons.py
    python3 scripts/generate_app_icons.py --bg-color '#14161B'
    python3 scripts/generate_app_icons.py --bg-color '#0F172A' --preview /tmp/preview.png
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

# ---------------------------------------------------------------------------
# Canonical v4-B Geometry Constants (100% centrally symmetric)
# Matched faithfully to /Users/mac/scrcpy-link-icons/v4/style_4_v4b_pierce_flat.png
# ---------------------------------------------------------------------------
DEFAULT_BG_COLOR = "#14161B"
ARC_COLOR = "#FFFFFF"
SHUTTLE_START_COLOR = "#22D3EE"  # Bottom-left cyan
SHUTTLE_END_COLOR = "#34D399"    # Top-right emerald

# Tinted grayscale hierarchy for iOS 18–27 Tinted / Clear modes (transparent background, pure neutral gray)
TINTED_ARC_COLOR = "#FFFFFF"
TINTED_SHUTTLE_START_COLOR = "#C0C0C0"
TINTED_SHUTTLE_END_COLOR = "#DCDCDC"

# Android 13–17 Themed Monochrome hierarchy (transparent background, alpha contrast)
MONO_ARC_ALPHA = 1.0
MONO_SHUTTLE_ALPHA = 0.72

# Normalized radii relative to overall circumradius R (= half of outer diameter D)
RATIO_ARC_OUTER = 0.844
RATIO_ARC_INNER = 0.606
RATIO_SHUTTLE_HALF_W = 0.120  # Full width = 0.240*R (matches arc thickness 0.238*R)

# Platform target circumradii
IOS_CANVAS = 1024.0
IOS_RADIUS = 348.0       # Circumdiameter = 696px = 67.97% of 1024px (golden 66%-70%)

ANDROID_VIEWPORT = 108.0
ANDROID_RADIUS = 30.8    # Circumdiameter = 61.6dp (strictly inside 60–64dp & 66dp safe zone)

# Android legacy mipmap sizes
ANDROID_LEGACY_DENSITIES = [
    ("mdpi", 48),
    ("hdpi", 72),
    ("xhdpi", 96),
    ("xxhdpi", 144),
    ("xxxhdpi", 192),
]

SQRT2 = math.sqrt(2.0)


def normalize_hex_color(value: str) -> str:
    raw = value.strip()
    if raw.startswith("#"):
        raw = raw[1:]
    if not re.fullmatch(r"[0-9a-fA-F]{6}", raw):
        raise ValueError(f"Invalid 6-digit hex color: {value!r} (expected e.g. '#14161B')")
    return f"#{raw.upper()}"


def fmt(val: float) -> str:
    s = f"{val:.3f}".rstrip("0").rstrip(".")
    return "0" if s == "-0" else s


def build_geometry_paths(cx: float, cy: float, radius: float) -> dict[str, object]:
    """Compute exact SVG / Android VectorDrawable paths for v4-B centered at (cx, cy)."""
    r_out = radius * RATIO_ARC_OUTER
    r_in = radius * RATIO_ARC_INNER
    r_cap = radius * RATIO_SHUTTLE_HALF_W
    half_center_span = radius - r_cap

    dl = half_center_span / SQRT2
    dr = r_cap / SQRT2
    grad_d = radius / SQRT2

    # Top-left 90-deg flat-cut annular arc (180 deg -> 270 deg)
    tl_arc = (
        f"M {fmt(cx - r_out)},{fmt(cy)} "
        f"A {fmt(r_out)},{fmt(r_out)} 0 0 1 {fmt(cx)},{fmt(cy - r_out)} "
        f"L {fmt(cx)},{fmt(cy - r_in)} "
        f"A {fmt(r_in)},{fmt(r_in)} 0 0 0 {fmt(cx - r_in)},{fmt(cy)} Z"
    )

    # Bottom-right 90-deg flat-cut annular arc (0 deg -> 90 deg)
    br_arc = (
        f"M {fmt(cx + r_out)},{fmt(cy)} "
        f"A {fmt(r_out)},{fmt(r_out)} 0 0 1 {fmt(cx)},{fmt(cy + r_out)} "
        f"L {fmt(cx)},{fmt(cy + r_in)} "
        f"A {fmt(r_in)},{fmt(r_in)} 0 0 0 {fmt(cx + r_in)},{fmt(cy)} Z"
    )

    # Diagonal 45-deg rounded capsule shuttle (bottom-left -> top-right)
    ax, ay = cx - dl - dr, cy + dl - dr
    bx, by = cx + dl - dr, cy - dl - dr
    cx_p, cy_p = cx + dl + dr, cy - dl + dr
    dx_p, dy_p = cx - dl + dr, cy + dl + dr

    shuttle = (
        f"M {fmt(ax)},{fmt(ay)} "
        f"L {fmt(bx)},{fmt(by)} "
        f"A {fmt(r_cap)},{fmt(r_cap)} 0 0 1 {fmt(cx_p)},{fmt(cy_p)} "
        f"L {fmt(dx_p)},{fmt(dy_p)} "
        f"A {fmt(r_cap)},{fmt(r_cap)} 0 0 1 {fmt(ax)},{fmt(ay)} Z"
    )

    return {
        "tl_arc": tl_arc,
        "br_arc": br_arc,
        "shuttle": shuttle,
        "grad_start": (cx - grad_d, cy + grad_d),
        "grad_end": (cx + grad_d, cy - grad_d),
        "r_out": r_out,
        "r_in": r_in,
        "r_cap": r_cap,
    }


def build_svg(bg_color: str | None, monochrome: bool = False, tinted: bool = False) -> str:
    g = build_geometry_paths(IOS_CANVAS / 2.0, IOS_CANVAS / 2.0, IOS_RADIUS)
    sx, sy = g["grad_start"]
    ex, ey = g["grad_end"]

    bg_elem = ""
    if bg_color is not None:
        bg_elem = f'  <rect width="1024" height="1024" fill="{bg_color}" />\n'

    if monochrome:
        defs = ""
        arc_fill = f'fill="{ARC_COLOR}"'
        shuttle_fill = f'fill="{ARC_COLOR}" fill-opacity="{MONO_SHUTTLE_ALPHA}"'
    elif tinted:
        defs = (
            "  <defs>\n"
            f'    <linearGradient id="shuttleGrad" gradientUnits="userSpaceOnUse" '
            f'x1="{fmt(sx)}" y1="{fmt(sy)}" x2="{fmt(ex)}" y2="{fmt(ey)}">\n'
            f'      <stop offset="0%" stop-color="{TINTED_SHUTTLE_START_COLOR}" />\n'
            f'      <stop offset="100%" stop-color="{TINTED_SHUTTLE_END_COLOR}" />\n'
            "    </linearGradient>\n"
            "  </defs>\n"
        )
        arc_fill = f'fill="{TINTED_ARC_COLOR}"'
        shuttle_fill = 'fill="url(#shuttleGrad)"'
    else:
        defs = (
            "  <defs>\n"
            f'    <linearGradient id="shuttleGrad" gradientUnits="userSpaceOnUse" '
            f'x1="{fmt(sx)}" y1="{fmt(sy)}" x2="{fmt(ex)}" y2="{fmt(ey)}">\n'
            f'      <stop offset="0%" stop-color="{SHUTTLE_START_COLOR}" />\n'
            f'      <stop offset="100%" stop-color="{SHUTTLE_END_COLOR}" />\n'
            "    </linearGradient>\n"
            "  </defs>\n"
        )
        arc_fill = f'fill="{ARC_COLOR}"'
        shuttle_fill = 'fill="url(#shuttleGrad)"'

    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n'
        f"{defs}"
        f"{bg_elem}"
        f'  <path d="{g["tl_arc"]}" {arc_fill} />\n'
        f'  <path d="{g["br_arc"]}" {arc_fill} />\n'
        f'  <path d="{g["shuttle"]}" {shuttle_fill} />\n'
        "</svg>\n"
    )


def build_android_foreground_xml() -> str:
    g = build_geometry_paths(ANDROID_VIEWPORT / 2.0, ANDROID_VIEWPORT / 2.0, ANDROID_RADIUS)
    sx, sy = g["grad_start"]
    ex, ey = g["grad_end"]
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Generated by scripts/generate_app_icons.py (v4-B Flat Arc Pierce) -->\n'
        '<!-- Outer circumdiameter: 61.6dp centered inside 108dp canvas (safe zone 66dp) -->\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    xmlns:aapt="http://schemas.android.com/aapt"\n'
        '    android:width="108dp"\n'
        '    android:height="108dp"\n'
        '    android:viewportWidth="108"\n'
        '    android:viewportHeight="108">\n'
        '\n'
        '    <!-- Top-left 90-degree flat-cut white arc -->\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:pathData="{g["tl_arc"]}" />\n'
        '\n'
        '    <!-- Bottom-right 90-degree flat-cut white arc -->\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:pathData="{g["br_arc"]}" />\n'
        '\n'
        '    <!-- 45-degree cyan-to-emerald diagonal capsule shuttle -->\n'
        f'    <path android:pathData="{g["shuttle"]}">\n'
        '        <aapt:attr name="android:fillColor">\n'
        '            <gradient\n'
        '                android:type="linear"\n'
        f'                android:startX="{fmt(sx)}"\n'
        f'                android:startY="{fmt(sy)}"\n'
        f'                android:endX="{fmt(ex)}"\n'
        f'                android:endY="{fmt(ey)}"\n'
        '                android:tileMode="clamp">\n'
        f'                <item android:offset="0.0" android:color="#FF{SHUTTLE_START_COLOR[1:]}" />\n'
        f'                <item android:offset="1.0" android:color="#FF{SHUTTLE_END_COLOR[1:]}" />\n'
        '            </gradient>\n'
        '        </aapt:attr>\n'
        '    </path>\n'
        '</vector>\n'
    )


def build_android_monochrome_xml() -> str:
    g = build_geometry_paths(ANDROID_VIEWPORT / 2.0, ANDROID_VIEWPORT / 2.0, ANDROID_RADIUS)
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Generated by scripts/generate_app_icons.py (v4-B Themed Monochrome Icon) -->\n'
        '<!-- Android 13–17 Themed Icons: single-color foreground with tonal alpha hierarchy -->\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="108dp"\n'
        '    android:height="108dp"\n'
        '    android:viewportWidth="108"\n'
        '    android:viewportHeight="108">\n'
        '\n'
        '    <!-- Top-left & bottom-right flat-cut arcs (full intensity) -->\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:pathData="{g["tl_arc"]}" />\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:pathData="{g["br_arc"]}" />\n'
        '\n'
        '    <!-- 45-degree diagonal capsule shuttle (subtle alpha contrast for crisp separation) -->\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:fillAlpha="{MONO_SHUTTLE_ALPHA}"\n'
        f'        android:pathData="{g["shuttle"]}" />\n'
        '</vector>\n'
    )


def build_android_adaptive_icon_xml() -> str:
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background" />\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground" />\n'
        '    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />\n'
        '</adaptive-icon>\n'
    )


def update_android_colors_xml(path: Path, bg_color: str) -> None:
    text = path.read_text(encoding="utf-8")
    entry = f'    <color name="ic_launcher_background">{bg_color}</color>'
    pattern = re.compile(r'^[ \t]*<color name="ic_launcher_background">[^<]*</color>', re.MULTILINE)
    if pattern.search(text):
        updated = pattern.sub(entry, text)
    else:
        block = f"\n    <!-- App Launcher Icon Background (Single Source of Truth) -->\n{entry}\n"
        updated = text.replace("</resources>", f"{block}</resources>")
    path.write_text(updated, encoding="utf-8")


SWIFT_RENDERER = r'''
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct RenderJob: Decodable {
    let kind: String          // "icon", "launch", "preview"
    let path: String
    let width: Int
    let height: Int
    let bgHex: String?
    let alpha: Bool
    let mode: String          // "color", "tinted", "mono"
    let radiusRatio: Double   // circumradius / min(w, h)
    let mask: String          // "none", "rounded_square", "circle"
    let maskInset: Double     // fraction of size
    let maskCornerRatio: Double
    let referencePath: String?
}

struct RenderConfig: Decodable {
    let ratioArcOuter: Double
    let ratioArcInner: Double
    let ratioShuttleHalfW: Double
    let shuttleStartHex: String
    let shuttleEndHex: String
    let tintedShuttleStartHex: String
    let tintedShuttleEndHex: String
    let monoShuttleAlpha: Double
    let jobs: [RenderJob]
}

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func parseHex(_ hex: String, alpha: CGFloat = 1.0) -> CGColor {
    let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let val = UInt32(clean, radix: 16) ?? 0
    let r = CGFloat((val >> 16) & 0xFF) / 255.0
    let g = CGFloat((val >> 8) & 0xFF) / 255.0
    let b = CGFloat(val & 0xFF) / 255.0
    return CGColor(colorSpace: srgb, components: [r, g, b, alpha])!
}

func writePNG(_ image: CGImage, to path: String, includeAlpha: Bool) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination at \(path)")
    }
    if includeAlpha {
        CGImageDestinationAddImage(dest, image, nil)
    } else {
        // Re-render into an opaque RGB-only context so PNG encoder outputs 24-bit RGB without alpha channel
        let w = image.width, h = image.height
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info.rawValue) else {
            fatalError("Failed to create opaque context")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let opaqueImg = ctx.makeImage() else { fatalError("Failed to create opaque image") }
        let props: [CFString: Any] = [
            kCGImagePropertyHasAlpha: false
        ]
        CGImageDestinationAddImage(dest, opaqueImg, props as CFDictionary)
    }
    if !CGImageDestinationFinalize(dest) {
        fatalError("Failed to finalize PNG at \(path)")
    }
}

// Draws v4-B in a standard top-left-origin coordinate system (ctx already flipped)
func drawV4BForeground(
    in ctx: CGContext,
    cx: CGFloat,
    cy: CGFloat,
    radius: CGFloat,
    mode: String,
    cfg: RenderConfig,
    monoColor: CGColor? = nil
) {
    let rOut = radius * CGFloat(cfg.ratioArcOuter)
    let rIn = radius * CGFloat(cfg.ratioArcInner)
    let rCap = radius * CGFloat(cfg.ratioShuttleHalfW)
    let halfSpan = radius - rCap
    let invSqrt2 = CGFloat(1.0 / sqrt(2.0))
    let dl = halfSpan * invSqrt2
    let dr = rCap * invSqrt2
    let gradD = radius * invSqrt2

    // 1. Top-left 90-deg flat-cut arc (180 deg -> 270 deg in screen coords: clockwise = false in CG flipped!)
    // Note: in a flipped CGContext (y down), angle 0 is +x, +pi/2 is +y (down), pi is -x (left), -pi/2 is -y (up).
    // CGContext addArc clockwise:false increases angle from pi to 3*pi/2 (180 -> 270 deg, i.e., left -> top).
    let tlArc = CGMutablePath()
    tlArc.move(to: CGPoint(x: cx - rOut, y: cy))
    tlArc.addArc(center: CGPoint(x: cx, y: cy), radius: rOut, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
    tlArc.addLine(to: CGPoint(x: cx, y: cy - rIn))
    tlArc.addArc(center: CGPoint(x: cx, y: cy), radius: rIn, startAngle: 1.5 * .pi, endAngle: .pi, clockwise: true)
    tlArc.closeSubpath()

    // 2. Bottom-right 90-deg flat-cut arc (0 deg -> 90 deg: right -> bottom)
    let brArc = CGMutablePath()
    brArc.move(to: CGPoint(x: cx + rOut, y: cy))
    brArc.addArc(center: CGPoint(x: cx, y: cy), radius: rOut, startAngle: 0, endAngle: 0.5 * .pi, clockwise: false)
    brArc.addLine(to: CGPoint(x: cx, y: cy + rIn))
    brArc.addArc(center: CGPoint(x: cx, y: cy), radius: rIn, startAngle: 0.5 * .pi, endAngle: 0, clockwise: true)
    brArc.closeSubpath()

    let arcColor: CGColor
    if mode == "mono", let mc = monoColor {
        arcColor = mc
    } else {
        arcColor = parseHex("#FFFFFF")
    }
    ctx.setFillColor(arcColor)
    ctx.addPath(tlArc)
    ctx.addPath(brArc)
    ctx.fillPath()

    // 3. Diagonal 45-deg capsule shuttle (bottom-left -> top-right)
    let p1 = CGPoint(x: cx - dl, y: cy + dl)
    let p2 = CGPoint(x: cx + dl, y: cy - dl)
    let aPt = CGPoint(x: p1.x - dr, y: p1.y - dr)
    let bPt = CGPoint(x: p2.x - dr, y: p2.y - dr)
    let dPt = CGPoint(x: p1.x + dr, y: p1.y + dr)

    let shuttle = CGMutablePath()
    shuttle.move(to: aPt)
    shuttle.addLine(to: bPt)
    // Angle from p2 to bPt is -135 deg (-3*pi/4); to cPt is +45 deg (+pi/4), going via top-right (-45 deg) => clockwise: false
    shuttle.addArc(center: p2, radius: rCap, startAngle: -0.75 * .pi, endAngle: 0.25 * .pi, clockwise: false)
    shuttle.addLine(to: dPt)
    // Angle from p1 to dPt is +45 deg (+pi/4); to aPt is -135 deg (5*pi/4), going via bottom-left (+135 deg) => clockwise: false
    shuttle.addArc(center: p1, radius: rCap, startAngle: 0.25 * .pi, endAngle: 1.25 * .pi, clockwise: false)
    shuttle.closeSubpath()

    ctx.saveGState()
    ctx.addPath(shuttle)
    ctx.clip()

    if mode == "mono" {
        let base = monoColor ?? parseHex("#FFFFFF")
        let comps = base.components ?? [1, 1, 1, 1]
        let shaded = CGColor(colorSpace: srgb, components: [comps[0], comps[1], comps[2], CGFloat(cfg.monoShuttleAlpha)])!
        ctx.setFillColor(shaded)
        ctx.fill(CGRect(x: cx - radius - 4, y: cy - radius - 4, width: radius * 2 + 8, height: radius * 2 + 8))
    } else {
        let startColor = mode == "tinted" ? parseHex(cfg.tintedShuttleStartHex) : parseHex(cfg.shuttleStartHex)
        let endColor = mode == "tinted" ? parseHex(cfg.tintedShuttleEndHex) : parseHex(cfg.shuttleEndHex)
        let grad = CGGradient(colorsSpace: srgb, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0])!
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: cx - gradD, y: cy + gradD),
            end: CGPoint(x: cx + gradD, y: cy - gradD),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()
}

func makeFlippedContext(width: Int, height: Int, alpha: Bool) -> CGContext {
    let info = CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info.rawValue)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    // Flip to top-left origin
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func downsample(_ hiRes: CGImage, toWidth w: Int, height h: Int, alpha: Bool) -> CGImage {
    let info = CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.draw(hiRes, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()!
}

func renderIconJob(_ job: RenderJob, cfg: RenderConfig) {
    // Use 4x supersampling for sub-pixel sharpness on small/legacy sizes, 2x for 1024px
    let ss = job.width <= 256 ? 4 : 2
    let rw = job.width * ss
    let rh = job.height * ss
    let ctx = makeFlippedContext(width: rw, height: rh, alpha: job.alpha)

    let rect = CGRect(x: 0, y: 0, width: rw, height: rh)
    let inset = CGFloat(job.maskInset) * CGFloat(min(rw, rh))
    let maskRect = rect.insetBy(dx: inset, dy: inset)

    ctx.saveGState()
    if job.mask == "circle" {
        ctx.addEllipse(in: maskRect)
        ctx.clip()
    } else if job.mask == "rounded_square" {
        let cr = maskRect.width * CGFloat(job.maskCornerRatio)
        let path = CGPath(roundedRect: maskRect, cornerWidth: cr, cornerHeight: cr, transform: nil)
        ctx.addPath(path)
        ctx.clip()
    }

    if let bgHex = job.bgHex {
        ctx.setFillColor(parseHex(bgHex))
        ctx.fill(rect)
    }

    let radius = CGFloat(min(rw, rh)) * CGFloat(job.radiusRatio)
    drawV4BForeground(
        in: ctx,
        cx: CGFloat(rw) / 2.0,
        cy: CGFloat(rh) / 2.0,
        radius: radius,
        mode: job.mode,
        cfg: cfg
    )
    ctx.restoreGState()

    let hi = ctx.makeImage()!
    let finalImg = downsample(hi, toWidth: job.width, height: job.height, alpha: job.alpha)
    writePNG(finalImg, to: job.path, includeAlpha: job.alpha)
}

func renderLaunchJob(_ job: RenderJob, cfg: RenderConfig) {
    // Matches original AppLaunchImage aspect (262x248 @2x, 393x372 @3x):
    // Rounded dark-charcoal v4-B icon centered above a clean "Scrcpy Remote" pill.
    let ss = 2
    let rw = job.width * ss
    let rh = job.height * ss
    let ctx = makeFlippedContext(width: rw, height: rh, alpha: true)

    let w = CGFloat(rw)
    let h = CGFloat(rh)

    // Top rounded-square icon (~64% of height, centered horizontally)
    let iconSize = h * 0.64
    let iconX = (w - iconSize) / 2.0
    let iconY = h * 0.02
    let iconRect = CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize)
    let corner = iconSize * 0.2237

    ctx.saveGState()
    let iconPath = CGPath(roundedRect: iconRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.addPath(iconPath)
    ctx.clip()
    ctx.setFillColor(parseHex(job.bgHex ?? "#14161B"))
    ctx.fill(iconRect)
    drawV4BForeground(
        in: ctx,
        cx: iconRect.midX,
        cy: iconRect.midY,
        radius: iconSize * (348.0 / 1024.0),
        mode: "color",
        cfg: cfg
    )
    ctx.restoreGState()

    // Subtle hairline border so dark icon stays crisp in dark mode Launch Screen too
    ctx.saveGState()
    ctx.addPath(iconPath)
    ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.10])!)
    ctx.setLineWidth(CGFloat(ss) * 1.5)
    ctx.strokePath()
    ctx.restoreGState()

    // Bottom pill with "Scrcpy Remote" label
    let pillH = h * 0.225
    let pillW = w * 0.96
    let pillRect = CGRect(x: (w - pillW) / 2.0, y: h - pillH - h * 0.015, width: pillW, height: pillH)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.24, cornerHeight: pillH * 0.24, transform: nil)
    ctx.setFillColor(parseHex("#ECEDF0"))
    ctx.addPath(pillPath)
    ctx.fillPath()

    // Draw crisp CoreText centered inside pill (unflip locally for CoreText)
    ctx.saveGState()
    ctx.translateBy(x: 0, y: h)
    ctx.scaleBy(x: 1, y: -1)
    let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, pillH * 0.50, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): parseHex("#2B2F38")
    ]
    let attrStr = NSAttributedString(string: "Scrcpy Remote", attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrStr)
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    let flippedPillMidY = h - pillRect.midY
    let baselineY = flippedPillMidY - (ascent - descent) / 2.0
    ctx.textPosition = CGPoint(x: (w - textW) / 2.0, y: baselineY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()

    let hi = ctx.makeImage()!
    let finalImg = downsample(hi, toWidth: job.width, height: job.height, alpha: true)
    writePNG(finalImg, to: job.path, includeAlpha: true)
}

func drawLabel(_ text: String, in ctx: CGContext, x: CGFloat, y: CGFloat, canvasH: CGFloat, size: CGFloat = 24, colorHex: String = "#D5DAE3") {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: canvasH)
    ctx.scaleBy(x: 1, y: -1)
    let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil)
    let attrStr = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): parseHex(colorHex)
    ])
    let line = CTLineCreateWithAttributedString(attrStr)
    ctx.textPosition = CGPoint(x: x, y: canvasH - y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func renderPreviewSheet(_ job: RenderJob, cfg: RenderConfig) {
    let w = job.width, h = job.height
    let ctx = makeFlippedContext(width: w, height: h, alpha: false)
    ctx.setFillColor(parseHex("#0D1016"))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

    drawLabel("Scrcpy Link v4-B Verification Sheet (Default BG: \(job.bgHex ?? "#14161B"))", in: ctx, x: 48, y: 52, canvasH: CGFloat(h), size: 30, colorHex: "#FFFFFF")

    let tileSize: CGFloat = 280
    let gap: CGFloat = 44
    let startX: CGFloat = 48
    let row1Y: CGFloat = 110
    let row2Y: CGFloat = 470

    // Helper for tile frame
    func drawTile(col: Int, row: Int, title: String, drawContent: (CGRect) -> Void) {
        let tx = startX + CGFloat(col) * (tileSize + gap)
        let ty = (row == 0 ? row1Y : row2Y)
        let r = CGRect(x: tx, y: ty, width: tileSize, height: tileSize)
        drawContent(r)
        drawLabel(title, in: ctx, x: tx, y: ty + tileSize + 32, canvasH: CGFloat(h), size: 20, colorHex: "#C9D0DC")
    }

    // Row 0 Col 0: Reference v4-B PNG
    drawTile(col: 0, row: 0, title: "0. Reference v4-B") { r in
        if let refPath = job.referencePath,
           let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: refPath) as CFURL, nil),
           let refImg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(refImg, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
            ctx.restoreGState()
        }
    }

    // Row 0 Col 1: iOS Default (Squircle mask simulation)
    drawTile(col: 1, row: 0, title: "1. iOS Default (#14161B)") { r in
        ctx.saveGState()
        let p = CGPath(roundedRect: r, cornerWidth: r.width * 0.2237, cornerHeight: r.width * 0.2237, transform: nil)
        ctx.addPath(p)
        ctx.clip()
        ctx.setFillColor(parseHex(job.bgHex ?? "#14161B"))
        ctx.fill(r)
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (348.0 / 1024.0), mode: "color", cfg: cfg)
        ctx.restoreGState()
    }

    // Row 0 Col 2: iOS Dark (Transparent FG over iOS dark glass plate)
    drawTile(col: 2, row: 0, title: "2. iOS Dark (Alpha FG)") { r in
        ctx.saveGState()
        let p = CGPath(roundedRect: r, cornerWidth: r.width * 0.2237, cornerHeight: r.width * 0.2237, transform: nil)
        ctx.addPath(p)
        ctx.clip()
        let grad = CGGradient(colorsSpace: srgb, colors: [parseHex("#2B2F37"), parseHex("#14171D")] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (348.0 / 1024.0), mode: "color", cfg: cfg)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(p)
        ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.16])!)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Row 0 Col 3: iOS Tinted (Grayscale FG over blue-tinted glass)
    drawTile(col: 3, row: 0, title: "3. iOS Tinted (Grayscale)") { r in
        ctx.saveGState()
        let p = CGPath(roundedRect: r, cornerWidth: r.width * 0.2237, cornerHeight: r.width * 0.2237, transform: nil)
        ctx.addPath(p)
        ctx.clip()
        let grad = CGGradient(colorsSpace: srgb, colors: [parseHex("#1E3A5F"), parseHex("#0E1D33")] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (348.0 / 1024.0), mode: "tinted", cfg: cfg)
        ctx.restoreGState()
    }

    // Row 1 Col 0: Android Adaptive Full 108dp canvas + 66dp safe / 72dp visible guides
    drawTile(col: 0, row: 1, title: "4. Android 108dp + Guides") { r in
        ctx.setFillColor(parseHex(job.bgHex ?? "#14161B"))
        ctx.fill(r)
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (30.8 / 108.0), mode: "color", cfg: cfg)
        // 72dp visible circle (green dashed)
        ctx.saveGState()
        let visR = r.width * (36.0 / 108.0)
        ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [0.2, 0.9, 0.5, 0.65])!)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.strokeEllipse(in: CGRect(x: r.midX - visR, y: r.midY - visR, width: visR * 2, height: visR * 2))
        // 66dp safe circle (amber dashed)
        let safeR = r.width * (33.0 / 108.0)
        ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [1.0, 0.75, 0.2, 0.85])!)
        ctx.strokeEllipse(in: CGRect(x: r.midX - safeR, y: r.midY - safeR, width: safeR * 2, height: safeR * 2))
        ctx.restoreGState()
    }

    // Row 1 Col 1: Android Circle Mask (72dp crop)
    drawTile(col: 1, row: 1, title: "5. Android Circle Mask") { r in
        ctx.saveGState()
        ctx.addEllipse(in: r)
        ctx.clip()
        ctx.setFillColor(parseHex(job.bgHex ?? "#14161B"))
        ctx.fill(r)
        // 72dp visible circle maps to r.width, so foreground radius is (30.8 / 72.0) * r.width
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (30.8 / 72.0), mode: "color", cfg: cfg)
        ctx.restoreGState()
    }

    // Row 1 Col 2: Android Rounded Square Mask (72dp crop)
    drawTile(col: 2, row: 1, title: "6. Android Rounded Sq") { r in
        ctx.saveGState()
        let p = CGPath(roundedRect: r, cornerWidth: r.width * 0.22, cornerHeight: r.width * 0.22, transform: nil)
        ctx.addPath(p)
        ctx.clip()
        ctx.setFillColor(parseHex(job.bgHex ?? "#14161B"))
        ctx.fill(r)
        drawV4BForeground(in: ctx, cx: r.midX, cy: r.midY, radius: r.width * (30.8 / 72.0), mode: "color", cfg: cfg)
        ctx.restoreGState()
    }

    // Row 1 Col 3: Android 13–17 Themed Monochrome (Material You Dark simulation)
    drawTile(col: 3, row: 1, title: "7. Android Themed Mono") { r in
        ctx.saveGState()
        ctx.addEllipse(in: r)
        ctx.clip()
        ctx.setFillColor(parseHex("#1E3442"))
        ctx.fill(r)
        drawV4BForeground(
            in: ctx,
            cx: r.midX,
            cy: r.midY,
            radius: r.width * (30.8 / 72.0),
            mode: "mono",
            cfg: cfg,
            monoColor: parseHex("#A6E3F5")
        )
        ctx.restoreGState()
    }

    let img = ctx.makeImage()!
    writePNG(img, to: job.path, includeAlpha: false)
}

let args = CommandLine.arguments
guard args.count >= 2 else { fatalError("Expected JSON config path") }
let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let cfg = try JSONDecoder().decode(RenderConfig.self, from: data)

for job in cfg.jobs {
    switch job.kind {
    case "icon":
        renderIconJob(job, cfg: cfg)
    case "launch":
        renderLaunchJob(job, cfg: cfg)
    case "preview":
        renderPreviewSheet(job, cfg: cfg)
    default:
        fatalError("Unknown job kind: \(job.kind)")
    }
}
print("Rendered \(cfg.jobs.count) PNG asset(s) successfully.")
'''


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate Scrcpy Link v4-B icons for iOS 18–27 & Android 8–17."
    )
    parser.add_argument(
        "--bg-color",
        default=DEFAULT_BG_COLOR,
        help=f"Background hex color for default icons (default: {DEFAULT_BG_COLOR})",
    )
    parser.add_argument(
        "--preview",
        default=None,
        help="Optional output path for a visual verification sheet PNG.",
    )
    parser.add_argument(
        "--reference",
        default="/Users/mac/scrcpy-link-icons/v4/style_4_v4b_pierce_flat.png",
        help="Optional reference image path shown on the preview sheet.",
    )
    args = parser.parse_args()

    bg_color = normalize_hex_color(args.bg_color)
    repo_root = Path(__file__).resolve().parent.parent

    # 1. Write single-source-of-truth SVG assets
    svg_dir = repo_root / "assets" / "app-icon"
    svg_dir.mkdir(parents=True, exist_ok=True)
    (svg_dir / "scrcpy-link-icon-foreground.svg").write_text(
        build_svg(bg_color=None, monochrome=False), encoding="utf-8"
    )
    (svg_dir / "scrcpy-link-icon-monochrome.svg").write_text(
        build_svg(bg_color=None, monochrome=True), encoding="utf-8"
    )
    (svg_dir / "scrcpy-link-icon-tinted.svg").write_text(
        build_svg(bg_color=None, tinted=True), encoding="utf-8"
    )
    (svg_dir / "scrcpy-link-icon-full.svg").write_text(
        build_svg(bg_color=bg_color, monochrome=False), encoding="utf-8"
    )
    print(f"[SVG] Updated canonical vector sources in {svg_dir.relative_to(repo_root)} (bg={bg_color})")

    # 2. Write Android adaptive vector & color XML resources
    android_res = repo_root / "android-cam" / "app" / "src" / "main" / "res"
    (android_res / "drawable" / "ic_launcher_foreground.xml").write_text(
        build_android_foreground_xml(), encoding="utf-8"
    )
    (android_res / "drawable" / "ic_launcher_monochrome.xml").write_text(
        build_android_monochrome_xml(), encoding="utf-8"
    )
    anydpi_dir = android_res / "mipmap-anydpi-v26"
    anydpi_dir.mkdir(parents=True, exist_ok=True)
    adaptive_xml = build_android_adaptive_icon_xml()
    (anydpi_dir / "ic_launcher.xml").write_text(adaptive_xml, encoding="utf-8")
    (anydpi_dir / "ic_launcher_round.xml").write_text(adaptive_xml, encoding="utf-8")
    update_android_colors_xml(android_res / "values" / "colors.xml", bg_color)
    update_android_colors_xml(android_res / "values-night" / "colors.xml", bg_color)
    print(f"[Android XML] Updated adaptive foreground/monochrome/anydpi-v26 & colors (bg={bg_color})")

    # 3. Assemble PNG render jobs
    ios_appicon_dir = repo_root / "scrcpy-app" / "Scrcpy Remote" / "Assets.xcassets" / "AppIcon.appiconset"
    ios_launch_dir = repo_root / "scrcpy-app" / "Scrcpy Remote" / "Assets.xcassets" / "AppLaunchImage.imageset"
    ios_companion_card_dir = repo_root / "scrcpy-app" / "Scrcpy Remote" / "Assets.xcassets" / "CompanionCardIcon.imageset"
    widget_assets = repo_root / "scrcpy-app" / "ScrcpyLiveActivityWidget" / "Assets.xcassets"

    ios_companion_card_dir.mkdir(parents=True, exist_ok=True)
    (ios_companion_card_dir / "Contents.json").write_text(
        json.dumps(
            {
                "images": [
                    {"filename": "CompanionCardIcon@1x.png", "idiom": "universal", "scale": "1x"},
                    {"filename": "CompanionCardIcon@2x.png", "idiom": "universal", "scale": "2x"},
                    {"filename": "CompanionCardIcon@3x.png", "idiom": "universal", "scale": "3x"},
                ],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )

    ios_ratio = IOS_RADIUS / IOS_CANVAS  # 348 / 1024 = 0.33984375

    jobs: list[dict[str, object]] = [
        # iOS AppIcon: Default / Any (24-bit RGB, NO alpha channel)
        {
            "kind": "icon",
            "path": str(ios_appicon_dir / "AppIcon1024x1024.png"),
            "width": 1024,
            "height": 1024,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # iOS AppIcon: Dark (32-bit RGBA, transparent background, color foreground)
        {
            "kind": "icon",
            "path": str(ios_appicon_dir / "AppIcon1024x1024 1.png"),
            "width": 1024,
            "height": 1024,
            "bgHex": None,
            "alpha": True,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # iOS AppIcon: Tinted (32-bit RGBA, transparent background, grayscale foreground)
        {
            "kind": "icon",
            "path": str(ios_appicon_dir / "AppIcon1024x1024 2.png"),
            "width": 1024,
            "height": 1024,
            "bgHex": None,
            "alpha": True,
            "mode": "tinted",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # Live Activity small icon (@2x 40x40, @3x 60x60)
        {
            "kind": "icon",
            "path": str(widget_assets / "AppIcon_live.imageset" / "AppIcon_live@2x.png"),
            "width": 40,
            "height": 40,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        {
            "kind": "icon",
            "path": str(widget_assets / "AppIcon_live.imageset" / "AppIcon_live@3x.png"),
            "width": 60,
            "height": 60,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # Live Activity fallback appicon imageset
        {
            "kind": "icon",
            "path": str(widget_assets / "appicon.imageset" / "appicon@2x.png"),
            "width": 1024,
            "height": 1024,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        {
            "kind": "icon",
            "path": str(widget_assets / "appicon.imageset" / "appicon@3x.png"),
            "width": 1024,
            "height": 1024,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # Launch Screen image (@2x 262x248, @3x 393x372)
        {
            "kind": "launch",
            "path": str(ios_launch_dir / "AppLaunchImage@2x.png"),
            "width": 262,
            "height": 248,
            "bgHex": bg_color,
            "alpha": True,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        {
            "kind": "launch",
            "path": str(ios_launch_dir / "AppLaunchImage@3x.png"),
            "width": 393,
            "height": 372,
            "bgHex": bg_color,
            "alpha": True,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        # iOS Settings Companion status card brand icon (30pt base: @1x 30px, @2x 60px, @3x 90px)
        {
            "kind": "icon",
            "path": str(ios_companion_card_dir / "CompanionCardIcon@1x.png"),
            "width": 30,
            "height": 30,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        {
            "kind": "icon",
            "path": str(ios_companion_card_dir / "CompanionCardIcon@2x.png"),
            "width": 60,
            "height": 60,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
        {
            "kind": "icon",
            "path": str(ios_companion_card_dir / "CompanionCardIcon@3x.png"),
            "width": 90,
            "height": 90,
            "bgHex": bg_color,
            "alpha": False,
            "mode": "color",
            "radiusRatio": ios_ratio,
            "mask": "none",
            "maskInset": 0.0,
            "maskCornerRatio": 0.0,
            "referencePath": None,
        },
    ]

    # Android legacy mipmap PNGs (rounded square + round circle)
    # Match Android adaptive 72dp visible viewport proportions:
    # 30.8dp / 72dp = 0.4278 inside the 92%-wide legacy shape => 0.4278 * 0.92 ≈ 0.3935
    # Using 0.355 gives clean balanced breathing room inside legacy 48..192px masks.
    legacy_fg_ratio = 0.355
    for density, px in ANDROID_LEGACY_DENSITIES:
        mipmap_dir = android_res / f"mipmap-{density}"
        jobs.append(
            {
                "kind": "icon",
                "path": str(mipmap_dir / "ic_launcher.png"),
                "width": px,
                "height": px,
                "bgHex": bg_color,
                "alpha": True,
                "mode": "color",
                "radiusRatio": legacy_fg_ratio,
                "mask": "rounded_square",
                "maskInset": 0.04,
                "maskCornerRatio": 0.22,
                "referencePath": None,
            }
        )
        jobs.append(
            {
                "kind": "icon",
                "path": str(mipmap_dir / "ic_launcher_round.png"),
                "width": px,
                "height": px,
                "bgHex": bg_color,
                "alpha": True,
                "mode": "color",
                "radiusRatio": legacy_fg_ratio,
                "mask": "circle",
                "maskInset": 0.04,
                "maskCornerRatio": 0.0,
                "referencePath": None,
            }
        )

    if args.preview:
        ref_path = args.reference if args.reference and os.path.exists(args.reference) else None
        jobs.append(
            {
                "kind": "preview",
                "path": str(Path(args.preview).resolve()),
                "width": 1348,
                "height": 830,
                "bgHex": bg_color,
                "alpha": False,
                "mode": "color",
                "radiusRatio": ios_ratio,
                "mask": "none",
                "maskInset": 0.0,
                "maskCornerRatio": 0.0,
                "referencePath": ref_path,
            }
        )

    config_payload = {
        "ratioArcOuter": RATIO_ARC_OUTER,
        "ratioArcInner": RATIO_ARC_INNER,
        "ratioShuttleHalfW": RATIO_SHUTTLE_HALF_W,
        "shuttleStartHex": SHUTTLE_START_COLOR,
        "shuttleEndHex": SHUTTLE_END_COLOR,
        "tintedShuttleStartHex": TINTED_SHUTTLE_START_COLOR,
        "tintedShuttleEndHex": TINTED_SHUTTLE_END_COLOR,
        "monoShuttleAlpha": MONO_SHUTTLE_ALPHA,
        "jobs": jobs,
    }

    with tempfile.TemporaryDirectory(prefix="scrcpy-icon-gen-") as tmp:
        cfg_file = Path(tmp) / "jobs.json"
        swift_file = Path(tmp) / "render.swift"
        cfg_file.write_text(json.dumps(config_payload, indent=2), encoding="utf-8")
        swift_file.write_text(SWIFT_RENDERER, encoding="utf-8")

        res = subprocess.run(
            ["swift", str(swift_file), str(cfg_file)],
            capture_output=True,
            text=True,
        )
        if res.returncode != 0:
            print("Swift CoreGraphics renderer failed:", file=sys.stderr)
            print(res.stdout, file=sys.stderr)
            print(res.stderr, file=sys.stderr)
            return res.returncode
        print(f"[PNG] {res.stdout.strip()}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

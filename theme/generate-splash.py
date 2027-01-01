#!/usr/bin/env python3
"""Generate a full-screen 1920x1080 resolution-adaptive Smart Boot Syslinux splash PNG."""

import math
import sys
from PIL import Image, ImageDraw, ImageFont

W, H = 1920, 1080

# Dark carbon-slate & warm amber/orange palette
BG_TOP   = (12, 15, 21)
BG_BOT   = (20, 25, 35)
ORANGE_L = (255, 140, 47)   # #FF8C2F
ORANGE_M = (241, 90, 44)    # #F15A2C
RED_R    = (226, 40, 40)    # #E22828
WHITE    = (244, 246, 250)
MUTED    = (145, 156, 175)

FONT_BOLD   = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
FONT_REG    = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
FONT_MONO   = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
FONT_MONO_B = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"


def lerp_color(c1, c2, t):
    t = max(0.0, min(1.0, t))
    return tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3))


def accent_grad(t):
    if t < 0.5:
        return lerp_color(ORANGE_L, ORANGE_M, t * 2.0)
    return lerp_color(ORANGE_M, RED_R, (t - 0.5) * 2.0)


def build_splash(out_path, preview_path=None):
    # Build smooth gradient + ambient glow at half-res then upscale with BICUBIC for speed & smoothness
    hw, hh = W // 2, H // 2
    bg = Image.new("RGB", (hw, hh), BG_TOP)
    px = bg.load()
    glow_cx, glow_cy = hw * 0.5, hh * 0.14

    for y in range(hh):
        base = lerp_color(BG_TOP, BG_BOT, y / float(hh - 1))
        for x in range(hw):
            dx = (x - glow_cx) / 420.0
            dy = (y - glow_cy) / 180.0
            dist = math.sqrt(dx * dx + dy * dy)
            if dist < 1.0:
                g = (1.0 - dist) ** 2.4 * 0.18
                px[x, y] = (
                    min(255, int(base[0] + ORANGE_M[0] * g)),
                    min(255, int(base[1] + ORANGE_M[1] * g)),
                    min(255, int(base[2] + ORANGE_M[2] * g)),
                )
            else:
                px[x, y] = base

    img = bg.resize((W, H), Image.Resampling.BICUBIC)
    px_full = img.load()

    # Subtle dot-grid texture across full screen
    for y in range(32, H - 24, 32):
        for x in range(32, W - 24, 32):
            c = px_full[x, y]
            px_full[x, y] = (min(255, c[0] + 7), min(255, c[1] + 8), min(255, c[2] + 10))

    draw = ImageDraw.Draw(img)

    # Top full-width gradient accent bar (6px) & subtle bottom edge bar (2px)
    for x in range(W):
        col = accent_grad(x / float(W - 1))
        draw.line([(x, 0), (x, 5)], fill=col)
        draw.line([(x, H - 2), (x, H - 1)], fill=lerp_color(BG_BOT, col, 0.45))

    # Centered Header (stays centered horizontally at any aspect ratio / scaling)
    f_title = ImageFont.truetype(FONT_BOLD, 54)
    f_sub   = ImageFont.truetype(FONT_REG, 19)

    w_smart = draw.textlength("SMART", font=f_title)
    w_boot  = draw.textlength("BOOT", font=f_title)
    gap_w   = 16
    icon_w  = 56
    icon_gap = 24
    total_header_w = icon_w + icon_gap + w_smart + gap_w + w_boot
    start_x = int((W - total_header_w) / 2)

    # Original geometric shield + checkmark emblem
    sx = start_x + icon_w // 2
    sy = 78
    shield_pts = [
        (sx, sy - 30),
        (sx + 25, sy - 20),
        (sx + 22, sy + 6),
        (sx, sy + 30),
        (sx - 22, sy + 6),
        (sx - 25, sy - 20),
    ]
    draw.polygon(shield_pts, fill=(36, 24, 24))
    for i in range(len(shield_pts)):
        p1 = shield_pts[i]
        p2 = shield_pts[(i + 1) % len(shield_pts)]
        draw.line([p1, p2], fill=accent_grad(i / float(len(shield_pts))), width=3)
    draw.line([(sx - 10, sy + 1), (sx - 2, sy + 9), (sx + 11, sy - 8)], fill=ORANGE_L, width=4)

    tx = start_x + icon_w + icon_gap
    draw.text((tx, 46), "SMART", font=f_title, fill=WHITE)
    draw.text((tx + w_smart + gap_w, 46), "BOOT", font=f_title, fill=ORANGE_M)

    sub_txt = "SELF-HEALING SYSTEM BOOT MANAGER   •   AUTO-REPAIR READY"
    sub_w = draw.textlength(sub_txt, font=f_sub)
    draw.text(((W - sub_w) / 2, 124), sub_txt, font=f_sub, fill=MUTED)

    # Centered horizontal gradient divider at y=166
    div_x0, div_x1 = 220, W - 220
    for x in range(div_x0, div_x1):
        t = (x - div_x0) / float(div_x1 - div_x0)
        fade = max(0.0, 1.0 - abs(t - 0.5) * 2.0)
        col = lerp_color((24, 30, 42), ORANGE_M, fade * 0.75)
        draw.line([(x, 166), (x, 167)], fill=col)

    # Save clean RGB PNG (Syslinux vesamenu.c32 compatible)
    img.save(out_path, format="PNG", optimize=True)

    # Optional preview simulating Syslinux dynamically centered menu at 1920x1080
    if preview_path:
        prev = img.copy()
        pdraw = ImageDraw.Draw(prev)
        fm  = ImageFont.truetype(FONT_MONO, 20)
        fmb = ImageFont.truetype(FONT_MONO_B, 20)

        # Simulated dynamically centered Syslinux menu box (menu margin 14)
        bx0, bx1 = 224, W - 224
        by0, by1 = 216, 620
        pdraw.rounded_rectangle([bx0, by0, bx1, by1], radius=8, fill=(22, 26, 35), outline=(58, 69, 89), width=2)
        pdraw.text((bx0 + 36, by0 + 24), "SELECT BOOT MODE", font=fmb, fill=ORANGE_L)
        pdraw.line([(bx0 + 24, by0 + 58), (bx1 - 24, by0 + 58)], fill=(42, 50, 66), width=1)

        entries = [
            "Unraid OS",
            "Unraid OS GUI Mode",
            "Unraid OS Safe Mode (no plugins, no GUI)",
            "Unraid OS GUI Safe Mode (no plugins)",
            "Unraid OS - Recovery Mode (auto-repair boot files)",
            "Memtest86+",
        ]
        for i, label in enumerate(entries):
            ry = by0 + 78 + i * 44
            if i == 0:
                pdraw.rectangle([bx0 + 24, ry - 6, bx1 - 24, ry + 30], fill=ORANGE_M)
                pdraw.text((bx0 + 40, ry), label, font=fmb, fill=WHITE)
            else:
                pdraw.text((bx0 + 40, ry), label, font=fm, fill=(212, 220, 232))

        t_txt = "Automatic boot in 5 seconds..."
        tw = pdraw.textlength(t_txt, font=fm)
        pdraw.text(((W - tw) / 2, by1 - 54), t_txt, font=fm, fill=ORANGE_L)

        h1 = "Standard Unraid OS headless boot with Smart Boot Recovery."
        h2 = "Automatically verifies and repairs faulty boot files on startup."
        pdraw.text(((W - pdraw.textlength(h1, font=fm)) / 2, 680), h1, font=fm, fill=(200, 208, 220))
        pdraw.text(((W - pdraw.textlength(h2, font=fm)) / 2, 712), h2, font=fm, fill=MUTED)

        tab = "Press [Tab] to edit boot options  |  [Up/Down] Select  |  [Enter] Boot"
        pdraw.text(((W - pdraw.textlength(tab, font=fm)) / 2, 960), tab, font=fm, fill=MUTED)

        prev.resize((960, 540), Image.Resampling.LANCZOS).save(preview_path, format="PNG")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "unraid-splash.png"
    prev = sys.argv[2] if len(sys.argv) > 2 else None
    build_splash(out, prev)
    print(f"Generated {out}" + (f" and {prev}" if prev else ""))

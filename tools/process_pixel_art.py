"""Reusable 32-bit Anime Pixel Art processing pipeline for Pixel Soul Legends.

Processes raw generated pixel-art images into clean, Roblox-ready PNGs:
- Corner flood-fill Chroma Key removal (#FF00FF magenta or #00FF00 green)
  plus strict enclosed neon-chroma hole removal and edge spill suppression.
- Tight square crop + Nearest-Neighbor pixel-grid snap.
- Integer upscale with Alpha Bleed Fix (prevents Roblox mipmap haloing).
- Generates a 1440x810 composite in-game battle mockup for visual inspection.
"""

from __future__ import annotations

import argparse
from collections import deque
from pathlib import Path
from typing import Literal

import numpy as np
from PIL import Image, ImageDraw

BgKind = Literal["magenta", "green"]


def detect_bg_kind(arr: np.ndarray) -> tuple[BgKind, np.ndarray]:
    """Detect whether the border chroma key is neon magenta or neon green."""
    h, w, _ = arr.shape
    border = np.concatenate(
        [
            arr[0, :, :3],
            arr[h - 1, :, :3],
            arr[:, 0, :3],
            arr[:, w - 1, :3],
        ],
        axis=0,
    )
    med = np.median(border, axis=0).astype(np.float32)
    r, g, b = float(med[0]), float(med[1]), float(med[2])
    if g > max(r, b) + 30.0:
        return "green", med
    return "magenta", med


def is_bg_pixel(rgb: np.ndarray, bg_kind: BgKind, bg_rgb: np.ndarray, tol: float) -> bool:
    """Return True if a single RGB pixel matches the detected chroma key."""
    r, g, b = float(rgb[0]), float(rgb[1]), float(rgb[2])
    dist = float(np.linalg.norm(rgb.astype(np.float32) - bg_rgb))
    if dist <= tol:
        return True
    if bg_kind == "green":
        # Green dominance catches darker/lighter shaded chroma green near edges.
        return g > 130.0 and (g - max(r, b)) > 48.0
    # Magenta dominance catches shaded magenta near edges.
    return min(r, b) > 130.0 and (min(r, b) - g) > 48.0


def remove_chroma_key(img: Image.Image, tol: float = 75.0) -> tuple[Image.Image, BgKind]:
    """Remove chroma key background via border BFS flood-fill + enclosed hole pass."""
    rgba = np.array(img.convert("RGBA"), dtype=np.uint8)
    h, w, _ = rgba.shape
    bg_kind, bg_rgb = detect_bg_kind(rgba)

    rgb_f = rgba[:, :, :3].astype(np.float32)
    dist_map = np.linalg.norm(rgb_f - bg_rgb.reshape(1, 1, 3), axis=2)

    r = rgb_f[:, :, 0]
    g = rgb_f[:, :, 1]
    b = rgb_f[:, :, 2]

    if bg_kind == "green":
        chroma_mask = (dist_map <= tol) | ((g > 110.0) & ((g - np.maximum(r, b)) > 36.0))
        strict_hole_mask = (dist_map <= 55.0) | ((g > 165.0) & ((g - np.maximum(r, b)) > 58.0))
    else:
        chroma_mask = (dist_map <= tol) | ((np.minimum(r, b) > 110.0) & ((np.minimum(r, b) - g) > 40.0))
        strict_hole_mask = (dist_map <= 50.0) | ((np.minimum(r, b) > 170.0) & ((np.minimum(r, b) - g) > 90.0))

    visited = np.zeros((h, w), dtype=bool)
    q: deque[tuple[int, int]] = deque()

    for x in range(w):
        for y in (0, h - 1):
            if chroma_mask[y, x] and not visited[y, x]:
                visited[y, x] = True
                q.append((y, x))
    for y in range(h):
        for x in (0, w - 1):
            if chroma_mask[y, x] and not visited[y, x]:
                visited[y, x] = True
                q.append((y, x))

    while q:
        cy, cx = q.popleft()
        for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
            if 0 <= ny < h and 0 <= nx < w and not visited[ny, nx] and chroma_mask[ny, nx]:
                visited[ny, nx] = True
                q.append((ny, nx))

    removed = visited | strict_hole_mask

    # Expand one additional fringe pass for JPEG compression halo pixels clearly tinted with BG chroma
    def dilate_mask(mask: np.ndarray) -> np.ndarray:
        p = np.pad(mask, 1, mode="constant", constant_values=True)
        return p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]

    band1 = (~removed) & dilate_mask(removed)
    if bg_kind == "green":
        fringe = band1 & ((g - np.maximum(r, b)) > 24.0)
    else:
        fringe = band1 & ((np.minimum(r, b) - g) > 24.0)
    removed = removed | fringe

    # Gently despill 2px boundary band touching removed background so edge halos vanish completely.
    band_a = (~removed) & dilate_mask(removed)
    band_b = (~removed) & dilate_mask(removed | band_a)
    touching_bg = band_a | band_b

    out = rgba.copy()
    if bg_kind == "green":
        spill = touching_bg & (g > np.maximum(r, b) + 6.0)
        out[spill, 1] = np.minimum(out[spill, 1], np.maximum(out[spill, 0], out[spill, 2]))
    else:
        # Remove pink/magenta spill on boundary pixels (especially bright yellow/white sparks over #FF00FF)
        spill = touching_bg & (np.minimum(r, b) > g + 8.0)
        new_b = np.clip(np.minimum(b, np.minimum(r, g + 8.0)), 0, 255).astype(np.uint8)
        out[spill, 2] = new_b[spill]
        # Bright yellow/white lightning sparks tainted pink by #FF00FF: boost G up to R when B was high
        yellow_spark = touching_bg & (r > 190.0) & (b > g + 12.0) & (g > 110.0)
        out[yellow_spark, 1] = np.maximum(out[yellow_spark, 1], np.clip(r[yellow_spark] * 0.92, 0, 255).astype(np.uint8))
        out[yellow_spark, 2] = np.minimum(out[yellow_spark, 2], out[yellow_spark, 1])

    out[removed, 3] = 0
    out[~removed, 3] = 255
    return Image.fromarray(out, mode="RGBA"), bg_kind


def tight_square_crop(img: Image.Image, pad_ratio: float = 0.06, bottom_align: bool = True) -> Image.Image:
    """Crop tightly around opaque pixels and place cleanly on a square transparent canvas."""
    arr = np.array(img)
    alpha = arr[:, :, 3]
    ys, xs = np.where(alpha > 0)
    if len(ys) == 0:
        return img
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    cropped = img.crop((x0, y0, x1, y1))

    cw, ch = cropped.size
    max_dim = max(cw, ch)
    pad = max(2, int(round(max_dim * pad_ratio)))
    side = max_dim + pad * 2
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    ox = (side - cw) // 2
    oy = (side - ch - pad) if bottom_align else (side - ch) // 2
    canvas.paste(cropped, (ox, oy))
    return canvas


def apply_alpha_bleed(img: Image.Image, passes: int = 8) -> Image.Image:
    """Dilate nearest opaque RGB values into transparent (alpha=0) pixels."""
    arr = np.array(img.convert("RGBA"), dtype=np.uint8)
    rgb = arr[:, :, :3].copy()
    has_color = arr[:, :, 3] > 0

    for _ in range(passes):
        if np.all(has_color):
            break
        new_rgb = rgb.copy()
        new_has = has_color.copy()
        for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (-1, 1), (1, -1), (1, 1)):
            shifted_has = np.roll(np.roll(has_color, dy, axis=0), dx, axis=1)
            shifted_rgb = np.roll(np.roll(rgb, dy, axis=0), dx, axis=1)
            # Zero out wrap-around edges from np.roll
            if dy > 0:
                shifted_has[:dy, :] = False
            elif dy < 0:
                shifted_has[dy:, :] = False
            if dx > 0:
                shifted_has[:, :dx] = False
            elif dx < 0:
                shifted_has[:, dx:] = False

            fill = (~new_has) & shifted_has
            new_rgb[fill] = shifted_rgb[fill]
            new_has[fill] = True
        rgb = new_rgb
        has_color = new_has

    out = arr.copy()
    out[:, :, :3] = rgb
    return Image.fromarray(out, mode="RGBA")


def nearest_upscale_rgba(img: Image.Image, scale: int) -> Image.Image:
    """Integer nearest-neighbor upscale preserving RGB values under alpha=0."""
    arr = np.array(img.convert("RGBA"), dtype=np.uint8)
    up = np.repeat(np.repeat(arr, scale, axis=0), scale, axis=1)
    return Image.fromarray(up, mode="RGBA")


def process_sprite(
    raw_path: Path,
    out_path: Path,
    native_size: int,
    upscale: int,
    bottom_align: bool = True,
    flip_horizontal: bool = False,
) -> Image.Image:
    """Run full chroma removal -> tight crop -> grid snap -> bleed fix -> integer upscale."""
    raw = Image.open(raw_path).convert("RGBA")
    if flip_horizontal:
        raw = raw.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    cutout, bg_kind = remove_chroma_key(raw)
    squared = tight_square_crop(cutout, pad_ratio=0.05, bottom_align=bottom_align)
    native = squared.resize((native_size, native_size), resample=Image.Resampling.NEAREST)
    # Enforce hard binary alpha after resize
    n_arr = np.array(native)
    n_arr[n_arr[:, :, 3] < 128, 3] = 0
    n_arr[n_arr[:, :, 3] >= 128, 3] = 255
    native = Image.fromarray(n_arr, mode="RGBA")

    bled = apply_alpha_bleed(native, passes=6)
    final_img = nearest_upscale_rgba(bled, upscale)
    final_img = apply_alpha_bleed(final_img, passes=4)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    final_img.save(out_path, format="PNG")
    print(f"[Sprite] {raw_path.name} (bg={bg_kind}) -> {out_path.name} ({final_img.size[0]}x{final_img.size[1]})")
    return final_img


def process_background(raw_path: Path, out_path: Path, native_w: int = 480, native_h: int = 270, upscale: int = 3) -> Image.Image:
    """Fit 16:9 background cleanly to crisp pixel grid and upscale by integer factor."""
    raw = Image.open(raw_path).convert("RGB")
    rw, rh = raw.size
    target_aspect = native_w / native_h
    src_aspect = rw / rh
    if src_aspect > target_aspect:
        new_w = int(round(rh * target_aspect))
        left = (rw - new_w) // 2
        raw = raw.crop((left, 0, left + new_w, rh))
    elif src_aspect < target_aspect:
        new_h = int(round(rw / target_aspect))
        top = (rh - new_h) // 2
        raw = raw.crop((0, top, rw, top + new_h))

    native = raw.resize((native_w, native_h), resample=Image.Resampling.NEAREST)
    final_img = native.resize((native_w * upscale, native_h * upscale), resample=Image.Resampling.NEAREST)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    final_img.save(out_path, format="PNG")
    print(f"[BG] {raw_path.name} -> {out_path.name} ({final_img.size[0]}x{final_img.size[1]})")
    return final_img


def draw_pixel_shadow(canvas: Image.Image, cx: int, cy: int, rx: int, ry: int) -> None:
    """Draw a pixelated oval shadow on the arena floor."""
    overlay = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    draw.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=(12, 10, 22, 130))
    # Snap shadow to 4px pixel blocks for cohesive retro aesthetic
    small = overlay.resize((canvas.width // 4, canvas.height // 4), resample=Image.Resampling.NEAREST)
    snapped = small.resize(canvas.size, resample=Image.Resampling.NEAREST)
    canvas.alpha_composite(snapped)


def draw_hp_bar(
    canvas: Image.Image,
    cx: int,
    top_y: int,
    width: int,
    ratio: float,
    fill_color: tuple[int, int, int, int],
    is_boss: bool = False,
) -> None:
    """Draw a crisp pixel-art HP + energy bar above a combatant."""
    draw = ImageDraw.Draw(canvas)
    h = 16 if is_boss else 12
    x0 = cx - width // 2
    x1 = cx + width // 2
    # Outer dark indigo outline
    draw.rectangle((x0 - 3, top_y - 3, x1 + 3, top_y + h + 3), fill=(20, 18, 29, 255))
    # Inner track
    draw.rectangle((x0, top_y, x1, top_y + h), fill=(35, 32, 54, 255))
    fill_w = max(4, int(round(width * max(0.0, min(1.0, ratio)))))
    draw.rectangle((x0, top_y, x0 + fill_w, top_y + h), fill=fill_color)
    # Crisp top highlight line
    hi = (min(255, fill_color[0] + 50), min(255, fill_color[1] + 50), min(255, fill_color[2] + 50), 255)
    draw.rectangle((x0, top_y, x0 + fill_w, top_y + 3), fill=hi)

    if not is_boss:
        # Energy bar below HP
        ey0 = top_y + h + 5
        ey1 = ey0 + 6
        draw.rectangle((x0 - 2, ey0 - 2, x1 + 2, ey1 + 2), fill=(20, 18, 29, 255))
        draw.rectangle((x0, ey0, x1, ey1), fill=(26, 32, 54, 255))
        ew = int(round(width * 0.72))
        draw.rectangle((x0, ey0, x0 + ew, ey1), fill=(58, 160, 242, 255))


def build_battle_mockup(processed_dir: Path, out_path: Path) -> None:
    """Compose a 1440x810 in-game 2D anime battle preview using processed pilot assets."""
    bg = Image.open(processed_dir / "bg_lantern_fortress.png").convert("RGBA")

    # Hero placement: staggered 2x2 squad cleanly spaced on the courtyard deck (no overlapping HP bars)
    hero_specs = [
        ("hero_spirit_warden.png", 170, 712, 204, 0.92),
        ("hero_eclipse_sovereign.png", 415, 692, 216, 0.85),
        ("hero_flame_alchemist.png", 295, 790, 208, 1.00),
        ("hero_thunder_ronin.png", 585, 774, 212, 0.78),
    ]
    # Sort back-to-front by ground Y
    hero_specs.sort(key=lambda item: item[2])

    for fname, gx, gy, target_size, hp_ratio in hero_specs:
        sprite = Image.open(processed_dir / fname).convert("RGBA")
        sprite_scaled = sprite.resize((target_size, target_size), resample=Image.Resampling.NEAREST)
        draw_pixel_shadow(bg, gx, gy - 8, int(target_size * 0.24), 12)
        bg.alpha_composite(sprite_scaled, (gx - target_size // 2, gy - target_size))
        draw_hp_bar(bg, gx, gy - target_size - 14, 96, hp_ratio, (77, 214, 160, 255), is_boss=False)

    # Boss on the right half standing on the courtyard floor
    boss = Image.open(processed_dir / "boss_crimson_oni.png").convert("RGBA")
    boss_size = 344
    boss_scaled = boss.resize((boss_size, boss_size), resample=Image.Resampling.NEAREST)
    bx, by = 1105, 770
    draw_pixel_shadow(bg, bx, by - 12, 104, 18)
    bg.alpha_composite(boss_scaled, (bx - boss_size // 2, by - boss_size))
    draw_hp_bar(bg, bx, by - boss_size - 12, 200, 0.64, (224, 70, 60, 255), is_boss=True)

    # Slash VFX striking the front side of the boss without covering his golden oni mask
    slash_path = processed_dir / "vfx_anime_slash.png"
    if slash_path.exists():
        slash = Image.open(slash_path).convert("RGBA")
        slash_size = 310
        slash_scaled = slash.resize((slash_size, slash_size), resample=Image.Resampling.NEAREST)
        bg.alpha_composite(slash_scaled, (bx - slash_size + 36, by - boss_size + 40))

    bg.convert("RGB").save(out_path, format="PNG")
    print(f"[Mockup] Saved composite battle scene -> {out_path}")


def build_banner_mockup(processed_dir: Path, out_path: Path) -> None:
    """Compose a 1440x810 Summon Banner preview placing two featured anime heroes on the cliff ledges."""
    bg = Image.open(processed_dir / "banner_eclipse_rivals.png").convert("RGBA")

    left_hero = Image.open(processed_dir / "hero_eclipse_sovereign.png").convert("RGBA")
    lh_size = 336
    left_scaled = left_hero.resize((lh_size, lh_size), resample=Image.Resampling.NEAREST)
    lx, ly = 255, 765
    draw_pixel_shadow(bg, lx, ly - 10, 82, 14)
    bg.alpha_composite(left_scaled, (lx - lh_size // 2, ly - lh_size))

    right_hero = Image.open(processed_dir / "hero_spirit_warden.png").convert("RGBA").transpose(
        Image.Transpose.FLIP_LEFT_RIGHT
    )
    rh_size = 312
    right_scaled = right_hero.resize((rh_size, rh_size), resample=Image.Resampling.NEAREST)
    rx, ry = 1190, 765
    draw_pixel_shadow(bg, rx, ry - 10, 76, 14)
    bg.alpha_composite(right_scaled, (rx - rh_size // 2, ry - rh_size))

    bg.convert("RGB").save(out_path, format="PNG")
    print(f"[Mockup] Saved composite summon banner -> {out_path}")


def resolve_raw_file(raw_dir: Path, stem: str) -> Path | None:
    """Locate a raw asset file by stem supporting .png, .jpg, or .jpeg."""
    for ext in (".png", ".jpg", ".jpeg"):
        candidate = raw_dir / f"{stem}{ext}"
        if candidate.exists():
            return candidate
    return None


def main() -> None:
    parser = argparse.ArgumentParser(description="Process pilot anime pixel art pack.")
    parser.add_argument("--raw-dir", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--flip", nargs="*", default=[], help="Filenames (without extension) to flip horizontally")
    args = parser.parse_args()

    flip_set = set(args.flip)

    sprites = [
        ("hero_flame_alchemist", 128, 3, True),
        ("hero_thunder_ronin", 128, 3, True),
        ("hero_spirit_warden", 128, 3, True),
        ("hero_eclipse_sovereign", 128, 3, True),
        ("minion_shadow_rogue", 128, 3, True),
        ("minion_cursed_oni", 128, 3, True),
        ("boss_crimson_oni", 160, 3, True),
        ("vfx_anime_slash", 128, 3, False),
        ("vfx_fire_pillar", 128, 3, True),
        ("vfx_lightning_strike", 128, 3, True),
        ("vfx_eclipse_burst", 128, 3, False),
    ]
    known_stems = {s[0] for s in sprites} | {"bg_lantern_fortress", "banner_eclipse_rivals"}
    if args.raw_dir.exists():
        for raw_file in sorted(args.raw_dir.iterdir()):
            if raw_file.is_file() and raw_file.suffix.lower() in (".png", ".jpg", ".jpeg"):
                stem = raw_file.stem
                if stem not in known_stems:
                    known_stems.add(stem)
                    if stem.startswith("boss_"):
                        sprites.append((stem, 160, 3, True))
                    elif stem.startswith("pet_"):
                        sprites.append((stem, 64, 3, False))
                    else:
                        sprites.append((stem, 128, 3, True))
    for stem, native, scale, bottom in sprites:
        src = resolve_raw_file(args.raw_dir, stem)
        if src is not None:
            process_sprite(
                src,
                args.out_dir / f"{stem}.png",
                native,
                scale,
                bottom_align=bottom,
                flip_horizontal=(stem in flip_set),
            )
        else:
            print(f"[WARN] Missing raw sprite: {args.raw_dir / stem}")

    for bg_stem in ("bg_lantern_fortress", "banner_eclipse_rivals"):
        src = resolve_raw_file(args.raw_dir, bg_stem)
        if src is not None:
            process_background(src, args.out_dir / f"{bg_stem}.png")
        else:
            print(f"[WARN] Missing raw background: {args.raw_dir / bg_stem}")

    if all((args.out_dir / f).exists() for f in (
        "bg_lantern_fortress.png",
        "hero_flame_alchemist.png",
        "hero_thunder_ronin.png",
        "hero_spirit_warden.png",
        "hero_eclipse_sovereign.png",
        "boss_crimson_oni.png",
    )):
        build_battle_mockup(args.out_dir, args.out_dir / "pilot_battle_mockup.png")

    if all((args.out_dir / f).exists() for f in (
        "banner_eclipse_rivals.png",
        "hero_eclipse_sovereign.png",
        "hero_spirit_warden.png",
    )):
        build_banner_mockup(args.out_dir, args.out_dir / "pilot_banner_mockup.png")


if __name__ == "__main__":
    main()

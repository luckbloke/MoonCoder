#!/usr/bin/env python3
"""mooncoder-cli 图标：生成 .ico 并写入 exe 资源（纯标准库，无需 Pillow）。

用法（在任意目录执行均可）：

    python scripts/windows/set-exe-icon.py generate scripts/windows/mooncoder-cli.ico
    python scripts/windows/set-exe-icon.py embed dist-win/mooncoder-cli.exe scripts/windows/mooncoder-cli.ico

`embed` 只写 RT_ICON / RT_GROUP_ICON，不改 PE 子系统，所以命令行程序依旧
带控制台窗口；桌面程序请继续用 scripts/finalize-desktop.ps1（它同时把
subsystem 改成 WINDOWS_GUI）。
"""
from __future__ import annotations

import ctypes
import struct
import sys
from ctypes import wintypes

ICON_SIZES = (16, 24, 32, 48, 64, 128, 256)
BG = (28, 34, 48)
FG = (94, 234, 212)
ACCENT = (77, 107, 254)
SS = 4  # 每个像素的超采样倍数


# ---------------------------------------------------------------- 绘制图标 ----

def _rounded_rect_cover(x: float, y: float, w: float, h: float, r: float) -> bool:
    """点 (x, y) 是否落在圆角矩形内（坐标 0..1 归一化）。"""
    cx = min(max(x, r), w - r)
    cy = min(max(y, r), h - r)
    if r <= 0:
        return 0 <= x <= w and 0 <= y <= h
    dx = x - cx
    dy = y - cy
    if (x < r or x > w - r) and (y < r or y > h - r):
        return dx * dx + dy * dy <= r * r
    return 0 <= x <= w and 0 <= y <= h


def _seg_dist(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    vx, vy = bx - ax, by - ay
    wx, wy = px - ax, py - ay
    denom = vx * vx + vy * vy
    t = 0.0 if denom == 0 else max(0.0, min(1.0, (wx * vx + wy * vy) / denom))
    dx, dy = px - (ax + t * vx), py - (ay + t * vy)
    return (dx * dx + dy * dy) ** 0.5


def render(size: int) -> list[list[tuple[int, int, int, int]]]:
    """返回 size×size 的 RGBA 像素（行优先）。"""
    n = size
    px = [[(0, 0, 0, 0)] * n for _ in range(n)]
    radius = 0.22
    half = 0.058  # 笔画半宽（归一化）
    chevron = [(0.30, 0.30), (0.47, 0.50), (0.30, 0.70)]
    bar = ((0.545, 0.70), (0.755, 0.70))
    samples = SS * SS
    for y in range(n):
        for x in range(n):
            bg_hit = fg_hit = 0
            for sy in range(SS):
                for sx in range(SS):
                    u = (x + (sx + 0.5) / SS) / n
                    v = (y + (sy + 0.5) / SS) / n
                    if not _rounded_rect_cover(u, v, 1.0, 1.0, radius):
                        continue
                    bg_hit += 1
                    d = min(
                        _seg_dist(u, v, *chevron[0], *chevron[1]),
                        _seg_dist(u, v, *chevron[1], *chevron[2]),
                        _seg_dist(u, v, *bar[0], *bar[1]),
                    )
                    if d <= half:
                        fg_hit += 1
            if bg_hit == 0:
                continue
            a_bg = bg_hit / samples
            a_fg = fg_hit / samples
            r, g, b = BG[0] * a_bg, BG[1] * a_bg, BG[2] * a_bg
            # 笔画直接替换底色（已超采样，边缘自然过渡）
            r += (FG[0] - r) * (a_fg / a_bg if a_bg else 0)
            g += (FG[1] - g) * (a_fg / a_bg if a_bg else 0)
            b += (FG[2] - b) * (a_fg / a_bg if a_bg else 0)
            px[y][x] = (int(r + 0.5), int(g + 0.5), int(b + 0.5), int(a_bg * 255 + 0.5))
    return px


# ------------------------------------------------------------------ ICO ----—

def dib_from_pixels(px: list[list[tuple[int, int, int, int]]]) -> bytes:
    h = len(px)
    w = len(px[0])
    header = struct.pack("<IiiHHIIiiII", 40, w, h * 2, 1, 32, 0, w * h * 4, 0, 0, 0, 0)
    xor = bytearray()
    for y in range(h - 1, -1, -1):  # 自下而上
        for (r, g, b, a) in px[y]:
            xor += bytes((b, g, r, a))
    stride = ((w + 31) // 32) * 4
    and_mask = bytearray()
    for y in range(h - 1, -1, -1):
        row = bytearray(stride)
        for x in range(w):
            if px[y][x][3] == 0:
                row[x // 8] |= 0x80 >> (x % 8)
        and_mask += row
    return header + bytes(xor) + bytes(and_mask)


def build_ico(path: str) -> None:
    images = [(s, dib_from_pixels(render(s))) for s in ICON_SIZES]
    out = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    for size, blob in images:
        out += struct.pack(
            "<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(blob), offset
        )
        offset += len(blob)
    for _, blob in images:
        out += blob
    with open(path, "wb") as f:
        f.write(out)


# ------------------------------------------------------------- 写 exe 资源 ----

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
kernel32.BeginUpdateResourceW.restype = wintypes.HANDLE
kernel32.BeginUpdateResourceW.argtypes = (wintypes.LPCWSTR, wintypes.BOOL)
kernel32.UpdateResourceW.restype = wintypes.BOOL
kernel32.UpdateResourceW.argtypes = (
    wintypes.HANDLE,
    ctypes.c_void_p,
    ctypes.c_void_p,
    wintypes.WORD,
    ctypes.c_void_p,
    wintypes.DWORD,
)
kernel32.EndUpdateResourceW.restype = wintypes.BOOL
kernel32.EndUpdateResourceW.argtypes = (wintypes.HANDLE, wintypes.BOOL)

RT_ICON = 3
RT_GROUP_ICON = 14
LANG_EN_US = 1033


def embed(exe: str, ico: str) -> None:
    raw = open(ico, "rb").read()
    reserved, kind, count = struct.unpack_from("<HHH", raw, 0)
    if reserved != 0 or kind != 1:
        raise SystemExit("不是有效的 .ico 文件")
    images = []
    for i in range(count):
        w, h, colors, res, planes, bpp, size, off = struct.unpack_from("<BBBBHHII", raw, 6 + 16 * i)
        images.append((w or 256, h or 256, bpp, raw[off : off + size]))
    group = struct.pack("<HHH", 0, 1, len(images))
    for idx, (w, h, bpp, blob) in enumerate(images, start=1):
        group += struct.pack("<BBBBHHIH", w % 256, h % 256, 0, 0, 1, bpp, len(blob), idx)

    handle = kernel32.BeginUpdateResourceW(exe, False)
    if not handle:
        raise SystemExit(f"BeginUpdateResource 失败: {ctypes.get_last_error()}")
    ok = True
    for idx, (_, _, _, blob) in enumerate(images, start=1):
        buf = ctypes.create_string_buffer(blob, len(blob))
        ok = ok and bool(
            kernel32.UpdateResourceW(
                handle, ctypes.c_void_p(RT_ICON), ctypes.c_void_p(idx),
                LANG_EN_US, buf, len(blob),
            )
        )
    gbuf = ctypes.create_string_buffer(group, len(group))
    ok = ok and bool(
        kernel32.UpdateResourceW(
            handle, ctypes.c_void_p(RT_GROUP_ICON), ctypes.c_void_p(1),
            LANG_EN_US, gbuf, len(group),
        )
    )
    if not ok:
        kernel32.EndUpdateResourceW(handle, True)
        raise SystemExit(f"UpdateResource 失败: {ctypes.get_last_error()}")
    if not kernel32.EndUpdateResourceW(handle, False):
        raise SystemExit(f"EndUpdateResource 失败: {ctypes.get_last_error()}")
    print(f"icon embedded: {exe} <- {ico} ({len(images)} sizes)")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    mode = sys.argv[1]
    if mode == "generate":
        build_ico(sys.argv[2])
        print(f"icon written: {sys.argv[2]}")
    elif mode == "embed":
        embed(sys.argv[2], sys.argv[3])
    else:
        raise SystemExit(__doc__)

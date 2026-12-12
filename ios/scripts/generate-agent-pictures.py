#!/usr/bin/env python3
"""Generate the bundled notification pictures from the native roster's pixel style."""

from pathlib import Path
import struct
import zlib


OUTPUT = Path(__file__).resolve().parents[1] / "MissionControl" / "AgentPictures"
SCALE = 4
WIDTH = 12
HEIGHT = 16
SKIN_PALETTE = [0xF0C8A0, 0xC68B59, 0x8D5524, 0xFFDBAC, 0xE0AC69, 0xA1665E]
HAIR_PALETTE = [0x2B2B2B, 0x5A3825, 0xC9A227, 0x8A8A8A, 0x7A3030, 0x4A6741]
SHIRT_PALETTE = [0x4FA4D8, 0xD84F6F, 0x5FCE7A, 0xC9A227, 0x9B6FD8, 0xD87F4F]
LEGS = 0x2D2D3D


def stable_hash(value):
    result = 0
    for character in value:
        result = (result * 31 + ord(character)) & 0xFFFFFFFF
    return result


def fallback_colors(name):
    value = stable_hash(name)
    return (
        SKIN_PALETTE[value % len(SKIN_PALETTE)],
        HAIR_PALETTE[(value // 7) % len(HAIR_PALETTE)],
        SHIRT_PALETTE[(value // 31) % len(SHIRT_PALETTE)],
    )


def profile(skin, hair, shirt, **values):
    return {
        "skin": skin,
        "hair": hair,
        "shirt": shirt,
        "secondary": None,
        "orientation": "vertical",
        "rows": [],
        "glyphs": {},
        "outline": None,
        "feature": None,
        "feature_color": None,
        "highlight": None,
        **values,
    }


def fallback_profile(name):
    skin, hair, shirt = fallback_colors(name)
    return profile(skin, hair, shirt)


def make_profiles():
    skin_x, hair_x, _ = fallback_colors("xavier")
    skin_storm, _, _ = fallback_colors("storm")
    _, hair_colossus, _ = fallback_colors("colossus")
    skin_sage, hair_sage, _ = fallback_colors("sage")
    skin_dazzler, _, _ = fallback_colors("dazzler")
    skin_magneto, _, _ = fallback_colors("magneto")
    skin_nightcrawler, hair_nightcrawler, _ = fallback_colors("nightcrawler")
    skin_rogue, _, _ = fallback_colors("rogue")
    skin_forge, hair_forge, _ = fallback_colors("forge")
    skin_beast, hair_beast, _ = fallback_colors("beast")
    skin_cyclops, hair_cyclops, _ = fallback_colors("cyclops")
    skin_bishop, hair_bishop, _ = fallback_colors("bishop")
    skin_psylocke, _, _ = fallback_colors("psylocke")
    skin_cap, hair_cap, _ = fallback_colors("cap")
    skin_loki, hair_loki, _ = fallback_colors("loki")
    skin_fury, hair_fury, _ = fallback_colors("fury")
    skin_spidey, hair_spidey, _ = fallback_colors("spidey")

    return {
        "xavier": profile(skin_x, None, 0x1C1C22, rows=["X...X", ".X.X.", "..X..", ".X.X.", "X...X"], glyphs={"X": 0xE8C170}),
        "storm": profile(skin_storm, 0xF2F2F2, 0x0078D4, rows=[".AAA.", "A...A", "AAAAA", "A...A", "A...A"], glyphs={"A": 0xFFFFFF}),
        "colossus": profile(0xC0C6CE, hair_colossus, 0x23232A, rows=["O....O", ".O..O.", "..OO..", "......", "......"], glyphs={"O": 0xF4901E}),
        "sage": profile(skin_sage, hair_sage, 0xF4F4F4, rows=["..yy..", ".ryyb.", "ryyybb", "ryyybb", "......"], glyphs={"r": 0xEA4335, "y": 0xFBBC05, "b": 0x4285F4}, outline=0x30343B),
        "dazzler": profile(skin_dazzler, 0xFFE066, 0xF2D38A, rows=["..SS..", "..SS..", ".SSSS.", "..SS..", "......"], glyphs={"S": 0xD97706}),
        "magneto": profile(skin_magneto, None, 0x5B2A86, rows=["TTTTT", "..T..", "..T..", "..T..", "..T.."], glyphs={"T": 0xFFFFFF}, feature="helmet", feature_color=0x7A1F2B),
        "nightcrawler": profile(0x3B5BDB, hair_nightcrawler, 0x2496ED, rows=[".WWWW.", "WWWWWW", ".WWWW.", "WWWWWW", "......"], glyphs={"W": 0xFFFFFF}),
        "rogue": profile(skin_rogue, 0x3A2A20, 0x17171C, rows=["W....W", "WW..WW", "WWWWWW", "WWWWWW", ".WWWW."], glyphs={"W": 0xFFFFFF}, feature="whiteStreak", feature_color=0xFFFFFF),
        "forge": profile(skin_forge, hair_forge, 0x3776AB, secondary=0xFFD43B),
        "beast": profile(skin_beast, hair_beast, 0x3178C6, rows=[".WWWW.", "W....W", "W....W", "W....W", ".WWWW."], glyphs={"W": 0xFFFFFF}),
        "cyclops": profile(skin_cyclops, hair_cyclops, 0x7A1F1F, feature="visor", feature_color=0xD42A2A, highlight=0xFF6B5E),
        "bishop": profile(skin_bishop, hair_bishop, 0x2E7D32, rows=[".GGGG.", "GGggGG", "GGggGG", "GGGGGG", ".GGGG."], glyphs={"G": 0xE8C170, "g": 0xC9A227}),
        "psylocke": profile(skin_psylocke, 0x8E44AD, 0x2E1A47, rows=["..PP..", "..PP..", "..PP..", ".PPPP.", "..PP.."], glyphs={"P": 0xE84393}),
        "cap": profile(skin_cap, hair_cap, 0x2456A6, feature="helmet", feature_color=0x2456A6),
        "loki": profile(skin_loki, hair_loki, 0x1E5631, feature="horns", feature_color=0xE8C170),
        "fury": profile(skin_fury, hair_fury, 0x2B2B33, feature="eyepatch", feature_color=0x101014),
        "spidey": profile(skin_spidey, hair_spidey, 0xC0392B, secondary=0x2471A3, orientation="horizontal"),
    }


def color_rgba(color):
    return ((color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF, 0xFF)


def png_chunk(kind, data):
    content = kind + data
    return struct.pack(">I", len(data)) + content + struct.pack(">I", zlib.crc32(content) & 0xFFFFFFFF)


def render_png(look):
    width = WIDTH * SCALE
    height = HEIGHT * SCALE
    pixels = [[(0, 0, 0, 0) for _ in range(width)] for _ in range(height)]

    def pixel(x, y, color, pixel_width=1, pixel_height=1):
        if color is None:
            return
        rgba = color_rgba(color)
        for py in range(y * SCALE, (y + pixel_height) * SCALE):
            if not 0 <= py < height:
                continue
            for px in range(x * SCALE, (x + pixel_width) * SCALE):
                if 0 <= px < width:
                    pixels[py][px] = rgba

    shirt = look["shirt"]
    secondary = look["secondary"]
    pixel(3, 11, LEGS, 2, 4)
    pixel(7, 11, LEGS, 2, 4)
    pixel(2, 7, shirt, 1, 4)
    right_arm = secondary if look["orientation"] == "vertical" and secondary is not None else shirt
    pixel(9, 7, right_arm, 1, 4)
    if secondary is None:
        pixel(3, 6, shirt, 6, 5)
    elif look["orientation"] == "vertical":
        pixel(3, 6, shirt, 3, 5)
        pixel(6, 6, secondary, 3, 5)
    else:
        pixel(3, 6, shirt, 6, 2)
        pixel(3, 8, secondary, 6, 3)
    pixel(3, 2, look["skin"], 6, 4)

    hair = look["hair"]
    if hair is not None:
        pixel(3, 1, hair, 6, 1)
        pixel(2, 2, hair, 1, 3)
        pixel(9, 2, hair, 1, 3)

    feature = look["feature"]
    feature_color = look["feature_color"]
    if feature == "helmet":
        pixel(2, 1, feature_color, 8, 2)
        pixel(3, 3, feature_color)
        pixel(8, 3, feature_color)
    elif feature == "whiteStreak":
        pixel(5, 1, feature_color, 2, 2)
    elif feature == "visor":
        pixel(3, 3, feature_color, 6, 1)
        pixel(4, 3, look["highlight"], 2, 1)
    elif feature == "horns":
        pixel(2, 0, feature_color, 2, 2)
        pixel(8, 0, feature_color, 2, 2)
    elif feature == "eyepatch":
        pixel(6, 3, feature_color, 2, 1)
        pixel(7, 3, feature_color, 1, 2)

    rows = look["rows"]
    glyph_width = max((len(row) for row in rows), default=0)
    start_x = max(3, (12 - glyph_width) // 2)
    outline = look["outline"]
    if outline is not None:
        for row_index, row in enumerate(rows):
            for column_index, glyph in enumerate(row):
                if glyph not in look["glyphs"]:
                    continue
                for dy in range(-1, 2):
                    for dx in range(-1, 2):
                        pixel(start_x + column_index + dx, 6 + row_index + dy, outline)
    for row_index, row in enumerate(rows):
        for column_index, glyph in enumerate(row):
            pixel(start_x + column_index, 6 + row_index, look["glyphs"].get(glyph))

    raw = b"".join(b"\x00" + bytes(channel for rgba in row for channel in rgba) for row in pixels)
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header) + png_chunk(b"IDAT", zlib.compress(raw, 9)) + png_chunk(b"IEND", b"")


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    profiles = make_profiles()
    for agent_id, look in profiles.items():
        (OUTPUT / f"agent-{agent_id}.png").write_bytes(render_png(look))
    (OUTPUT / "agent-fallback.png").write_bytes(render_png(fallback_profile("unknown")))
    print(f"Generated {len(profiles) + 1} bundled agent pictures.")


if __name__ == "__main__":
    main()

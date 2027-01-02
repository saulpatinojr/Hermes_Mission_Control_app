#!/usr/bin/env python3
"""Draw the agents' robots and the office furniture, in pixels.

This script is the only source of the drawings. It writes:

- MissionControl/AgentPictures/agent-<callsign>.png, the notification pictures
- MissionControl/Models/RobotArtData.swift, the same robots plus the desk
  furniture, for the Office and the Overview

Run it after changing a drawing, then commit what it wrote:

    python3 ios/scripts/generate-agent-pictures.py

It needs nothing beyond the Python standard library. Every robot is our own
design. It holds the tool of its job, so agents can be told apart by shape and
not only by color, and it wears the uniform of its team: a work vest for the
builders, a striped scarf for the storytellers. The Watcher belongs to neither.
"""

from pathlib import Path
import struct
import zlib


ROOT = Path(__file__).resolve().parents[1] / "MissionControl"
PICTURES = ROOT / "AgentPictures"
SWIFT = ROOT / "Models" / "RobotArtData.swift"

INK = "#0B1A30"
FACE = "#0E1E3A"
PICTURE_BACKGROUND = "#BFD8F6"
PICTURE_CELLS = 32
PICTURE_SCALE = 8

# Bodies for agents the roster does not know, chosen by a hash of the name.
PLAIN_TINTS = ["#4C8FC4", "#C65A74", "#3F9E63", "#B58A2A", "#8663C4", "#C27545"]


def rgb(color):
    text = color[1:]
    if len(text) == 3:
        text = "".join(character * 2 for character in text)
    return tuple(int(text[index:index + 2], 16) for index in (0, 2, 4))


def mix(first, second, amount):
    channels = zip(rgb(first), rgb(second))
    return "#" + "".join(f"{int(a + (b - a) * amount + 0.5):02X}" for a, b in channels)


def light(color, amount=0.32):
    return mix(color, "#FFFFFF", amount)


def dark(color, amount=0.26):
    return mix(color, INK, amount)


class Canvas:
    """A small grid of colored cells."""

    def __init__(self, width, height):
        self.width = width
        self.height = height
        self.cells = {}

    def dot(self, x, y, color):
        if 0 <= x < self.width and 0 <= y < self.height:
            self.cells[(x, y)] = mix(color, color, 0)

    def rect(self, x, y, width, height, color):
        for row in range(height):
            for column in range(width):
                self.dot(x + column, y + row, color)

    def block(self, x, y, width, height, color, corner=1):
        """A shaded block: light from the top left, corners cut by `corner`."""
        for row in range(height):
            for column in range(width):
                if min(column, width - 1 - column) + min(row, height - 1 - row) < corner:
                    continue
                shade = color
                if column == width - 1 or row == height - 1:
                    shade = dark(color)
                elif row == 0 or column == 0:
                    shade = light(color)
                self.dot(x + column, y + row, shade)

    def art(self, x, y, rows, colors):
        for row_index, row in enumerate(rows):
            for column_index, key in enumerate(row):
                if key in colors:
                    self.dot(x + column_index, y + row_index, colors[key])

    def outlined(self):
        """The drawing with a one-cell ink outline, on a grid one cell larger."""
        result = Canvas(self.width + 2, self.height + 2)
        for (x, y) in self.cells:
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                if (x + dx, y + dy) not in self.cells:
                    result.dot(x + dx + 1, y + dy + 1, INK)
        for (x, y), color in self.cells.items():
            result.dot(x + 1, y + 1, color)
        return result


# --- Robots, on a 28 by 26 grid ---------------------------------------------

VEST = "#D8F04E"
VEST_DARK = "#8FA61F"
SCARF = "#FFFFFF"
SCARF_STRIPE = "#23407A"
STEEL = "#D7DEEA"
STEEL_DARK = "#8A97AE"
WOOD = "#C98B4E"


class Robot(Canvas):
    """The body stands in columns 0 to 23. The tool is held up beside it, in
    columns -4 to 3."""

    TOOL_ROOM = 4

    def __init__(self, body):
        super().__init__(24 + self.TOOL_ROOM, 26)
        self.body = body
        self.eye_color = "#FFFFFF"
        self.eyes = {}
        shade = dark(body, 0.35)
        self.block(8, 20, 3, 5, shade, 0)
        self.block(13, 20, 3, 5, shade, 0)
        self.rect(7, 24, 4, 1, dark(body, 0.55))
        self.rect(13, 24, 4, 1, dark(body, 0.55))
        self.rect(10, 12, 4, 2, "#8A97AE")
        self.block(4, 14, 3, 6, body)
        self.block(17, 14, 3, 6, body)
        self.block(7, 13, 10, 8, body)

    def dot(self, x, y, color):
        super().dot(x + self.TOOL_ROOM, y, color)

    def hold(self, rows, colors, x=-4, y=0):
        """Raise the arm on the left and put the tool in its hand."""
        for row in range(13, 21):
            for column in range(3, 7):
                self.cells.pop((column + self.TOOL_ROOM, row), None)
        self.block(3, 14, 4, 3, self.body)
        self.art(x, y, rows, colors)
        self.block(1, 11, 3, 5, self.body)
        self.rect(1, 10, 3, 2, light(self.body, 0.55))

    def wear_vest(self):
        """The builders' work vest, with a square nut as the badge."""
        for x in (7, 15):
            self.rect(x, 13, 2, 8, VEST)
        self.rect(7, 19, 2, 1, VEST_DARK)
        self.rect(15, 19, 2, 1, VEST_DARK)
        self.rect(17, 15, 3, 3, VEST)
        self.dot(18, 16, INK)

    def wear_scarf(self):
        """The storytellers' striped scarf, with a round badge."""
        for x in range(7, 17):
            color = SCARF_STRIPE if x % 3 == 0 else SCARF
            self.rect(x, 13, 1, 2, color)
        for y in range(15, 19):
            self.rect(7, y, 2, 1, SCARF_STRIPE if y == 17 else SCARF)
        self.art(17, 15, [".W.", "WBW", ".W."], {"W": SCARF, "B": SCARF_STRIPE})

    def face(self, x, y, width, color, height=5):
        self.rect(x, y, width, height, FACE)
        self.eye_color = color
        left, right = x + 1, x + width - 3
        inset = 1 if width > 8 else 0
        cross = ((0, 0), (2, 0), (1, 1), (0, 2), (2, 2))
        self.eyes = {
            "awake": square(left, y + 1) + square(right, y + 1),
            "looking": square(left + 1, y + 1) + square(right + 1, y + 1),
            "resting": [(left, y + 2), (left + 1, y + 2), (right, y + 2), (right + 1, y + 2)],
            "stuck": [(start + dx, y + 1 + dy)
                      for start in (x + inset, x + width - 3 - inset)
                      for dx, dy in cross],
        }

    def hard_hat(self, color):
        self.block(7, 2, 10, 4, color, 2)
        self.rect(5, 5, 14, 1, dark(color, 0.12))
        self.rect(11, 2, 2, 3, light(color, 0.6))


def square(x, y):
    return [(x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1)]


def item():
    return Canvas(10, 10)


def cap():
    body = "#2F6FDE"
    r = Robot(body)
    r.block(6, 4, 12, 9, body)
    r.face(8, 6, 8, "#9BE1FF")
    r.rect(7, 3, 10, 1, "#F4F7FC")
    r.block(4, 6, 3, 5, "#F4F7FC")
    r.block(17, 6, 3, 5, "#F4F7FC")
    r.rect(18, 11, 1, 2, "#F4F7FC")
    r.rect(15, 12, 3, 1, "#F4F7FC")
    r.rect(10, 15, 1, 1, "#9BE1FF")
    r.rect(12, 15, 2, 1, "#F4F7FC")
    r.rect(10, 17, 1, 1, "#9BE1FF")
    r.rect(12, 17, 2, 1, "#F4F7FC")
    r.wear_vest()
    r.hold(["PPPPPPP", "PCCCCCP", "PWWWWWP", "PWKKKWP", "PWWWWWP", "PWKKWWP", "PWWWWWP", "PWKKKWP", "PWWWWWP", "PPPPPPP"],
           {"P": WOOD, "C": STEEL_DARK, "W": "#FFF", "K": "#2F6FDE"}, x=-3, y=1)
    i = item()
    i.block(0, 0, 6, 8, "#C98B4E")
    i.rect(1, 2, 4, 5, "#FFF")
    i.rect(2, 3, 2, 1, "#7C8AA3")
    i.rect(2, 5, 2, 1, "#7C8AA3")
    i.rect(2, 0, 2, 1, "#7C8AA3")
    return r, i


def thor():
    body = "#1C9CC4"
    r = Robot(body)
    r.block(7, 4, 10, 9, body)
    r.face(8, 7, 8, "#CFF6FF")
    r.hard_hat("#F4F7FC")
    r.rect(9, 16, 6, 1, "#FFF")
    r.rect(9, 18, 4, 1, "#FFF")
    r.wear_vest()
    r.hold(["BBBBBBBB", "BWWWWWWB", "BWBBWBWB", "BWBBWBWB", "BWWWWBBB", "BWBBBBWB", "BWWWWWWB", "BBBBBBBB", "CCCCCCCC"],
           {"B": "#2C62D6", "W": "#E3EDFF", "C": "#F4F7FC"}, x=-4, y=1)
    i = item()
    i.block(0, 3, 8, 3, "#3E7BE8")
    i.rect(0, 3, 1, 3, "#FFF")
    i.rect(3, 3, 1, 2, "#A9C8FF")
    return r, i


def doctorstrange():
    body = "#4A5C7C"
    r = Robot(body)
    r.block(6, 3, 12, 10, "#EE9A3A", 3)
    r.face(8, 6, 8, "#FFE2B8")
    r.rect(11, 1, 2, 2, body)
    r.rect(10, 15, 4, 4, "#EE9A3A")
    r.rect(11, 16, 2, 2, "#FFE2B8")
    r.wear_vest()
    r.hold(["O......", "OO.....", "OOO....", "OOOO...", "OO.OO..", "OO..OO.", "OO...OO", "OOOOOOO", "OKOKOKO"],
           {"O": "#FFB45C", "K": INK}, x=-3, y=2)
    i = item()
    for row in range(7):
        i.rect(0, row, row + 1, 1, "#EE9A3A")
    i.rect(2, 4, 2, 2, INK)
    return r, i


def vision():
    body = "#DDE4F0"
    r = Robot(body)
    r.block(5, 5, 14, 8, body)
    r.face(7, 7, 10, "#8FF0C8")
    r.rect(8, 3, 1, 2, "#8A97AE")
    r.rect(15, 3, 1, 2, "#8A97AE")
    r.dot(8, 2, "#4C8DF6")
    r.dot(15, 2, "#F2C037")
    r.rect(9, 15, 2, 2, "#4C8DF6")
    r.rect(13, 15, 2, 2, "#E9574A")
    r.rect(9, 18, 2, 2, "#F2C037")
    r.rect(13, 18, 2, 2, "#33A86B")
    r.wear_vest()
    r.hold(["...S...", "...S...", "..SGS..", "..SSS..", ".SS.SS.", ".S...S.", "SS...SS", "S.....S", "S.....R"],
           {"S": STEEL_DARK, "G": "#F2C037", "R": "#E9574A"}, x=-3, y=1)
    i = item()
    i.rect(3, 0, 2, 2, "#8A97AE")
    i.rect(2, 2, 1, 3, "#8A97AE")
    i.rect(5, 2, 1, 3, "#8A97AE")
    i.rect(1, 5, 1, 3, "#8A97AE")
    i.rect(6, 5, 1, 3, "#8A97AE")
    return r, i


def wanda():
    body = "#39B596"
    r = Robot(body)
    r.block(6, 5, 12, 8, body)
    r.face(8, 7, 8, "#E6FFF7")
    r.block(5, 2, 13, 3, "#F0715E")
    r.rect(11, 1, 2, 1, "#F0715E")
    r.dot(10, 16, "#F2C037")
    r.dot(13, 15, "#F0715E")
    r.dot(12, 18, "#4C8DF6")
    r.dot(9, 18, "#FFF")
    r.wear_vest()
    r.hold(["...R...", "..RRR..", "..RRR..", ".RRRRR.", ".RRRRR.", ".SSSSS.", "..SSS..", "...W...", "...W...", "...W..."],
           {"R": "#F0715E", "S": STEEL, "W": WOOD}, x=-2, y=1)
    i = item()
    i.block(0, 3, 8, 5, "#E2B27A")
    i.dot(2, 4, "#F0715E")
    i.dot(4, 4, "#4C8DF6")
    i.dot(6, 5, "#F2C037")
    i.dot(3, 6, INK)
    i.rect(6, 0, 1, 4, "#8A97AE")
    return r, i


def panther():
    body = "#7C5BDD"
    r = Robot(body)
    r.block(6, 6, 12, 7, body)
    r.block(8, 2, 8, 4, "#A58BF0")
    r.rect(11, 3, 2, 1, "#FFF")
    r.face(8, 8, 8, "#EADFFF", 4)
    r.rect(9, 15, 3, 3, "#A58BF0")
    r.rect(13, 15, 2, 3, "#CDBDFB")
    r.rect(9, 19, 6, 1, "#CDBDFB")
    r.wear_vest()
    r.hold(["...S...", "..SSS..", "..SSS..", ".SSSSS.", ".SSSSS.", "SSSSSSS", "...K...", "...K...", "...W...", "...W..."],
           {"S": STEEL, "K": STEEL_DARK, "W": WOOD}, x=-2, y=1)
    i = item()
    i.block(0, 4, 4, 4, body, 0)
    i.block(4, 4, 4, 4, "#CDBDFB", 0)
    i.block(2, 0, 4, 4, "#A58BF0", 0)
    return r, i


def antman():
    body = "#2B83DC"
    r = Robot(body)
    r.block(4, 4, 16, 9, body, 0)
    for x in (5, 18):
        r.rect(x, 5, 1, 7, dark(body))
    r.face(7, 6, 10, "#D6ECFF")
    r.rect(6, 2, 3, 2, "#F4F7FC")
    r.rect(10, 2, 3, 2, "#A9D2FF")
    r.rect(14, 2, 3, 2, "#F4F7FC")
    r.rect(9, 16, 6, 1, "#FFF")
    r.rect(9, 18, 6, 1, "#A9D2FF")
    r.wear_vest()
    r.hold(["BBBBTBBB", "BLLLTLLB", "BBBBTBBB", "BDDDTDDB", "BBBBTBBB", "BBBBBBBB", "BWWBBBBB", "BBBBBBBB"],
           {"B": "#D89A55", "L": "#E9BB85", "D": "#B57B3B", "T": "#F4F7FC", "W": "#FFF"}, x=-4, y=3)
    i = item()
    i.block(0, 2, 8, 6, "#D89A55", 0)
    i.rect(1, 4, 6, 1, dark("#D89A55"))
    i.rect(3, 3, 2, 4, "#F4F7FC")
    return r, i


def spidey():
    body = "#5E6B85"
    r = Robot(body)
    r.block(6, 5, 12, 8, body)
    r.face(8, 7, 8, "#B9F5CB")
    r.rect(9, 2, 1, 3, "#44BE74")
    r.rect(9, 3, 5, 1, "#44BE74")
    r.rect(14, 1, 1, 3, "#44BE74")
    r.rect(8, 1, 3, 2, "#7FE3A2")
    r.rect(13, 0, 3, 2, "#7FE3A2")
    r.rect(10, 15, 2, 2, "#7FE3A2")
    r.rect(10, 17, 1, 3, "#44BE74")
    r.rect(13, 16, 2, 2, "#7FE3A2")
    r.wear_vest()
    r.hold(["SS...SS", "SS...SS", "SSS.SSS", ".SSSSS.", "..SSS..", "..SDS..", "..SDS..", "..SDS..", "..SDS..", "..SSS.."],
           {"S": STEEL, "D": STEEL_DARK}, x=-2, y=1)
    i = item()
    i.art(0, 0, ["MM..MM", "MM..MM", ".MMMM.", "..MM..", "..MM..", "..MM..", "..MM..", "..MM.."],
          {"M": "#A9B4C8"})
    return r, i


def laptop(screen):
    i = item()
    i.block(0, 1, 8, 5, "#3A4A66", 0)
    i.rect(1, 2, 6, 3, screen)
    i.rect(0, 6, 8, 1, "#8A97AE")
    return i


def ironman():
    body = "#3C78B8"
    r = Robot(body)
    r.block(6, 4, 12, 9, "#F3CB45", 2)
    r.face(8, 6, 8, "#FFF3C2")
    r.rect(4, 7, 2, 3, body)
    r.rect(18, 7, 2, 3, body)
    r.rect(11, 2, 2, 2, body)
    r.rect(9, 15, 6, 2, "#F3CB45")
    r.rect(9, 18, 3, 1, "#F3CB45")
    r.wear_vest()
    r.hold(["...S...", "...S...", "...S...", "...S...", "...S...", "..SSS..", "..RRR..", "..RDR..", "..RDR..", "..RRR.."],
           {"S": STEEL_DARK, "R": "#E9574A", "D": "#B93E33"}, x=-2, y=1)
    return r, laptop("#9BE1FF")


def hulk():
    body = "#B9784C"
    r = Robot(body)
    r.block(7, 2, 10, 11, body)
    r.face(8, 5, 8, "#FFE6D2")
    r.rect(6, 6, 1, 3, "#8A97AE")
    r.rect(17, 6, 1, 3, "#8A97AE")
    r.art(9, 15, [".W..W.", "W....W", "W....W", ".W..W."], {"W": "#FFF"})
    r.wear_vest()
    r.hold(["..S.S..", ".SSSSS.", "SSDDDSS", ".SD.DS.", "SSDDDSS", ".SSSSS.", "..S.S.."],
           {"S": STEEL, "D": STEEL_DARK}, x=-2, y=3)
    return r, laptop("#FFD9BE")


def hawkeye():
    body = "#24958D"
    r = Robot(body)
    r.block(6, 4, 12, 9, body)
    r.face(8, 6, 8, "#C8FFF6")
    r.rect(8, 2, 2, 2, "#F2C037")
    r.rect(14, 2, 2, 2, "#F2C037")
    r.art(9, 15, [".....W", "....WW", "W..WW.", "WWWW..", ".WW..."], {"W": "#FFF"})
    r.wear_vest()
    r.hold([".YYYY..", "YGGGGY.", "YGWGGGY", "YGGGGGY", "YGGGGGY", ".YGGGY.", "..YYY..", "...W...", "...W...", "...W..."],
           {"Y": "#F2C037", "G": "#D6EEFF", "W": WOOD}, x=-2, y=1)
    i = item()
    i.art(0, 0, [".MMMM..", "MGGGGM.", "MGWGGM.", "MGGGGM.", ".MMMM..", "....BB.", ".....BB"],
          {"M": "#F2C037", "G": "#CFEBFF", "W": "#FFF", "B": "#C98B4E"})
    return r, i


def fury():
    r = Robot("#2F9C68")
    r.block(6, 4, 12, 9, "#DDE4F0")
    r.face(8, 7, 8, "#C9FFE0")
    r.rect(6, 3, 12, 2, "#2F9C68")
    r.rect(5, 5, 14, 1, "#57C08D")
    r.block(9, 15, 6, 5, "#F2C037")
    r.rect(11, 16, 2, 3, "#B98A14")
    r.wear_vest()
    r.hold(["KKKKKKK", "KGGGGGK", "KGGGGGK", "KKKKKKK", "KWKWKRK", "KKKKKKK", "KWKWKRK", "KKKKKKK", "KWKWKYK", "KKKKKKK"],
           {"K": "#3A4A66", "G": "#A9F0C4", "W": "#FFF", "R": "#F0715E", "Y": "#F2C037"}, x=-3, y=1)
    i = item()
    for coin in range(4):
        i.rect(1, 1 + coin * 2, 6, 1, "#F7D766")
        i.rect(1, 2 + coin * 2, 6, 1, "#C99A20")
    return r, i


def widow():
    body = "#7E8BA4"
    r = Robot(body)
    r.block(6, 5, 12, 8, body)
    r.face(8, 7, 8, "#FFE9A8")
    r.rect(8, 1, 8, 1, "#D7DEEA")
    r.rect(8, 1, 2, 4, "#D7DEEA")
    r.rect(14, 1, 2, 4, "#AEB9CC")
    r.block(9, 15, 6, 5, "#F2C037")
    r.rect(11, 16, 2, 3, INK)
    r.wear_vest()
    r.hold([".YYYYY.", "YYYYYYY", "YY...YY", "YY...YY", "YYYYYYY", ".YYYYY.", "...Y...", "...YYY.", "...Y...", "...YYY."],
           {"Y": "#F2C037"}, x=-2, y=1)
    i = item()
    i.art(0, 1, [".YYY...", "Y...Y..", "Y...YYYY", "Y...Y.Y.", ".YYY..Y."], {"Y": "#F2C037"})
    return r, i


def captainmarvel():
    body = "#C98A3C"
    r = Robot(body)
    r.block(6, 5, 12, 8, body)
    r.face(8, 7, 8, "#FFF0CF")
    r.block(5, 2, 14, 2, "#3A4A66", 0)
    r.rect(9, 4, 6, 1, "#3A4A66")
    r.rect(18, 3, 1, 4, "#F0715E")
    r.rect(8, 15, 8, 2, "#E8B871")
    r.rect(8, 18, 8, 2, "#E8B871")
    r.rect(11, 15, 2, 1, INK)
    r.rect(11, 18, 2, 1, INK)
    r.wear_vest()
    r.hold(["RRRRRRR", "RYYYYYR", "RRRRRRR", "RRYYYRR", "RRRRRRR", "RRRRRRR", "RRRRRRR", "RWWWWWW", "RRRRRRR"],
           {"R": "#B8453A", "Y": "#FFE08A", "W": "#FFF"}, x=-3, y=2)
    i = item()
    i.block(0, 1, 8, 3, "#F0715E", 0)
    i.block(1, 4, 7, 2, "#4C8DF6", 0)
    i.block(0, 6, 8, 2, "#39B596", 0)
    return r, i


def xavier():
    body = "#4F5BD0"
    r = Robot(body)
    r.block(6, 4, 12, 9, body, 2)
    r.face(8, 6, 8, "#D9DDFF")
    r.rect(11, 0, 1, 4, "#D7DEEA")
    r.rect(12, 0, 4, 2, "#F0715E")
    r.art(9, 15, [".WWWW.", "WRRRRW", "WRWWRW", "WRRRRW", ".WWWW."], {"W": "#FFF", "R": "#F0715E"})
    r.wear_scarf()
    r.hold([".GG.....", "GGGG....", "GGGYY...", ".GYBBB..", "..YBBBB.", "...BBBYY", "....BYYS", ".....YSS", "......SS"],
           {"G": "#D6EEFF", "Y": "#F2C037", "B": "#8A5A2B", "S": STEEL}, x=-4, y=2)
    i = item()
    i.block(0, 1, 9, 6, "#F3E8CF", 0)
    i.rect(1, 5, 2, 1, "#F0715E")
    i.dot(3, 4, "#F0715E")
    i.dot(4, 3, "#F0715E")
    i.dot(5, 3, "#F0715E")
    i.rect(6, 2, 2, 2, body)
    return r, i


def beast():
    r = Robot("#4D7F78")
    r.rect(8, 0, 8, 5, "#FFF")
    r.rect(9, 1, 5, 1, "#8A97AE")
    r.rect(9, 3, 3, 1, "#8A97AE")
    r.block(5, 5, 14, 8, "#F0E2C2")
    r.face(7, 7, 10, "#FFF6DE")
    for key in range(3):
        r.dot(9 + key * 2, 16, "#F0E2C2")
        r.dot(10 + key * 2, 18, "#F0E2C2")
    r.wear_scarf()
    r.hold(["..K..", ".PPP.", ".PPP.", "YYYYY", "YOYOY", "YOYOY", "YOYOY", "YOYOY", "SSSSS", "RRRRR"],
           {"K": INK, "P": "#F3D9B1", "Y": "#F2C037", "O": "#D79C1C", "S": STEEL, "R": "#F0715E"}, x=-1, y=1)
    i = item()
    i.block(0, 3, 8, 5, "#FFF", 0)
    i.rect(1, 4, 5, 1, "#8A97AE")
    i.rect(1, 6, 4, 1, "#8A97AE")
    i.rect(6, 0, 1, 5, "#F2C037")
    return r, i


def cyclops():
    body = "#CF5245"
    r = Robot(body)
    r.block(6, 4, 12, 9, "#EBC9A9")
    r.rect(7, 6, 10, 5, "#EBC9A9")
    r.rect(7, 6, 4, 4, "#3A4A66")
    r.rect(13, 6, 4, 4, "#3A4A66")
    r.rect(11, 7, 2, 1, "#3A4A66")
    r.rect(10, 11, 4, 1, "#9C6B4C")
    r.rect(6, 3, 12, 2, body)
    r.rect(18, 3, 3, 1, "#F2C037")
    r.rect(17, 4, 3, 1, "#F2C037")
    r.rect(9, 16, 6, 1, "#FFF")
    r.rect(9, 18, 6, 1, "#FFF")
    r.eye_color = "#FFF6DE"
    r.eyes = {
        "awake": square(8, 7) + square(14, 7),
        "looking": square(9, 7) + square(15, 7),
        "resting": [(8, 8), (9, 8), (14, 8), (15, 8)],
        "stuck": [(8, 7), (9, 8), (15, 7), (14, 8)],
    }
    r.wear_scarf()
    r.hold(["S.....S", "SS...SS", ".SS.SS.", "..SSS..", "...K...", "..SSS..", ".CC.CC.", "C..C..C", "C..C..C", ".CC.CC."],
           {"S": STEEL_DARK, "K": INK, "C": "#2C62D6"}, x=-3, y=1)
    i = item()
    i.block(0, 0, 7, 8, "#FFF", 0)
    i.rect(1, 2, 4, 1, "#8A97AE")
    i.rect(1, 4, 5, 1, body)
    i.rect(1, 6, 3, 1, "#8A97AE")
    return r, i


def dazzler():
    body = "#DD62A6"
    r = Robot(body)
    r.block(6, 5, 12, 8, body, 2)
    r.face(8, 7, 8, "#FFE1F2")
    r.block(13, 0, 8, 4, "#FFF")
    r.dot(14, 4, "#FFF")
    for x in (15, 17, 19):
        r.dot(x, 2, body)
    r.rect(4, 7, 2, 4, "#FFD1E8")
    r.rect(18, 7, 2, 4, "#FFD1E8")
    r.art(9, 15, [".W..W.", "WWWWWW", "WWWWWW", ".WWWW.", "..WW.."], {"W": "#FFF"})
    r.wear_scarf()
    r.hold(["Y......", "YYY....", "YOYYY..", "YOYYYYR", "YOYYYYR", "YOYYY..", "YYY.W..", "Y...W..", "....W.."],
           {"Y": "#F2C037", "O": "#D79C1C", "R": "#FFF", "W": STEEL_DARK}, x=-4, y=2)
    i = item()
    i.art(0, 1, ["......FF", "...FFFFF", "FFFFFFFF", "FFFFFFFF", "...FFFFF", ".F....FF", ".F......"],
          {"F": "#F2C037"})
    return r, i


def forge():
    body = "#B0562A"
    r = Robot(body)
    r.block(6, 5, 12, 8, body, 2)
    r.face(8, 7, 8, "#FFE3C9")
    r.rect(4, 8, 2, 3, light(body, 0.4))
    r.rect(18, 8, 2, 3, light(body, 0.4))
    r.art(10, 16, ["G....", ".G...", "..G.."], {"G": "#F2C037"})
    r.wear_scarf()
    r.hold(["..SSS..", ".SWWWS.", "SWWNWWS", "SWWWNWS", "SWWWWWS", ".SWWWS.", "..SSS..", "....S..", "....S..", "....S.."],
           {"S": STEEL_DARK, "W": "#FFF", "N": "#E9574A"}, x=-4, y=1)
    i = item()
    i.art(1, 1, [
        ".OOOOO.",
        "OYYYYYO",
        "OYYRYYO",
        "OYRRRYO",
        "OYYRYYO",
        "OYYYYYO",
        ".OOOOO.",
    ], {"O": "#C99A20", "Y": "#F2C037", "R": "#B0342A"})
    return r, i


def tutor():
    body = "#8E3B54"
    r = Robot(body)
    r.block(6, 4, 12, 9, body, 2)
    r.face(8, 6, 8, "#FFE9D6")
    r.rect(5, 2, 14, 2, "#33384A")
    r.rect(10, 1, 4, 1, "#33384A")
    r.rect(18, 4, 1, 3, "#F2C037")
    r.art(10, 16, ["T..", ".T.", "..T"], {"T": "#F2C037"})
    r.wear_scarf()
    r.hold(["BBB..BBB", "BWWBBWWB", "BWWBBWWB", "BWWBBWWB", ".BBBBBB."],
           {"B": "#8A5A2B", "W": "#FFF"}, x=-4, y=6)
    i = item()
    i.block(0, 0, 9, 7, "#8A5A2B", 1)
    i.rect(1, 1, 7, 5, "#2F5D46")
    i.rect(2, 2, 5, 1, "#FFF")
    i.rect(2, 4, 3, 1, "#FFF")
    i.dot(6, 4, "#F2C037")
    return r, i


def watcher():
    """A small lighthouse: the lamp room is the face, the stripes the coat."""
    r = Robot("#C8463C")
    r.rect(11, 0, 2, 1, "#8A97AE")
    r.block(8, 1, 8, 2, "#C8463C", 1)
    r.rect(6, 3, 12, 1, "#8E2F2A")
    r.block(6, 4, 12, 8, "#FFE08A", 0)
    r.face(7, 5, 10, "#FFF3C4", 6)
    r.rect(4, 12, 16, 1, "#8A97AE")
    r.rect(4, 11, 1, 1, "#8A97AE")
    r.rect(19, 11, 1, 1, "#8A97AE")
    r.rect(7, 15, 10, 2, "#FFFFFF")
    r.rect(7, 19, 10, 2, "#FFFFFF")
    r.hold(["..KKK..", ".K...K.", "KKKKKKK", ".YYYYY.", ".YWWWY.", ".YWWWY.", ".YYYYY.", "KKKKKKK"],
           {"K": "#4A5A78", "Y": "#F2C037", "W": "#FFF8DC"}, x=-3, y=2)
    i = item()
    i.block(1, 2, 7, 5, "#F2C037", 1)
    i.rect(0, 7, 9, 1, "#C98A1C")
    i.rect(4, 0, 1, 2, "#C98A1C")
    i.rect(4, 8, 1, 1, "#8A97AE")
    return r, i


def plain(tint):
    r = Robot(tint)
    r.block(6, 4, 12, 9, tint)
    r.face(8, 6, 8, "#E8F4FF")
    r.rect(11, 2, 2, 2, "#8A97AE")
    r.rect(4, 7, 2, 3, "#8A97AE")
    r.rect(18, 7, 2, 3, "#8A97AE")
    r.rect(9, 16, 6, 1, "#FFF")
    r.rect(9, 18, 4, 1, "#FFF")
    return r, laptop("#9BE1FF")


AGENTS = [
    cap, thor, doctorstrange, vision, wanda, panther, antman, spidey, ironman,
    hulk, hawkeye, fury, widow, captainmarvel, xavier, beast, cyclops, dazzler,
    forge, tutor, watcher,
]


# --- Furniture ---------------------------------------------------------------


def monitor(state, night):
    accents = {"working": "#5BE39A", "stuck": "#FFB057", "review": "#C2A6FF", "ready": "#86BDFF"}
    accent = accents.get(state)
    frame = "#33476B" if night else "#53637F"
    foot = "#4A5F87" if night else "#6F7F9B"
    asleep = "#1A2945" if night else "#2A3A57"
    m = Canvas(17, 15)
    m.block(0, 0, 17, 12, frame, 0)
    m.rect(1, 1, 15, 9, FACE if accent else asleep)
    if state == "working":
        m.rect(2, 2, 6, 1, accent)
        m.rect(4, 4, 9, 1, "#9BE1FF")
        m.rect(4, 6, 5, 1, "#9BE1FF")
        m.rect(2, 8, 8, 1, accent)
    elif state == "stuck":
        m.rect(8, 2, 1, 1, accent)
        m.rect(7, 3, 3, 2, accent)
        m.rect(6, 5, 5, 2, accent)
        m.rect(5, 7, 7, 2, accent)
        m.rect(8, 4, 1, 2, INK)
        m.dot(8, 7, INK)
    elif state == "review":
        m.rect(3, 2, 7, 7, "#FFF")
        m.rect(4, 3, 5, 1, "#8A97AE")
        m.rect(4, 5, 4, 1, "#8A97AE")
        m.rect(4, 7, 3, 1, "#8A97AE")
        m.rect(11, 4, 3, 1, accent)
        m.rect(11, 6, 3, 1, accent)
    elif state == "ready":
        m.rect(3, 2, 3, 2, accent)
        m.rect(7, 2, 6, 1, accent)
        for y in (5, 7):
            m.rect(3, y, 3, 1, "#6E86AD")
            m.rect(7, y, 6, 1, "#6E86AD")
    m.rect(7, 12, 3, 2, foot)
    m.rect(5, 14, 7, 1, foot)
    return m


def chair(night):
    c = Canvas(18, 15)
    c.block(0, 0, 18, 15, "#22355A" if night else "#8094B5", 2)
    return c


def coffee_machine():
    c = Canvas(18, 21)
    c.block(1, 0, 16, 20, "#8C9AB3")
    c.rect(3, 3, 12, 3, FACE)
    c.rect(4, 4, 3, 1, "#5BE39A")
    c.rect(4, 8, 10, 8, FACE)
    c.rect(7, 11, 4, 4, "#FFF")
    c.rect(11, 12, 1, 2, "#FFF")
    c.rect(8, 8, 2, 2, "#C98B4E")
    c.rect(3, 17, 12, 1, "#5F6D86")
    return c


# --- Output ------------------------------------------------------------------


def png_chunk(kind, data):
    content = kind + data
    return struct.pack(">I", len(data)) + content + struct.pack(">I", zlib.crc32(content) & 0xFFFFFFFF)


def picture(robot):
    """A square notification picture: the awake robot on a plain wall."""
    drawing = Canvas(PICTURE_CELLS, PICTURE_CELLS)
    drawing.rect(0, 0, PICTURE_CELLS, PICTURE_CELLS, PICTURE_BACKGROUND)
    awake = robot.outlined()
    for x, y in robot.eyes["awake"]:
        awake.dot(x + robot.TOOL_ROOM + 1, y + 1, robot.eye_color)
    for (x, y), color in awake.cells.items():
        drawing.dot(x + 1, y + 2, color)
    raw = b""
    for y in range(PICTURE_CELLS):
        row = b"".join(bytes(rgb(drawing.cells[(x, y)])) * PICTURE_SCALE for x in range(PICTURE_CELLS))
        raw += (b"\x00" + row) * PICTURE_SCALE
    side = PICTURE_CELLS * PICTURE_SCALE
    header = struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header)
            + png_chunk(b"IDAT", zlib.compress(raw, 9)) + png_chunk(b"IEND", b""))


KEYS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"


def swift_art(canvas, indent):
    palette = []
    rows = []
    for y in range(canvas.height):
        row = ""
        for x in range(canvas.width):
            color = canvas.cells.get((x, y))
            if color is None:
                row += "."
                continue
            if color not in palette:
                palette.append(color)
            row += KEYS[palette.index(color)]
        rows.append(row)
    pad = " " * indent
    colors = ", ".join("0x" + color[1:] for color in palette)
    lines = [f"PixelArt(", f"{pad}    palette: [{colors}],", f"{pad}    rows: ["]
    lines += [f'{pad}        "{row}",' for row in rows]
    lines += [f"{pad}    ])"]
    return "\n".join(lines)


def swift_robot(name, robot, thing):
    lines = [f"    static let {name}: RobotArt = RobotArt("]
    lines.append(f"        body: {swift_art(robot.outlined(), 8)},")
    lines.append(f"        eyeColor: 0x{mix(robot.eye_color, robot.eye_color, 0)[1:]},")
    for mood in ("awake", "looking", "resting", "stuck"):
        cells = ", ".join(f"[{x + robot.TOOL_ROOM + 1}, {y + 1}]" for x, y in robot.eyes[mood])
        lines.append(f"        {mood}: [{cells}],")
    lines.append(f"        deskItem: {swift_art(thing.outlined(), 8)})")
    return "\n".join(lines)


def swift_source():
    parts = [
        "// Written by scripts/generate-agent-pictures.py. Change the drawing there",
        "// and run the script again; edits made here are lost.",
        "",
        "enum RobotArtData {",
        f"    static let plainCount = {len(PLAIN_TINTS)}",
        "",
        "    static func robot(_ id: String) -> RobotArt? {",
        "        switch id {",
    ]
    names = [agent.__name__ for agent in AGENTS] + [f"plain{index}" for index in range(len(PLAIN_TINTS))]
    parts += [f'        case "{name}": {name}' for name in names]
    parts += ["        default: nil", "        }", "    }", ""]
    drawings = [(agent.__name__, *agent()) for agent in AGENTS]
    drawings += [(f"plain{index}", *plain(tint)) for index, tint in enumerate(PLAIN_TINTS)]
    for name, robot, thing in drawings:
        parts += [swift_robot(name, robot, thing), ""]
    for state in ("working", "stuck", "review", "ready", "asleep"):
        for night in (False, True):
            name = f"monitor{state.capitalize()}{'Night' if night else 'Day'}"
            parts += [f"    static let {name}: PixelArt = {swift_art(monitor(state, night).outlined(), 4)}", ""]
    parts += [f"    static let chairDay: PixelArt = {swift_art(chair(False), 4)}", ""]
    parts += [f"    static let chairNight: PixelArt = {swift_art(chair(True), 4)}", ""]
    parts += [f"    static let coffeeMachine: PixelArt = {swift_art(coffee_machine().outlined(), 4)}", "}", ""]
    return "\n".join(parts)


def main():
    PICTURES.mkdir(parents=True, exist_ok=True)
    expected = {f"agent-{agent.__name__}.png" for agent in AGENTS} | {"agent-fallback.png"}
    for old in PICTURES.glob("agent-*.png"):
        if old.name not in expected:
            old.unlink()
    for agent in AGENTS:
        (PICTURES / f"agent-{agent.__name__}.png").write_bytes(picture(agent()[0]))
    (PICTURES / "agent-fallback.png").write_bytes(picture(plain(PLAIN_TINTS[0])[0]))
    SWIFT.write_text(swift_source(), encoding="utf-8")
    print(f"Drew {len(expected)} pictures and {SWIFT.name}.")


if __name__ == "__main__":
    main()

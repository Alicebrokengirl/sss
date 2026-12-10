"""Намалювати схему зі спільних даних про дороги й квартали."""

import json
from pathlib import Path
from xml.sax.saxutils import escape


MAP_FILE = Path(__file__).with_name("village_map.json")
NODE_COLORS = {"district": "#6051a1", "stop": "#126883", "gate": "#6a6a61", "refuge": "#176344"}


def load_map():
    return json.loads(MAP_FILE.read_text(encoding="utf-8"))


def walkway_id(first, second):
    return ":".join(sorted((first, second)))


def draw_map(village, overlay=""):
    width, height = village["width_m"], village["height_m"]
    nodes = village["nodes"]
    forest = " ".join(f"{x},{y}" for x, y in village["forest_outline"])
    residents = {group["node"]: group["people"] for group in village["groups"]}
    shapes = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" role="img">',
        "<title>Схема вигаданого селища для планування евакуації</title>",
        '<desc>Три квартали, три зупинки, пішохідні стежки та дороги до пункту прийому.</desc>',
        f'<rect width="{width}" height="{height}" fill="#f5f3e9"/>',
        f'<polygon points="{forest}" fill="#cfdfc9"/>',
        '<text x="105" y="165" fill="#355842" font-family="sans-serif" font-size="38">Ліс</text>',
    ]

    def line(first, second, style):
        x1, y1 = nodes[first]["xy_m"]
        x2, y2 = nodes[second]["xy_m"]
        return f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" {style}/>'

    shapes.extend(
        line(first, second, 'stroke="#898275" stroke-width="7" stroke-dasharray="16 12"')
        for first, second in village["walkways"]
    )
    shapes.extend(
        line(*road["ends"], 'stroke="#596276" stroke-width="11" stroke-linecap="round"')
        for road in village["roads"]
    )
    if overlay:
        shapes.append(overlay)
    shapes.append('<g font-family="sans-serif" font-size="29" font-weight="600">')
    for key, node in nodes.items():
        x, y = node["xy_m"]
        color = NODE_COLORS[node["kind"]]
        label = escape(node["name"])
        if key in residents:
            label += f" · {residents[key]}"
        shapes.append(f'<circle cx="{x}" cy="{y}" r="15" fill="{color}" stroke="white" stroke-width="4"/>')
        shapes.append(f'<text x="{x}" y="{y - 25}" text-anchor="middle" fill="{color}" '
                      f'style="paint-order:stroke;stroke:#f5f3e9;stroke-width:8px;stroke-linejoin:round">{label}</text>')
    shapes.append("</g>")
    shapes.extend([
        '<g fill="#42434a" font-family="sans-serif" font-size="26">',
        '<path d="M90 1020h100" stroke="#596276" stroke-width="9"/><text x="215" y="1030">Дорога</text>',
        '<path d="M90 1070h100" stroke="#898275" stroke-width="7" stroke-dasharray="16 12"/>'
        '<text x="215" y="1080">Піший шлях</text>',
        '<path d="M90 1145v-13h100v13" fill="none" stroke="#42434a" stroke-width="3"/>'
        '<text x="215" y="1146">100 м</text>',
        "</g>",
        "</svg>",
    ])
    return "\n".join(shapes) + "\n"


if __name__ == "__main__":
    MAP_FILE.with_name("village_map.svg").write_text(draw_map(load_map()), encoding="utf-8")

#!/usr/bin/env python3
"""Render orderflow architecture to PNG + draw.io XML from one layout.

Usage: python3 render.py  (run inside docs/)
Outputs: architecture.png, architecture.drawio
"""
import base64
import math
import pathlib
import xml.etree.ElementTree as ET
from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).parent
ICONS = HERE / "assets" / "aws-icons"
INK = (35, 47, 62)
ORANGE = (255, 153, 0)
GRAY = (120, 130, 140)
ICON = 96
W, H = 1600, 1020
BG = (255, 255, 255)

try:
    FB = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 21)
    FR = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 19)
    FS = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 16)
    FT = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 30)
except OSError:
    FB = FR = FS = FT = ImageFont.load_default()

# (id, icon_file|None, title, subtitle, x, y) — x,y = icon top-left
NODES = [
    ("client", None, "Client", "POST /orders", 70, 200),
    ("cf", "cloudfront.png", "CloudFront", "CDN + TLS", 270, 200),
    ("waf", "waf.png", "WAF", "managed + rate rule", 470, 200),
    ("apigw", "api-gateway.png", "API Gateway", "POST /orders", 670, 200),
    ("api", "lambda.png", "api-handler", "validate + idempotent write", 870, 200),
    ("ddb", "dynamodb.png", "DynamoDB", "metadata only: orders, items, IDEM", 1110, 200),
    ("eb", "eventbridge.png", "EventBridge", "bus + 7d archive", 870, 580),
    ("inv", "lambda.png", "inventory", "CREATED to RESERVED", 1110, 580),
    ("notif", "lambda.png", "notifier", "RESERVED to NOTIFIED", 1110, 800),
    ("sm", "secrets-manager.png", "Secrets Manager", "webhook, ARN in env", 1350, 800),
    ("s3", "s3.png", "S3 assets", "bytes: product JPGs, edge-cached", 270, 580),
    ("dlq", "simple-queue-service-sqs.png", "SQS DLQ", "3 retries, 14d", 1350, 580),
    ("cw", "cloudwatch.png", "CloudWatch", "SLO dashboard + alarms", 1350, 200),
]

pos = {n[0]: (n[4], n[5]) for n in NODES}


def c(nid):
    x, y = pos[nid]
    return (x + ICON // 2, y + ICON // 2)


def border(nid, toward):
    """Point on nid's icon border facing `toward` (x, y)."""
    x, y = pos[nid]
    cx, cy = x + ICON // 2, y + ICON // 2
    tx, ty = toward
    dx, dy = tx - cx, ty - cy
    h = ICON // 2
    if abs(dx) > abs(dy):
        return (cx + h if dx > 0 else cx - h, cy)
    return (cx, cy + h if dy > 0 else cy - h)


# Explicit routes: list of waypoints; endpoints auto-snapped to icon borders.
# (from, to, label, dashed, via)
# LABEL_POS overrides auto midpoint: {route_index: (x, y, anchor)}
ROUTES = [
    ("client", "cf", "", False, []),
    ("cf", "waf", "", False, []),
    ("waf", "apigw", "", False, []),
    ("apigw", "api", "", False, []),
    ("api", "ddb", "write", False, []),
    ("api", "eb", "OrderPlaced", False, []),
    ("eb", "inv", "OrderPlaced", False, []),
    ("inv", "ddb", "reserve", False, []),
    ("eb", "dlq", "after 3 retries", True, [(918, 540), (1398, 540)]),
    ("notif", "ddb", "notify", False, [(1280, 848), (1280, 248)]),
    ("notif", "sm", "resolve at runtime", False, []),
    ("api", "client", "201: order + image URLs (sync, via API GW + CloudFront)", False, [(918, 160), (118, 160)]),
    ("cf", "s3", "origin fetch on miss — hits served from edge", False, []),
]
LABEL_POS = {
    8: (1215, 528, "mm"),   # dlq label: above the run, clear of subtitles
    9: (1294, 548, "lm"),   # notify label: right of the vertical riser
    11: (518, 148, "mm"),   # sync response label: above the return lane
    12: (332, 438, "lm"),   # s3 fetch label: right of the vertical drop
}
EDGE_COLOR = {11: (255, 153, 0)}  # orange = synchronous response path


def route_points(a, b, via):
    pts = list(via)
    start = border(a, pts[0] if pts else c(b))
    end = border(b, pts[-1] if pts else c(a))
    return [start] + pts + [end]


def arrow(d, pts, col, width):
    for i in range(len(pts) - 1):
        d.line([pts[i], pts[i + 1]], fill=col, width=width)
    (x1, y1), (x2, y2) = pts[-2], pts[-1]
    ang = math.atan2(y2 - y1, x2 - x1)
    s = 12
    d.polygon([(x2, y2),
               (x2 - s * math.cos(ang - 0.42), y2 - s * math.sin(ang - 0.42)),
               (x2 - s * math.cos(ang + 0.42), y2 - s * math.sin(ang + 0.42))],
              fill=col)


def dotted(d, pts, col):
    for i in range(len(pts) - 1):
        (x1, y1), (x2, y2) = pts[i], pts[i + 1]
        dist = max(abs(x2 - x1), abs(y2 - y1))
        steps = max(int(dist // 10), 1)
        for s in range(0, steps, 2):
            t1, t2 = s / steps, min((s + 1) / steps, 1)
            d.line([x1 + (x2 - x1) * t1, y1 + (y2 - y1) * t1,
                    x1 + (x2 - x1) * t2, y1 + (y2 - y1) * t2], fill=col, width=2)
    (x1, y1), (x2, y2) = pts[-2], pts[-1]
    ang = math.atan2(y2 - y1, x2 - x1)
    s = 11
    d.polygon([(x2, y2),
               (x2 - s * math.cos(ang - 0.42), y2 - s * math.sin(ang - 0.42)),
               (x2 - s * math.cos(ang + 0.42), y2 - s * math.sin(ang + 0.42))],
              fill=col)


def render_png():
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    d.text((60, 36), "orderflow — event-driven order pipeline", font=FT, fill=INK)
    d.text((60, 76), "API Gateway  to  Lambda  to  EventBridge  to  DynamoDB  (local sim on floci, prod on AWS)",
           font=FS, fill=GRAY)
    for nid, icon, title, sub, x, y in NODES:
        if icon:
            im = Image.open(ICONS / icon).convert("RGBA").resize((ICON, ICON))
            img.paste(im, (x, y), im)
        else:
            d.rounded_rectangle([x, y, x + ICON, y + ICON], radius=18, outline=ORANGE, width=4)
            d.text((x + ICON // 2, y + ICON // 2 - 12), "client", font=FB, fill=INK, anchor="mm")
        d.text((x + ICON // 2, y + ICON + 10), title, font=FB, fill=INK, anchor="ma")
        d.text((x + ICON // 2, y + ICON + 36), sub, font=FS, fill=GRAY, anchor="ma")
    d.text((1300 + ICON // 2, 950), "all resources emit metrics + alarms to CloudWatch",
           font=FS, fill=GRAY, anchor="ma")
    # legend, top-right
    d.line([(1390, 48), (1440, 48)], fill=ORANGE, width=3)
    d.polygon([(1440, 48), (1428, 42), (1428, 54)], fill=ORANGE)
    d.text((1450, 48), "sync 201 response", font=FS, fill=GRAY, anchor="lm")
    for i, (a, b, label, dashed, via) in enumerate(ROUTES):
        pts = route_points(a, b, via)
        col = EDGE_COLOR.get(i, GRAY if dashed else INK)
        if dashed:
            dotted(d, pts, col)
        else:
            arrow(d, pts, col, 3)
        if label:
            if i in LABEL_POS:
                mx, my, anchor = LABEL_POS[i]
            else:
                mx = sum(p[0] for p in pts) / len(pts)
                my = sum(p[1] for p in pts) / len(pts) - 12
                anchor = "mm"
            d.text((mx, my), label, font=FS, fill=col if i in EDGE_COLOR else GRAY, anchor=anchor)
    img.save(HERE / "architecture.png")
    print("wrote architecture.png", img.size)


def render_drawio():
    mxfile = ET.Element("mxfile", host="orderflow")
    diagram = ET.SubElement(mxfile, "diagram", name="orderflow", id="orderflow-v1")
    model = ET.SubElement(diagram, "mxGraphModel", dx="800", dy="500",
                          grid="1", gridSize="10", guides="1", tooltips="1",
                          connect="1", arrows="1", fold="1", page="1",
                          pageScale="1", pageWidth="1600", pageHeight="1020")
    root = ET.SubElement(model, "root")
    ET.SubElement(root, "mxCell", id="0")
    ET.SubElement(root, "mxCell", id="1", parent="0")
    title = ET.SubElement(root, "mxCell", id="title", parent="1",
                          value="orderflow — event-driven order pipeline",
                          style="text;fontSize=26;fontStyle=1;fillColor=none;strokeColor=none;",
                          vertex="1")
    ET.SubElement(title, "mxGeometry", x="60", y="30", width="900", height="40", attrib={"as": "geometry"})
    for nid, icon, title_, sub, x, y in NODES:
        if icon:
            data = base64.b64encode((ICONS / icon).read_bytes()).decode()
            style = ("shape=image;image=data:image/png;base64," + data +
                     ";verticalLabelPosition=bottom;verticalAlign=top;labelBackgroundColor=none;"
                     "fontSize=13;align=center;")
            val = f"{title_}&lt;div style='font-size:11px;color:#78716C'&gt;{sub}&lt;/div&gt;"
            hh = ICON + 56
        else:
            style = ("rounded=1;arcSize=20;strokeColor=#FF9900;strokeWidth=4;fillColor=none;"
                     "fontSize=14;fontStyle=1;align=center;verticalAlign=middle;")
            val, hh = title_, ICON
        cell = ET.SubElement(root, "mxCell", id=f"n-{nid}", value=val, style=style,
                             vertex="1", parent="1")
        ET.SubElement(cell, "mxGeometry", x=str(x), y=str(y),
                      width=str(ICON), height=str(hh), attrib={"as": "geometry"})
    for i, (a, b, label, dashed, via) in enumerate(ROUTES):
        pts = route_points(a, b, via)
        col = "#FF9900" if i in EDGE_COLOR else ("#78716C" if dashed else "#232F3E")
        style = ("endArrow=classic;endFill=1;strokeWidth=" + ("2" if dashed else "3") +
                 ";strokeColor=" + col +
                 (";dashed=1" if dashed else "") + ";fontSize=11;fontColor=" + col + ";")
        cell = ET.SubElement(root, "mxCell", id=f"e-{i}", value=label, style=style,
                             edge="1", parent="1", source=f"n-{a}", target=f"n-{b}")
        geo = ET.SubElement(cell, "mxGeometry", attrib={"relative": "1", "as": "geometry"})
        if len(pts) > 2:
            arr = ET.SubElement(geo, "Array", attrib={"as": "points"})
            for (px, py) in pts[1:-1]:
                ET.SubElement(arr, "mxPoint", x=str(int(px)), y=str(int(py)))
    legend = ET.SubElement(root, "mxCell", id="n-legend", parent="1",
                           value="orange arrow = sync 201 response",
                           style="text;fontSize=12;fontColor=#78716C;fillColor=none;strokeColor=none;align=right;",
                           vertex="1")
    ET.SubElement(legend, "mxGeometry", x="1290", y="40", width="250", height="20",
                  attrib={"as": "geometry"})
    note = ET.SubElement(root, "mxCell", id="n-note", parent="1",
                         value="all resources emit metrics + alarms to CloudWatch",
                         style="text;fontSize=12;fontColor=#78716C;fillColor=none;strokeColor=none;",
                         vertex="1")
    ET.SubElement(note, "mxGeometry", x="1050", y="950", width="500", height="20",
                  attrib={"as": "geometry"})
    tree = ET.ElementTree(mxfile)
    ET.indent(tree, space="  ")
    tree.write(HERE / "architecture.drawio", encoding="utf-8", xml_declaration=True)
    print("wrote architecture.drawio")


if __name__ == "__main__":
    render_png()
    render_drawio()

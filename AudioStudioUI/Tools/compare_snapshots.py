#!/usr/bin/env python3
import html
import json
import sys
from pathlib import Path
from PIL import Image, ImageChops

ROOT = Path(__file__).resolve().parent.parent
SNAP = ROOT / ".snapshots"
REF_DIR = SNAP / "reference"
ACT_DIR = SNAP / "actual"
DIFF_DIR = SNAP / "diff"
DIFF_DIR.mkdir(parents=True, exist_ok=True)

manifest = json.loads((ROOT.parent / "UI_Kit/manifest.json").read_text(encoding="utf-8"))


def white_fraction(img: Image.Image, box: tuple[int, int, int, int]) -> float:
    crop = img.crop(box)
    pixels = crop.get_flattened_data() if hasattr(crop, "get_flattened_data") else list(crop.getdata())
    total = len(pixels)
    if total == 0:
        return 1.0
    white = sum(1 for r, g, b in pixels if r >= 252 and g >= 252 and b >= 252)
    return white / total


results = []
failures = 0

for item in manifest:
    aid = item["id"]
    title = item["title"]
    ref_p = REF_DIR / f"{aid}.png"
    act_p = ACT_DIR / f"{aid}.png"
    if not ref_p.exists() or not act_p.exists():
        results.append((aid, title, 999.0, 100.0, "MISSING"))
        failures += 1
        continue

    with Image.open(ref_p) as ref_im, Image.open(act_p) as act_im:
        ref = ref_im.convert("RGB")
        act = act_im.convert("RGB")

    if ref.size != act.size:
        results.append((aid, title, 999.0, 100.0, f"SIZE_MISMATCH({ref.size}!={act.size})"))
        failures += 1
        continue

    W, H = ref.size
    x0 = min(260, int(W * 0.28))
    x1 = max(x0 + 1, W - 20)
    y0 = 135
    y1 = max(y0 + 1, H - 70)
    ref_white = white_fraction(ref, (x0, y0, x1, y1))
    act_white = white_fraction(act, (x0, y0, x1, y1))

    diff = ImageChops.difference(ref, act)
    hist = diff.convert("L").histogram()
    total_px = W * H
    mae = sum(i * count for i, count in enumerate(hist)) / max(1, total_px)
    changed_px = sum(count for i, count in enumerate(hist) if i > 25)
    changed_pct = 100.0 * changed_px / max(1, total_px)

    mask = diff.convert("L").point(lambda p: 255 if p > 25 else 0)
    red_overlay = Image.new("RGB", ref.size, (220, 40, 40))
    base = Image.blend(ref, Image.new("RGB", ref.size, (255, 255, 255)), 0.55)
    highlighted = Image.composite(red_overlay, base, mask)
    highlighted.save(DIFF_DIR / f"{aid}.png")

    if act_white > 0.995 and ref_white < 0.95:
        results.append((aid, title, mae, changed_pct, "BLANK_CONTENT"))
        failures += 1
    else:
        results.append((aid, title, mae, changed_pct, "OK"))

results.sort(key=lambda x: x[2], reverse=True)
ok_rows = [r for r in results if r[4] == "OK"]
maes = sorted(r[2] for r in ok_rows)
pcts = sorted(r[3] for r in ok_rows)

print(f"Compared {len(ok_rows)} / {len(manifest)} artboards (failures={failures}).")
if ok_rows:
    print(f"MAE: min={maes[0]:.2f}, median={maes[len(maes)//2]:.2f}, mean={sum(maes)/len(maes):.2f}, max={maes[-1]:.2f}")
    print(f"Changed(>25): min={pcts[0]:.2f}%, median={pcts[len(pcts)//2]:.2f}%, mean={sum(pcts)/len(pcts):.2f}%, max={pcts[-1]:.2f}%")
    print("\nTop 15 highest diff artboards:")
    for r in results[:15]:
        print(f"  {r[0]:32s}  MAE={r[2]:6.2f}  Changed={r[3]:5.2f}%  [{r[4]}] ({r[1]})")

rows_html = []
for aid, title, mae, pct, st in results:
    rows_html.append(
        f"<tr><td>{html.escape(aid)}</td><td>{html.escape(title)}</td><td>{mae:.2f}</td><td>{pct:.2f}%</td><td>{html.escape(st)}</td></tr>"
    )

doc = f"""<!doctype html><html><head><meta charset="utf-8"><title>Snapshot Diff Report (150 Artboards)</title>
<style>body{{font-family:-apple-system,sans-serif;margin:24px}}table{{border-collapse:collapse;width:100%}}th,td{{border:1px solid #ddd;padding:6px 10px;text-align:left;font-size:13px}}th{{background:#f5f5f5}}</style>
</head><body><h1>Audio Studio V6.0 · 150 Artboard Snapshot Report</h1>
<table><tr><th>ID</th><th>Title</th><th>MAE</th><th>Changed (&gt;25)</th><th>Status</th></tr>
{''.join(rows_html)}</table></body></html>"""
(SNAP / "report.html").write_text(doc, encoding="utf-8")
print("Wrote", SNAP / "report.html")

if failures > 0:
    sys.exit(1)

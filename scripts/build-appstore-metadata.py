#!/usr/bin/env python3
"""Check the App Store listing text against Apple's limits and write it out.

Reads Localization/appstore.json and writes, for each App Store locale:
  AppStore/metadata/<locale>/{name,subtitle,keywords,promotional_text,description,
                               support_url,marketing_url,privacy_url}.txt
(the fastlane `deliver` layout, also easy to paste by hand), plus
  AppStore/in-app-purchases.csv  (display name and description of all 22 products
                                  per locale, for App Store Connect).
Exits non-zero, writing nothing, if any text breaks a limit.

  python3 scripts/build-appstore-metadata.py          # check and write
  python3 scripts/build-appstore-metadata.py --check  # check only (CI)
"""
import csv, json, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = json.loads((ROOT / "Localization/appstore.json").read_text(encoding="utf-8"))
PRODUCTS = json.loads((ROOT / "App/DCAudioTours/Resources/Content/products.json").read_text(encoding="utf-8"))
CATALOG = json.loads((ROOT / "App/DCAudioTours/Resources/Content/catalog.json").read_text(encoding="utf-8"))
LIMITS = {"name": 30, "subtitle": 30, "keywords": 100, "promotional_text": 170, "description": 4000}
IAP_NAME, IAP_DESC = 30, 45
LANGS = ["en", "es", "fr", "de", "ja", "ko", "zh", "pt"]

errors = []
def check(where, text, limit):
    if not text or not text.strip():
        errors.append(f"{where}: empty")
    elif len(text) > limit:
        errors.append(f"{where}: {len(text)} characters, limit {limit}: {text[:60]}…")

for lang in LANGS:
    listing = SRC["listing"].get(lang)
    if not listing:
        errors.append(f"listing.{lang}: missing"); continue
    for field, limit in LIMITS.items():
        check(f"listing.{lang}.{field}", listing.get(field, ""), limit)
    kw = listing.get("keywords", "")
    if ", " in kw:
        errors.append(f"listing.{lang}.keywords: use commas without spaces (spaces count toward the 100)")
    words = [w for w in kw.split(",") if w]
    if len(words) != len(set(words)):
        errors.append(f"listing.{lang}.keywords: repeated keyword")
    if "DC Audio Tours".lower() in kw.lower():
        errors.append(f"listing.{lang}.keywords: the app name is already indexed; don't repeat it")

titles = {t["id"]: t["title"] for t in CATALOG["tours"]}
P = SRC["purchases"]
rows = []
for prod in PRODUCTS["products"] if isinstance(PRODUCTS, dict) else PRODUCTS:
    pid = prod["id"] if "id" in prod else prod["productId"]
    kind = prod.get("kind") or ("all" if pid.endswith(".all") else "bundle" if pid.endswith(".starter") else "tour")
    for lang in LANGS:
        if kind == "all":
            name, desc = P["all"][lang]
        elif kind == "bundle":
            name, desc = P["bundle"][lang]
            desc = desc.replace("{tours}", P["short_names"]["bundle_tours"][lang])
        else:
            tid = (prod.get("tourIds") or [pid.rsplit(".", 1)[-1]])[0]
            title = titles.get(tid)
            if not title:
                errors.append(f"{pid}: no tour '{tid}' in catalog.json"); break
            # Apple allows 30 characters: tour titles that are longer have a short name in appstore.json.
            name = P.get("short_tour_names", {}).get(tid, {}).get(lang) or title.get(lang) or title["en"]
            desc = P["tour"][lang]
        check(f"{pid} [{lang}] name", name, IAP_NAME)
        check(f"{pid} [{lang}] description", desc, IAP_DESC)
        rows.append([pid, lang, name, desc])

if errors:
    print("App Store text problems:\n  " + "\n  ".join(errors), file=sys.stderr)
    sys.exit(1)
if "--check" in sys.argv:
    print(f"OK: {len(SRC['locales'])} listing locales, {len(rows)} in-app purchase localizations")
    sys.exit(0)

out = ROOT / "AppStore"
urls = SRC["urls"]
for locale, lang in SRC["locales"].items():
    d = out / "metadata" / locale
    d.mkdir(parents=True, exist_ok=True)
    for field in LIMITS:
        (d / f"{field}.txt").write_text(SRC["listing"][lang][field] + "\n", encoding="utf-8")
    (d / "support_url.txt").write_text(urls["support"] + "\n", encoding="utf-8")
    (d / "marketing_url.txt").write_text(urls["marketing"] + "\n", encoding="utf-8")
    (d / "privacy_url.txt").write_text(urls["privacy"][lang] + "\n", encoding="utf-8")
with open(out / "in-app-purchases.csv", "w", newline="", encoding="utf-8") as f:
    w = csv.writer(f)
    w.writerow(["product_id", "language", "display_name", "description"])
    w.writerows(rows)
print(f"Wrote {len(SRC['locales'])} locales to AppStore/metadata and {len(rows)} rows to AppStore/in-app-purchases.csv")

#!/usr/bin/env python3
"""Generates App/DCAudioTours/Products.storekit (a StoreKit testing configuration) from the bundled catalog.

  python3 scripts/make-storekit-config.py

Product ids and prices follow the server contract (see docs/ios-features.md):
  <bundleId>.all      all-access      $19.99
  <bundleId>.starter  Starter bundle  $6.99  (oddities + food-markets)
  <bundleId>.tour.<tourId with '-' -> '_'>   one tour   $3.99   (every paid tour, area tours included)
If Resources/Content/products.json exists (written by the web repo's export script) its ids and prices win.
Selected as the run scheme's StoreKit configuration in project.yml, so purchases work in the simulator
without an Apple account.
"""
import json, pathlib, uuid

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONTENT = ROOT / "App/DCAudioTours/Resources/Content"
OUT = ROOT / "App/DCAudioTours/Products.storekit"
BUNDLE = "com.fettink.dcaudiotours"
STARTER = ["oddities", "food-markets"]

catalog = json.loads((CONTENT / "catalog.json").read_text(encoding="utf-8"))
tours = {t["id"]: t for t in catalog["tours"]}
free = catalog.get("freeTourId")

def title(tid):
    t = tours.get(tid, {})
    return (t.get("title") or {}).get("en") or tid

entries = []  # (id, kind, tourIds, cents)
products_file = CONTENT / "products.json"
if products_file.exists():
    data = json.loads(products_file.read_text(encoding="utf-8"))
    BUNDLE = data.get("bundleId", BUNDLE)
    for p in data.get("products", []):
        entries.append((p["id"], p["kind"], p.get("tourIds", []), int(p["usdCents"])))
else:
    entries.append((f"{BUNDLE}.all", "all", [], 1999))
    entries.append((f"{BUNDLE}.starter", "bundle", STARTER, 699))
    for t in catalog["tours"]:
        if t.get("isFree") or t["id"] == free:
            continue
        entries.append((f"{BUNDLE}.tour.{t['id'].replace('-', '_')}", "tour", [t["id"]], 399))

def names(kind, tids):
    if kind == "all":
        return "All-Access Pass", "Every paid tour, now and later."
    if kind == "bundle":
        n = " + ".join(title(t) for t in tids)
        return "Starter Bundle", f"Starter bundle: {n}."
    return title(tids[0]), f"Full audio tour: {title(tids[0])}."

def stable_id(pid):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, pid)).upper()

products = []
for pid, kind, tids, cents in entries:
    display, desc = names(kind, tids)
    products.append({
        "displayPrice": f"{cents // 100}.{cents % 100:02d}",
        "familyShareable": False,
        "internalID": stable_id(pid),
        "localizations": [{"description": desc, "displayName": display, "locale": "en_US"}],
        "productID": pid,
        "referenceName": display,
        "type": "NonConsumable",
    })

config = {
    "identifier": stable_id(BUNDLE + ".storekit"),
    "nonRenewingSubscriptions": [],
    "products": products,
    "settings": {"_failTransactionsEnabled": False, "_locale": "en_US", "_storefront": "USA"},
    "subscriptionGroups": [],
    "version": {"major": 3, "minor": 0},
}
OUT.write_text(json.dumps(config, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
print(f"wrote {OUT.relative_to(ROOT)}: {len(products)} products")

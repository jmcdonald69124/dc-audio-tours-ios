#!/usr/bin/env python3
"""Exports the Terms of Service (and the Privacy Policy) to App/DCAudioTours/Resources/Content/legal.json.

  python3 scripts/export-legal.py ../metro-events            # path of the web repo checkout
  python3 scripts/export-legal.py ../metro-events --check    # fail if legal.json is stale (CI-friendly)

Terms: copied VERBATIM from the web repo's src/i18n/locales/<lang>.json, keys `app.tos_*` and
`app.last_updated`, in the section order of src/components/TosModal.jsx. Re-run whenever the web text changes.
Privacy: the web has no standalone privacy page, only the "Privacy" paragraph of its Terms. That paragraph is
exported verbatim as the first Privacy section; the rest comes from Localization/legal/privacy-ios.json, an iOS
DRAFT that has not been legally reviewed (flagged `draft: true` so the app shows a notice).
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "App" / "DCAudioTours" / "Resources" / "Content" / "legal.json"
LANGS = ["en", "es", "fr", "de", "ja", "ko", "zh", "pt"]
# (section id, web key stem) in TosModal.jsx order.
TERMS_SECTIONS = [("what", "what"), ("risk", "risk"), ("warranty", "warranty"), ("liability", "liability"),
                  ("thirdParty", "third_party"), ("ai", "ai"), ("privacy", "privacy"), ("changes", "changes"),
                  ("operator", "operator"), ("contact", "contact")]


def tos_version(web: pathlib.Path) -> str:
    m = re.search(r"TOS_VERSION\s*=\s*'([^']+)'", (web / "src/components/TosModal.jsx").read_text(encoding="utf-8"))
    if not m:
        sys.exit("could not find TOS_VERSION in TosModal.jsx")
    return m.group(1)


def build(web: pathlib.Path) -> dict:
    draft = json.loads((ROOT / "Localization/legal/privacy-ios.json").read_text(encoding="utf-8"))
    languages = {}
    for lang in LANGS:
        app = json.loads((web / f"src/i18n/locales/{lang}.json").read_text(encoding="utf-8"))["app"]
        need = ["last_updated", "tos_header_title", "tos_agree_label"] + \
               [f"tos_{k}_{part}" for _, k in TERMS_SECTIONS for part in ("title", "body")]
        missing = [k for k in need if not app.get(k, "").strip()]
        if missing:
            sys.exit(f"{lang}: web locale is missing {missing}")
        terms_sections = [{"id": sid, "title": app[f"tos_{k}_title"], "body": app[f"tos_{k}_body"]}
                          for sid, k in TERMS_SECTIONS]
        privacy_sections = [{"id": "termsSummary", "title": app["tos_privacy_title"], "body": app["tos_privacy_body"]}]
        privacy_sections += [{"id": s["id"], "title": s["title"][lang], "body": s["body"][lang]} for s in draft["sections"]]
        languages[lang] = {
            "terms": {"title": app["tos_header_title"], "updated": app["last_updated"],
                      "agreeLabel": app["tos_agree_label"], "sections": terms_sections},
            "privacy": {"title": draft["title"][lang], "updated": app["last_updated"], "draft": True,
                        "draftNotice": draft["draftNotice"][lang], "sections": privacy_sections},
        }
    return {"version": tos_version(web), "languages": languages}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        sys.exit(__doc__)
    web = pathlib.Path(args[0]).expanduser().resolve()
    text = json.dumps(build(web), ensure_ascii=False, indent=2) + "\n"
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            sys.exit("legal.json is stale: run scripts/export-legal.py <path-to-metro-events> and commit")
        print("legal.json is current")
        return
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)} (version {json.loads(text)['version']})")


main()

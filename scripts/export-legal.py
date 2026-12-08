#!/usr/bin/env python3
"""Exports the Terms of Service and the Privacy Policy to App/DCAudioTours/Resources/Content/legal.json.

  python3 scripts/export-legal.py ../metro-events            # path of the web repo checkout
  python3 scripts/export-legal.py ../metro-events --check    # fail if legal.json is stale (CI-friendly)

The web repo is the single source. Everything is copied VERBATIM from its src/i18n/locales/<lang>.json, keys
`app.tos_*` and `app.last_updated`; the section order is that of getTosSections() in src/components/TosModal.jsx
and the version is its TOS_VERSION. Re-run whenever the web text changes.
  Terms:   every section of the web Terms in the web's order (including the short Privacy paragraph and the
           Apple App Store (iOS Users) section).
  Privacy: the web's tos_privacy intro followed by its sub-sections (collect, location, use, share, retention,
           rights, transfer, changes). The screen title is a fixed localized "Privacy Policy" (the web has no
           such key; its section is just called "Privacy").
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "App" / "DCAudioTours" / "Resources" / "Content" / "legal.json"
LANGS = ["en", "es", "fr", "de", "ja", "ko", "zh", "pt"]
# (section id, web key stem) in getTosSections() order.
TERMS_SECTIONS = [("what", "what"), ("eligibility", "eligibility"), ("purchases", "purchases"), ("license", "license"),
                  ("risk", "risk"), ("ai", "ai"), ("warranty", "warranty"), ("liability", "liability"),
                  ("thirdParty", "third_party"), ("apple", "apple"), ("operator", "operator"),
                  ("privacy", "privacy"), ("changes", "changes"), ("contact", "contact")]
PRIVACY_SUBSECTIONS = ["collect", "location", "use", "share", "retention", "rights", "transfer", "changes"]
PRIVACY_TITLE = {"en": "Privacy Policy", "es": "Política de privacidad", "fr": "Politique de confidentialité",
                 "de": "Datenschutzerklärung", "ja": "プライバシーポリシー", "ko": "개인정보 처리방침",
                 "zh": "隐私政策", "pt": "Política de Privacidade"}


def tos_version(web: pathlib.Path) -> str:
    m = re.search(r"TOS_VERSION\s*=\s*'([^']+)'", (web / "src/components/TosModal.jsx").read_text(encoding="utf-8"))
    if not m:
        sys.exit("could not find TOS_VERSION in TosModal.jsx")
    return m.group(1)


def build(web: pathlib.Path) -> dict:
    languages = {}
    for lang in LANGS:
        app = json.loads((web / f"src/i18n/locales/{lang}.json").read_text(encoding="utf-8"))["app"]
        need = ["last_updated", "tos_header_title", "tos_agree_label"] + \
               [f"tos_{k}_{part}" for _, k in TERMS_SECTIONS for part in ("title", "body")] + \
               [f"tos_privacy_{k}_{part}" for k in PRIVACY_SUBSECTIONS for part in ("title", "body")]
        missing = [k for k in need if not app.get(k, "").strip()]
        if missing:
            sys.exit(f"{lang}: web locale is missing {missing}")
        terms_sections = [{"id": sid, "title": app[f"tos_{k}_title"], "body": app[f"tos_{k}_body"]}
                          for sid, k in TERMS_SECTIONS]
        privacy_sections = [{"id": "intro", "title": app["tos_privacy_title"], "body": app["tos_privacy_body"]}]
        privacy_sections += [{"id": k, "title": app[f"tos_privacy_{k}_title"], "body": app[f"tos_privacy_{k}_body"]}
                             for k in PRIVACY_SUBSECTIONS]
        languages[lang] = {
            "terms": {"title": app["tos_header_title"], "updated": app["last_updated"],
                      "agreeLabel": app["tos_agree_label"], "sections": terms_sections},
            "privacy": {"title": PRIVACY_TITLE[lang], "updated": app["last_updated"], "sections": privacy_sections},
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

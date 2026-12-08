"""Render the Client manual and check the reader's route through Haddock."""

import argparse
from html import escape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit


ROOT = Path(__file__).resolve().parents[1]
GUIDE = "manual/README.html"
MODULE = "Ollama-Native-Client.html"
JOURNEY = (
    "run-chat-offline",
    "configure-a-live-server",
    "stream-an-answer",
    "handle-typed-failures",
)


def render(source):
    from markdown import markdown

    title = source.splitlines()[0].removeprefix("# ")
    body = markdown(source, extensions=["fenced_code", "tables", "toc"])
    return f"""<!doctype html>
<!-- Generated from manual/README.md by ci/RenderManual.py. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{escape(title)} · ollama-client</title>
<style>
  body {{ color: #202124; background: #fff; font: 1rem/1.6 system-ui, sans-serif;
          max-width: 76rem; margin: auto; padding: 1.5rem; }}
  a {{ color: #174b93; }}
  code {{ background: #f3f5f7; overflow-wrap: anywhere; }}
  pre {{ background: #f3f5f7; overflow: auto; padding: .8rem; }}
  table {{ display: block; overflow: auto; border-collapse: collapse; }}
  th, td {{ border: 1px solid #c8cdd3; padding: .4rem .65rem; vertical-align: top; }}
  th {{ background: #f3f5f7; text-align: left; }}
</style>
</head>
<body>
<main>
{body}
</main>
</body>
</html>
"""


class Document(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.links = set()
        self.anchors = {}
        self.feed(path.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if tag == "a" and attributes.get("href"):
            self.links.add(attributes["href"])
        if attributes.get("id"):
            self.anchors[attributes["id"]] = tag


def check_haddock(root):
    root = root.resolve()
    guide_path = root / GUIDE
    guide = Document(guide_path)
    api = Document(root / MODULE)
    if MODULE not in Document(root / "index.html").links:
        raise SystemExit(f"Haddock index lacks the Client module link in {root}")
    for heading in JOURNEY:
        href = f"{GUIDE}#{heading}"
        if href not in api.links or guide.anchors.get(heading) != "h2":
            raise SystemExit(f"Broken Client Haddock reader link: {href}")
    for heading in JOURNEY[1:]:
        if f"#{heading}" not in guide.links:
            raise SystemExit(f"Missing next step in {GUIDE}: #{heading}")
    if "../examples/OllamaExamples.hs" not in guide.links:
        raise SystemExit(f"Missing shared examples link in {GUIDE}")
    for href in sorted(guide.links):
        url = urlsplit(href)
        if url.scheme in {"https", "http"} and url.netloc:
            continue
        target = (guide_path.parent / unquote(url.path)).resolve() if url.path else guide_path
        if url.scheme or url.netloc or not target.is_relative_to(root) or not target.is_file():
            raise SystemExit(f"Broken rendered manual link in {GUIDE}: {href}")
        if url.fragment:
            document = guide if target == guide_path else Document(target)
            if unquote(url.fragment) not in document.anchors:
                raise SystemExit(f"Broken rendered manual heading in {GUIDE}: {href}")
    print(f"Verified the rendered Client manual and Haddock reader links in {root}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="compare generated HTML with the checkout")
    mode.add_argument("--check-haddock", type=Path, help="check the guide shipped with Haddock")
    args = parser.parse_args()
    if args.check_haddock is not None:
        check_haddock(args.check_haddock)
        return
    page = ROOT / GUIDE
    html = render(page.with_suffix(".md").read_text(encoding="utf-8"))
    if args.check:
        if not page.is_file() or page.read_text(encoding="utf-8") != html:
            raise SystemExit(f"Regenerate {GUIDE} with python3 ci/RenderManual.py")
    else:
        page.write_text(html, encoding="utf-8")


if __name__ == "__main__":
    main()

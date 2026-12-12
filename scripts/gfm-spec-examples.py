#!/usr/bin/env python3
"""Extracts the examples of the extensions of the GitHub Flavored Markdown spec (0.29-gfm) from its official page.

    python3 scripts/gfm-spec-examples.py [https://github.github.com/gfm/] > Fixtures/Conformance/gfm-0.29-extensions.json

The page has no machine readable form, so the examples are read from its HTML: every `div.example` holds the
Markdown (left) and the HTML (right) of an example, the sections are the `h2`/`h3` headings. Only the sections
marked "(extension)" are kept (tables, task list items, strikethrough, autolinks, disallowed raw HTML): the rest
of the page is the CommonMark spec, which is tested from its own `spec.json`. The output has the same fields as
`spec.json` of CommonMark (`markdown`, `html`, `example`, `section`).

The page shows a tab as `→` and a space at the end of a line as `<span class="space"> </span>`; both are turned
back into the characters. Licence: CC BY-SA 4.0, see Fixtures/Conformance/README.md.
"""

import html
import json
import re
import sys
import urllib.request

url = sys.argv[1] if len(sys.argv) > 1 else "https://github.github.com/gfm/"
page = urllib.request.urlopen(url, timeout=60).read().decode("utf-8")

token = re.compile(
    r'<h([23]) id="[^"]*"[^>]*>(?P<heading>.*?)</h\1>|'
    r'<div class="example" id="example-(?P<number>\d+)">(?P<body>.*?)</div>\s*</div>\s*(?=<)',
    re.S,
)
code = re.compile(r'<pre><code class="language-(?:markdown|html)">(.*?)</code></pre>', re.S)


def clean(fragment: str) -> str:
    fragment = re.sub(r'<span class="space">(.*?)</span>', r"\1", fragment, flags=re.S)
    fragment = re.sub(r"<[^>]+>", "", fragment)  # remaining markup of the page (none expected)
    return html.unescape(fragment).replace("→", "\t")


section = ""
examples = []
for match in token.finditer(page):
    if match.group("heading") is not None:
        title = re.sub(r"<[^>]+>", "", match.group("heading"))
        section = re.sub(r"^\d+(\.\d+)*\s*", "", html.unescape(title).strip())
        continue
    parts = code.findall(match.group("body"))
    if len(parts) != 2 or not section.endswith("(extension)"):
        continue
    examples.append(
        {
            "markdown": clean(parts[0]),
            "html": clean(parts[1]),
            "example": int(match.group("number")),
            "section": section,
        }
    )

json.dump(examples, sys.stdout, ensure_ascii=False, indent=1)
sys.stdout.write("\n")

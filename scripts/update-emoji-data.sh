#!/bin/bash
# Optional maintainer task. The generated English index and notices ship with
# onebar. Neither the application nor a normal build downloads this package.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "$@" <<'PY'
from pathlib import Path
import base64, hashlib, io, json, sys, tarfile, urllib.request

root = Path("Resources/Unicode")
package = "https://registry.npmjs.org/emojibase-data/-/emojibase-data-17.0.0.tgz"
digest = "Yvgb5AWoHViHV/gq1qr5ZAarcBip+B27/ZLRsUJkbgAEaLlZ/fof9g882LTpmEpyhBNEC0m2SEmItljHsTygjA=="
blob = Path(sys.argv[1]).read_bytes() if len(sys.argv)>1 else urllib.request.urlopen(package,timeout=45).read()
if base64.b64encode(hashlib.sha512(blob).digest()).decode() != digest:
    raise SystemExit("Emojibase distribution checksum mismatch")
archive = tarfile.open(fileobj=io.BytesIO(blob),mode="r:gz")
def read(name):
    return json.load(archive.extractfile("package/en/"+name+".json"))
def key(sequence):
    return "".join(chr(int(x,16)) for x in sequence.split("-") if x not in {"FE0F","FE0E"})

# Limit vocabulary to the shipped version of fully qualified Unicode emoji.
glyphs = {}
for row in (root/"emoji-test.txt").read_text().splitlines():
    if "; fully-qualified" in row:
        glyph = row.split("#",1)[-1].split()[0]
        glyphs[glyph.replace("\ufe0f","")] = glyph
tags = {}
for item in read("data"):
    tags[key(item["hexcode"])] = item.get("tags",[])
    for skin in item.get("skins",[]):
        tags[key(skin["hexcode"])] = skin.get("tags",tags[key(item["hexcode"])])

codes = {k:[] for k in glyphs}
seen = set()
# Resolve collisions deterministically. These are static name lists, never
# runtime calls to the services where the shortcodes originated.
for source in ["github","emojibase","iamcal","cldr"]:
    for hx,values in read("shortcodes/"+source).items():
        k=key(hx)
        if k not in codes: continue
        for alias in values if isinstance(values,list) else [values]:
            name=alias.casefold()
            if name not in seen:
                codes[k].append(name)
                seen.add(name)
lines = ["# Emojibase 17.0.0 (MIT) / Unicode 17.0 (Unicode-3.0). See EMOJIBASE-LICENSE.txt and LICENSE.txt.",
         "# glyph<TAB>shortcodes<TAB>English search keywords"]
for k,glyph in glyphs.items():
    words = sorted({v.casefold().strip() for v in tags.get(k,[]) if v.strip()})
    fields = (glyph,"|".join(codes[k]),"|".join(words))
    assert not any("\t" in v or "\n" in v for v in fields)
    lines.append("\t".join(fields))
print(f"{len(glyphs)} glyphs, {len(seen)} distinct shortcodes")
(root/"emoji-keywords.tsv").write_text("\n".join(lines)+"\n")
(root/"EMOJIBASE-LICENSE.txt").write_bytes(archive.extractfile("package/LICENSE").read())
manifest=Path("Resources/MODELS.sha256")
files=[root/"emoji-keywords.tsv",root/"EMOJIBASE-LICENSE.txt"]
lines=[line for line in manifest.read_text().splitlines() if not any(line.endswith(str(p)) for p in files)]
for p in files: lines.append(hashlib.sha256(p.read_bytes()).hexdigest()+"  "+str(p))
manifest.write_text("\n".join(lines)+"\n")
PY

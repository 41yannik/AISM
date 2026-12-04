#!/bin/bash
# Regenerates the correlation matrix inside the window-navigation analysis from
# the lab's own report, so no number in that document is ever hand-written.
#
#   scripts/update-navigation-report.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$root/.build/aism-navigation-lab"
document="$root/docs/experiments/window-navigation-method-analysis.md"
begin="<!-- BEGIN matrix (generiert) -->"
end="<!-- END matrix (generiert) -->"

cd "$root"
swift run -c release aism-navigation-lab \
  --suite Experiments/WindowNavigation/suite.json \
  --output "$output"

if ! grep -qF "$begin" "$document" || ! grep -qF "$end" "$document"; then
  echo "update-navigation-report: markers missing in $document" >&2
  exit 1
fi

python3 - "$document" "$output/report.md" "$output/results.json" "$begin" "$end" <<'PY'
import json, re, sys

document, report, results, begin, end = sys.argv[1:6]
text = open(document, encoding="utf-8").read()
generated = open(report, encoding="utf-8").read()
data = json.load(open(results, encoding="utf-8"))

metrics = generated.split("## Kennzahlen", 1)[1].split("## Szenarien", 1)[0].strip()
scenarios = generated.split("## Szenarien", 1)[1].split("\nDiese Stufe", 1)[0].strip()
m = data["metrics"]
# `passes` is a computed property and therefore not encoded; derive it from
# the three numbers it is made of.
ok = (m["falseActivationRate"] == 0 and m["ambiguityRefusalRate"] == 1
      and m["decisionAccuracy"] == 1)
gate = "bestanden" if ok else "NICHT bestanden"
block = "\n".join([
    begin,
    "",
    f"Szenarien: {data['metrics']['scenarios']}. Gate: {gate}.",
    "",
    metrics,
    "",
    "### Szenarien",
    "",
    scenarios,
    "",
    end,
])
open(document, "w", encoding="utf-8").write(
    re.sub(re.escape(begin) + r".*?" + re.escape(end), lambda _: block, text, flags=re.S))
print(f"updated {document} from {report}")
PY

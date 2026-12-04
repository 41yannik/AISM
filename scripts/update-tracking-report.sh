#!/bin/bash
# Regenerates the ranking table inside the tracking analysis document from the
# lab's own report. Numbers in the document are therefore never hand-written.
#
#   scripts/update-tracking-report.sh [iterations]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
iterations="${1:-200}"
output="$root/.build/aism-tracking-lab"
document="$root/docs/experiments/session-tracking-method-analysis.md"
begin="<!-- BEGIN ranking (generiert) -->"
end="<!-- END ranking (generiert) -->"

cd "$root"
swift run -c release aism-tracking-lab \
  --suite Experiments/SessionTracking/suite.json \
  --output "$output" \
  --iterations "$iterations"

if ! grep -qF "$begin" "$document" || ! grep -qF "$end" "$document"; then
  echo "update-tracking-report: markers missing in $document" >&2
  exit 1
fi

python3 - "$document" "$output/report.md" "$output/results.json" "$begin" "$end" <<'PY'
import json, re, sys

document, report, results, begin, end = sys.argv[1:6]
text = open(document, encoding="utf-8").read()
generated = open(report, encoding="utf-8").read()
data = json.load(open(results, encoding="utf-8"))

table = generated.split("## Ranking", 1)[1].split("##", 1)[0].strip()
gate = data["releaseGate"]
block = "\n".join([
    begin,
    "",
    table,
    "",
    f"Sieger: `{data['winnerVariantID']}`. "
    f"Produktionsbereit: {'ja' if gate['productionReady'] else 'nein'}. "
    f"Offene Gates: {', '.join(gate['failures']) or 'keine'}.",
    "",
    end,
])
open(document, "w", encoding="utf-8").write(
    re.sub(re.escape(begin) + r".*?" + re.escape(end), lambda _: block, text, flags=re.S))
print(f"updated {document} from {report}")
PY

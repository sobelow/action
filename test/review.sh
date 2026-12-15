#!/usr/bin/env bash
# Run from the repository root after building the Action image.
set -euo pipefail

engine=${CONTAINER_ENGINE:-docker}
image=${1:-sobelow-action-test}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/project"
summary="$tmp/summary"
log="$tmp/log"
cp -R test/app "$repo"
cd "$repo"
git init -q -b main
git config user.name Example
git config user.email ci@example.invalid

commit() {
    git add .
    git commit -qm "$1"
    git rev-parse HEAD
}

# Use the pinned scanner to review the one existing low-confidence finding.
"$engine" run --rm --network none --entrypoint elixir -v "$repo:/project:ro" \
    "$image" -pa '/opt/sobelow/lib/*/ebin' -e '
    {:ok, report} = Sobelow.scan(root: "/project")
    {:ok, json} = Sobelow.Baseline.export(report,
      owner: "example-private-owner", reason: "example-private-reason")
    IO.puts(json)
    ' > "approved reviews.json"

common=$(commit common)
git switch -qc feature
controller=lib/page_controller.ex
sed 's/load("example-private-source")/load(params["example-private-source"])/' "$controller" > updated
mv updated "$controller"
echo 'untrusted head baseline' > "approved reviews.json"
echo '[ignore: ["Traversal"]]' > .sobelow-conf
echo 'lib export-ignore' > .gitattributes
caller=$(commit caller)

cat > 'lib/new, path_controller.ex' <<'EX'
defmodule Example.OtherController do
  use ExampleWeb, :controller
  def show(conn, params), do: File.read(params["example-private-source"])
end
EX
added=$(commit added)
echo 'defmodule Broken do # example-private-diagnostic' > lib/broken.ex
partial=$(commit partial)
git rm -q lib/broken.ex
ln -s /etc/passwd lib/outside.ex
external=$(commit external)

git switch -qc nested "$common"
mkdir -p "apps/demo site"
git mv lib mix.exs "apps/demo site/"
sub_base=$(commit nested)
git show "$added:lib/new, path_controller.ex" > "apps/demo site/lib/new, path_controller.ex"
sub_head=$(commit nested-change)

git switch -qc moved "$common"
{ printf '\n\n'; cat "$controller"; } > updated
mv updated "$controller"
moved=$(commit moved)
git switch -qc removed "$added"
git rm -q 'lib/new, path_controller.ex'
removed=$(commit removed)
git switch -q main
echo '# Base only' > README.md
base=$(commit base)
# Simulate the runner's merge checkout and an unrelated dirty file.
git merge -q --no-ff -m merge "$caller"
echo 'invalid working copy' > "$controller"
original=$(git status --porcelain)

review() {
    local head=$1 expected=$2 flags=${3:-} baseline=${4:-} report=${5:-false} status=0
    printf '{"pull_request":{"base":{"sha":"%s"},"head":{"sha":"%s"}}}\n' \
        "$base" "$head" > "$tmp/event.json"
    echo 'Earlier summary' > "$summary"
    "$engine" run --rm --network none -w /github/workspace \
        -v "$repo:/github/workspace" -v "$tmp/event.json:/event.json:ro" -v "$summary:/summary" \
        -e GITHUB_WORKSPACE=/github/workspace -e GITHUB_EVENT_PATH=/event.json \
        -e GITHUB_EVENT_NAME="${event:-pull_request}" -e GITHUB_STEP_SUMMARY=/summary \
        "$image" "$flags" "$report" true "$baseline" > "$log" 2>&1 || status=$?
    if [[ $status != "$expected" ]] || grep -q 'example-private-' "$summary" "$log"; then
        echo "Unexpected review result. Expected $expected and received $status." >&2
        exit 1
    fi
    grep -q 'Earlier summary' "$summary"
    grep -q '## Sobelow review' "$summary"
    if [[ $expected == 2 ]]; then
        grep -Eq 'Comparison unavailable|Cannot create results.sarif' "$summary"
        test ! -s "$log"
    fi
}

review "$caller" 1 '--no-router --strict --private --no-config --threshold low' 'approved reviews.json'
grep -q '0 new findings · 1 evidence change' "$summary"
grep -q 'accepted → reopened' "$summary"
grep -q 'low (.*literal_argument.*) → high (.*request_path.*)' "$summary"
grep -q 'Head path .*lib/page_controller.ex:8:' "$summary"
test ! -s "$log"
test ! -e results.sarif
cp "$summary" "$tmp/first"
review "$caller" 1 '--no-router' 'approved reviews.json'
cmp "$summary" "$tmp/first"

review "$added" 1 '-i Config --only Traversal --exit medium' '' true
grep -q '1 new finding · 1 evidence change' "$summary"
grep -q '^::warning file=lib/new%2C path_controller.ex,line=3,' "$log"
test "$(wc -l < "$log")" -eq 1
python3 - <<'PY'
import json
with open("results.sarif") as f:
    results = json.load(f)["runs"][0]["results"]
assert len(results) == 2
assert {r["locations"][0]["physicalLocation"]["artifactLocation"]["uri"] for r in results} == {
    "lib/page_controller.ex", "lib/new%2C%20path_controller.ex"
}
PY
rm results.sarif

# This finding is absent on the advanced base but the PR did not add its line.
base="$removed" review "$added" 1
grep -q '1 new finding' "$summary"
test ! -s "$log"
base="$sub_base" review "$sub_head" 1 '-r "apps/demo site"' 'approved reviews.json' true
grep -q '^::warning file=apps/demo site/lib/new%2C path_controller.ex,line=3,' "$log"
grep -q 'apps/demo%20site/lib/new%2C%20path_controller.ex' results.sarif
rm results.sarif

review "$moved" 0
grep -q '1 unchanged (1 never reviewed)' "$summary"
test ! -s "$log"
review "$moved" 1 '--exit low'
grep -q '0 new findings · 0 evidence changes' "$summary"
review "$moved" 1 '--exit'
review "$added" 0 '--only XSS'
grep -q '0 new findings' "$summary"
review "$caller" 2 '--only XSS' 'approved reviews.json'
grep -q 'unexamined' "$summary"
review "$partial" 2
grep -q 'Head | partial' "$summary"
review "$external" 2
review "$caller" 2 '--skip'
review "$caller" 2 '--threshold high'
review "$caller" 2 '--config'
review "$caller" 2 '--out results.json'
review "$caller" 2 '--root ../base'
review "$caller" 2 '' 'missing.json'
review "$caller" 2 '' '../head/approved reviews.json'
event=push review "$caller" 2
ln -s mix.exs results.sarif
review "$caller" 2 '' '' true
grep -q 'Cannot create results.sarif' "$summary"
grep -q '1 evidence change' "$summary"
git diff --exit-code -- mix.exs
rm results.sarif
test "$original" = "$(git status --porcelain)"

git clone --quiet --depth 1 "file://$repo" "$tmp/shallow"
repo="$tmp/shallow"
review "$caller" 2
grep -q 'fetch-depth' "$summary"
echo "Review tests passed."

#!/usr/bin/env bash
# Tests for scripts/check-bump-scope.sh (demo #282, decision D3). No cluster, no network:
#
#   scripts/test-check-bump-scope.sh
#
# Builds a throwaway git repo from this repo's two real kustomization files, applies one change per
# case, and checks the verdict. The first four PASS cases are the tag transitions of real merged
# bump PRs (#141, #142, #144, #152); every FAIL case is something a bump PR must not do.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="${here}/check-bump-scope.sh"
repo=$(git -C "$here" rev-parse --show-toplevel)
BK=apps/link-shortener/base/kustomization.yaml
OC=apps/oncall-assistant/base/kustomization.yaml
BK_IMG=ghcr.io/sandeep-rn/oci-k8s-gitops-demo-app-backend
OC_IMG=ghcr.io/sandeep-rn/oncall-assistant

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
fails=0 total=0

# new_case: fresh repo whose base commit has both files with the given tags ($1 backend, $2 oncall).
new_case() {
  rm -rf "$work/r"; mkdir "$work/r"; cd "$work/r"
  git init -q . >/dev/null; git config core.autocrlf false; git config core.safecrlf false
  mkdir -p "$(dirname "$BK")" "$(dirname "$OC")" .github/workflows argocd/clusters/k3s/apps
  for f in "$BK" "$OC"; do git -C "$repo" show "HEAD:${f}" > "$f"; done
  sed -i -E "s/^(    newTag: ).*/\1$1/" "$BK"
  sed -i -E "s/^(    newTag: ).*/\1$2/" "$OC"
  echo "name: validate" > .github/workflows/validate.yml
  printf 'kind: Application\nspec:\n  project: demo\n' > argocd/clusters/k3s/apps/x.yaml
  echo "readme" > README.md
  git add -A; git commit -qm base
}
settag() { sed -i -E "s/^(    newTag: ).*/\1$2/" "$1"; }

# run_case NAME EXPECT(pass|fail) BRANCH LABELS  (the change is already in the worktree)
run_case() {
  local name=$1 expect=$2 branch=$3 labels=$4 out rc=0
  git add -A; git commit -qm head --allow-empty
  out=$("$script" HEAD~1 HEAD "$branch" "$labels" 2>&1) || rc=$?
  total=$((total + 1))
  if { [ "$expect" = pass ] && [ "$rc" -eq 0 ]; } || { [ "$expect" = fail ] && [ "$rc" -eq 1 ]; }; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}: expected ${expect}, exit ${rc}: ${out}"; fails=$((fails + 1))
  fi
}

OLD40=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NEW=3de2fe17309533b84d438f47b94b6a3b2dc5d4a9   # shape of a real tag; branch prefix 3de2fe173095

# --- real merged PRs: old tag -> new tag, as in the PR diffs ------------------------------
new_case d3084cf1ce8fa037662012b55e9aecd1c90b00ad $OLD40
settag $BK 03b7cac775ce07988286659bbe29e8b86ab1884a
run_case "real #141 backend" pass bump/backend-03b7cac775ce tag-bump
new_case 03b7cac775ce07988286659bbe29e8b86ab1884a $OLD40
settag $BK 3de2fe17309533b84d438f47b94b6a3b2dc5d4a9
run_case "real #144 backend" pass bump/backend-3de2fe173095 tag-bump
new_case $OLD40 5ba4a0f6ecffe673a96d734c34742e9080b0ea79
settag $OC 717d42f08301b771bab2ebbd6eb61c9bbc9aa4eb
run_case "real #142 oncall-assistant" pass bump/oncall-assistant-717d42f08301 tag-bump
new_case $OLD40 5f9cb39f410d143b50bb7951aeab47fcee876ad8
settag $OC fe106f60bd247642e3cc835e324fa7ea477c8b9f
run_case "real #152 oncall-assistant" pass bump/oncall-assistant-fe106f60bd24 tag-bump
new_case $OLD40 $OLD40; settag $BK $NEW
run_case "branch signal only (label not yet added)" pass bump/backend-3de2fe173095 ""
new_case $OLD40 $OLD40; settag $BK $NEW
run_case "label case/space tolerated" pass bump/backend-3de2fe173095 "x, Tag-Bump"

# --- must fail: extra or different changes ------------------------------------------------
B=bump/backend-3de2fe173095
f() { new_case $OLD40 $OLD40; settag $BK $NEW; }
f; echo more >> README.md;                       run_case "also edits another file (README)" fail $B tag-bump
f; echo '# x' >> .github/workflows/validate.yml; run_case "also edits a workflow" fail $B tag-bump
f; sed -i 's/demo/default/' argocd/clusters/k3s/apps/x.yaml
run_case "also edits an Application (project)" fail $B tag-bump
new_case $OLD40 $OLD40; sed -i 's/demo/default/' argocd/clusters/k3s/apps/x.yaml
run_case "ONLY edits an Application, bump branch" fail $B tag-bump
f; sed -i 's/^# CI.s tag-bump.*/# changed comment/' $BK
run_case "also edits another line in the same file" fail $B tag-bump
f; sed -i -E 's/^(  - name: ).*/\1ghcr.io\/evil\/image/' $BK
run_case "image name changed, tag changed" fail $B tag-bump
f; printf '  - name: ghcr.io/evil/second\n    newTag: %s\n' $NEW >> $BK
run_case "a second image appended" fail $B tag-bump
f; sed -i -E 's/^(    newTag: ).*/\1latest/' $BK
run_case "tag is not 40 hex (latest)" fail $B tag-bump
f; settag $BK 3DE2FE17309533B84D438F47B94B6A3B2DC5D4A9
run_case "tag uppercase" fail $B tag-bump
f; settag $BK 3de2fe173095
run_case "tag only 12 hex" fail $B tag-bump
f; settag $BK 4444444444444444444444444444444444444444
run_case "tag does not match the branch's sha" fail $B tag-bump
f; sed -i -E 's/^    newTag: /      newTag: /' $BK
run_case "indentation changed" fail $B tag-bump
f; sed -i -E 's/$/\r/' $BK
run_case "line endings changed (many lines)" fail $B tag-bump
new_case $OLD40 $OLD40
run_case "empty change" fail $B tag-bump
new_case $OLD40 $OLD40; settag $BK $NEW; settag $OC $NEW
run_case "both apps' tags in one PR" fail $B tag-bump
new_case $OLD40 $OLD40; settag $OC $NEW
run_case "backend branch changes the oncall file" fail $B tag-bump
f; echo x > newfile.yaml
run_case "adds a new file" fail $B tag-bump
f; git rm -q README.md
run_case "deletes a file" fail $B tag-bump
f; git mv README.md README2.md
run_case "renames a file" fail $B tag-bump
f; chmod +x $BK; git update-index --chmod=+x $BK 2>/dev/null || true
run_case "mode change on the allowed file" fail $B tag-bump
new_case $OLD40 $OLD40; rm $BK; ln -s README.md $BK 2>/dev/null || cp README.md $BK
run_case "allowed file replaced by link/other content" fail $B tag-bump
new_case $OLD40 $OLD40; sed -i -E 's/^(  - name: ).*/  - name: other/' $BK; settag $BK $NEW
run_case "base has no matching image line" fail $B tag-bump
# the allowed image's tag moved, while a decoy second image exists elsewhere: only the one after the name line counts
new_case $OLD40 $OLD40; printf '  - name: ghcr.io/evil/second\n    newTag: %s\n' $OLD40 >> $BK; git add -A; git commit -qm decoy
sed -i -E "0,/^    newTag: .*/! {/^    newTag: /s/.*/    newTag: $NEW/}" $BK
run_case "changes the decoy second image's tag instead" fail $B tag-bump

# --- must fail: signals without the exact shape --------------------------------------------
f; run_case "label but non-bump branch" fail feature/x tag-bump
f; run_case "unknown app in branch" fail bump/evil-3de2fe173095 tag-bump
f; run_case "uppercase Bump/ branch" fail Bump/backend-3de2fe173095 ""
f; run_case "branch with trailing junk" fail bump/backend-3de2fe173095-x ""
f; run_case "branch with 40-hex instead of 12" fail bump/backend-$NEW ""
f; run_case "no arguments misuse (empty branch, label only)" fail "" tag-bump

# --- documented limit: no signal means no limit --------------------------------------------
new_case $OLD40 $OLD40; sed -i 's/demo/default/' argocd/clusters/k3s/apps/x.yaml
run_case "LIMIT: unlabeled non-bump branch is not checked" pass feature/loosen-project ""

echo "${total} cases, ${fails} failed"
[ "$fails" -eq 0 ]

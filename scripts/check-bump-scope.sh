#!/usr/bin/env bash
# Limit what an automated image-bump PR may change (demo #282, design decision D3).
#
#   scripts/check-bump-scope.sh BASE_REV HEAD_REV BRANCH LABELS
#
# BASE_REV..HEAD_REV is the PR's net change, BRANCH its head branch, LABELS its labels joined with
# commas (may be empty). Exit 0: the PR is not a bump PR (no limit applied) or it is a bump PR that
# changes nothing but the one image tag line it is allowed to change. Exit 1: anything else.
#
# What counts as a bump PR: label `tag-bump` OR a head branch starting with `bump/` (compared
# case-insensitively). Either signal is enough, so removing the label does not lift the limit and
# a missing label (the app CI adds it after opening) does not either. A PR that carries a signal
# must then match the exact shape the app repos' CI produces, and everything unusual fails:
#   - branch `bump/<app>-<12 hex>`, <app> one of the table below;
#   - exactly ONE changed file, the file the table gives for that app, plain modify (no add,
#     delete, rename, mode or type change);
#   - after replacing the 40-hex `newTag` value that follows the app's `- name: <image>` line with a
#     placeholder, the old and new file are byte-identical (so no other line, whitespace or line
#     ending moved), and the placeholder occurs exactly once;
#   - the new tag is 40 lowercase hex, differs from the old one, and starts with the branch's
#     12 hex (the tag and the branch name cannot disagree).
#
# Limit (see the validate.yml step): a PR with NO signal is not limited. The signals are chosen by
# whoever opens the PR, so this script alone cannot stop a token that opens a normal-looking PR and
# enables auto-merge. That needs an identity rule (decision D3, "with C9").
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }
[ "$#" -eq 4 ] || fail "usage: $0 BASE_REV HEAD_REV BRANCH LABELS"
base=$1 head=$2 branch=$3 labels=$4

# One row per automated image: <branch app name>|<file>|<image name in that file>.
# A new app that gets bump PRs is added here first, in a reviewed PR; until then its bump PR fails.
ALLOWED=(
  "backend|apps/link-shortener/base/kustomization.yaml|ghcr.io/sandeep-rn/oci-k8s-gitops-demo-app-backend"
  "oncall-assistant|apps/oncall-assistant/base/kustomization.yaml|ghcr.io/sandeep-rn/oncall-assistant"
)

lc_labels=",$(tr '[:upper:]' '[:lower:]' <<<"$labels" | tr -d ' ' ),"
lc_branch=$(tr '[:upper:]' '[:lower:]' <<<"$branch")
case "$lc_labels" in *,tag-bump,*) signal=label ;; *) signal= ;; esac
case "$lc_branch" in bump/*) signal="${signal:+$signal+}branch" ;; esac
if [ -z "$signal" ]; then
  echo "Not a tag-bump PR (no tag-bump label, branch '${branch}' not under bump/): no scope limit applied."
  exit 0
fi
echo "Tag-bump PR (signal: ${signal}); applying the scope limit."

# --- Branch name -> app -> the one file and image allowed ---------------------------------
[[ "$branch" =~ ^bump/([a-z-]+)-([0-9a-f]{12})$ ]] \
  || fail "branch '${branch}' must be exactly bump/<app>-<12 lowercase hex>"
app=${BASH_REMATCH[1]} sha12=${BASH_REMATCH[2]}
file= image=
for row in "${ALLOWED[@]}"; do
  IFS='|' read -r a f i <<<"$row"
  if [ "$a" = "$app" ]; then file=$f image=$i; fi
done
[ -n "$file" ] || fail "bump app '${app}' is not in the allowed table of $0"

# --- Which files changed, and how --------------------------------------------------------
# --no-renames so a rename shows as delete + add (both refused). -z so odd file names cannot
# confuse the parsing; a name that is not exactly the allowed one fails below anyway.
n=0
while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
  n=$((n + 1))
  [ "$n" -eq 1 ] || fail "a bump PR may change exactly one file; also changed: ${path}"
  [ "$path" = "$file" ] || fail "bump/${app} may only change ${file}, not ${path}"
  # ":<old mode> <new mode> <old sha> <new sha> <status>"
  read -r om nm _ _ st <<<"${meta#:}"
  [ "$st" = M ] && [ "$om" = 100644 ] && [ "$nm" = 100644 ] \
    || fail "${path}: must be a plain modification of a regular file (status ${st}, mode ${om} -> ${nm})"
done < <(git diff --no-renames --raw -z "$base" "$head")
[ "$n" -eq 1 ] || fail "bump PR changes ${n} files; expected exactly ${file}"

stat=$(git diff --no-renames --numstat "$base" "$head")
[ "$stat" = "$(printf '1\t1\t%s' "$file")" ] || fail "expected a +1 -1 change in ${file}, got: ${stat}"

# --- The change itself: only the tag value after the allowed image's name line ------------
# mode=norm prints the file with that value replaced by a marker, plus a count line;
# mode=tag prints the value. Plain awk (no interval expressions: mawk on the runner).
tagawk='
  armed {
    armed = 0
    if (NF == 2 && $1 == "newTag:" && $0 == "    newTag: " $2 && length($2) == 40 && $2 ~ /^[0-9a-f]+$/) {
      n++; tag = $2
      if (mode == "norm") print "    newTag: @TAG@"
      next
    }
  }
  $0 == "  - name: " img { armed = 1 }
  mode == "norm" { print }
  END { if (mode == "norm") print "#placeholders=" n + 0; else print tag }
'
view() { git show "${1}:${file}" | awk -v mode="$2" -v img="$image" "$tagawk"; }
old_norm=$(view "$base" norm; echo x) new_norm=$(view "$head" norm; echo x)
case "$new_norm" in *$'\n#placeholders=1\nx') ;; *) fail "${file}: expected exactly one '- name: ${image}' followed by a 40-hex newTag line" ;; esac
[ "$old_norm" = "$new_norm" ] || fail "${file}: something other than the ${image} newTag value changed"

old_tag=$(view "$base" tag) new_tag=$(view "$head" tag)
[ "$old_tag" != "$new_tag" ] || fail "${file}: the tag did not change"
[ "${new_tag:0:12}" = "$sha12" ] || fail "${file}: new tag ${new_tag:0:12}... does not match branch ${sha12}"

echo "OK: bump/${app} changes only the ${image} tag in ${file}."

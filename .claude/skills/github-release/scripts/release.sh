#!/bin/bash
# Vydanie novej verzie: (voliteľne) zvýši verziu, commitne, pushne, počká na GitHub Actions,
# pri prechodnej chybe raz zopakuje zlyhané joby a overí assety releasu.
# Použitie: release.sh "popis zmeny" [--bump | --version X.Y] [--no-wait]
set -u
MSG="${1:?Chýba popis zmeny}"; shift
BUMP=""; VER=""; WAIT=1
while [ $# -gt 0 ]; do case "$1" in
  --bump) BUMP=1;; --version) VER="$2"; shift;; --no-wait) WAIT=0;; esac; shift; done

ROOT=$(git rev-parse --show-toplevel) || exit 1; cd "$ROOT"
REPO=$(git remote get-url origin | sed -E 's#.*github.com[:/]##; s#\.git$##; s#^.*/git/##')
BRANCH=$(git branch --show-current)

# Verzia v Info.plist (Mac) – Windows build ju preberá v CI.
if [ -f Info.plist ] && { [ -n "$BUMP" ] || [ -n "$VER" ]; }; then
  python3 - "$VER" <<'PY'
import plistlib, sys
p = 'Info.plist'; d = plistlib.load(open(p, 'rb'))
v = sys.argv[1]
if not v:
    a = [int(x) for x in d['CFBundleShortVersionString'].split('.')] + [0]
    v = f'{a[0]}.{a[1] + 1}'
d['CFBundleShortVersionString'] = v
d['CFBundleVersion'] = str(int(d.get('CFBundleVersion', '0')) + 1)
plistlib.dump(d, open(p, 'wb'))
print('Verzia:', v, '/ build', d['CFBundleVersion'])
PY
fi
TAG=""; [ -f Info.plist ] && TAG="v$(python3 -c "import plistlib;print(plistlib.load(open('Info.plist','rb'))['CFBundleShortVersionString'])")"

git add -A
git diff --cached --quiet && { echo "Nie je čo commitnúť."; } || git commit -q -m "$MSG${COMMIT_TRAILER:+

$COMMIT_TRAILER}"
for i in 1 2 3 4; do git push -q -u origin "$BRANCH" 2>&1 | tail -2 && break; sleep $((2**i)); done
[ $WAIT = 0 ] && exit 0

SHA=$(git rev-parse HEAD); sleep 15
wait_run() {
  for i in $(seq 1 60); do
    RUN=$(gh run list -R "$REPO" -L 10 --json status,conclusion,databaseId,headSha --jq ".[] | select(.headSha==\"$SHA\")" | head -1)
    echo "$RUN" | grep -q '"completed"' && return; sleep 15
  done
}
wait_run; echo "$RUN"
[ -z "$RUN" ] && { echo "Pre commit $SHA nebeží žiadny workflow."; exit 0; }
ID=$(echo "$RUN" | python3 -c "import sys,json;print(json.load(sys.stdin)['databaseId'])")
if echo "$RUN" | grep -q failure; then
  ERR=$(gh run view "$ID" -R "$REPO" --log-failed 2>&1 | grep -E " error: |##\[error\]|status [0-9]{3}" | sed 's/.*Z //' | sort -u | head -40)
  echo "$ERR"
  if echo "$ERR" | grep -qiE "status [0-9]{3}|ETIMEDOUT|ECONNRESET|503|502|network"; then
    echo "Prechodná chyba – opakujem zlyhané joby…"
    gh api -X POST "repos/$REPO/actions/runs/$ID/rerun-failed-jobs" >/dev/null; sleep 20; wait_run; echo "$RUN"
  fi
  echo "$RUN" | grep -q failure && exit 1
fi
if [ -n "$TAG" ]; then
  echo "Release:"; gh api "repos/$REPO/releases/latest" --jq '.tag_name, (.assets[] | "  " + .name)'
  echo "Odkazy: https://github.com/$REPO/releases/latest"
fi

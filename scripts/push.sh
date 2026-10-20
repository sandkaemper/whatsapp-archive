#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$PROJECT_DIR"

if [ -n "$(git status --porcelain)" ]; then
    printf 'Arbeitsverzeichnis ist nicht sauber. Bitte Änderungen zuerst committen.\n' >&2
    exit 1
fi

BRANCH=$(git branch --show-current)
if [ -z "$BRANCH" ]; then
    printf 'Kein aktiver Branch gefunden.\n' >&2
    exit 1
fi

UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name "${BRANCH}@{upstream}" 2>/dev/null || true)
if [ -z "$UPSTREAM" ]; then
    printf 'Branch hat kein Upstream-Remote. Zuerst git push -u origin %s ausführen.\n' "$BRANCH" >&2
    exit 1
fi

AHEAD=$(git rev-list --count "$UPSTREAM..$BRANCH")
if [ "$AHEAD" -eq 0 ]; then
    printf 'Keine lokalen Commits zum Pushen.\n'
    exit 0
fi

PYTHON_BIN="$PROJECT_DIR/.venv/bin/python"
if [ ! -x "$PYTHON_BIN" ]; then
    PYTHON_BIN=python3
fi
"$PYTHON_BIN" -m unittest discover -s tests -v
swift build -c release --product whatsapp-archive

LAST_SUBJECT=$(git log -1 --format=%s)
case "$LAST_SUBJECT" in
    "chore(release): v"*)
        # A previous push may have failed after its version commit was created.
        ;;
    *)
        python3 - "$PROJECT_DIR/VERSION" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
version = path.read_text(encoding="utf-8").strip()
if not re.fullmatch(r"\d+\.\d+\.\d+", version):
    raise SystemExit(f"Ungültige Version in VERSION: {version!r}; erwartet wird MAJOR.MINOR.PATCH.")
major, minor, patch = map(int, version.split("."))
path.write_text(f"{major}.{minor}.{patch + 1}\n", encoding="utf-8")
PY
        VERSION=$(cat VERSION)
        ./scripts/build_app.sh
        git add VERSION
        git commit -m "chore(release): v$VERSION"
        ;;
esac

git push "$@"

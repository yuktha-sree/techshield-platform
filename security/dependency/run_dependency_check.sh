
#!/usr/bin/env bash
set -euo pipefail

TARGET="${1:-}"
REPORTS_DIR="${2:-reports}"

VERSION="13.0.0"
INSTALL_DIR="${RUNNER_TEMP:-/tmp}/dependency-check-${VERSION}"
ZIP_FILE="${RUNNER_TEMP:-/tmp}/dependency-check-${VERSION}.zip"
DATA_DIR="${HOME}/.dependency-check-data"

if [[ -z "$TARGET" || ! -d "$TARGET" ]]; then
  echo "::error::A valid target repository directory is required."
  exit 1
fi

mkdir -p "$REPORTS_DIR" "$DATA_DIR"

if ! command -v java >/dev/null 2>&1; then
  echo "::error::Java is required to run OWASP Dependency-Check."
  exit 1
fi

if [[ ! -x "$INSTALL_DIR/dependency-check/bin/dependency-check.sh" ]]; then
  echo "Downloading OWASP Dependency-Check ${VERSION}..."

  mkdir -p "$INSTALL_DIR"

  curl -fL --retry 3 \
    "https://github.com/dependency-check/DependencyCheck/releases/download/v${VERSION}/dependency-check-${VERSION}-release.zip" \
    -o "$ZIP_FILE"

  unzip -q -o "$ZIP_FILE" -d "$INSTALL_DIR"
fi

CLI="$INSTALL_DIR/dependency-check/bin/dependency-check.sh"

if [[ ! -x "$CLI" ]]; then
  echo "::error::Dependency-Check executable was not found after extraction."
  exit 1
fi

ARGS=(
  --project "${PROJECT_NAME:-TechShield}"
  --scan "$TARGET"
  --out "$REPORTS_DIR"
  --format JSON
  --data "$DATA_DIR"
  --nvdMaxRetryCount 10
)

if [[ -n "${NVD_API_KEY:-}" ]]; then
  ARGS+=(--nvdApiKey "$NVD_API_KEY")
else
  echo "::warning::NVD_API_KEY is not configured. Database updates may be slow."
fi

echo "Running OWASP Dependency-Check..."
"$CLI" "${ARGS[@]}"

REPORT="$REPORTS_DIR/dependency-check-report.json"

if [[ ! -s "$REPORT" ]]; then
  echo "::error::Dependency-Check did not create its JSON report."
  exit 1
fi

python3 - "$REPORT" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as report_file:
    report = json.load(report_file)

if not isinstance(report.get("dependencies"), list):
    raise SystemExit("Invalid Dependency-Check report: dependencies array is missing.")

print("Dependency-Check report validated successfully.")
print("Dependencies analyzed:", len(report["dependencies"]))
PY

echo "OWASP Dependency-Check completed successfully."

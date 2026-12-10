
name: Scan Repository

on:
  workflow_dispatch:
    inputs:
      scan_id:
        description: Scan id created by the platform backend
        required: true
        type: string

permissions:
  contents: read

env:
  BACKEND_URL: ${{ vars.BACKEND_URL }}
  SCAN_ID: ${{ inputs.scan_id }}
  SCAN_SECRET: ${{ secrets.SCAN_SECRET }}

jobs:
  scan:
    name: Scan, gate and deploy
    runs-on: ubuntu-latest
    timeout-minutes: 45

    steps:
      - name: Check inputs
        run: |
          set -euo pipefail
          [[ "$SCAN_ID" =~ ^[0-9]+$ ]] || { echo "::error::scan_id must be a number"; exit 1; }
          [ -n "$BACKEND_URL" ] || { echo "::error::Set BACKEND_URL in repository variables"; exit 1; }
          [ -n "$SCAN_SECRET" ] || { echo "::error::Set SCAN_SECRET in repository secrets"; exit 1; }

      - name: Checkout scanner tools
        uses: actions/checkout@v4

      - name: Mark scan as running
        run: |
          set -euo pipefail
          python3 security/ci/platform_client.py start \
            --run-url "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

      - name: Fetch repository details from the platform
        run: |
          set -euo pipefail
          python3 security/ci/platform_client.py source \
            --out "$RUNNER_TEMP/source.json"
          test -s "$RUNNER_TEMP/source.json"
          jq -e '.repository and .branch and .token and .slug' "$RUNNER_TEMP/source.json" >/dev/null

      - name: Clone the repository to scan
        id: clone
        run: |
          set -euo pipefail
          SRC="$RUNNER_TEMP/source.json"
          REPO=$(jq -r '.repository' "$SRC")
          BRANCH=$(jq -r '.branch' "$SRC")
          TOKEN=$(jq -r '.token' "$SRC")
          SLUG=$(jq -r '.slug' "$SRC")

          [ -n "$REPO" ] && [ "$REPO" != "null" ] || { echo "::error::Repository is missing"; exit 1; }
          [ -n "$BRANCH" ] && [ "$BRANCH" != "null" ] || { echo "::error::Branch is missing"; exit 1; }
          [ -n "$TOKEN" ] && [ "$TOKEN" != "null" ] || { echo "::error::Repository token is missing"; exit 1; }
          [ -n "$SLUG" ] && [ "$SLUG" != "null" ] || { echo "::error::Repository slug is missing"; exit 1; }

          AUTH=$(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)
          echo "::add-mask::$AUTH"
          unset TOKEN

          TARGET="$RUNNER_TEMP/target/$SLUG"
          mkdir -p "$RUNNER_TEMP/target"

          git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $AUTH" \
            clone --depth 200 --branch "$BRANCH" \
            "https://github.com/$REPO.git" "$TARGET"

          COMMIT=$(git -C "$TARGET" rev-parse HEAD)
          [ -n "$COMMIT" ] || { echo "::error::Could not determine commit SHA"; exit 1; }

          echo "target=$TARGET" >> "$GITHUB_OUTPUT"
          echo "commit=$COMMIT" >> "$GITHUB_OUTPUT"

      - name: Validate cloned repository
        env:
          TARGET: ${{ steps.clone.outputs.target }}
          COMMIT: ${{ steps.clone.outputs.commit }}
        run: |
          set -euo pipefail
          [ -n "$TARGET" ] || { echo "::error::TARGET is empty"; exit 1; }
          [ -d "$TARGET/.git" ] || { echo "::error::Repository clone is missing"; exit 1; }
          [ -n "$COMMIT" ] || { echo "::error::COMMIT is empty"; exit 1; }
          echo "Repository clone validated successfully."

      - name: Build the Docker image (if the repository has a Dockerfile)
        id: image
        env:
          TARGET: ${{ steps.clone.outputs.target }}
        run: |
          set -euo pipefail
          if [ -f "$TARGET/Dockerfile" ]; then
            if docker build -t "scan-target:$SCAN_ID" "$TARGET"; then
              echo "name=scan-target:$SCAN_ID" >> "$GITHUB_OUTPUT"
            else
              echo "::warning::Docker build failed; Trivy will scan the source tree instead"
            fi
          else
            echo "No Dockerfile; Trivy will scan the source tree"
          fi

      - uses: actions/setup-python@v5
        with:
          python-version: "3.12"

      - name: Install Semgrep
        run: pip install --quiet semgrep

      - name: Cache the CVE database for Dependency-Check
        uses: actions/cache@v4
        with:
          path: ~/.dependency-check-data
          key: dependency-check-data-v1-${{ runner.os }}-${{ github.run_id }}
          restore-keys: |
            dependency-check-data-v1-${{ runner.os }}-

      - name: Run the four scanners
        env:
          TARGET: ${{ steps.clone.outputs.target }}
          IMAGE: ${{ steps.image.outputs.name }}
          NVD_API_KEY: ${{ secrets.NVD_API_KEY }}
          SEMGREP_CONFIG: p/default
          PROJECT_NAME: scan-${{ inputs.scan_id }}
        run: |
          set -uo pipefail
          [ -n "$TARGET" ] && [ -d "$TARGET/.git" ] || { echo "::error::Target repository is unavailable"; exit 1; }
          mkdir -p reports

          echo "Starting Semgrep..."
          bash security/sast/run_semgrep.sh "$TARGET" reports || echo "::warning::Semgrep failed"

          echo "Starting Gitleaks..."
          bash security/secrets/run_gitleaks.sh "$TARGET" reports || echo "::warning::Gitleaks failed"

          echo "Starting Trivy..."
          bash security/container/run_trivy.sh "$TARGET" reports "${IMAGE:-}" || echo "::warning::Trivy failed"

          echo "Starting Dependency-Check..."
          bash security/dependency/run_dependency_check.sh "$TARGET" reports || echo "::warning::Dependency-Check failed"

          echo "All scanner commands have finished."

      - name: Normalize results and evaluate the security gate
        env:
          COMMIT: ${{ steps.clone.outputs.commit }}
        run: |
          set -euo pipefail
          test -s "$RUNNER_TEMP/source.json"
          test -n "$COMMIT"
          mkdir -p reports

          jq .gateConfig "$RUNNER_TEMP/source.json" > reports/gate-config.json

          python3 security/normalizer/normalize.py \
            --reports reports \
            --output reports/normalized.json

          python3 security/security-gate/gate.py \
            --input reports/normalized.json \
            --output reports/gate-result.json \
            --config reports/gate-config.json || true

          test -s reports/gate-result.json

          python3 security/normalizer/to_backend_payload.py \
            --input reports/normalized.json \
            --gate reports/gate-result.json \
            --commit "$COMMIT" \
            --output reports/payload.json

      - name: Send results to the platform
        id: report
        run: |
          set -euo pipefail
          python3 security/ci/platform_client.py results \
            --payload reports/payload.json

      - name: Upload the security report
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: security-report-${{ inputs.scan_id }}
          path: |
            reports/normalized.json
            reports/gate-result.json
          if-no-files-found: ignore
          retention-days: 14

      - name: Deploy to Vercel (only when the gate passed)
        if: success() && steps.report.outputs.final_status == 'PASS' && steps.report.outputs.deploy == 'true'
        env:
          TARGET: ${{ steps.clone.outputs.target }}
          VERCEL_TOKEN: ${{ secrets.VERCEL_TOKEN }}
          VERCEL_SCOPE: ${{ vars.VERCEL_SCOPE }}
        run: |
          set -euo pipefail

          if [ -z "${VERCEL_TOKEN:-}" ]; then
            python3 security/ci/platform_client.py deployment \
              --status failed \
              --logs "Gate passed, but VERCEL_TOKEN is not configured."
            exit 0
          fi

          npm install -g vercel@latest >/dev/null 2>&1
          cd "$TARGET"
          rm -rf .git

          SCOPE=()
          [ -n "${VERCEL_SCOPE:-}" ] && SCOPE=(--scope "$VERCEL_SCOPE")

          if URL=$(vercel deploy --prod --yes --token "$VERCEL_TOKEN" \
            "${SCOPE[@]}" 2>"$RUNNER_TEMP/vercel.err" | tail -n 1) &&
            [[ "$URL" =~ ^https://[^[:space:]]+$ ]]; then
            python3 "$GITHUB_WORKSPACE/security/ci/platform_client.py" \
              deployment --status deployed --url "$URL"
          else
            ERR=$(tail -c 600 "$RUNNER_TEMP/vercel.err" | tr '\n' ' ')
            python3 "$GITHUB_WORKSPACE/security/ci/platform_client.py" \
              deployment --status failed --logs "Vercel deployment failed: $ERR"
            exit 1
          fi

      - name: Report a failed workflow to the platform
        if: failure()
        run: |
          python3 security/ci/platform_client.py fail \
            --message "The scan workflow failed. Open the GitHub Actions run for details." || \
            echo "::error::Could not update scan status in the platform backend"

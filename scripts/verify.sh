#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_DIR}"

RUN_SAMPLES=0
RUN_APP=0
SHOW_OVERLAY=0

usage() {
    cat <<'EOF'
Usage: ./scripts/verify.sh [--samples] [--app] [--all] [--show-overlay]

Runs local verification gates for lemonin:
  (default)       Git hygiene check + swift build + swift run LemoninTestRunner
  --samples       Also run ENABLE_REAL_SAMPLES=1 tests and clean samples/output/
  --app           Also run ./scripts/build_app.sh + codesign --verify --deep --strict
  --all           Run all checks (--samples + --app)
  --show-overlay  Show live overlay panel windows during test runs (hidden by default)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --samples) RUN_SAMPLES=1 ;;
        --app) RUN_APP=1 ;;
        --all) RUN_SAMPLES=1; RUN_APP=1 ;;
        --show-overlay) SHOW_OVERLAY=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

cleanup_samples_output() {
    if [[ -d "${REPO_DIR}/samples/output" ]]; then
        find "${REPO_DIR}/samples/output" -mindepth 1 ! -name '.gitkeep' -delete
    fi
}

check_git_hygiene() {
    echo "🍋 Checking git hygiene..."
    local bad_files=()
    local line path
    while IFS= read -r line; do
        [[ -z "${line}" ]] && continue
        path="${line:3}"
        path="${path##* -> }"
        path="${path#\"}"
        path="${path%\"}"
        case "${path}" in
            .env|.env.*|*/.env|*/.env.*|spaces|spaces/*|docs/progress.md|.build|.build/*|dist|dist/*)
                bad_files+=("${path}")
                ;;
            samples/output/*)
                if [[ "${path}" != "samples/output/.gitkeep" ]]; then
                    bad_files+=("${path}")
                fi
                ;;
        esac
    done < <(git -c core.quotepath=false status --porcelain -uall)

    if [[ ${#bad_files[@]} -gt 0 ]]; then
        echo "❌ Hygiene check failed. Forbidden tracked/untracked files detected:" >&2
        printf '   - %s\n' "${bad_files[@]}" >&2
        exit 1
    fi
    echo "✔ Git hygiene clean."
}

check_git_hygiene

echo "🍋 Building Swift package..."
swift build

if [[ ${RUN_SAMPLES} -eq 1 ]]; then
    trap cleanup_samples_output EXIT
    echo "🍋 Running LemoninTestRunner (with ENABLE_REAL_SAMPLES=1)..."
    ENABLE_REAL_SAMPLES=1 SHOW_TEST_OVERLAY="${SHOW_OVERLAY}" swift run LemoninTestRunner
else
    echo "🍋 Running LemoninTestRunner..."
    SHOW_TEST_OVERLAY="${SHOW_OVERLAY}" swift run LemoninTestRunner
fi

if [[ ${RUN_APP} -eq 1 ]]; then
    echo "🍋 Building and verifying signed app bundles (production + test)..."
    "${REPO_DIR}/scripts/build_app.sh"
    codesign --verify --deep --strict "${REPO_DIR}/dist/Lemonin.app"
    "${REPO_DIR}/scripts/build_app.sh" --test
    codesign --verify --deep --strict "${REPO_DIR}/dist/Lemonin Test.app"
    echo "✔ Both app bundles passed codesign verification."
fi

echo "🎉 All requested verification gates passed."

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APPIUM_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SDK_ROOT="$(cd "$APPIUM_DIR/../.." && pwd)"

# ── Load .env if present ─────────────────────────────────────────────────────
source "$SCRIPT_DIR/run-local/env.sh"
load_env_defaults "$SCRIPT_DIR/.env"

RUN_LOCAL_LIB_DIR="$SCRIPT_DIR/run-local"
source "$RUN_LOCAL_LIB_DIR/common.sh"
source "$RUN_LOCAL_LIB_DIR/repo-dir.sh"
source "$RUN_LOCAL_LIB_DIR/config.sh"
source "$RUN_LOCAL_LIB_DIR/device-picker.sh"
source "$RUN_LOCAL_LIB_DIR/sdk-artifacts.sh"
source "$RUN_LOCAL_LIB_DIR/build.sh"
source "$RUN_LOCAL_LIB_DIR/runtime.sh"

restore_demo_files
trap 'dump_quiet_setup_log; restore_demo_files' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

configure_runner "$@"

# ── 4. Run tests ─────────────────────────────────────────────────────────────
install_test_deps() {
  cd "$APPIUM_DIR"
  info "Installing test dependencies..."
  vp install
}

run_tests() {
  cd "$APPIUM_DIR"
  local conf="wdio.${PLATFORM}.conf.ts"
  # Only forward --spec when the user explicitly overrode it. Passing --spec
  # to wdio re-expands the glob into one runner per file (~10-30s of session
  # setup each on iOS) and bypasses the grouped specs in the conf.
  local -a wdio_args=("$conf")
  if [[ -n "$SPEC" ]]; then
    # Normalize bare fragments like `--spec=12_` into a recursive glob so
    # wdio's ConfigParser globs to a real file instead of substring-matching
    # the conf's specs array and emitting "pattern X did not match any file".
    # Pre-existing paths and globs pass through untouched.
    case "$SPEC" in
      */*|*\**|*\?*|*\[*) ;;
      *) [[ -e "$SPEC" ]] || SPEC="**/${SPEC}*.spec.ts" ;;
    esac
    info "Running tests (conf: $conf, spec: $SPEC)..."
    wdio_args+=(--spec "$SPEC")
  else
    info "Running tests (conf: $conf, spec: <conf default>)..."
  fi

  # Match CI's FID-off job: its own test user, and only the push spec by default.
  local e2e_variant="$DEMO_NAME" specs=""
  if [[ "$FID_OFF" == true ]]; then
    e2e_variant="fid-off"
    [[ -n "$SPEC" ]] || specs="02_push"
    info "FID off: E2E_VARIANT=$e2e_variant${specs:+, SPECS=$specs}"
  elif [[ -n "$e2e_variant" ]]; then
    info "E2E_VARIANT=$e2e_variant"
  fi

  # Force local mode even if BROWSERSTACK_* is exported globally (e.g. in ~/.zshrc).
  # wdio.shared.conf.ts switches to the BrowserStack hub when BROWSERSTACK_USERNAME is set.
  env -u BROWSERSTACK_USERNAME -u BROWSERSTACK_ACCESS_KEY \
    SDK_TYPE="$SDK_TYPE" \
    PLATFORM="$PLATFORM" \
    APP_PATH="$APP_PATH" \
    DEVICE="$DEVICE" \
    OS_VERSION="$OS_VERSION" \
    BUNDLE_ID="${BUNDLE_ID:-}" \
    ONESIGNAL_APP_ID="${ONESIGNAL_APP_ID:-}" \
    ONESIGNAL_API_KEY="${ONESIGNAL_API_KEY:-}" \
    APPIUM_PORT="$APPIUM_PORT" \
    E2E_VARIANT="$e2e_variant" \
    SPECS="$specs" \
    WDA_LOCAL_PORT="${WDA_LOCAL_PORT:-}" \
    SYSTEM_PORT="${SYSTEM_PORT:-}" \
    UDID="${UDID:-}" \
    APPIUM_UDID="${ANDROID_UDID:-}" \
    XCODE_TEAM_ID="${XCODE_TEAM_ID:-}" \
    XCODE_SIGNING_ID="${XCODE_SIGNING_ID:-}" \
    vpx wdio run "${wdio_args[@]}"
}

# ── Main ──────────────────────────────────────────────────────────────────────
main() {
  info "=== OneSignal E2E — $SDK_TYPE / $PLATFORM ==="
  echo ""

  begin_quiet_setup
  build_app
  if [[ "$INSTALL_ONLY" == true ]]; then
    prepare_install_only
    end_quiet_setup
    echo ""
    info "=== Installed (--install-only, tests skipped) ==="
    return
  fi
  prepare_runtime
  install_test_deps
  end_quiet_setup
  run_tests

  echo ""
  info "=== Done ==="
}

main

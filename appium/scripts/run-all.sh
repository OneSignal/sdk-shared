#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SDK_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

source "$SCRIPT_DIR/run-local/env.sh"
load_env_defaults "$SCRIPT_DIR/.env"

source "$SCRIPT_DIR/run-local/repo-dir.sh"
source "$SCRIPT_DIR/run-local/device-picker.sh"

# ── Colors / logging ─────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ── Args (forwarded as-is to run-local.sh) ────────────────────────────────────
ALL_SDKS=(android cordova capacitor dotnet expo flutter ios react-native unity)

EXTRA_ARGS=()
PLATFORM_FILTER=""
SDKS_FILTER=""
BAIL=0
DEMO_ARG=""
RELEASE=0
MAIN=0
WIPE_EMULATOR=0
PICK_DEVICE=0
INSTALL_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --skip-build|--skip-device|--skip-reset|--skip|--quiet|-q)
      EXTRA_ARGS+=("$arg") ;;
    --install-only)
      INSTALL_ONLY=1
      EXTRA_ARGS+=("$arg") ;;
    --wipe-emulator)
      WIPE_EMULATOR=1 ;;
    --demo=*)
      DEMO_ARG="$arg" ;;
    --release)
      RELEASE=1 ;;
    --main)
      MAIN=1 ;;
    --spec=*)
      EXTRA_ARGS+=("$arg") ;;
    --platform=ios|--platform=android)
      PLATFORM_FILTER="${arg#--platform=}" ;;
    --platform=*)
      error "Invalid --platform value: ${arg#--platform=} (expected: ios or android)"
      exit 2 ;;
    --sdks=*|--sdk=*)
      SDKS_FILTER="${arg#*=}" ;;
    --bail)
      BAIL=1 ;;
    --pick-device)
      PICK_DEVICE=1 ;;
    --help|-h)
      cat <<USAGE
Usage: $0 [OPTIONS]

Runs the Appium E2E suite across every SDK/platform combo by delegating
to run-local.sh. Combos: cordova, capacitor, react-native, flutter, dotnet,
expo, unity on ios + android, plus android (native) on android only and
ios (native) on ios only.

Options:
  --platform=ios|android   Only run combos for the given platform (default: both)
  --sdks=LIST              Comma-separated SDKs to run (default: all)
                           Valid: cordova, capacitor, react-native, flutter,
                                  dotnet, expo, unity, android, ios
                           Note: 'android' (native) skips --platform=ios and
                                 'ios' (native) skips --platform=android.
  --bail                   Stop after the first failing combo
  --pick-device            Prompt up front for which iOS simulator and/or
                           Android emulator to use (one per platform run)
  --release                Check out the latest release point for the selected
                           SDK repos first (honors *_DIR from .env). Stashes
                           uncommitted changes, including untracked files.
  --main                   Check out main at the latest origin/main for the
                           selected SDK repos first (honors *_DIR from .env).
                           Stashes uncommitted changes, including untracked files.

Options forwarded to run-local.sh:
  --skip-build     Skip per-app build (reuse existing artifact)
  --skip-device    Skip simulator/emulator launch
  --skip-reset     Keep existing app data
  --skip           Shortcut for --skip-build --skip-device --skip-reset
  --install-only   Build and install without running tests. Allows one SDK
                   per platform, since every demo shares one bundle id.
  --wipe-emulator  Wipe the Android AVD before the first Android combo
  --demo=NAME      Use examples/demo-NAME; skips SDKs without that demo
  --spec=GLOB      Spec glob to run (default: full suite, grouped into one session)
  -q, --quiet      Show only test output; build/setup output goes to a
                   log file printed if setup fails
  -h, --help       Show this help

Exits non-zero if any combo fails. Prints a summary at the end.
USAGE
      exit 0
      ;;
    *) warn "Unknown option: $arg (ignored)" ;;
  esac
done

if (( RELEASE && MAIN )); then
  error "--release and --main are mutually exclusive"
  exit 2
fi

if [[ -n "$PLATFORM_FILTER" ]]; then
  PLATFORMS=("$PLATFORM_FILTER")
else
  PLATFORMS=(ios android)
fi

if [[ -n "$SDKS_FILTER" ]]; then
  IFS=',' read -r -a SDKS <<< "$SDKS_FILTER"
  for sdk in "${SDKS[@]}"; do
    valid=0
    for known in "${ALL_SDKS[@]}"; do
      if [[ "$sdk" == "$known" ]]; then valid=1; break; fi
    done
    if (( ! valid )); then
      error "Invalid --sdks value: '$sdk' (valid: ${ALL_SDKS[*]})"
      exit 2
    fi
  done
else
  SDKS=("${ALL_SDKS[@]}")
fi

# Native SDKs only run on their own platform.
combo_runs() {
  local sdk="$1" platform="$2"
  [[ ! ( "$sdk" == android && "$platform" == ios ) \
    && ! ( "$sdk" == ios && "$platform" == android ) ]]
}

# Drop native SDKs up front so --release/--main don't touch or prompt for
# repos that won't run.
if [[ -n "$PLATFORM_FILTER" ]]; then
  RUN_SDKS=()
  for sdk in "${SDKS[@]}"; do
    combo_runs "$sdk" "$PLATFORM_FILTER" && RUN_SDKS+=("$sdk")
  done
else
  RUN_SDKS=("${SDKS[@]}")
fi

if (( INSTALL_ONLY )); then
  for platform in "${PLATFORMS[@]}"; do
    platform_sdks=()
    for sdk in ${RUN_SDKS[@]+"${RUN_SDKS[@]}"}; do
      combo_runs "$sdk" "$platform" && platform_sdks+=("$sdk")
    done
    if (( ${#platform_sdks[@]} > 1 )); then
      error "--install-only would install ${platform_sdks[*]} on $platform, but every demo shares one bundle id so only the last would remain. Narrow with --sdks= or --platform=."
      exit 2
    fi
  done
fi

# --release/--main switch the default checkout to a fixed ref, so there is no
# worktree to choose.
if (( RELEASE || MAIN )); then
  export SDK_DIR_NO_PROMPT=1
fi

# Resolve each SDK's checkout once so both platforms (and --release/--main)
# use the same one.
for sdk in ${RUN_SDKS[@]+"${RUN_SDKS[@]}"}; do
  resolve_sdk_dir "$sdk"
done

if [[ -n "$DEMO_ARG" ]]; then
  demo_subdir="demo-${DEMO_ARG#--demo=}"
  kept=() skipped=()
  for sdk in ${RUN_SDKS[@]+"${RUN_SDKS[@]}"}; do
    spec=$(sdk_dir_spec "$sdk")
    var="${spec%% *}"
    if [[ -d "${!var}/examples/$demo_subdir" ]]; then kept+=("$sdk"); else skipped+=("$sdk"); fi
  done
  (( ${#skipped[@]} == 0 )) || warn "No examples/$demo_subdir; skipping: ${skipped[*]}"
  RUN_SDKS=(${kept[@]+"${kept[@]}"})
  remaining=()
  for sdk in "${SDKS[@]}"; do
    [[ " ${skipped[*]-} " == *" $sdk "* ]] || remaining+=("$sdk")
  done
  SDKS=(${remaining[@]+"${remaining[@]}"})
fi

IOS_DEVICE_ARGS=()
ANDROID_DEVICE_ARGS=()
if (( PICK_DEVICE )); then
  for platform in "${PLATFORMS[@]}"; do
    has_combo=0
    for sdk in ${RUN_SDKS[@]+"${RUN_SDKS[@]}"}; do
      combo_runs "$sdk" "$platform" && { has_combo=1; break; }
    done
    (( has_combo )) || continue
    pick_device "$platform" || exit 2
    if [[ "$platform" == "ios" ]]; then
      IOS_DEVICE_ARGS=(--device="$PICKED_DEVICE" --udid="$PICKED_UDID")
    else
      ANDROID_DEVICE_ARGS=(--device="$PICKED_DEVICE")
    fi
  done
fi

if (( RELEASE && ${#RUN_SDKS[@]} > 0 )); then
  echo -e "${BOLD}━━━ Checking out latest releases ━━━${NC}"
  if ! "$SCRIPT_DIR/checkout-releases.sh" "${RUN_SDKS[@]}"; then
    error "checkout-releases.sh failed; aborting before running combos"
    exit 1
  fi
  echo ""
fi

if (( MAIN && ${#RUN_SDKS[@]} > 0 )); then
  echo -e "${BOLD}━━━ Checking out latest main ━━━${NC}"
  if ! "$SCRIPT_DIR/checkout-releases.sh" --main "${RUN_SDKS[@]}"; then
    error "checkout-releases.sh --main failed; aborting before running combos"
    exit 1
  fi
  echo ""
fi

declare -a RESULTS
FAILED=0
BAILED=0
SKIPPED=0
BAIL_OUT=0
ANDROID_EMULATOR_WIPED=0

for platform in "${PLATFORMS[@]}"; do
  for sdk in "${SDKS[@]}"; do
    # Native demos only target their own platform, so the platform suffix
    # is redundant — keep the summary table consistent by using the short
    # label in all branches (SKIP, PASS, FAIL).
    if [[ "$sdk" == "ios" || "$sdk" == "android" ]]; then
      label="${sdk}"
    else
      label="${sdk} / ${platform}"
    fi
    if ! combo_runs "$sdk" "$platform"; then
      if [[ -n "$PLATFORM_FILTER" ]]; then
        warn "--sdk=$sdk only runs on --platform=$sdk; skipping --platform=$platform"
        RESULTS+=("SKIP  ${label}")
        SKIPPED=$((SKIPPED + 1))
      fi
      continue
    fi
    echo ""
    echo -e "${BOLD}━━━ Running: ${label} ━━━${NC}"
    # Under `set -u`, a bare empty-array expansion can error on older bash.
    combo_args=()
    if (( ${#EXTRA_ARGS[@]} > 0 )); then
      combo_args+=("${EXTRA_ARGS[@]}")
    fi
    if [[ -n "$DEMO_ARG" ]]; then
      combo_args+=("$DEMO_ARG")
    fi
    if [[ "$platform" == "ios" ]]; then
      combo_args+=(${IOS_DEVICE_ARGS[@]+"${IOS_DEVICE_ARGS[@]}"})
    else
      combo_args+=(${ANDROID_DEVICE_ARGS[@]+"${ANDROID_DEVICE_ARGS[@]}"})
    fi
    if [[ "$platform" == "android" ]] && (( WIPE_EMULATOR )) && (( ! ANDROID_EMULATOR_WIPED )); then
      combo_args+=(--wipe-emulator)
      ANDROID_EMULATOR_WIPED=1
    fi
    if "$SCRIPT_DIR/run-local.sh" --platform="$platform" --sdk="$sdk" ${combo_args[@]+"${combo_args[@]}"}; then
      RESULTS+=("PASS  ${label}")
    else
      RESULTS+=("FAIL  ${label}")
      FAILED=$((FAILED + 1))
      if (( BAIL )); then
        BAILED=1
        BAIL_OUT=1
        warn "Bailing out after first failure (--bail)"
        break
      fi
    fi
  done
  (( BAIL_OUT )) && break
done

echo ""
echo -e "${BOLD}━━━ Summary ━━━${NC}"
for line in "${RESULTS[@]}"; do
  if [[ "$line" == PASS* ]]; then
    echo -e "  ${GREEN}${line}${NC}"
  elif [[ "$line" == SKIP* ]]; then
    echo -e "  ${YELLOW}${line}${NC}"
  else
    echo -e "  ${RED}${line}${NC}"
  fi
done

if (( FAILED > 0 )); then
  echo ""
  if (( BAILED )); then
    error "${FAILED} combo(s) failed (bailed out after first failure)"
  else
    error "${FAILED} combo(s) failed"
  fi
  exit 1
fi

echo ""
if (( SKIPPED > 0 )); then
  info "No combos failed"
else
  info "All combos passed"
fi

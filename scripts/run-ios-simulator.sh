#!/usr/bin/env bash
set -euo pipefail

_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="${ACTUALIST_PROJECT:-Actualist.xcodeproj}"
SCHEME="${ACTUALIST_SCHEME:-Actualist}"

case "$SCHEME" in
  Actualist)
    DEFAULT_CONFIGURATION=Debug
    EXPECTED_BUNDLE_ID=com.sporez.actualist
    ;;
  "Actualist Dev")
    DEFAULT_CONFIGURATION=Dev
    EXPECTED_BUNDLE_ID=com.sporez.actualist.dev
    ;;
  *)
    echo "error: ACTUALIST_SCHEME must be Actualist or Actualist Dev" >&2
    exit 2
    ;;
esac

if [[ -n "${ACTUALIST_BUNDLE_ID+x}" && "$ACTUALIST_BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ]]; then
  echo "error: ACTUALIST_BUNDLE_ID contradicts the identity selected by ACTUALIST_SCHEME" >&2
  exit 2
fi
: "${ACTUALIST_BUNDLE_ID:=$EXPECTED_BUNDLE_ID}"

# shellcheck source=lib/load-destinations.sh
source "$_script_dir/lib/load-destinations.sh"

CONFIGURATION="${ACTUALIST_CONFIGURATION:-$DEFAULT_CONFIGURATION}"
SIMULATOR_NAME="${ACTUALIST_SIMULATOR_NAME:-iPhone 17 Pro}"
BUNDLE_ID="${ACTUALIST_BUNDLE_ID:-}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-.derivedData}"
SCREENSHOT_DIR="${ACTUALIST_SCREENSHOT_DIR:-.artifacts/screenshots}"
BOOT_IF_NEEDED=0
CAPTURE_SCREENSHOT=0
LAUNCH_APP=1
RESET_APP=0
REVIEW_PROMPT_NOW=0
ENTER_DEMO=0
TRACKING_DEMO=0
SCREEN_NAME=""
LAUNCH_WAIT_SECONDS="${ACTUALIST_LAUNCH_WAIT_SECONDS:-}"

APP_PATH="${DERIVED_DATA_PATH}/Build/Products/${CONFIGURATION}-iphonesimulator/Actualist.app"

usage() {
  cat <<'EOF'
Usage: scripts/run-ios-simulator.sh [options]

Build, install into the UDID-pinned simulator, and launch the app.

Options:
  --boot              Boot the pinned simulator if none is booted.
  --tracking-demo     Launch the synthetic tracking demo (onboarding only).
  --demo              Launch into the bundled demo budget (onboarding only).
  --screen PATH       Open a screen after launch. Slash paths are allowed
                      (settings/appearance). Unique settings pages also work
                      as shorthand (appearance, privacy, connection).
  --reset             Uninstall first so demo starts from a clean onboarding.
  --screenshot        Capture a screenshot after the settle delay.
  --settle SECONDS    Wait after launch before screenshot (default 3, 5 with --demo).
  --review-prompt-now Ask for an App Store rating after every successful
                      budgeting action, skipping the usage rules.
  --no-launch         Build and install without launching.
  -h, --help          Show this help.

Environment overrides:
  ACTUALIST_SCHEME (Actualist or Actualist Dev), ACTUALIST_PROJECT,
  ACTUALIST_CONFIGURATION, ACTUALIST_SIMULATOR_ID, ACTUALIST_SIMULATOR_NAME,
  ACTUALIST_SIMULATOR_DEVICE_TYPE, ACTUALIST_SIMULATOR_RUNTIME (see lib/simulator.sh),
  ACTUALIST_BUNDLE_ID, ACTUALIST_SCREENSHOT_DIR, ACTUALIST_LAUNCH_WAIT_SECONDS,
  DERIVED_DATA_PATH (shared with scripts/test.sh)
The old unprefixed names (SCHEME, CONFIGURATION, BUNDLE_ID, SIMULATOR_ID, ...)
are no longer read.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --boot)
      BOOT_IF_NEEDED=1
      ;;
    --tracking-demo)
      ENTER_DEMO=1
      TRACKING_DEMO=1
      ;;
    --demo)
      ENTER_DEMO=1
      ;;
    --screen)
      SCREEN_NAME="${2:-}"
      [[ -n "$SCREEN_NAME" ]] || { echo "error: --screen requires a name" >&2; exit 2; }
      shift
      ;;
    --reset)
      RESET_APP=1
      ;;
    --screenshot)
      CAPTURE_SCREENSHOT=1
      ;;
    --settle)
      LAUNCH_WAIT_SECONDS="${2:-}"
      [[ -n "$LAUNCH_WAIT_SECONDS" ]] || { echo "error: --settle requires seconds" >&2; exit 2; }
      shift
      ;;
    --review-prompt-now)
      REVIEW_PROMPT_NOW=1
      ;;
    --no-launch)
      LAUNCH_APP=0
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "$SCHEME:$CONFIGURATION" in
  Actualist:Debug|Actualist:Release|"Actualist Dev:Dev") ;;
  *)
    echo "error: CONFIGURATION '$CONFIGURATION' contradicts ACTUALIST_SCHEME '$SCHEME'" >&2
    exit 2
    ;;
esac

if [[ "$ACTUALIST_BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ]]; then
  echo "error: ACTUALIST_BUNDLE_ID '$ACTUALIST_BUNDLE_ID' contradicts ACTUALIST_SCHEME '$SCHEME'" >&2
  exit 2
fi
if [[ "$BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ]]; then
  echo "error: bundle identifier '$BUNDLE_ID' contradicts ACTUALIST_SCHEME '$SCHEME'" >&2
  exit 2
fi

# shellcheck source=lib/simulator.sh
source "$_script_dir/lib/simulator.sh"
actualist_resolve_simulator || exit 2
SIMULATOR_ID="$ACTUALIST_SIMULATOR_ID"
DESTINATION="platform=iOS Simulator,id=${SIMULATOR_ID}"

if [[ -z "$LAUNCH_WAIT_SECONDS" ]]; then
  if [[ "$ENTER_DEMO" == "1" ]]; then
    LAUNCH_WAIT_SECONDS=5
  else
    LAUNCH_WAIT_SECONDS=3
  fi
fi

echo "Building ${SCHEME} for ${DESTINATION}"
xcodebuild \
  -project "${PROJECT}" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination "${DESTINATION}" \
  -derivedDataPath "${DERIVED_DATA_PATH}" \
  build

if [[ ! -f "$APP_PATH/Info.plist" ]]; then
  echo "error: built app Info.plist not found at $APP_PATH/Info.plist" >&2
  exit 1
fi
if ! COMPILED_BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw -o - "$APP_PATH/Info.plist" 2>/dev/null)"; then
  echo "error: could not read the built app bundle identifier" >&2
  exit 1
fi
if [[ "$COMPILED_BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ]]; then
  echo "error: built app identifier '$COMPILED_BUNDLE_ID' does not match '$EXPECTED_BUNDLE_ID'; refusing to uninstall or install" >&2
  exit 1
fi

if ! xcrun simctl list devices booted | grep -Fq "${SIMULATOR_ID}"; then
  if [[ "${BOOT_IF_NEEDED}" == "1" ]]; then
    echo "Booting ${SIMULATOR_NAME} (${SIMULATOR_ID})"
    xcrun simctl boot "${SIMULATOR_ID}" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "${SIMULATOR_ID}" -b
  else
    echo "The pinned simulator is not booted. Start it in Simulator, or rerun with --boot." >&2
    exit 1
  fi
fi

if [[ "${RESET_APP}" == "1" ]]; then
  echo "Uninstalling ${BUNDLE_ID}"
  xcrun simctl uninstall "${SIMULATOR_ID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
fi

echo "Installing ${APP_PATH}"
xcrun simctl install "${SIMULATOR_ID}" "${APP_PATH}"

if [[ "${LAUNCH_APP}" == "1" ]]; then
  xcrun simctl terminate "${SIMULATOR_ID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
  launch_args=()
  if [[ "${ENTER_DEMO}" == "1" ]]; then
    if [[ "$TRACKING_DEMO" == "1" ]]; then
      launch_args+=(-actualist-tracking-demo)
    else
      launch_args+=(-actualist-demo)
    fi
  fi
  if [[ -n "${SCREEN_NAME}" ]]; then
    launch_args+=(-actualist-screen "${SCREEN_NAME}")
  fi
  if [[ "${REVIEW_PROMPT_NOW}" == "1" ]]; then
    launch_args+=(-actualist-review-prompt-now)
  fi
  echo "Launching ${BUNDLE_ID} ${launch_args[*]:-}"
  xcrun simctl launch "${SIMULATOR_ID}" "${BUNDLE_ID}" "${launch_args[@]+"${launch_args[@]}"}"
fi

if [[ "${CAPTURE_SCREENSHOT}" == "1" ]]; then
  mkdir -p "${SCREENSHOT_DIR}"
  sleep "${LAUNCH_WAIT_SECONDS}"
  screen_slug="${SCREEN_NAME:-app}"
  screen_slug="${screen_slug//\//-}"
  SCREENSHOT_PATH="${SCREENSHOT_DIR}/actualist-${screen_slug}-$(date +%Y%m%d-%H%M%S).png"
  echo "Capturing ${SCREENSHOT_PATH}"
  xcrun simctl io "${SIMULATOR_ID}" screenshot "${SCREENSHOT_PATH}"
  echo "Done: ${SCREENSHOT_PATH}"
else
  echo "Done."
fi

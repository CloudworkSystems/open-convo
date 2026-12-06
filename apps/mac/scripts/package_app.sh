#!/usr/bin/env bash
# Build and assemble "True Convo.app" in dist/.
#
#   scripts/package_app.sh                  build dist/True Convo.app (ad-hoc signed)
#   scripts/package_app.sh --install        also swap it into ~/Applications
#   scripts/package_app.sh --test-identity  build dist/True Convo Test.app instead
#
# Test copy (--test-identity): "True Convo Test.app", bundle id
# com.trueconvo.voice-cursor.test, program "True Convo Test", Services entry
# "Correct With True Convo Test" on port "True Convo Test". The app reads that
# bundle id and keeps its own settings, Keychain items, archive
# (~/.tca-dictate-test) and Desk folder, so it can sit next to the real app in
# the same macOS account. Only the copied Info.plist in dist is changed, never
# Packaging/Info.plist, and the names are read back before signing. It is
# always ad-hoc signed and never installed, quit or opened by this script: it
# refuses --install and TRUE_CONVO_SIGN_IDENTITY, and it deletes and replaces
# only dist/True Convo Test.app. If it stops for any reason after it starts
# making that app and before signing it, it removes the half-made app (and
# nothing else). Without the option, nothing here changes.
#
# The test copy also carries the participant supervisor helper, still
# inactive (contract section 11): it is built in its own scratch folder,
# .build/test-identity (git-ignored), separate from the release build's
# .build/release; it refuses unless the whole checkout is clean (git status
# --porcelain --untracked-files=all, whatever git's own settings say, and no
# tracked file marked assume-unchanged or skip-worktree; ignored files are
# excluded) and records that commit as TCSourceCommit in the copied
# Info.plist; it copies ParticipantSupervisor into Contents/MacOS (0755); the
# bundle may hold no other program file (Mach-O) and no link; it signs the
# helper ad hoc with the identifier
# com.trueconvo.voice-cursor.test.participant-supervisor, then the app
# without --deep (which would re-sign the helper and drop that identifier),
# and checks both signatures and both identifiers (a failing codesign -dv
# read-back counts as a failed check). If signing or a check fails, the
# signed app is removed too.
#
# Desk window (invented data): set TRUE_CONVO_WITH_DESK=1 to bundle the Desk,
# built offline from this checkout's clean apps/desk (it refuses local
# changes, untracked files or a missing node_modules, and never fetches
# anything). The build writes only into a fresh private temporary folder made
# by this script; apps/desk or an old apps/desk/native-dist that is a symbolic
# link, or not a plain folder of this user's, is refused before anything is
# built. Without it the app has no Desk and its menu item says so. To try it
# next to the real app, add --test-identity.
#
# Desk install (step 1, PR 4; the owner approved replacing today's True Convo
# with the Desk build on October 12): a Desk build may be installed with
# --install or signed with TRUE_CONVO_SIGN_IDENTITY. Such a build must come
# from a reviewed commit: the whole checkout must be clean (the same check as
# the test copy) before anything is built and again right before signing, at
# the same commit, which the app records as TCSourceCommit. Otherwise it
# refuses and nothing is signed or installed. Running it is the owner's call
# each time; this script never runs on its own.
#
# Every build (with or without the Desk) deletes the old app in dist/ and
# assembles the new one there, so dist, and the app folders it replaces, must
# be plain folders of this user's (or not there yet), never links. Otherwise
# it refuses before anything is built: a dist link would send the delete and
# the new build to wherever the link points, such as ~/Applications.
#
# Signing: ad-hoc by default. To sign a copy that stays on this Mac with a
# Developer ID, set TRUE_CONVO_SIGN_IDENTITY to the certificate's SHA-1
# fingerprint (see `security find-identity -v -p codesigning`). Choosing by
# fingerprint matters because two certificates on this Mac share one name.
# This script never notarizes, uploads, or publishes anything.
#
# Updater (docs/plans/app-self-update.md): every app, the test copy included,
# carries Sparkle.framework from the build folder in Contents/Frameworks,
# copied with its links intact (ditto), without its build-only headers and
# module map. The bundle check allows only Sparkle's own programs and its
# versioned-framework links, each relative and pointing inside the framework;
# every other program file or link is refused. Signing goes inside out, never
# with --deep: Sparkle's XPC services, Autoupdate and Updater.app, then the
# framework, then (test copy) the helper, then the app. Ad hoc builds sign
# with --timestamp=none and no hardened runtime. A Developer ID build signs
# every program with a secure timestamp (--timestamp) and the hardened
# runtime (--options runtime), the app with Packaging/TrueConvo.entitlements.
# The real app's updater stays off unless TRUE_CONVO_FEED_URL (an https://
# address) and TRUE_CONVO_UPDATE_PUBLIC_KEY (the public half of the update
# key, never the private one) are both set; they become SUFeedURL and
# SUPublicEDKey in the copied Info.plist. The test copy refuses both and has
# its updater off (no SUFeedURL, SUEnableAutomaticChecks false).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="True Convo"
EXECUTABLE_NAME="True Convo"
BUNDLE_ID="com.trueconvo.voice-cursor"
# The test copy's names. They must match AppIdentity.test in
# Sources/TrueConvoIdentity (a unit test checks these lines).
TEST_APP_NAME="True Convo Test"
TEST_EXECUTABLE_NAME="True Convo Test"
TEST_BUNDLE_ID="com.trueconvo.voice-cursor.test"
TEST_SERVICES_MENU_ITEM="Correct With True Convo Test"
TEST_SERVICES_PORT_NAME="True Convo Test"
# The test copy's own build folder (inside the git-ignored .build) and its
# participant supervisor helper.
TEST_BUILD_DIR="${ROOT_DIR}/.build/test-identity"
SUPERVISOR_NAME="ParticipantSupervisor"
TEST_SUPERVISOR_IDENTIFIER="com.trueconvo.voice-cursor.test.participant-supervisor"
APP_DIR="${ROOT_DIR}/dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
INFO_PLIST="${ROOT_DIR}/Packaging/Info.plist"
BINARY_SRC="${ROOT_DIR}/.build/release/VoiceCursorMac"
ICONSET_DIR="${ROOT_DIR}/Packaging/AppIcon.iconset"
ICON_SRC="${ROOT_DIR}/Packaging/AppIcon.icns"
TRUE_CONVO_ICON_SRC="${ROOT_DIR}/Packaging/TrueConvoIcon.png"
SIGN_IDENTITY="${TRUE_CONVO_SIGN_IDENTITY:--}"
INSTALL_DIR="${TRUE_CONVO_INSTALL_DIR:-${HOME}/Applications}"
DESK_DIR="$(cd "${ROOT_DIR}/.." && pwd -P)/desk"
DESK_MANIFEST_TOOL="${ROOT_DIR}/.build/release/DeskBundleManifest"
WITH_DESK="${TRUE_CONVO_WITH_DESK:-0}"
SPARKLE_SRC="${ROOT_DIR}/.build/release/Sparkle.framework"
ENTITLEMENTS="${ROOT_DIR}/Packaging/TrueConvo.entitlements"
FEED_URL="${TRUE_CONVO_FEED_URL:-}"
UPDATE_PUBLIC_KEY="${TRUE_CONVO_UPDATE_PUBLIC_KEY:-}"

INSTALL=0
TEST_IDENTITY=0
for arg in "$@"; do
  case "${arg}" in
    --install) INSTALL=1 ;;
    --test-identity) TEST_IDENTITY=1 ;;
    *) echo "Unknown option: ${arg}" >&2; exit 2 ;;
  esac
done

if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  if [[ "${INSTALL}" -eq 1 ]]; then
    echo "Test copy: --test-identity never installs. This script would quit and move apps in ~/Applications; it never does that for the test copy. Nothing was built or changed." >&2
    exit 2
  fi
  if [[ "${SIGN_IDENTITY}" != "-" ]]; then
    echo "Test copy: --test-identity is always ad-hoc signed; run it without TRUE_CONVO_SIGN_IDENTITY. Nothing was built or changed." >&2
    exit 2
  fi
  if [[ -n "${FEED_URL}" || -n "${UPDATE_PUBLIC_KEY}" ]]; then
    echo "Test copy: --test-identity never checks for updates; run it without TRUE_CONVO_FEED_URL and TRUE_CONVO_UPDATE_PUBLIC_KEY. Nothing was built or changed." >&2
    exit 2
  fi
  APP_NAME="${TEST_APP_NAME}"
  EXECUTABLE_NAME="${TEST_EXECUTABLE_NAME}"
  BUNDLE_ID="${TEST_BUNDLE_ID}"
  APP_DIR="${ROOT_DIR}/dist/${APP_NAME}.app"
  CONTENTS_DIR="${APP_DIR}/Contents"
  MACOS_DIR="${CONTENTS_DIR}/MacOS"
  RESOURCES_DIR="${CONTENTS_DIR}/Resources"
  BINARY_SRC="${TEST_BUILD_DIR}/release/VoiceCursorMac"
  DESK_MANIFEST_TOOL="${TEST_BUILD_DIR}/release/DeskBundleManifest"
  SUPERVISOR_SRC="${TEST_BUILD_DIR}/release/${SUPERVISOR_NAME}"
  SPARKLE_SRC="${TEST_BUILD_DIR}/release/Sparkle.framework"
fi
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
SPARKLE_DIR="${FRAMEWORKS_DIR}/Sparkle.framework"
SPARKLE_VERSION_DIR="${SPARKLE_DIR}/Versions/B"
# Sparkle's programs, relative to the app: the only program files allowed
# outside Contents/MacOS.
SPARKLE_PROGRAMS=(
  "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
  "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
  "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater"
  "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"
  "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"
)
# Sparkle's versioned-framework links, relative to the app, each with the one
# relative target it may have. Every other link is refused.
SPARKLE_LINKS=(
  "Contents/Frameworks/Sparkle.framework/Versions/Current=B"
  "Contents/Frameworks/Sparkle.framework/Sparkle=Versions/Current/Sparkle"
  "Contents/Frameworks/Sparkle.framework/Resources=Versions/Current/Resources"
  "Contents/Frameworks/Sparkle.framework/XPCServices=Versions/Current/XPCServices"
  "Contents/Frameworks/Sparkle.framework/Autoupdate=Versions/Current/Autoupdate"
  "Contents/Frameworks/Sparkle.framework/Updater.app=Versions/Current/Updater.app"
)

# The updater's feed address and public key: both or neither, an https://
# address with a host and no user name, and a key that looks like Sparkle's
# public EdDSA key (44 characters of base64).
if [[ -n "${FEED_URL}" || -n "${UPDATE_PUBLIC_KEY}" ]]; then
  if [[ -z "${FEED_URL}" || -z "${UPDATE_PUBLIC_KEY}" ]]; then
    echo "Updater: set both TRUE_CONVO_FEED_URL and TRUE_CONVO_UPDATE_PUBLIC_KEY, or neither. Nothing was built or changed." >&2
    exit 2
  fi
  if [[ ! "${FEED_URL}" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[^[:space:]]*)?$ ]]; then
    echo "Updater: TRUE_CONVO_FEED_URL must be an https:// address; refusing to build an app that checks for updates over anything else. Nothing was built or changed." >&2
    exit 2
  fi
  if [[ ! "${UPDATE_PUBLIC_KEY}" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo "Updater: TRUE_CONVO_UPDATE_PUBLIC_KEY must be the public update key (44 characters, from Sparkle's generate_keys). Nothing was built or changed." >&2
    exit 2
  fi
fi

# A Desk build that leaves dist: installed, or signed with a Developer ID.
DESK_INSTALL=0
if [[ "${WITH_DESK}" == "1" && "${TEST_IDENTITY}" -eq 0 ]] && [[ "${INSTALL}" -eq 1 || "${SIGN_IDENTITY}" != "-" ]]; then
  DESK_INSTALL=1
fi

# Refuses (exit 1) unless the path is absent or a plain folder of this user's.
# A link is refused even if it points at a folder: nothing is built, deleted or
# written through a link. Arguments: message prefix, path, name to show.
refuse_unless_plain_folder() {
  local prefix="$1" path="$2" name="$3"
  if [[ -L "${path}" ]]; then
    echo "${prefix}${name} is a symbolic link; refusing to build through it. Nothing was built or changed." >&2
    exit 1
  fi
  if [[ -e "${path}" ]] && { [[ ! -d "${path}" ]] || [[ "$(stat -f %u "${path}")" != "$(id -u)" ]]; }; then
    echo "${prefix}${name} is not a plain folder of yours; refusing to build. Nothing was built or changed." >&2
    exit 1
  fi
}

# Checks where the app is assembled, before anything is built and again right
# before the old app is deleted: dist and the app folders it replaces. The
# test copy replaces only dist/True Convo Test.app.
output_preflight() {
  local name
  refuse_unless_plain_folder "" "${ROOT_DIR}/dist" "dist"
  if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
    refuse_unless_plain_folder "" "${APP_DIR}" "dist/${APP_NAME}.app"
    return
  fi
  for name in "${APP_NAME}.app" "Convo Cursor.app" "Voice Cursor.app"; do
    refuse_unless_plain_folder "" "${ROOT_DIR}/dist/${name}" "dist/${name}"
  done
}

# Test copy only: gives the copied Info.plist the test copy's names. The
# permission prompts name "True Convo Test" too, so they can be told apart.
apply_test_identity_plist() {
  local plist="$1" key value
  plutil -replace CFBundleIdentifier -string "${TEST_BUNDLE_ID}" "${plist}"
  plutil -replace CFBundleName -string "${TEST_APP_NAME}" "${plist}"
  plutil -replace CFBundleDisplayName -string "${TEST_APP_NAME}" "${plist}"
  plutil -replace CFBundleExecutable -string "${TEST_EXECUTABLE_NAME}" "${plist}"
  plutil -replace NSServices.0.NSMenuItem.default -string "${TEST_SERVICES_MENU_ITEM}" "${plist}"
  plutil -replace NSServices.0.NSPortName -string "${TEST_SERVICES_PORT_NAME}" "${plist}"
  for key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSCalendarsFullAccessUsageDescription NSCalendarsUsageDescription; do
    if ! value="$(plutil -extract "${key}" raw -o - "${plist}" 2>/dev/null)"; then
      rm -rf "${APP_DIR}"
      echo "Test copy: ${key} is missing from Info.plist. Removed dist/${APP_NAME}.app; nothing was signed." >&2
      exit 1
    fi
    plutil -replace "${key}" -string "${value/#True Convo /${TEST_APP_NAME} }" "${plist}"
  done
  plutil -remove SUFeedURL "${plist}" >/dev/null 2>&1 || true
  plutil -remove SUPublicEDKey "${plist}" >/dev/null 2>&1 || true
  plutil -insert SUEnableAutomaticChecks -bool NO "${plist}"
  plutil -insert TCSourceCommit -string "${SOURCE_COMMIT}" "${plist}"
}

# Test copy only: reads every name back, and checks that every permission
# prompt starts with "True Convo Test ". A test-named app carrying the real
# bundle id would share the real app's settings, keys and archive, so any
# mismatch removes dist/True Convo Test.app and stops (exit 1).
verify_test_identity_plist() {
  local plist="$1" pair key expected actual
  for key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSCalendarsFullAccessUsageDescription NSCalendarsUsageDescription; do
    actual="$(plutil -extract "${key}" raw -o - "${plist}" 2>/dev/null || true)"
    if [[ "${actual}" != "${TEST_APP_NAME} "* ]]; then
      rm -rf "${APP_DIR}"
      echo "Test copy: ${key} does not start with \"${TEST_APP_NAME} \". Removed dist/${APP_NAME}.app; nothing was signed." >&2
      exit 1
    fi
  done
  for pair in \
    "CFBundleIdentifier=${TEST_BUNDLE_ID}" \
    "CFBundleName=${TEST_APP_NAME}" \
    "CFBundleDisplayName=${TEST_APP_NAME}" \
    "CFBundleExecutable=${TEST_EXECUTABLE_NAME}" \
    "NSServices.0.NSMenuItem.default=${TEST_SERVICES_MENU_ITEM}" \
    "NSServices.0.NSPortName=${TEST_SERVICES_PORT_NAME}" \
    "TCSourceCommit=${SOURCE_COMMIT}"; do
    key="${pair%%=*}"
    expected="${pair#*=}"
    actual="$(plutil -extract "${key}" raw -o - "${plist}" 2>/dev/null || true)"
    if [[ "${actual}" != "${expected}" ]]; then
      rm -rf "${APP_DIR}"
      echo "Test copy: ${key} reads \"${actual}\", not \"${expected}\". Removed dist/${APP_NAME}.app; nothing was signed." >&2
      exit 1
    fi
  done
  # Its updater is off: no feed address, no update key, no automatic checks.
  for key in SUFeedURL SUPublicEDKey; do
    if plutil -extract "${key}" raw -o - "${plist}" >/dev/null 2>&1; then
      rm -rf "${APP_DIR}"
      echo "Test copy: ${key} is set; the test copy never checks for updates. Removed dist/${APP_NAME}.app; nothing was signed." >&2
      exit 1
    fi
  done
  if [[ "$(plutil -extract SUEnableAutomaticChecks raw -o - "${plist}" 2>/dev/null || true)" != "false" ]]; then
    rm -rf "${APP_DIR}"
    echo "Test copy: SUEnableAutomaticChecks is not false. Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
  if [[ ! -x "${MACOS_DIR}/${TEST_EXECUTABLE_NAME}" ]]; then
    rm -rf "${APP_DIR}"
    echo "Test copy: Contents/MacOS/${TEST_EXECUTABLE_NAME} is missing. Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
}

# Test copy only: the exit trap from the moment this run starts making
# dist/True Convo Test.app until it is about to be signed. If the script stops
# in between, for any reason (a failing plutil, cp or Desk step), it removes
# that half-made app and nothing else, so no test-named app with the real
# app's Info.plist is left behind. A Desk build's temporary folder, when there
# is one, is removed as before. From signing until every signature and
# identifier check has passed, a failure removes the signed app the same way,
# so no test copy whose helper failed a check is left behind.
TEST_COPY_UNSIGNED=0
TEST_COPY_SIGNING=0
remove_unsigned_test_copy() {
  local status=$?
  if [[ "${status}" -ne 0 ]] && [[ -e "${APP_DIR}" || -L "${APP_DIR}" ]]; then
    if [[ "${TEST_COPY_UNSIGNED}" -eq 1 ]]; then
      rm -rf "${APP_DIR}"
      echo "Test copy: packaging stopped before signing (exit ${status}). Removed dist/${APP_NAME}.app; nothing was signed." >&2
    elif [[ "${TEST_COPY_SIGNING}" -eq 1 ]]; then
      rm -rf "${APP_DIR}"
      echo "Test copy: packaging stopped while signing or checking the signatures (exit ${status}). Removed dist/${APP_NAME}.app." >&2
    fi
  fi
}

# The test copy and a Desk install, before anything is built and again right
# before signing: the whole checkout must be clean and still at the same
# commit, so TCSourceCommit names the tracked source that was built. Untracked files are
# always listed (--untracked-files=all overrides a status.showUntrackedFiles
# setting), and a tracked file git is told to treat as unchanged
# (assume-unchanged or skip-worktree, which hide its local changes from git
# status) is refused too. Ignored files, such as .build, dist and
# apps/desk/node_modules, are not checked, so the commit does not cover them.
# Arguments: the message prefix ("Test copy: " or "Desk install: "), then what
# to say after the refusal.
SOURCE_COMMIT=""
test_copy_source_check() { source_check "Test copy: " "$1"; }
source_check() {
  local prefix="$1" after="$2" changes listed hidden commit
  if ! changes="$(git --no-optional-locks -C "${ROOT_DIR}" status --porcelain --untracked-files=all --ignore-submodules=none)" \
    || ! listed="$(git --no-optional-locks -C "${ROOT_DIR}" ls-files -v -- ':/')" \
    || ! commit="$(git --no-optional-locks -C "${ROOT_DIR}" rev-parse --verify HEAD)" || [[ -z "${commit}" ]]; then
    echo "${prefix}could not read this checkout's git status; refusing to package. ${after}" >&2
    exit 1
  fi
  if [[ -n "${changes}" ]]; then
    echo "${prefix}the checkout has local changes or untracked files; refusing to package them. Save or set them aside first. ${after}" >&2
    exit 1
  fi
  # git ls-files -v: a lowercase tag is assume-unchanged, S is skip-worktree.
  hidden="$(printf '%s\n' "${listed}" | grep -E '^([a-z]|S) ' || true)"
  if [[ -n "${hidden}" ]]; then
    echo "${prefix}git is told to treat some tracked files as unchanged (assume-unchanged or skip-worktree), so their local changes would not show; refusing to package. Clear those marks first. ${after}" >&2
    exit 1
  fi
  if [[ -n "${SOURCE_COMMIT}" && "${commit}" != "${SOURCE_COMMIT}" ]]; then
    echo "${prefix}the checkout moved from ${SOURCE_COMMIT} to ${commit} while packaging; refusing. ${after}" >&2
    exit 1
  fi
  SOURCE_COMMIT="${commit}"
}

# Test copy only: copies the release ParticipantSupervisor from the test
# copy's build folder into Contents/MacOS (0755).
copy_test_copy_supervisor() {
  if [[ -L "${SUPERVISOR_SRC}" || ! -f "${SUPERVISOR_SRC}" || ! -x "${SUPERVISOR_SRC}" ]]; then
    rm -rf "${APP_DIR}"
    echo "Test copy: ${SUPERVISOR_NAME} is missing from .build/test-identity/release (or is not a plain program file). Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
  cp "${SUPERVISOR_SRC}" "${MACOS_DIR}/${SUPERVISOR_NAME}"
  chmod 755 "${MACOS_DIR}/${SUPERVISOR_NAME}"
}

# Right before signing, for every app: Contents/MacOS holds exactly the
# program (and, in the test copy, ParticipantSupervisor, which the real app
# doesn't carry until it uses it: docs/desk-native-participant-contract.md,
# section 11, "Packaging"); Sparkle's programs
# are all there; the only links are Sparkle's own versioned-framework links,
# each with its one relative target; and no other file anywhere in the app is
# a program file (Mach-O, by its first four bytes). Test-only products
# (ParticipantFakeCLI, ParticipantTestHost, ParticipantPausingSupervisor,
# ParticipantAvailabilityProbe), the DeskBundleManifest packaging tool or any
# other program are refused. A refusal removes the unsigned app.
check_bundle_programs() {
  local prefix="" found expected path relative magic link pair target allowed listed
  local programs=("Contents/MacOS/${EXECUTABLE_NAME}")
  expected="${EXECUTABLE_NAME}"
  if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
    prefix="Test copy: "
    programs+=("Contents/MacOS/${SUPERVISOR_NAME}")
    expected="$(printf '%s\n' "${TEST_EXECUTABLE_NAME}" "${SUPERVISOR_NAME}")"
  fi
  programs+=("${SPARKLE_PROGRAMS[@]}")
  found="$(cd "${MACOS_DIR}" && ls -A | LC_ALL=C sort | tr '\n' '|')"
  expected="$(printf '%s\n' "${expected}" | LC_ALL=C sort | tr '\n' '|')"
  if [[ "${found}" != "${expected}" ]]; then
    rm -rf "${APP_DIR}"
    echo "${prefix}Contents/MacOS holds \"${found}\", not exactly \"${expected}\". Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
  for relative in "${SPARKLE_PROGRAMS[@]}"; do
    if [[ -L "${APP_DIR}/${relative}" || ! -f "${APP_DIR}/${relative}" ]]; then
      rm -rf "${APP_DIR}"
      echo "${prefix}${relative} is missing; Sparkle.framework must be whole. Removed dist/${APP_NAME}.app; nothing was signed." >&2
      exit 1
    fi
  done
  while IFS= read -r -d '' link; do
    relative="${link#"${APP_DIR}/"}"
    target="$(readlink "${link}")"
    allowed=0
    for pair in "${SPARKLE_LINKS[@]}"; do
      if [[ "${relative}" == "${pair%%=*}" && "${target}" == "${pair#*=}" ]]; then allowed=1; fi
    done
    if [[ "${allowed}" -ne 1 ]]; then
      rm -rf "${APP_DIR}"
      if [[ "${relative}" == Contents/Frameworks/Sparkle.framework/* ]]; then
        echo "${prefix}${relative} is a link to \"${target}\", not one of Sparkle's own relative links inside Sparkle.framework. Removed dist/${APP_NAME}.app; nothing was signed." >&2
      else
        echo "${prefix}the app holds a symbolic link (${relative}). Removed dist/${APP_NAME}.app; nothing was signed." >&2
      fi
      exit 1
    fi
  done < <(find "${APP_DIR}" -type l -print0)
  while IFS= read -r -d '' path; do
    magic="$(head -c 4 "${path}" | od -An -tx1 | tr -d ' \n')"
    case "${magic}" in
      feedface|cefaedfe|feedfacf|cffaedfe|cafebabe|bebafeca|cafebabf|bfbafeca)
        relative="${path#"${APP_DIR}/"}"
        allowed=0
        for listed in "${programs[@]}"; do
          [[ "${relative}" == "${listed}" ]] && allowed=1
        done
        if [[ "${allowed}" -ne 1 ]]; then
          rm -rf "${APP_DIR}"
          if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
            echo "Test copy: ${relative} is a program file (Mach-O); the test copy may hold only Contents/MacOS/${TEST_EXECUTABLE_NAME}, Contents/MacOS/${SUPERVISOR_NAME} and Sparkle's programs. Removed dist/${APP_NAME}.app; nothing was signed." >&2
          else
            echo "${relative} is a program file (Mach-O); the app may hold only Contents/MacOS/${EXECUTABLE_NAME} and Sparkle's programs. Removed dist/${APP_NAME}.app; nothing was signed." >&2
          fi
          exit 1
        fi
        ;;
    esac
  done < <(find "${APP_DIR}" -type f -print0)
}

# Every app: copies Sparkle.framework from the build folder into
# Contents/Frameworks with its links intact (ditto never follows them), drops
# its build-only headers and module map, and gives the program the rpath
# @executable_path/../Frameworks so it finds the framework at launch.
embed_sparkle() {
  local prefix="" part
  [[ "${TEST_IDENTITY}" -eq 1 ]] && prefix="Test copy: "
  if [[ -L "${SPARKLE_SRC}" || ! -d "${SPARKLE_SRC}" ]]; then
    rm -rf "${APP_DIR}"
    echo "${prefix}Sparkle.framework is missing from the build folder (or is a link). Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
  mkdir -p "${FRAMEWORKS_DIR}"
  ditto --noqtn "${SPARKLE_SRC}" "${SPARKLE_DIR}"
  for part in Headers PrivateHeaders Modules; do
    rm -rf "${SPARKLE_DIR:?}/${part}" "${SPARKLE_VERSION_DIR:?}/${part}"
  done
  local program="${MACOS_DIR}/${EXECUTABLE_NAME}" rpaths rpath
  rpaths="$(otool -l "${program}" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p')"
  # SwiftPM adds this checkout's own build folder as a search path; it means
  # nothing on another Mac and names this Mac's folders, so it goes.
  while IFS= read -r rpath; do
    if [[ -n "${rpath}" && "${rpath}" == "${ROOT_DIR}/"* ]]; then
      install_name_tool -delete_rpath "${rpath}" "${program}"
    fi
  done <<< "${rpaths}"
  if ! printf '%s\n' "${rpaths}" | grep -qxF "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${program}"
  fi
}

# Signs Sparkle inside out with the given codesign options: its XPC services,
# Autoupdate and Updater.app, then the framework. The Downloader keeps the
# entitlements Sparkle gave it.
sign_sparkle() {
  codesign "$@" "${SPARKLE_VERSION_DIR}/XPCServices/Installer.xpc"
  codesign "$@" --preserve-metadata=entitlements "${SPARKLE_VERSION_DIR}/XPCServices/Downloader.xpc"
  codesign "$@" "${SPARKLE_VERSION_DIR}/Autoupdate"
  codesign "$@" "${SPARKLE_VERSION_DIR}/Updater.app"
  codesign "$@" "${SPARKLE_DIR}"
}

# Test copy only: ad hoc signs the helper with its own identifier, then the
# app without --deep (--deep would re-sign the helper and replace that
# identifier), verifies both, and reads both identifiers back. A read-back
# whose codesign -dv fails is refused before its output is read, whatever it
# printed (Codex F2-M1): an Identifier line from a failed display is not
# evidence.
sign_test_copy() {
  local helper="${MACOS_DIR}/${SUPERVISOR_NAME}" pair path expected actual display status
  sign_sparkle --force --timestamp=none --sign -
  codesign --force --timestamp=none --sign - --identifier "${TEST_SUPERVISOR_IDENTIFIER}" "${helper}"
  codesign --force --timestamp=none --sign - "${APP_DIR}"
  codesign --verify --strict "${helper}"
  codesign --verify --deep --strict "${APP_DIR}"
  for pair in "${helper}=${TEST_SUPERVISOR_IDENTIFIER}" "${APP_DIR}=${TEST_BUNDLE_ID}"; do
    path="${pair%=*}"
    expected="${pair##*=}"
    status=0
    display="$(codesign -dv "${path}" 2>&1)" || status=$?
    if [[ "${status}" -ne 0 ]]; then
      echo "Test copy: could not read the signature of ${path#"${ROOT_DIR}/"} (codesign -dv exited ${status}); refusing." >&2
      exit 1
    fi
    actual="$(printf '%s\n' "${display}" | sed -n 's/^Identifier=//p')"
    if [[ "${actual}" != "${expected}" ]]; then
      echo "Test copy: ${path#"${ROOT_DIR}/"} is signed with identifier \"${actual}\", not \"${expected}\"." >&2
      exit 1
    fi
  done
  echo "Test copy: ${SUPERVISOR_NAME} signed ad hoc as ${TEST_SUPERVISOR_IDENTIFIER} (bundled, still inactive)."
}

# Checks the Desk source before anything is built, and again right before the
# Desk build. apps/desk and an old apps/desk/native-dist must be plain folders
# of this user's, never links: the build is never pointed through a link.
desk_preflight() {
  refuse_unless_plain_folder "Desk: " "${DESK_DIR}" "apps/desk"
  refuse_unless_plain_folder "Desk: " "${DESK_DIR}/native-dist" "apps/desk/native-dist"
  if [[ ! -d "${DESK_DIR}" ]]; then
    echo "Desk: apps/desk is missing; nothing to build." >&2
    exit 1
  fi
  if [[ -n "$(git -C "${DESK_DIR}" status --porcelain --untracked-files=all -- .)" ]]; then
    echo "Desk: apps/desk has local changes; refusing to bundle them. Save or set them aside first." >&2
    exit 1
  fi
  if [[ ! -d "${DESK_DIR}/node_modules" ]]; then
    echo "Desk: apps/desk/node_modules is missing. This script never fetches; installing it needs the network and the owner's OK." >&2
    exit 1
  fi
}

output_preflight
if [[ "${WITH_DESK}" == "1" ]]; then
  desk_preflight
fi
if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  # The build folder is never a link, so the build never writes elsewhere.
  refuse_unless_plain_folder "Test copy: " "${ROOT_DIR}/.build" ".build"
  refuse_unless_plain_folder "Test copy: " "${TEST_BUILD_DIR}" ".build/test-identity"
  test_copy_source_check "Nothing was built or changed."
fi
if [[ "${DESK_INSTALL}" -eq 1 ]]; then
  source_check "Desk install: " "Nothing was built, signed or installed."
fi

if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  if [[ ! "${SIGN_IDENTITY}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "TRUE_CONVO_SIGN_IDENTITY must be a 40-character SHA-1 fingerprint." >&2
    exit 2
  fi
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -i "${SIGN_IDENTITY}" | grep -q '"Developer ID Application:'; then
    echo "No valid Developer ID Application certificate with fingerprint ${SIGN_IDENTITY} on this Mac." >&2
    exit 2
  fi
fi

if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  echo "Test copy: building release binaries in .build/test-identity (low priority, 2 jobs)..."
  nice -n 10 swift build -c release -j 2 --package-path "${ROOT_DIR}" --scratch-path "${TEST_BUILD_DIR}"
else
  echo "Building release binary (low priority, 2 jobs)..."
  nice -n 10 swift build -c release -j 2 --package-path "${ROOT_DIR}"
fi

echo "Generating app icon..."
swift "${ROOT_DIR}/scripts/generate_app_icon.swift" "${ICONSET_DIR}" "${TRUE_CONVO_ICON_SRC}" >/dev/null
iconutil -c icns "${ICONSET_DIR}" -o "${ICON_SRC}"

echo "Assembling ${APP_DIR}..."
output_preflight
if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  rm -rf "${APP_DIR}"
  TEST_COPY_UNSIGNED=1
  trap remove_unsigned_test_copy EXIT
else
  rm -rf "${APP_DIR}" "${ROOT_DIR}/dist/Convo Cursor.app" "${ROOT_DIR}/dist/Voice Cursor.app"
fi
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BINARY_SRC}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"
cp "${ICON_SRC}" "${RESOURCES_DIR}/AppIcon.icns"
cp "${TRUE_CONVO_ICON_SRC}" "${RESOURCES_DIR}/TrueConvoIcon.png"
chmod 755 "${MACOS_DIR}/${EXECUTABLE_NAME}"
embed_sparkle
if [[ -n "${FEED_URL}" ]]; then
  plutil -insert SUFeedURL -string "${FEED_URL}" "${CONTENTS_DIR}/Info.plist"
  plutil -insert SUPublicEDKey -string "${UPDATE_PUBLIC_KEY}" "${CONTENTS_DIR}/Info.plist"
  if [[ "$(plutil -extract SUFeedURL raw -o - "${CONTENTS_DIR}/Info.plist")" != "${FEED_URL}" ]]; then
    rm -rf "${APP_DIR}"
    echo "Updater: SUFeedURL did not read back as set. Removed dist/${APP_NAME}.app; nothing was signed." >&2
    exit 1
  fi
  echo "Updater: on, feed ${FEED_URL}"
else
  [[ "${TEST_IDENTITY}" -eq 1 ]] || echo "Updater: off (no TRUE_CONVO_FEED_URL)"
fi
if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  copy_test_copy_supervisor
  echo "Test copy: setting bundle id ${TEST_BUNDLE_ID} and the name \"${TEST_APP_NAME}\" in the copied Info.plist..."
  apply_test_identity_plist "${CONTENTS_DIR}/Info.plist"
  verify_test_identity_plist "${CONTENTS_DIR}/Info.plist"
fi
plutil -lint "${CONTENTS_DIR}/Info.plist"

if [[ "${WITH_DESK}" == "1" ]]; then
  echo "Desk: building the invented-data Desk from apps/desk (offline)..."
  desk_preflight
  # A fresh private folder of this run's own, named explicitly to the build,
  # so the build never empties or writes into apps/desk/native-dist.
  DESK_TMP_ROOT="${TMPDIR:-/tmp}"
  DESK_BUILD_OUT="$(mktemp -d "${DESK_TMP_ROOT%/}/true-convo-desk-build.XXXXXXXX")"
  trap 'rm -rf "${DESK_BUILD_OUT}"' EXIT
  if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
    trap 'remove_unsigned_test_copy; rm -rf "${DESK_BUILD_OUT}"' EXIT
  fi
  chmod 700 "${DESK_BUILD_OUT}"
  (cd "${DESK_DIR}" && npm_config_offline=true npm run build:native-proof -- --outDir "${DESK_BUILD_OUT}")
  # The output folder itself (-mindepth 0) as well as everything in it.
  if [[ -L "${DESK_BUILD_OUT}" || ! -d "${DESK_BUILD_OUT}" || "$(stat -f %u "${DESK_BUILD_OUT}")" != "$(id -u)" ]] \
    || [[ -n "$(find "${DESK_BUILD_OUT}" -mindepth 0 \( -type l -o -name '.*' \) -print)" ]]; then
    echo "Desk: the build output is or holds a symbolic link or hidden file; refusing to bundle it." >&2
    exit 1
  fi
  ditto --norsrc --noextattr --noqtn "${DESK_BUILD_OUT}" "${RESOURCES_DIR}/Desk"
  "${DESK_MANIFEST_TOOL}" write "${RESOURCES_DIR}/Desk" "${RESOURCES_DIR}/desk-manifest.json"
  "${DESK_MANIFEST_TOOL}" --verify "${RESOURCES_DIR}/Desk" "${RESOURCES_DIR}/desk-manifest.json"
  DESK_COMMIT="$(git -C "${DESK_DIR}" rev-parse HEAD)"
  /usr/libexec/PlistBuddy -c "Add :TCDeskSourceCommit string ${DESK_COMMIT}" "${CONTENTS_DIR}/Info.plist"
  plutil -lint "${CONTENTS_DIR}/Info.plist"
  echo "Desk: included (source commit ${DESK_COMMIT})"
  if [[ "${DESK_INSTALL}" -eq 1 ]]; then
    /usr/libexec/PlistBuddy -c "Add :TCSourceCommit string ${SOURCE_COMMIT}" "${CONTENTS_DIR}/Info.plist"
    plutil -lint "${CONTENTS_DIR}/Info.plist"
    echo "Desk install: source commit ${SOURCE_COMMIT} (TCSourceCommit)."
  fi
else
  echo "Desk: not included"
fi

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  echo "Signing ad-hoc (this Mac only)..."
else
  echo "Signing for this Mac with Developer ID certificate ${SIGN_IDENTITY:0:8}..."
fi
if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  verify_test_identity_plist "${CONTENTS_DIR}/Info.plist"
  check_bundle_programs
  test_copy_source_check "Nothing was signed."
  TEST_COPY_UNSIGNED=0
  TEST_COPY_SIGNING=1
  sign_test_copy
else
  if [[ "${DESK_INSTALL}" -eq 1 ]]; then
    source_check "Desk install: " "Nothing was signed or installed."
  fi
  check_bundle_programs
  if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    sign_sparkle --force --timestamp=none --sign -
    codesign --force --timestamp=none --sign - "${APP_DIR}"
  else
    sign_sparkle --force --timestamp --options runtime --sign "${SIGN_IDENTITY}"
    codesign --force --timestamp --options runtime --entitlements "${ENTITLEMENTS}" --sign "${SIGN_IDENTITY}" "${APP_DIR}"
  fi
  codesign --verify --deep --strict "${APP_DIR}"
fi
if [[ "${WITH_DESK}" == "1" ]]; then
  "${DESK_MANIFEST_TOOL}" --verify "${RESOURCES_DIR}/Desk" "${RESOURCES_DIR}/desk-manifest.json"
fi
TEST_COPY_SIGNING=0
echo "Packaged ${APP_DIR}"
if [[ "${TEST_IDENTITY}" -eq 1 ]]; then
  echo "Test copy: source commit ${SOURCE_COMMIT} (TCSourceCommit)."
  echo "Test copy: bundle id ${TEST_BUNDLE_ID}, ad-hoc signed. Not installed, not opened. Copy it to ~/Applications/${APP_NAME}.app to try it next to True Convo."
fi

if [[ "${INSTALL}" -eq 0 ]]; then
  exit 0
fi

# --install: quit the running copy, back up any installed copy, install this one.
# If any install step fails, only what this run changed is undone: the new copy
# is removed only if this run started creating it, and only apps this run
# actually moved into the backup folder are moved back. An installed app that
# was never moved is never touched.
BACKUP_DIR="${ROOT_DIR}/dist/install-backups/$(date +%Y%m%d-%H%M%S)"
[[ -d "${APP_DIR}" ]] || { echo "No packaged app at ${APP_DIR}; nothing installed." >&2; exit 1; }

MOVED_TO_BACKUP=()   # names of apps this run moved into BACKUP_DIR
MOVING_NOW=""        # the app being moved right now, if a move is in progress
CREATED_NEW_COPY=0   # 1 once this run starts copying the new app into INSTALL_DIR

restore_after_failed_install() {
  local status=$?
  trap - ERR
  set +e
  echo "Install failed; undoing only what this run changed..." >&2
  if [[ "${CREATED_NEW_COPY}" -eq 1 ]]; then
    rm -rf "${INSTALL_DIR}/${APP_NAME}.app"
    echo "Removed the new copy at ${INSTALL_DIR}/${APP_NAME}.app." >&2
  fi
  if [[ -n "${MOVING_NOW}" && -e "${BACKUP_DIR}/${MOVING_NOW}" ]]; then
    echo "Moving ${MOVING_NOW} failed partway. Nothing was deleted; check ${INSTALL_DIR}/${MOVING_NOW} and the partial copy at ${BACKUP_DIR}/${MOVING_NOW}." >&2
  fi
  local name
  for name in "${MOVED_TO_BACKUP[@]+"${MOVED_TO_BACKUP[@]}"}"; do
    if [[ -e "${INSTALL_DIR}/${name}" ]]; then
      if [[ -e "${BACKUP_DIR}/${name}" ]]; then
        echo "Did not move ${name} back: something is already at ${INSTALL_DIR}/${name}. The backup is kept at ${BACKUP_DIR}/${name}." >&2
      else
        echo "Left ${INSTALL_DIR}/${name} where it is." >&2
      fi
    elif mv "${BACKUP_DIR}/${name}" "${INSTALL_DIR}/${name}"; then
      echo "Restored ${INSTALL_DIR}/${name}. Open it to keep dictating." >&2
    else
      echo "Could not move ${name} back. It is safe at ${BACKUP_DIR}/${name}." >&2
    fi
  done
  exit "${status}"
}
running_pids() { pgrep -x "VoiceCursorMac" || true; pgrep -x "${EXECUTABLE_NAME}" || true; }

if [[ -n "$(running_pids)" ]]; then
  echo "Quitting the running dictation app..."
  pkill -TERM -x "VoiceCursorMac" || true
  pkill -TERM -x "${EXECUTABLE_NAME}" || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ -z "$(running_pids)" ]] && break
    sleep 1
  done
  if [[ -n "$(running_pids)" ]]; then
    echo "The running app did not quit. Quit it from its menu, then run this again." >&2
    exit 1
  fi
fi

mkdir -p "${INSTALL_DIR}"
trap restore_after_failed_install ERR
for old in "Convo Cursor.app" "Voice Cursor.app" "${APP_NAME}.app"; do
  if [[ -e "${INSTALL_DIR}/${old}" ]]; then
    mkdir -p "${BACKUP_DIR}"
    MOVING_NOW="${old}"
    mv "${INSTALL_DIR}/${old}" "${BACKUP_DIR}/${old}"
    MOVED_TO_BACKUP+=("${old}")
    MOVING_NOW=""
    echo "Backed up ${INSTALL_DIR}/${old} to ${BACKUP_DIR}/"
  fi
done

if [[ -e "${INSTALL_DIR}/${APP_NAME}.app" ]]; then
  echo "${INSTALL_DIR}/${APP_NAME}.app is still there after the backup step; refusing to copy over it." >&2
  false
fi
CREATED_NEW_COPY=1
ditto "${APP_DIR}" "${INSTALL_DIR}/${APP_NAME}.app"
codesign --verify --deep --strict "${INSTALL_DIR}/${APP_NAME}.app"
open "${INSTALL_DIR}/${APP_NAME}.app"
trap - ERR
echo "Installed and opened ${INSTALL_DIR}/${APP_NAME}.app (bundle id ${BUNDLE_ID})."
if [[ -d "${BACKUP_DIR}" ]]; then
  echo "To go back: quit True Convo, then move the app in ${BACKUP_DIR} back to ${INSTALL_DIR} and open it."
fi

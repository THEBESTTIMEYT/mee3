#!/usr/bin/env bash
set -euo pipefail

# Packages Messenger.app into Messenger-iOS935.ipa for jailbroken iOS 9.3.5 (AppSync / Filza).
# - Bundles Swift 5.1.5 ARMv7 runtime dylibs (excluding libswiftMetal.dylib)
# - Removes Assets.car and strips modern codesign CodeDirectory v20400 signatures
# - Ad-hoc signs the binary and ALL .dylibs with ldid -S
# - Converts Info.plist to binary1

BINARY_PATH="${1:?Usage: package-ipa.sh <compiled-binary> <swift-stdlib-dir> <output-ipa>}"
SWIFT_LIBS_DIR="${2:?Missing swift stdlib dir}"
OUTPUT_IPA="${3:-Messenger-iOS935.ipa}"

WORK_DIR="$(pwd)/build/ipa_stage"
APP_DIR="${WORK_DIR}/Payload/Messenger.app"
FRAMEWORKS_DIR="${APP_DIR}/Frameworks"

rm -rf "${WORK_DIR}"
mkdir -p "${FRAMEWORKS_DIR}"

echo "==> Copying Messenger binary and Info.plist..."
cp "${BINARY_PATH}" "${APP_DIR}/Messenger"
chmod +x "${APP_DIR}/Messenger"
cp "$(pwd)/App/Info.plist" "${APP_DIR}/Info.plist"

# Ensure no Assets.car breaks iOS 9 icon loading
rm -f "${APP_DIR}/Assets.car"

# Generate standalone PNG icons
python3 "$(pwd)/scripts/generate-icons.py" "${APP_DIR}"

# Convert Info.plist to binary1 (required for reliable iOS 9 SpringBoard loading)
plutil -convert binary1 "${APP_DIR}/Info.plist"

echo "==> Inspecting Messenger binary linkage (otool -L & min OS)..."
otool -L "${APP_DIR}/Messenger" || true
otool -l "${APP_DIR}/Messenger" | grep -A 3 -E "LC_VERSION_MIN_IPHONEOS|LC_BUILD_VERSION" || true

# Strip existing signatures BEFORE install_name_tool edits Mach-O headers
rm -rf "${APP_DIR}/_CodeSignature" "${APP_DIR}/embedded.mobileprovision"
if command -v codesign >/dev/null 2>&1; then
  codesign --remove-signature "${APP_DIR}/Messenger" 2>/dev/null || true
fi

# Critical iOS 9.3.5 fix: iOS 9 has NO /usr/lib/swift/ directory (added in iOS 12.2).
# Rewrite any hardcoded /usr/lib/swift/libswift*.dylib load commands to @rpath/.
rewrite_usr_lib_swift_to_rpath() {
  local bin="$1"
  local abs_libs
  abs_libs="$(otool -L "${bin}" 2>/dev/null | awk '/\/usr\/lib\/swift\/libswift.*\.dylib/{print $1}' || true)"
  for abs_lib in ${abs_libs}; do
    local base_name
    base_name="$(basename "${abs_lib}")"
    echo "    ~ Rewriting ${abs_lib} -> @rpath/${base_name} in $(basename "${bin}")"
    install_name_tool -change "${abs_lib}" "@rpath/${base_name}" "${bin}"
  done
}

echo "==> Rewriting any /usr/lib/swift/ paths in Messenger to @rpath/..."
rewrite_usr_lib_swift_to_rpath "${APP_DIR}/Messenger"

# Check if Messenger has a NON-WEAK reference to libswiftMetal.dylib (fatal on A5 iOS 9.3.5)
METAL_REQUIRED="$(otool -L "${APP_DIR}/Messenger" 2>/dev/null | awk '/libswiftMetal\.dylib/ && !/, weak\)$/{print $1}' || true)"
if [ -n "${METAL_REQUIRED}" ]; then
  echo "::error::Messenger binary has a required (non-weak) link to libswiftMetal.dylib, which cannot run on iOS 9.3.5 (32-bit armv7)."
  exit 1
fi

echo "==> Bundling Swift 5.1.5 ARMv7 runtime dylibs (direct + transitive, excluding libswiftMetal.dylib)..."
# Always include baseline core overlays, then trace otool -L transitively from Messenger & every copied dylib
QUEUE="libswiftCore.dylib libswiftCoreFoundation.dylib libswiftCoreGraphics.dylib libswiftDarwin.dylib libswiftDispatch.dylib libswiftFoundation.dylib libswiftObjectiveC.dylib libswiftQuartzCore.dylib libswiftUIKit.dylib libswiftos.dylib"
REQUIRED_FROM_APP=" "
WEAK_FROM_APP=" "

ALL_APP_SWIFT="$(otool -L "${APP_DIR}/Messenger" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/{name=$1; sub(/^@rpath\//, "", name); weak=($0 ~ /, weak\)$/) ? "W" : "R"; print weak ":" name}' || true)"
for entry in ${ALL_APP_SWIFT}; do
  kind="${entry%%:*}"
  lib="${entry#*:}"
  if [ "${lib}" = "libswiftMetal.dylib" ]; then
    echo "    - Skipping weak ${lib} (incompatible with iOS 9.3.5 / non-Metal armv7)"
    continue
  fi
  if [ "${kind}" = "R" ]; then
    REQUIRED_FROM_APP="${REQUIRED_FROM_APP}${lib} "
  else
    WEAK_FROM_APP="${WEAK_FROM_APP}${lib} "
  fi
  QUEUE="${QUEUE} ${lib}"
done

VISITED=" "
while [ -n "${QUEUE}" ]; do
  set -- ${QUEUE}
  if [ "$#" -eq 0 ]; then
    break
  fi
  dylib="$1"
  shift
  QUEUE="$*"

  case "${VISITED}" in
    *" ${dylib} "*) continue ;;
  esac
  VISITED="${VISITED}${dylib} "

  if [ "${dylib}" = "libswiftMetal.dylib" ]; then
    echo "    - Skipping ${dylib} (incompatible with iOS 9.3.5 / non-Metal armv7)"
    continue
  fi

  SRC_LIB="${SWIFT_LIBS_DIR}/${dylib}"
  if [ -f "${SRC_LIB}" ]; then
    echo "    + ${dylib}"
    cp "${SRC_LIB}" "${FRAMEWORKS_DIR}/${dylib}"
    chmod 755 "${FRAMEWORKS_DIR}/${dylib}"
    # Extract armv7 slice only if fat binary containing armv7
    LIPO_INFO="$(lipo -info "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null || true)"
    if [[ "${LIPO_INFO}" == *"fat file"* ]] && [[ "${LIPO_INFO}" == *"armv7"* ]]; then
      lipo "${FRAMEWORKS_DIR}/${dylib}" -thin armv7 -output "${FRAMEWORKS_DIR}/${dylib}.thin" || true
      if [ -f "${FRAMEWORKS_DIR}/${dylib}.thin" ]; then
        mv "${FRAMEWORKS_DIR}/${dylib}.thin" "${FRAMEWORKS_DIR}/${dylib}"
        chmod 755 "${FRAMEWORKS_DIR}/${dylib}"
      fi
    fi

    CURRENT_ID="$(otool -D "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null | sed -n '2p' | xargs || true)"
    HAS_USR_SWIFT="$(otool -L "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null | awk 'NR>2 && /\/usr\/lib\/swift\/libswift.*\.dylib/{print $1}' || true)"
    if [ "${CURRENT_ID}" != "@rpath/${dylib}" ]; then
      install_name_tool -id "@rpath/${dylib}" "${FRAMEWORKS_DIR}/${dylib}" || echo "    ! Skipped -id rewrite on ${dylib} (current: ${CURRENT_ID})"
    fi
    if [ -n "${HAS_USR_SWIFT}" ]; then
      for abs_lib in ${HAS_USR_SWIFT}; do
        base_name="$(basename "${abs_lib}")"
        echo "    ~ Rewriting ${abs_lib} -> @rpath/${base_name} in ${dylib}"
        install_name_tool -change "${abs_lib}" "@rpath/${base_name}" "${FRAMEWORKS_DIR}/${dylib}" || echo "    ! Failed -change rewrite for ${abs_lib} in ${dylib}"
      done
    fi
    if command -v codesign >/dev/null 2>&1; then
      codesign --remove-signature "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null || true
    fi

    # Check if this dylib has a NON-WEAK dependency on libswiftMetal.dylib
    DYLIB_METAL_REQ="$(otool -L "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null | awk '/libswiftMetal\.dylib/ && !/, weak\)$/{print $1}' || true)"
    if [ -n "${DYLIB_METAL_REQ}" ]; then
      case "${REQUIRED_FROM_APP}" in
        *" ${dylib} "*)
          echo "::warning::Required library ${dylib} links libswiftMetal.dylib (may fail on non-Metal armv7)"
          ;;
        *)
          echo "    - Dropping optional ${dylib} because it requires libswiftMetal.dylib"
          rm -f "${FRAMEWORKS_DIR}/${dylib}"
          continue
          ;;
      esac
    fi

    # Enqueue any transitive @rpath/libswift*.dylib dependencies
    TRANS_RPATH="$(otool -L "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/{print $1}' | sed 's|@rpath/||' || true)"
    for dep in ${TRANS_RPATH}; do
      if [ "${dep}" = "libswiftMetal.dylib" ]; then
        continue
      fi
      case "${VISITED}" in
        *" ${dep} "*) ;;
        *) QUEUE="${QUEUE} ${dep}" ;;
      esac
    done
  else
    echo "    ! Runtime lib not found in toolchain: ${dylib}"
  fi
done

# Guarantee libswiftMetal.dylib is never shipped inside iOS 9.3.5 package
rm -f "${FRAMEWORKS_DIR}/libswiftMetal.dylib"

echo "==> Verifying zero /usr/lib/swift/ paths and all required @rpath/libswift*.dylib dependencies..."
BAD_PATHS=""
MISSING_LIBS=""
for target in "${APP_DIR}/Messenger" "${FRAMEWORKS_DIR}"/*.dylib; do
  [ -f "${target}" ] || continue
  ABS_LEFT="$(otool -L "${target}" 2>/dev/null | awk '/\/usr\/lib\/swift\//{print $1}' || true)"
  if [ -n "${ABS_LEFT}" ]; then
    echo "::error::Unresolved /usr/lib/swift/ path(s) in $(basename "${target}"): ${ABS_LEFT}"
    BAD_PATHS="${BAD_PATHS} $(basename "${target}")"
  fi
  REQ_DEPS="$(otool -L "${target}" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/ && !/, weak\)$/{print $1}' | sed 's|@rpath/||' || true)"
  for dep in ${REQ_DEPS}; do
    if [ "${dep}" = "libswiftMetal.dylib" ]; then
      continue
    fi
    if [ ! -f "${FRAMEWORKS_DIR}/${dep}" ]; then
      echo "::error::Missing required bundled dependency ${dep} for $(basename "${target}")"
      MISSING_LIBS="${MISSING_LIBS} ${dep}"
    fi
  done
done
if [ -n "${BAD_PATHS}" ] || [ -n "${MISSING_LIBS}" ]; then
  echo "::error::Aborting IPA packaging (bad /usr/lib/swift/:${BAD_PATHS}; missing required:${MISSING_LIBS})"
  exit 1
fi

echo "==> Final Messenger otool -L after @rpath rewrite:"
otool -L "${APP_DIR}/Messenger" || true

echo "==> Bundled Frameworks:"
ls -lh "${FRAMEWORKS_DIR}"

echo "==> Signing all .dylibs and Messenger binary with ldid -S..."
for dylib_path in "${FRAMEWORKS_DIR}"/*.dylib; do
  [ -f "${dylib_path}" ] || continue
  ldid -S "${dylib_path}"
done
ldid -S "${APP_DIR}/Messenger"

echo "==> Zipping ${OUTPUT_IPA}..."
rm -f "${OUTPUT_IPA}"
(cd "${WORK_DIR}" && zip -qry "../$(basename "${OUTPUT_IPA}")" Payload)
mv "${WORK_DIR}/../$(basename "${OUTPUT_IPA}")" "${OUTPUT_IPA}"

echo "==> Built ${OUTPUT_IPA} successfully!"
ls -lh "${OUTPUT_IPA}"

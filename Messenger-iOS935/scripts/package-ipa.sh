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

echo "==> Bundling Swift 5.1.5 ARMv7 runtime dylibs (direct + transitive, excluding libswiftMetal.dylib)..."
# Always include baseline core overlays, then trace otool -L transitively from Messenger & every copied dylib
QUEUE="libswiftCore.dylib libswiftCoreFoundation.dylib libswiftCoreGraphics.dylib libswiftDarwin.dylib libswiftDispatch.dylib libswiftFoundation.dylib libswiftObjectiveC.dylib libswiftQuartzCore.dylib libswiftUIKit.dylib libswiftos.dylib"
DIRECT_RPATH="$(otool -L "${APP_DIR}/Messenger" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/{print $1}' | sed 's|@rpath/||' || true)"
for lib in ${DIRECT_RPATH}; do
  if [ "${lib}" = "libswiftMetal.dylib" ]; then
    echo "::error::Messenger binary directly links libswiftMetal.dylib, which cannot run on iOS 9.3.5 (32-bit armv7)."
    exit 1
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

    # Enqueue any transitive @rpath/libswift*.dylib dependencies
    TRANS_RPATH="$(otool -L "${FRAMEWORKS_DIR}/${dylib}" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/{print $1}' | sed 's|@rpath/||' || true)"
    for dep in ${TRANS_RPATH}; do
      if [ "${dep}" = "libswiftMetal.dylib" ]; then
        echo "::warning::${dylib} references ${dep} (excluded for iOS 9.3.5)"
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

echo "==> Verifying all @rpath/libswift*.dylib dependencies are bundled..."
MISSING_LIBS=""
for target in "${APP_DIR}/Messenger" "${FRAMEWORKS_DIR}"/*.dylib; do
  [ -f "${target}" ] || continue
  DEPS="$(otool -L "${target}" 2>/dev/null | awk '/@rpath\/libswift.*\.dylib/{print $1}' | sed 's|@rpath/||' || true)"
  for dep in ${DEPS}; do
    if [ "${dep}" = "libswiftMetal.dylib" ]; then
      continue
    fi
    if [ ! -f "${FRAMEWORKS_DIR}/${dep}" ]; then
      echo "::error::Missing bundled dependency ${dep} required by $(basename "${target}")"
      MISSING_LIBS="${MISSING_LIBS} ${dep}"
    fi
  done
done
if [ -n "${MISSING_LIBS}" ]; then
  echo "::error::Aborting IPA packaging due to missing Swift runtime libraries:${MISSING_LIBS}"
  exit 1
fi

echo "==> Bundled Frameworks:"
ls -lh "${FRAMEWORKS_DIR}"

echo "==> Stripping modern codesign signatures and signing with ldid -S..."
rm -rf "${APP_DIR}/_CodeSignature" "${APP_DIR}/embedded.mobileprovision"

if command -v codesign >/dev/null 2>&1; then
  for dylib_path in "${FRAMEWORKS_DIR}"/*.dylib; do
    [ -f "${dylib_path}" ] || continue
    codesign --remove-signature "${dylib_path}" 2>/dev/null || true
  done
  codesign --remove-signature "${APP_DIR}/Messenger" 2>/dev/null || true
fi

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

#!/usr/bin/env bash
set -euo pipefail

# Downloads and extracts the No-JIT Threaded Interpreter (TCI) QEMU framework
# from upstream UTM-SE (built against the identical dependency sysroot) and
# stages it as qemu-aarch64-tci.framework so WinPad can run both native JIT
# and No-JIT TCI engines side-by-side.

UTM_REF="${1:-v5.0.9-2}"
FRAMEWORK_ROOT="${2:-Vendor/Sysroot/Frameworks}"
CACHE_ROOT="${3:-Vendor/TCI-Cache}"

TCI_NAME="qemu-aarch64-tci.framework"
CACHE_TCI="${CACHE_ROOT}/${TCI_NAME}"
DEST_TCI="${FRAMEWORK_ROOT}/${TCI_NAME}"
IPA_URL="https://github.com/utmapp/UTM/releases/download/${UTM_REF}/UTM-SE.ipa"

mkdir -p "${FRAMEWORK_ROOT}" "${CACHE_ROOT}"

if [[ ! -f "${CACHE_TCI}/qemu-aarch64-tci" ]]; then
  WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "${WORK_DIR}"' EXIT

  echo "Downloading UTM-SE (${UTM_REF}) for TCI framework..."
  curl -fsSL -L -o "${WORK_DIR}/UTM-SE.ipa" "${IPA_URL}"

  mkdir -p "${WORK_DIR}/unzipped"
  unzip -q "${WORK_DIR}/UTM-SE.ipa" "Payload/UTM SE.app/Frameworks/*" -d "${WORK_DIR}/unzipped"

  SRC_FRAMEWORKS="${WORK_DIR}/unzipped/Payload/UTM SE.app/Frameworks"
  SRC_QEMU_TCI="${SRC_FRAMEWORKS}/qemu-aarch64-softmmu.framework"
  if [[ ! -f "${SRC_QEMU_TCI}/qemu-aarch64-softmmu" ]]; then
    echo "Error: qemu-aarch64-softmmu.framework not found inside UTM-SE.ipa" >&2
    exit 1
  fi

  rm -rf "${CACHE_TCI}"
  cp -a "${SRC_QEMU_TCI}" "${CACHE_TCI}"
  mv "${CACHE_TCI}/qemu-aarch64-softmmu" "${CACHE_TCI}/qemu-aarch64-tci"

  PLIST="${CACHE_TCI}/Info.plist"
  if [[ -f "${PLIST}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable qemu-aarch64-tci" "${PLIST}"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName qemu-aarch64-tci" "${PLIST}" || true
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.winpad.qemu-aarch64-tci" "${PLIST}" || true
  fi

  install_name_tool -id "@rpath/qemu-aarch64-tci.framework/qemu-aarch64-tci" "${CACHE_TCI}/qemu-aarch64-tci"
  rm -rf "${CACHE_TCI}/_CodeSignature"

  # Cache any TCI-specific helper framework missing from the standard JIT sysroot
  while IFS= read -r dep; do
    rel="${dep#@rpath/}"
    fw_name="${rel%%/*}"
    if [[ "${fw_name}" == "qemu-aarch64-softmmu.framework" || "${fw_name}" == "${TCI_NAME}" ]]; then
      continue
    fi
    if [[ ! -e "${FRAMEWORK_ROOT}/${rel}" && -d "${SRC_FRAMEWORKS}/${fw_name}" && ! -d "${CACHE_ROOT}/${fw_name}" ]]; then
      echo "Caching missing TCI dependency ${fw_name}..."
      cp -a "${SRC_FRAMEWORKS}/${fw_name}" "${CACHE_ROOT}/${fw_name}"
      rm -rf "${CACHE_ROOT}/${fw_name}/_CodeSignature"
    fi
  done < <(otool -L "${CACHE_TCI}/qemu-aarch64-tci" | awk '/@rpath\//{print $1}')
fi

# Copy cached TCI framework (and any extra TCI-only dependency frameworks) without overwriting JIT sysroot frameworks
for fw in "${CACHE_ROOT}"/*.framework; do
  [ -d "${fw}" ] || continue
  fw_name="$(basename "${fw}")"
  if [[ "${fw_name}" == "${TCI_NAME}" ]]; then
    rm -rf "${DEST_TCI}"
    cp -a "${fw}" "${DEST_TCI}"
  elif [[ ! -d "${FRAMEWORK_ROOT}/${fw_name}" ]]; then
    cp -a "${fw}" "${FRAMEWORK_ROOT}/${fw_name}"
  fi
done

echo "Verifying TCI @rpath dependencies in ${FRAMEWORK_ROOT}..."
missing=0
while IFS= read -r dep; do
  rel="${dep#@rpath/}"
  if [[ "${rel}" == "${TCI_NAME}/"* ]]; then
    continue
  fi
  if [[ ! -e "${FRAMEWORK_ROOT}/${rel}" ]]; then
    echo "Missing TCI dependency: ${FRAMEWORK_ROOT}/${rel}" >&2
    missing=1
  fi
done < <(otool -L "${DEST_TCI}/qemu-aarch64-tci" | awk '/@rpath\//{print $1}')

if [[ "${missing}" -ne 0 ]]; then
  exit 1
fi

echo "Verified ${TCI_NAME} at ${DEST_TCI}"

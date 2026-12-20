#!/usr/bin/env bash

# TFC - Onion-routed, endpoint secure messaging system
# Copyright (C) 2013-2027  Markus Ottela
#
# This file is part of TFC.
#
# TFC is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# TFC is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
# PURPOSE. See the GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with TFC. If not, see <https://www.gnu.org/licenses/>.
#
# ---
#
# Prepare and check TFC locally before publishing to the Dulwich-based LAN Git server.
#

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
BOOTSTRAP_PYTHON="${TFC_DEPLOY_PYTHON:-/usr/bin/python3}"

UV_VERSION='0.14.0'
declare -A uv_archive_hashes=(
    ['uv-aarch64-unknown-linux-gnu.tar.gz']='8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef'
    ['uv-x86_64-unknown-linux-gnu.tar.gz']='5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9'
)
UV_BIN=''


download_uv() (
    # Download uv, verify the archive checksum, and unpack it into the chosen directory.

    set -euo pipefail
    local uv_root="$1"
    local architecture
    local archive_name
    local archive_url
    local expected_hash
    local temporary_directory
    local archive_path

    case "$(uname -m)" in
        x86_64|amd64 ) architecture='x86_64-unknown-linux-gnu' ;;
        aarch64|arm64 ) architecture='aarch64-unknown-linux-gnu' ;;
        * ) echo 'Unsupported CPU architecture for uv.' >&2; return 1 ;;
    esac
    archive_name="uv-${architecture}.tar.gz"
    archive_url="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/${archive_name}"
    expected_hash="${uv_archive_hashes[${archive_name}]}"
    temporary_directory="$(mktemp -d -t tfc-uv.XXXXXXXX)" || return
    trap 'rm -rf -- "${temporary_directory}"' EXIT
    archive_path="${temporary_directory}/${archive_name}"

    curl --fail --location --silent --show-error --output "${archive_path}" "${archive_url}" || return
    if ! echo "${expected_hash}  ${archive_path}" | sha256sum --check --status; then
        echo "uv archive checksum failed: ${archive_name}" >&2
        return 1
    fi
    mkdir -p "${uv_root}" || return
    tar -xzf "${archive_path}" -C "${uv_root}" --strip-components=1
)

ensure_uv() {
    # Use uv from PATH or the cache, downloading the pinned version if needed.

    local uv_root="$1"

    if command -v uv >/dev/null 2>&1; then
        UV_BIN="$(command -v uv)"
        return
    fi
    UV_BIN="${uv_root}/uv"
    if [[ ! -x "${UV_BIN}" ]]; then
        download_uv "${uv_root}" || return
    fi
}

print_step() {
    # Print a heading for the current release step.

    printf '\n== %s ==\n' "$*"
}

cleanup_release_workdir() {
    # Remove the temporary release directory if it exists.

    if [[ -n "${RELEASE_WORKDIR}" && -d "${RELEASE_WORKDIR}" ]]; then
        rm -rf -- "${RELEASE_WORKDIR}"
    fi
}

create_virtualenv() {
    # Create a virtual environment with the chosen Python interpreter.

    local env_dir="$1"

    "${UV_BIN}" venv --python "${BOOTSTRAP_PYTHON}" --link-mode copy \
        --no-managed-python --no-python-downloads "${env_dir}"
}

create_release_environment() {
    # Set up a temporary workspace and a Python environment for release tools.

    if [[ ! -x "${BOOTSTRAP_PYTHON}" ]]; then
        echo "Python interpreter not found: ${BOOTSTRAP_PYTHON}" >&2
        return 1
    fi
    # Each check gets its own parent directory so every environment is named venv.
    RELEASE_WORKDIR="$(mktemp -d -t tfc-release.XXXXXXXX)"
    trap cleanup_release_workdir EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    export PYTHONPYCACHEPREFIX="${RELEASE_WORKDIR}/pycache"
    export PYTHONNOUSERSITE=1
    unset PYTHONHOME PYTHONPATH
    print_step "Creating deployment environment in ${RELEASE_WORKDIR}"
    create_virtualenv "${RELEASE_WORKDIR}/automation/venv"
    AUTOMATION_PYTHON="${RELEASE_WORKDIR}/automation/venv/bin/python"
}

update_dependencies() {
    # Refresh the Python requirements, uv pins, and Rust dependencies.

    print_step 'Updating dependencies'
    "${AUTOMATION_PYTHON}" "${SCRIPT_DIR}/update_requirements_files.py"
    "${AUTOMATION_PYTHON}" "${SCRIPT_DIR}/update_uv_pins.py"
    update_rust_dependencies
}

update_rust_dependencies() {
    # Refresh the Reed-Solomon crate constraints and lockfile.

    if cargo upgrade --help >/dev/null 2>&1; then
        cargo upgrade --manifest-path "${PROJECT_ROOT}/reed_solomon/Cargo.toml"
    else
        echo 'cargo upgrade unavailable; keeping Cargo.toml version constraints.'
    fi
    cargo update --manifest-path "${PROJECT_ROOT}/reed_solomon/Cargo.toml"
}

check_runtime_startup() {
    # Check that the required modules load and Qt starts without a display.

    local env_python="$1"
    local role="$2"

    QT_QPA_PLATFORM=offscreen "${env_python}" - "${role}" <<'PY'
import importlib
import sys

from PySide6.QtCore import qVersion
from PySide6.QtWidgets import QApplication

modules = ['cryptography.hazmat.primitives.asymmetric.x448',
           'nacl.bindings', 'serial', 'PySide6.QtPrintSupport']
if sys.argv[1] in ('endpoint', 'local'):
    modules.append('argon2.low_level')
if sys.argv[1] in ('relay', 'local'):
    modules.extend(['flask', 'requests', 'socks', 'stem.control'])
for module in modules:
    importlib.import_module(module)
application = QApplication([])
print(f'{sys.argv[1]} imports and offscreen Qt {qVersion()} startup passed.')
PY
}

check_requirement_environment() {
    # Install from the pinned requirements, then check dependencies and startup.

    local role="$1"
    shift

    local env_dir="${RELEASE_WORKDIR}/${role}/venv"
    local env_python="${env_dir}/bin/python"
    local requirement_file
    local requirement_args=()

    for requirement_file in "$@"; do
        requirement_args+=(-r "${PROJECT_ROOT}/${requirement_file}")
    done

    print_step "Checking ${role} requirements in a fresh virtualenv"
    create_virtualenv "${env_dir}"
    "${UV_BIN}" pip install --python "${env_python}" --no-managed-python --no-python-downloads \
        --require-hashes --no-deps "${requirement_args[@]}"
    "${UV_BIN}" pip check --python "${env_python}"
    check_runtime_startup "${env_python}" "${role}"
}

test_requirement_files_with_pinned_hashes() {
    # Check the pinned requirements for endpoint, relay, and local installs.

    check_requirement_environment endpoint install/requirements_files/requirements.txt
    check_requirement_environment relay install/requirements_files/requirements-relay.txt
    # The local installer combines both requirement sets in one environment.
    check_requirement_environment local \
        install/requirements_files/requirements.txt install/requirements_files/requirements-relay.txt
}

create_development_environment() {
    # Install development tools with the same runtime versions the installers use.

    local env_dir="$1"
    local env_python="${env_dir}/bin/python"
    local constraints="${RELEASE_WORKDIR}/runtime-constraints.txt"

    # Test the installer versions even though development requirements use >=.
    awk '/^[[:alnum:]_.-]+==/ {print $1}' \
        "${PROJECT_ROOT}/install/requirements_files/requirements.txt" \
        "${PROJECT_ROOT}/install/requirements_files/requirements-relay.txt" | sort -u > "${constraints}"
    create_virtualenv "${env_dir}"
    "${UV_BIN}" pip install --python "${env_python}" --no-managed-python --no-python-downloads -c "${constraints}" \
        -r "${PROJECT_ROOT}/install/requirements_files/requirements-dev.txt"
    "${UV_BIN}" pip install --python "${env_python}" --no-managed-python --no-python-downloads \
        --require-hashes --no-deps -r "${PROJECT_ROOT}/install/requirements_files/requirements-wiki.txt"
    "${UV_BIN}" pip check --python "${env_python}"
}

run_unit_tests() {
    # Run the unit tests with the same dependency versions the installers use.

    local env_dir="${RELEASE_WORKDIR}/unit-tests/venv"
    local env_python="${env_dir}/bin/python"

    print_step 'Testing in a separate development virtualenv'
    create_development_environment "${env_dir}"
    QT_QPA_PLATFORM=offscreen TFC_E2E_INTERACTIVE=0 "${env_python}" -m pytest \
        -o "cache_dir=${RELEASE_WORKDIR}/pytest-cache" tests/unittests
}

update_installer_digests() {
    # Update the pinned file hashes and verify both installers.

    print_step 'Updating installer pinned BLAKE2b hashes'
    "${AUTOMATION_PYTHON}" "${SCRIPT_DIR}/update_pinned_hashes.py" \
        "${PROJECT_ROOT}/install/install.sh" "${PROJECT_ROOT}/dev/install_dev.sh"
    print_step 'Verifying both installers'
    bash "${PROJECT_ROOT}/install/install.sh" test
    bash "${PROJECT_ROOT}/dev/install_dev.sh" test
}

sign_the_installer() {
    # Create a separate GPG signature for the production installer.

    print_step 'Signing production installer'
    gpg --detach-sign --armor "${PROJECT_ROOT}/install/install.sh"
}

main() (
    # Run the selected release steps in a subshell so callers keep their shell settings.

    cd "${PROJECT_ROOT}"
    ensure_uv "${HOME}/.cache/tfc/uv-bin"
    create_release_environment
    # update_dependencies
    test_requirement_files_with_pinned_hashes
    run_unit_tests
    update_installer_digests
    print_step 'Local release preparation completed successfully'
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main
fi

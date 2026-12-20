#!/usr/bin/env bash

# TFC - Onion-routed, endpoint secure messaging system
# Copyright (C) 2013-2027  Markus Ottela

# This file is part of TFC.
# TFC is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version. TFC is
# distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
# even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU General Public License for more details. You should have received a
# copy of the GNU General Public License along with TFC. If not, see
# <https://www.gnu.org/licenses/>.
#
# ---
#
# I use this script to setup TFC dev environment after OS reinstall. It
#   * Installs system dependencies and enables Tor.
#   * Recreates the venv using uv.
#   * Compiles the Reed-Solomon.
#   * Installs the desktop launchers and icon.
#
# Note: If you're a developer, you should use the installer
# one-liner that's launched with the `dev` argument instead.


set -euo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
INSTALL_DIR="${PROJECT_ROOT}/install"
LAUNCHERS_DIR="${INSTALL_DIR}/launchers"
VENV_DIR="${PROJECT_ROOT}/venv"
PYTHON_BIN="${VENV_DIR}/bin/python3"
UV_ROOT="${HOME}/.cache/tfc/uv-bin"

DEV_REQUIREMENTS="${INSTALL_DIR}/requirements_files/requirements-dev.txt"
PIXMAP_SOURCE="${PROJECT_ROOT}/assets/tfc.png"
PIXMAP_TARGET="/usr/share/pixmaps/tfc.png"
DESKTOP_TEMPLATE="${LAUNCHERS_DIR}/tfc-dev.desktop"
DESKTOP_TARGET="/usr/share/applications/tfc-dev.desktop"

REED_SOLOMON_MANIFEST="${PROJECT_ROOT}/reed_solomon/Cargo.toml"
REED_SOLOMON_OUTPUT="${PROJECT_ROOT}/reed_solomon/target/release/libreed_solomon.so"

UV_VERSION='0.14.0'
declare -A uv_archive_hashes=(
    ['uv-aarch64-unknown-linux-gnu.tar.gz']='8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef'
    ['uv-x86_64-unknown-linux-gnu.tar.gz']='5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9'
)
UV_BIN=''

function install_apt_dev_mode_dependencies() {
    echo "Installing Ubuntu/Debian system dependencies"

    sudo apt update
    sudo apt install -y \
        build-essential \
        cargo \
        curl \
        git \
        libffi-dev \
        libssl-dev \
        python3 \
        python3-dev \
        rustc \
        tor \
        wget
}

function install_system_dependencies() {
    if command -v apt >/dev/null 2>&1; then
        install_apt_dev_mode_dependencies
    fi
}

function ensure_tor_running() {
    if ! command -v systemctl >/dev/null 2>&1; then
        return
    fi

    echo "Starting Tor service"
    sudo systemctl enable --now tor
}

function require_command() {
    local command_name="$1"

    if ! command -v "${command_name}" >/dev/null 2>&1; then
        echo "Error: Required command '${command_name}' is not installed." >&2
        exit 1
    fi
}

function require_file() {
    local file_path="$1"

    if [[ ! -f "${file_path}" ]]; then
        echo "Error: Required file '${file_path}' is missing." >&2
        exit 1
    fi
}

function escape_sed_replacement() {
    printf '%s' "$1" | sed 's/[&|\\]/\\&/g'
}

download_uv() (
    # Install a checksum-verified uv release into the selected user directory.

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
    # Reuse installed uv or bootstrap the pinned release for development tools.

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

function recreate_virtualenv() {
    echo "Recreating ${VENV_DIR}"

    rm -rf "${VENV_DIR}" 2>/dev/null || sudo rm -rf "${VENV_DIR}"

    "${UV_BIN}" venv \
        --python python3 \
        --link-mode copy \
        --no-managed-python \
        --no-python-downloads \
        "${VENV_DIR}"

    "${UV_BIN}" pip install \
        --python "${PYTHON_BIN}" \
        --link-mode copy \
        --no-managed-python \
        --no-python-downloads \
        -r "${DEV_REQUIREMENTS}"
}

function build_reed_solomon_extension() {
    # Build and install the Rust Reed-Solomon extension for the development venv.
    local runtime_dir="${PROJECT_ROOT}/reed_solomon"

    echo "Building Reed-Solomon extension"

    cargo fetch --locked --manifest-path "${REED_SOLOMON_MANIFEST}"
    env PYO3_PYTHON="${PYTHON_BIN}" \
        cargo build --locked --offline --release --manifest-path "${REED_SOLOMON_MANIFEST}" --target-dir "${PROJECT_ROOT}/reed_solomon/target"

    if [[ ! -s "${REED_SOLOMON_OUTPUT}" ]]; then
        echo "Error: Reed-Solomon extension build did not produce ${REED_SOLOMON_OUTPUT}" >&2
        exit 1
    fi
    if ! (
        # Keep the copy separate from Cargo's files and replace it atomically.
        staged_path="$(mktemp -- "${runtime_dir}/.reed_solomon-XXXXXXXX")" || exit 1
        trap 'rm -f -- "${staged_path}"' EXIT
        install -m 644 -- "${REED_SOLOMON_OUTPUT}" "${staged_path}" &&
            sync -- "${staged_path}" &&
            mv -fT -- "${staged_path}" "${runtime_dir}/libreed_solomon.so" &&
            sync -- "${runtime_dir}"
    ); then
        echo "Error: Reed-Solomon extension could not be installed" >&2
        exit 1
    fi
}

function install_desktop_assets() {
    local project_root_escaped
    local rendered_desktop

    echo "Installing desktop assets"

    project_root_escaped="$(escape_sed_replacement "${PROJECT_ROOT}")"
    rendered_desktop="$(mktemp)"

    sed "s|/TFC_PROJECT_ROOT|${project_root_escaped}|g" \
        "${DESKTOP_TEMPLATE}" > "${rendered_desktop}"

    sudo install -o root -g root -m 644 "${PIXMAP_SOURCE}" "${PIXMAP_TARGET}"
    sudo install -o root -g root -m 644 "${rendered_desktop}" "${DESKTOP_TARGET}"

    rm -f "${rendered_desktop}"
}

function main() {
    require_command python3
    require_command sudo
    install_system_dependencies
    ensure_tor_running
    ensure_uv "${UV_ROOT}"
    require_command cargo
    require_file "${DEV_REQUIREMENTS}"
    require_file "${PIXMAP_SOURCE}"
    require_file "${DESKTOP_TEMPLATE}"
    require_file "${REED_SOLOMON_MANIFEST}"

    recreate_virtualenv
    build_reed_solomon_extension
    install_desktop_assets

    echo "Development environment is ready at ${PROJECT_ROOT}"
}

main

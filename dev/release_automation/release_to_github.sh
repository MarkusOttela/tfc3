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
# Prepare a GitHub release in the local checkout. Sign and publish it manually.

set -euo pipefail

# shellcheck source=dev/release_automation/run_pre_release_checks.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/run_pre_release_checks.sh"

build_release_extension() (
    # Build against the test interpreter using the installer's locked, offline build.

    local env_python="$1"
    local crate_dir="${PROJECT_ROOT}/reed_solomon"
    local target_dir="${RELEASE_WORKDIR}/reed-solomon-target"
    local staged_library

    cargo fetch --locked --manifest-path "${crate_dir}/Cargo.toml"
    PYO3_PYTHON="${env_python}" cargo build --locked --offline --release \
        --manifest-path "${crate_dir}/Cargo.toml" --target-dir "${target_dir}"
    if [[ ! -s "${target_dir}/release/libreed_solomon.so" ]]; then
        echo 'Reed-Solomon build produced no shared library.' >&2
        return 1
    fi

    # The tests load the installed runtime copy before looking in Cargo's target tree.
    staged_library="$(mktemp -- "${crate_dir}/.reed_solomon-XXXXXXXX")"
    trap 'rm -f -- "${staged_library}"' EXIT
    install -m 644 -- "${target_dir}/release/libreed_solomon.so" "${staged_library}"
    mv -fT -- "${staged_library}" "${crate_dir}/libreed_solomon.so"
)

prepare_github_release() {
    # Refresh dependencies, run the release checks, and regenerate the installer hashes.

    BOOTSTRAP_PYTHON="${TFC_DEPLOY_PYTHON:-/usr/bin/python3}"
    RELEASE_WORKDIR=''
    AUTOMATION_PYTHON=''
    cd "${PROJECT_ROOT}"

    ensure_uv "${HOME}/.cache/tfc/uv-bin"
    create_release_environment

    print_step 'Updating Python requirements and hashes'
    "${AUTOMATION_PYTHON}" "${SCRIPT_DIR}/update_requirements_files.py"
    print_step 'Updating Rust dependencies'
    update_rust_dependencies

    test_requirement_files_with_pinned_hashes
    print_step 'Creating a clean development environment'
    local env_dir="${RELEASE_WORKDIR}/development/venv"
    local env_python="${env_dir}/bin/python"
    create_development_environment "${env_dir}"

    print_step 'Running linters'
    "${env_python}" -m scripts.run_all_linters
    print_step 'Building the Reed-Solomon extension'
    build_release_extension "${env_python}"
    print_step 'Checking dedicated unit test coverage'
    "${env_python}" -m scripts.test_coverage --python "${env_python}"

    update_installer_digests
    print_step 'Local GitHub release preparation completed successfully'
}

prepare_github_release

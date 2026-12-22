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
# Check and publish the TFC source, signed installer, and signed wiki bundle to GitHub.

set -euo pipefail

# shellcheck source=dev/release_automation/run_pre_release_checks.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/run_pre_release_checks.sh"

GITHUB_RELEASE_URL='git@github.com:MarkusOttela/tfc3.git'
GITHUB_RELEASE_REF='refs/heads/master'
GITHUB_RELEASE_REPOSITORY='MarkusOttela/tfc3'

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

#    print_step 'Running linters'
#    if ! MYPYPATH="${PROJECT_ROOT}/typings" "${env_python}" -m scripts.run_all_linters; then
#        if [[ -f tracker_mypy.md ]]; then
#            cat -- tracker_mypy.md >&2
#        fi
#        return 1
#    fi
    print_step 'Building the Reed-Solomon extension'
    build_release_extension "${env_python}"
#    print_step 'Checking dedicated unit test coverage'
#    local coverage_report="${RELEASE_WORKDIR}/coverage.txt"
#    if ! TFC_E2E_INTERACTIVE=0 "${env_python}" -m scripts.test_coverage \
#        --python "${env_python}" --output "${coverage_report}"; then
#        if [[ -f "${coverage_report}" ]]; then
#            cat -- "${coverage_report}" >&2
#        fi
#        return 1
#    fi

    update_installer_digests
}

sign_release_installer() {
    local signing_key="$1"
    local bundle_dir="${RELEASE_WORKDIR}/installer"

    print_step 'Signing and verifying the production installer'
    mkdir -- "${bundle_dir}"
    gpg --batch --armor --export "${signing_key}" > "${bundle_dir}/pubkey.asc"
    if [[ ! -s "${bundle_dir}/pubkey.asc" ]]; then
        echo 'GPG did not export the release signing public key.' >&2
        return 1
    fi
    gpg --batch --dearmor --output "${bundle_dir}/pubkey.gpg" "${bundle_dir}/pubkey.asc"
    if cmp -s "${bundle_dir}/pubkey.asc" install/pubkey.asc \
        && gpgv --keyring "${bundle_dir}/pubkey.gpg" install/install.sh.asc install/install.sh >/dev/null 2>&1; then
        return 0
    fi
    gpg --local-user "${signing_key}" --armor --detach-sign \
        --output "${bundle_dir}/install.sh.asc" install/install.sh
    gpgv --keyring "${bundle_dir}/pubkey.gpg" "${bundle_dir}/install.sh.asc" install/install.sh
    install -m 644 -- "${bundle_dir}/install.sh.asc" "${bundle_dir}/pubkey.asc" install/
}

prepare_github_wiki() {
    local wiki_source="$1"
    local wiki_key="$2"
    local bundle_dir="$3"
    local key_digest manifest_digest

    print_step 'Building and signing the GitHub wiki bundle'
    mkdir -- "${bundle_dir}"
    bash "${PROJECT_ROOT}/dev/dev_server/sign_wiki.sh" --bundle "${wiki_source}" "${bundle_dir}" "${wiki_key}"
    key_digest="$(b2sum < "${bundle_dir}/wiki-key.gpg")"
    manifest_digest="$(b2sum < "${bundle_dir}/pinned_hashes_wiki.txt")"
    sed -i \
        -e "s/^WIKI_KEY_DIGEST=.*/WIKI_KEY_DIGEST='${key_digest%% *}'/" \
        -e "s/^WIKI_MANIFEST_DIGEST=.*/WIKI_MANIFEST_DIGEST='${manifest_digest%% *}'/" \
        install/install.sh
    printf 'wiki-%s-%s\n' "${manifest_digest:0:24}" "${key_digest:0:24}" > "${bundle_dir}/release-tag"
}

publish_github_wiki() {
    local bundle_dir="$1"
    local target_commit="$2"
    local tag status draft asset_state
    local -a repository=(--repo "${GITHUB_RELEASE_REPOSITORY}")

    tag="$(<"${bundle_dir}/release-tag")"
    if status="$(gh release view "${tag}" "${repository[@]}" --json isDraft,assets \
                    --jq '[.isDraft, ([.assets[] | select(.name == "wiki-bundle.tar") | .state][0] // "missing")] | @tsv')"; then
        IFS=$'\t' read -r draft asset_state <<< "${status}"
        case "${asset_state}" in
            uploaded ) ;;
            missing  ) gh release upload "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" ;;
            starter  ) gh release upload "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" --clobber ;;
            *        ) echo "Unexpected GitHub wiki asset state: ${asset_state}" >&2; return 1 ;;
        esac
        if [[ "${draft}" == true ]]; then
            gh release edit "${tag}" "${repository[@]}" --draft=false --latest=false
        fi
    else
        print_step "Creating GitHub wiki release ${tag} and uploading wiki-bundle.tar"
        gh release create "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" \
            --target "${target_commit}" --prerelease --latest=false --title "Signed wiki ${tag#wiki-}" \
            --notes 'Signed offline Help bundle for the TFC installer.'
    fi
}

commit_github_release() (
    PROJECT_ROOT="$1"
    SCRIPT_DIR="${PROJECT_ROOT}/dev/release_automation"

    prepare_github_release
    prepare_github_wiki "$3" "$4" "$5"
    sign_release_installer "$2"
    git add -- dev/install_dev.sh install/install.sh install/install.sh.asc install/pubkey.asc \
        install/pinned_hashes.txt install/requirements_files/ reed_solomon/Cargo.toml reed_solomon/Cargo.lock
    if ! git diff --cached --quiet; then
        git commit --edit -m 'Prepare TFC GitHub release'
    fi
)

check_release_checkout() {
    local status

    status="$(git status --porcelain --untracked-files=no)"
    if [[ "$(git symbolic-ref --quiet HEAD)" != "${GITHUB_RELEASE_REF}" ]] \
        || [[ -n "${status}" ]]; then
        echo 'Switch to master and commit tracked changes before deploying TFC.' >&2
        return 1
    fi
}

publish_github_release() (
    local signing_key="${TFC_GITHUB_SIGNING_KEY:-}"
    local wiki_key="${TFC_GITHUB_WIKI_SIGNING_KEY:-}"
    local wiki_source="${TFC_GITHUB_WIKI_SOURCE:-${PROJECT_ROOT}_wiki}"
    local installer_fingerprint wiki_fingerprint
    local source_commit remote_ref remote_commit release_commit
    local worktree_parent worktree

    cd "${PROJECT_ROOT}"
    check_release_checkout
    if [[ -z "${signing_key}" ]]; then
        signing_key="$(git config --local --get tfc.githubSigningKey || true)"
    fi
    if [[ ! "${signing_key}" =~ ^[[:xdigit:]]{40}$ ]] \
        || ! gpg --batch --list-secret-keys "${signing_key}" >/dev/null; then
        echo 'Set tfc.githubSigningKey or TFC_GITHUB_SIGNING_KEY to an available OpenPGP signing key fingerprint.' >&2
        return 1
    fi
    if [[ -z "${wiki_key}" ]]; then
        wiki_key="$(git config --local --get tfc.githubWikiSigningKey || true)"
    fi
    if [[ ! "${wiki_key}" =~ ^[[:xdigit:]]{40}$ ]] \
        || ! wiki_fingerprint="$(gpg --batch --with-colons --list-secret-keys "${wiki_key}" \
            | awk -F: '$1 == "fpr" && !seen { print $10; seen = 1 }')"; then
        echo 'Set tfc.githubWikiSigningKey or TFC_GITHUB_WIKI_SIGNING_KEY to a separate OpenPGP signing key fingerprint.' >&2
        return 1
    fi
    installer_fingerprint="$(gpg --batch --with-colons --list-secret-keys "${signing_key}" \
        | awk -F: '$1 == "fpr" && !seen { print $10; seen = 1 }')"
    if [[ -z "${wiki_fingerprint}" || "${wiki_fingerprint}" == "${installer_fingerprint}" ]]; then
        echo 'The wiki signing key must be separate from the installer signing key.' >&2
        return 1
    fi
    wiki_source="$(cd -- "${wiki_source}" && pwd -P)"
    if ! command -v gh >/dev/null || ! gh auth status --hostname github.com; then
        echo 'Authenticate the GitHub CLI to publish the signed wiki bundle.' >&2
        return 1
    fi
    if [[ -t 0 ]]; then
        GPG_TTY="$(tty)"
        export GPG_TTY
    fi

    source_commit="$(git rev-parse HEAD)"
    remote_ref="$(git ls-remote --exit-code --refs "${GITHUB_RELEASE_URL}" "${GITHUB_RELEASE_REF}")"
    remote_commit="${remote_ref%%$'\t'*}"
    if ! git merge-base --is-ancestor "${remote_commit}" "${source_commit}"; then
        echo 'GitHub master has commits missing locally. Update your branch before deploying TFC.' >&2
        return 1
    fi

    # Keep the Qt virtualenvs off the system tmpfs unless the caller chose a TMPDIR.
    if [[ -z "${TMPDIR:-}" ]]; then
        TMPDIR="${HOME}/.cache/tfc"
        mkdir -p -- "${TMPDIR}"
        export TMPDIR
    fi
    worktree_parent="$(mktemp -d -t tfc-github.XXXXXXXX)"
    worktree="${worktree_parent}/checkout"
    trap 'git worktree remove --force -- "${worktree}"; rm -rf -- "${worktree_parent}"' EXIT
    git worktree add --detach -- "${worktree}" "${source_commit}"
    TFC_PYPI_CACHE_DIR="${PROJECT_ROOT}/.pypi_cache" \
        commit_github_release "${worktree}" "${signing_key}" "${wiki_source}" "${wiki_key}" "${worktree_parent}/wiki-bundle"
    release_commit="$(git -C "${worktree}" rev-parse HEAD)"

    print_step 'Publishing the signed wiki bundle to GitHub'
    publish_github_wiki "${worktree_parent}/wiki-bundle" "${remote_commit}"

    check_release_checkout
    if [[ "$(git rev-parse HEAD)" != "${source_commit}" ]]; then
        echo 'Local master changed during the release checks. Run the deployment again.' >&2
        return 1
    fi
    print_step 'Publishing the checked release to GitHub master'
    git merge --ff-only --no-overwrite-ignore "${release_commit}"
    git push "${GITHUB_RELEASE_URL}" "${release_commit}:${GITHUB_RELEASE_REF}"
)

publish_github_release

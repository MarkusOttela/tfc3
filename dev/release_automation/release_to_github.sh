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
# Check the TFC release and publish it to GitHub. If the installer needs a new
# signature, sign it separately and save it at the path the script prints.

# Stop on unexpected command failures or unset variables.
set -euo pipefail

# Load the shared release functions from the same directory as this script.
# shellcheck source=dev/release_automation/run_pre_release_checks.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/run_pre_release_checks.sh"

# ┌───────────────────────┐
# │ Release configuration │
# └───────────────────────┘
GITHUB_RELEASE_URL='git@github.com:maqp/tfc.git'
GITHUB_RELEASE_REF='refs/heads/master'
GITHUB_RELEASE_REPOSITORY='maqp/tfc'
GITHUB_INSTALLER_SIGNING_KEY='5525700B747C6DDF8C11678851855308162083A3'


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                  Helpers                                  │
# └───────────────────────────────────────────────────────────────────────────┘

read_installer_signing_key() {
    # Read the installer key from the environment, Git config, or the default above.
    local installer_key
    installer_key="${TFC_GITHUB_SIGNING_KEY:-$(git config --local --default '' --get tfc.githubSigningKey)}" || return
    printf '%s\n' "${installer_key:-${GITHUB_INSTALLER_SIGNING_KEY}}"
}

read_wiki_signing_key() {
    # Read the wiki signing key from the environment or this repo's Git config.
    local wiki_key
    wiki_key="${TFC_GITHUB_WIKI_SIGNING_KEY:-$(git config --local --default '' --get tfc.githubWikiSigningKey)}" || return
    printf '%s\n' "${wiki_key}"
}

read_wiki_source_dir() (
    # Print the full path to the wiki folder, using the sibling folder by default.
    local wiki_source="${TFC_GITHUB_WIKI_SOURCE:-${PROJECT_ROOT}_wiki}"
    cd -- "${wiki_source}" && pwd -P
)

check_gpgv_is_installed() {
    # Check that gpgv is installed before waiting for a signature.
    gpgv --version >/dev/null
}

check_github_cli_login() {
    # Check the GitHub CLI login for the wiki upload before building the release.
    gh auth status --hostname github.com
}

read_commit_id() {
    # Print the commit ID for the project files in the given folder.
    git -C "$1" rev-parse HEAD
}

set_release_temp_directory() {
    # Use ~/.cache/tfc unless TMPDIR is set. Some systems keep /tmp in RAM.
    export TMPDIR="${TMPDIR:-${HOME}/.cache/tfc}"
    mkdir -p -- "${TMPDIR}"
}

create_release_directory() {
    # Create a new folder for the build and wiki download, then print its path.
    mktemp -d -t tfc-github.XXXXXXXX
}

create_release_worktree() {
    # Put the files from the starting commit in a separate build folder.
    local worktree="$1"
    local source_commit="$2"
    git worktree add --detach -- "${worktree}" "${source_commit}"
}

remove_release_workspace() {
    # Remove the separate copy of the project and the files generated for release.
    local worktree="$1"
    local release_dir="$2"
    git worktree remove --force -- "${worktree}"
    rm -rf -- "${release_dir}"
}

schedule_release_cleanup() {
    # Remove the release files when the release function exits, even on failure.

    local worktree="$1"
    local release_dir="$2"
    local cleanup_command

    # Quote both paths so spaces and shell characters survive until cleanup runs.
    printf -v cleanup_command 'remove_release_workspace %q %q' "${worktree}" "${release_dir}"
    trap "${cleanup_command}" EXIT
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                          Checks before the build                          │
# └───────────────────────────────────────────────────────────────────────────┘

require_clean_master() {
    # Check that we're on master branch and all tracked files are committed.

    local branch_ref status

    branch_ref="$(git symbolic-ref HEAD)"
    status="$(git status --porcelain --untracked-files=no)"
    if [[ "${branch_ref}" != "${GITHUB_RELEASE_REF}" || -n "${status}" ]]; then
        echo 'Switch to master and commit tracked changes before deploying TFC.' >&2
        return 1
    fi
}

check_release_signing_keys() {
    # Check for the installer public key and a separate private key for the wiki.

    local installer_key="$1"
    local wiki_key="$2"
    local installer_fingerprint wiki_fingerprint

    # Use full fingerprints to identify the keys, even if they have the same name.
    if [[ ! "${installer_key}" =~ ^[[:xdigit:]]{40}$ || ! "${wiki_key}" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo 'Set full OpenPGP fingerprints in tfc.githubSigningKey and tfc.githubWikiSigningKey.' >&2
        return 1
    fi

    # Compare the main GPG keys. Each is listed before its additional keys.
    installer_fingerprint="$(gpg --batch --with-colons --list-keys "${installer_key}" \
        | awk -F: '$1 == "fpr" && !seen { print $10; seen = 1 }')"
    wiki_fingerprint="$(gpg --batch --with-colons --list-secret-keys "${wiki_key}" \
        | awk -F: '$1 == "fpr" && !seen { print $10; seen = 1 }')"
    if [[ "${wiki_fingerprint}" == "${installer_fingerprint}" ]]; then
        echo 'The wiki signing key must be separate from the installer signing key.' >&2
        return 1
    fi
}

find_github_release_base() {
    # Find the latest commit on GitHub's master and check that local master has it.

    local source_commit="$1"
    local remote_commit

    remote_commit="$(git ls-remote --exit-code --refs "${GITHUB_RELEASE_URL}" "${GITHUB_RELEASE_REF}" | cut -f 1)" || return
    if ! git merge-base --is-ancestor "${remote_commit}" "${source_commit}"; then
        echo 'GitHub master has commits missing locally. Update your branch before deploying TFC.' >&2
        return 1
    fi
    printf '%s\n' "${remote_commit}"
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                         Prepare the release commit                        │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────────────────────┐
# │ Build and test the source │
# └───────────────────────────┘

compile_reed_solomon() {
    # Build the Reed-Solomon library for the Python used in the release tests.

    local env_python="$1"
    local crate_dir="${PROJECT_ROOT}/reed_solomon"
    local target_dir="${RELEASE_WORKDIR}/reed-solomon-target"

    print_step 'Building the Reed-Solomon extension'
    # Download the dependencies listed in Cargo.lock, then build offline.
    cargo fetch --locked --manifest-path "${crate_dir}/Cargo.toml"

    # Build for the test Python using the dependencies just downloaded.
    PYO3_PYTHON="${env_python}" cargo build --locked --offline --release \
        --manifest-path "${crate_dir}/Cargo.toml" --target-dir "${target_dir}"
    install -m 644 -- "${target_dir}/release/libreed_solomon.so" "${crate_dir}/libreed_solomon.so"
}

run_release_checks() {
    # Check TFC dependencies, run the code quality checks, and require full unit test coverage.

    local env_dir="${RELEASE_WORKDIR}/development/venv"
    local env_python="${env_dir}/bin/python"
    local coverage_report="${RELEASE_WORKDIR}/coverage.txt"

    test_requirement_files_with_pinned_hashes
    print_step 'Creating a clean development environment'
    create_development_environment "${env_dir}"

    # Print the report if a check fails, before the build folder is removed.
    print_step 'Running linters'
    MYPYPATH="${PROJECT_ROOT}/typings" "${env_python}" -m scripts.run_all_linters || {
        cat -- tracker_mypy.md >&2 2>/dev/null
        return 1
    }

    compile_reed_solomon "${env_python}"
    print_step 'Checking dedicated unit test coverage'
    TFC_E2E_INTERACTIVE=0 "${env_python}" -m scripts.test_coverage \
        --python "${env_python}" --output "${coverage_report}" || {
        cat -- "${coverage_report}" >&2 2>/dev/null
        return 1
    }
}

prepare_release_source() {
    # Update dependencies, run the release checks, and refresh the installer hashes.

    ensure_uv "${HOME}/.cache/tfc/uv-bin"
    create_release_environment

    print_step 'Updating Python requirements and hashes'
    "${AUTOMATION_PYTHON}" "${SCRIPT_DIR}/update_requirements_files.py"
    print_step 'Updating Rust dependencies'
    update_rust_dependencies

    run_release_checks
    update_installer_digests
}

# ┌─────────────────────────┐
# │ Build the wiki download │
# └─────────────────────────┘

build_and_pin_wiki_bundle() {
    # Build and sign the wiki download, then add its hashes to install.sh.

    local wiki_source="$1"
    local wiki_key="$2"
    local bundle_dir="$3"
    local key_digest manifest_digest

    # Tell GPG which terminal to use if it needs the wiki key's passphrase.
    if [[ -t 0 ]]; then
        GPG_TTY="$(tty)"
        export GPG_TTY
    fi
    print_step 'Building and signing the GitHub wiki bundle'
    mkdir -- "${bundle_dir}"
    bash "${PROJECT_ROOT}/dev/lan_server/local/sign_wiki.sh" --bundle "${wiki_source}" "${bundle_dir}" "${wiki_key}"

    # Record hashes of the wiki public key and file list so the installer can
    # check that it downloaded the right bundle.
    key_digest="$(b2sum < "${bundle_dir}/wiki-key.gpg" | cut -d ' ' -f 1)"
    manifest_digest="$(b2sum < "${bundle_dir}/pinned_hashes_wiki.txt" | cut -d ' ' -f 1)"
    sed -i \
        -e "s/^WIKI_KEY_DIGEST=.*/WIKI_KEY_DIGEST='${key_digest}'/" \
        -e "s/^WIKI_MANIFEST_DIGEST=.*/WIKI_MANIFEST_DIGEST='${manifest_digest}'/" \
        install/install.sh
    # Name the GitHub release from the first 24 characters of each hash.
    printf 'wiki-%s-%s\n' "${manifest_digest:0:24}" "${key_digest:0:24}" > "${bundle_dir}/release-tag"
}

# ┌───────────────────────────────┐
# │ Check the installer signature │
# └───────────────────────────────┘

copy_verified_installer_signature() {
    # Copy the signature first so we can publish the exact file GPG checked.

    local signing_dir="$1"
    local signature="$2"
    local copied_signature="${signing_dir}/install.sh.asc"

    cp -- "${signature}" "${copied_signature}" 2>/dev/null &&
        gpgv --keyring "${signing_dir}/pubkey.gpg" "${copied_signature}" "${signing_dir}/install.sh" >/dev/null 2>&1
}

wait_for_installer_signature() {
    # Wait for a signature that GPG can verify for this installer.

    local signing_dir="$1"
    local signature="$2"
    local message='Waiting for new signature...'
    local frame
    local animate=false

    if copy_verified_installer_signature "${signing_dir}" "${signature}"; then
        return
    fi

    printf 'Sign this installer in the separate signing environment\n  %s\n' "${signing_dir}/install.sh" >&2
    printf 'Replace the detached signature here\n  %s\n' "${signature}" >&2

    # Show the spinner on screen. Write one line if output is going to a log.
    if [[ -t 2 && "${TERM:-dumb}" != dumb ]]; then
        animate=true
    else
        printf '%s\n' "${message}" >&2
    fi

    # Check the signature again about once a second.
    until copy_verified_installer_signature "${signing_dir}" "${signature}"; do
        if [[ "${animate}" == true ]]; then
            for frame in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do
                printf '\r%s %s' "${frame}" "${message}" >&2
                sleep 0.1
            done
        else
            sleep 1
        fi
    done

    # Clear the spinner line before printing the result.
    if [[ "${animate}" == true ]]; then
        printf '\r\033[K' >&2
    fi
    printf 'Installer signature verified.\n' >&2
}

prepare_installer_signature() {
    # Put the checked signature and its public key beside install.sh.

    local installer_key="$1"
    local signing_dir="${RELEASE_WORKDIR}/installer"
    local install_dir="${PROJECT_ROOT}/install"
    local installer="${install_dir}/install.sh"

    print_step "Verifying the production installer signature with ${installer_key}"
    mkdir -- "${signing_dir}"
    cp -- "${installer}" "${signing_dir}/install.sh"
    gpg --batch --export "${installer_key}" > "${signing_dir}/pubkey.gpg"
    # Stop if GPG wrote an empty key file, even if it reported success.
    test -s "${signing_dir}/pubkey.gpg"

    wait_for_installer_signature "${signing_dir}" "${installer}.asc"
    # Stop if install.sh changed while we waited for the signature.
    cmp -- "${signing_dir}/install.sh" "${installer}"
    install -m 644 -- "${signing_dir}/install.sh.asc" "${signing_dir}/pubkey.gpg" "${install_dir}/"
}

# ┌───────────────────────────┐
# │ Create the release commit │
# └───────────────────────────┘

commit_release_files() {
    # Commit the files the release generates if they changed.

    git add -- dev/install_dev.sh install/install.sh install/install.sh.asc install/pubkey.gpg \
        install/pinned_hashes.txt install/requirements_files/ reed_solomon/Cargo.toml reed_solomon/Cargo.lock
    # Compare what git add selected with the last commit.
    if ! git diff --cached --quiet; then
        git commit --edit -m 'Prepare TFC GitHub release'
    fi
}

prepare_release_commit() (
    # Build, check, and commit the release in the separate copy of the project.

    local worktree="$1"
    local wiki_source="$2"
    local wiki_key="$3"
    local bundle_dir="$4"
    local installer_key="$5"

    # Keep downloaded Python packages in the original folder for the next run.
    export TFC_PYPI_CACHE_DIR="${PROJECT_ROOT}/.pypi_cache"
    PROJECT_ROOT="${worktree}"
    SCRIPT_DIR="${worktree}/dev/release_automation"
    cd "${worktree}"

    prepare_release_source
    build_and_pin_wiki_bundle "${wiki_source}" "${wiki_key}" "${bundle_dir}"
    prepare_installer_signature "${installer_key}"
    commit_release_files
)


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                             Publish to GitHub                             │
# └───────────────────────────────────────────────────────────────────────────┘

publish_github_wiki() {
    # Make the signed wiki download available in GitHub Releases.

    local bundle_dir="$1"
    local target_commit="$2"
    local tag status draft asset_state
    local -a repository=(--repo "${GITHUB_RELEASE_REPOSITORY}")

    print_step 'Publishing the signed wiki bundle to GitHub'
    read -r tag < "${bundle_dir}/release-tag"

    # Look up the wiki release. If the lookup fails, try creating it.
    if ! status="$(gh release view "${tag}" "${repository[@]}" --json isDraft,assets \
                    --jq '[.isDraft, ([.assets[] | select(.name == "wiki-bundle.tar") | .state][0] // "missing")]
                          | @tsv')"; then
        gh release create "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" \
            --target "${target_commit}" --prerelease --latest=false --title "Signed wiki ${tag#wiki-}" \
            --notes 'Signed offline Help bundle for the TFC installer.'
        return
    fi

    # Read the draft flag and upload status from the two tab-separated values.
    IFS=$'\t' read -r draft asset_state <<< "${status}"
    # GitHub calls an unfinished upload "starter". Replace that file on retry.
    case "${asset_state}" in
        uploaded ) ;;
        missing  ) gh release upload "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" ;;
        starter  ) gh release upload "${tag}" "${bundle_dir}/wiki-bundle.tar" "${repository[@]}" --clobber ;;
        *        ) echo "Unexpected GitHub wiki asset state: ${asset_state}" >&2; return 1 ;;
    esac
    if [[ "${draft}" == true ]]; then
        gh release edit "${tag}" "${repository[@]}" --draft=false --latest=false
    fi
}

push_release_commit() {
    # Update local master to the release commit and push that commit to GitHub.

    local source_commit="$1"
    local release_commit="$2"
    local current_commit

    require_clean_master
    current_commit="$(read_commit_id "${PROJECT_ROOT}")"
    # Make sure master is still on the commit we started from.
    if [[ "${current_commit}" != "${source_commit}" ]]; then
        echo 'Local master changed during the release. Run the deployment again.' >&2
        return 1
    fi

    print_step 'Publishing the checked release to GitHub master'
    # Move master to the release commit. Stop if that needs a merge commit
    # or would overwrite files listed in Git's ignore rules.
    git merge --ff-only --no-overwrite-ignore "${release_commit}"
    git push "${GITHUB_RELEASE_URL}" "${release_commit}:${GITHUB_RELEASE_REF}"
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                           Run the GitHub release                          │
# └───────────────────────────────────────────────────────────────────────────┘

publish_github_release() (
    # Run the release checks, wait for the installer signature, and publish to GitHub.

    local installer_key wiki_key wiki_source
    local source_commit remote_commit release_commit
    local release_dir worktree bundle_dir

    cd "${PROJECT_ROOT}"
    require_clean_master

    installer_key="$(read_installer_signing_key)"
    wiki_key="$(read_wiki_signing_key)"
    wiki_source="$(read_wiki_source_dir)"
    check_release_signing_keys "${installer_key}" "${wiki_key}"
    check_gpgv_is_installed
    check_github_cli_login

    source_commit="$(read_commit_id "${PROJECT_ROOT}")"
    remote_commit="$(find_github_release_base "${source_commit}")"

    set_release_temp_directory
    release_dir="$(create_release_directory)"
    worktree="${release_dir}/checkout"
    bundle_dir="${release_dir}/wiki-bundle"

    schedule_release_cleanup "${worktree}" "${release_dir}"
    create_release_worktree "${worktree}" "${source_commit}"

    prepare_release_commit "${worktree}" "${wiki_source}" "${wiki_key}" "${bundle_dir}" "${installer_key}"
    release_commit="$(read_commit_id "${worktree}")"
    publish_github_wiki "${bundle_dir}" "${remote_commit}"
    push_release_commit "${source_commit}" "${release_commit}"
)

# Start the release only when the file is run directly
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    publish_github_release
fi

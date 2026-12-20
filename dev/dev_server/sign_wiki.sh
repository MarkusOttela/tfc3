#!/usr/bin/env bash

# TFC - Onion-routed, endpoint secure messaging system
# Copyright (C) 2013-2027  Markus Ottela
#
# This file is part of TFC.
# TFC is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version. TFC is
# distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
# even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
# PURPOSE. See the GNU General Public License for more details. You should have received a
# copy of the GNU General Public License along with TFC. If not, see
# <https://www.gnu.org/licenses/>.
#
# In LAN deployment mode this script
#   1. Hashes the wiki-articles and images/files of the TFC wiki into `pinned_hashes_wiki.txt`.
#   2. Creates a detached signature for the pinned hashes.
#   3. Pushes the wiki commit with the manifest and its signature, then publishes `wiki-bundle.tar`
#      as a single HTTP download. The bundle contains
#        * `wiki.tar.gz` (wiki archive)
#        * `pinned_hashes_wiki.txt` (manifest)
#        * `pinned_hashes_wiki.txt.asc` (detached signature)
#        * `wiki-key.gpg` (public key)
#      The default URL is `http://192.168.1.8:5002/maqp/tfc.wiki.git/wiki-bundle.tar`.
# With --bundle, it builds the archive for GitHub using a key from the local GPG keyring.


# Stop on unhandled command failures, unset variables, or failures anywhere in a pipeline.
set -euo pipefail

# Use the script's directory so callers can run it from any working directory.
source "$(dirname -- "${BASH_SOURCE[0]}")/install_server.sh"

WIKI_MANIFEST='pinned_hashes_wiki.txt'
WIKI_SIGNATURE="${WIKI_MANIFEST}.asc"

# Git's `exclude,top` pathspecs omit both generated files from the wiki root.
WIKI_CONTENT_PATHS=(. ":(exclude,top)${WIKI_MANIFEST}" ":(exclude,top)${WIKI_SIGNATURE}")

# Match the installer's SSH options and ignore SSH config files with `-F /dev/null`.
export GIT_SSH_COMMAND='ssh -F /dev/null -o ConnectTimeout=10'

# Require the wiki history locally, even in a partial clone.
export GIT_NO_LAZY_FETCH=1

wiki_content_commit() {
    # Reuse the content commit when only the publication files have changed.
    local wiki_source="$1"
    local wiki_head="$2"
    local previous_commit

    # Read the first manifest line and check that it names an ancestor with the same wiki files.
    if previous_commit="$(git -C "${wiki_source}" show "${wiki_head}:${WIKI_MANIFEST}" 2>/dev/null | sed -n '1p')" \
        && [[ "${previous_commit}" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] \
        && git -C "${wiki_source}" merge-base --is-ancestor "${previous_commit}" "${wiki_head}" 2>/dev/null \
        && git -C "${wiki_source}" diff --quiet "${previous_commit}" "${wiki_head}" -- "${WIKI_CONTENT_PATHS[@]}"; then
        printf '%s\n' "${previous_commit}"
    else
        printf '%s\n' "${wiki_head}"
    fi
}

render_wiki_diagrams() (
    # Convert Mermaid fences to PNG links in a temporary wiki tree.
    local wiki_tree="$1"
    local article
    local -a articles=()

    for article in "${wiki_tree}"/*.md; do
        if [[ -f "${article}" ]] && LC_ALL=C grep -Eq '^[[:space:]]*(```|:::)mermaid[[:space:]]*$' "${article}"; then
            articles+=("${article}")
        fi
    done
    if (( ${#articles[@]} == 0 )); then
        return
    fi

    if ! command -v npm >/dev/null 2>&1; then
        echo 'Install Node.js and npm to render the wiki Mermaid diagrams.' >&2
        return 1
    fi

    if [[ -z "${PUPPETEER_EXECUTABLE_PATH:-}" ]]; then
        PUPPETEER_EXECUTABLE_PATH="$(command -v google-chrome || command -v chromium || true)"
    fi
    if [[ -n "${PUPPETEER_EXECUTABLE_PATH}" ]]; then
        export PUPPETEER_EXECUTABLE_PATH
        export PUPPETEER_SKIP_DOWNLOAD=true
    fi

    local images="${wiki_tree}/images/help-mermaid"
    mkdir -p -- "${wiki_tree}/images" || return
    mkdir -- "${images}" || return
    for article in "${articles[@]}"; do
        npm exec --yes --package @mermaid-js/mermaid-cli@12.2.0 -- mmdc \
            --input "${article}" --output "${article}" --artefacts "${images}" \
            --outputFormat png --theme dark --backgroundColor transparent --scale 2 || return
    done
)

write_wiki_manifest() {
    # Hash the archive and every regular file it contains in stable path order.
    local wiki_source="$1"
    local wiki_commit="$2"
    local bundle_dir="$3"
    local wiki_tree="${bundle_dir}/wiki"

    git -C "${wiki_source}" archive --format=tar.gz "${wiki_commit}" -- "${WIKI_CONTENT_PATHS[@]}" \
        > "${bundle_dir}/wiki.tar.gz" || return
    mkdir "${wiki_tree}" || return

    # Extract the gzip archive into the temporary tree and stop at the first unsupported file type.
    tar -xzf "${bundle_dir}/wiki.tar.gz" -C "${wiki_tree}" || return
    if [[ -n "$(find "${wiki_tree}" ! -type d ! -type f -print -quit)" ]]; then
        echo 'Wiki snapshots must contain regular files and directories.' >&2
        return 1
    fi

    render_wiki_diagrams "${wiki_tree}" || return
    if [[ -d "${wiki_tree}/images/help-mermaid" ]]; then
        # Fix the archive's entry order, timestamps, and numeric ownership so signatures can be reused.
        local commit_time
        commit_time="$(git -C "${wiki_source}" show -s --format=%ct "${wiki_commit}")" || return
        tar --sort=name --mtime="@${commit_time}" --owner=0 --group=0 --numeric-owner \
            -czf "${bundle_dir}/wiki.tar.gz" -C "${wiki_tree}" . || return
    fi

    {
        printf '%s\n' "${wiki_commit}"
        (cd "${bundle_dir}" && b2sum wiki.tar.gz) || return

        # Use a fixed sort order and NUL-separated paths to preserve spaces and newlines in filenames.
        (cd "${wiki_tree}" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r b2sum --)
    } > "${bundle_dir}/${WIKI_MANIFEST}"
}

commit_wiki_manifest() {
    # Write the two publication files in a child commit using an isolated index.
    local wiki_source="$1"
    local wiki_head="$2"
    local bundle_dir="$3"
    local key_home="${bundle_dir}/keyring"
    local manifest_blob signature_blob tree

    # Compare the manifests byte for byte and reuse the signature if it still verifies.
    if git -C "${wiki_source}" show "${wiki_head}:${WIKI_MANIFEST}" 2>/dev/null \
        | cmp -s "${bundle_dir}/${WIKI_MANIFEST}" - \
        && git -C "${wiki_source}" show "${wiki_head}:${WIKI_SIGNATURE}" > "${bundle_dir}/${WIKI_SIGNATURE}" \
        && gpgv --homedir "${key_home}" --keyring "${bundle_dir}/wiki-key.gpg" \
                "${bundle_dir}/${WIKI_SIGNATURE}" "${bundle_dir}/${WIKI_MANIFEST}" >/dev/null 2>&1; then
        printf '%s\n' "${wiki_head}"
        return
    fi

    # Ignore user GPG settings and supply the test key's empty passphrase without a pinentry prompt.
    # Write the signature as a separate ASCII-armored file.
    gpg --no-options --homedir "${key_home}" --batch --yes --pinentry-mode loopback --passphrase '' \
        --armor --detach-sign --output "${bundle_dir}/${WIKI_SIGNATURE}" "${bundle_dir}/${WIKI_MANIFEST}" || return
    manifest_blob="$(git -C "${wiki_source}" hash-object -w "${bundle_dir}/${WIKI_MANIFEST}")" || return
    signature_blob="$(git -C "${wiki_source}" hash-object -w "${bundle_dir}/${WIKI_SIGNATURE}")" || return

    # Load the parent tree into a temporary index and add the two blobs as regular files (mode 100644).
    export GIT_INDEX_FILE="${bundle_dir}/git-index"
    git -C "${wiki_source}" read-tree "${wiki_head}" || return
    git -C "${wiki_source}" update-index --add --cacheinfo "100644,${manifest_blob},${WIKI_MANIFEST}" \
                                        --cacheinfo "100644,${signature_blob},${WIKI_SIGNATURE}" || return
    tree="$(git -C "${wiki_source}" write-tree)" || return
    # Create an unsigned child commit. The caller advances the local branch after staging the bundle.
    git -C "${wiki_source}" -c commit.gpgsign=false commit-tree "${tree}" -p "${wiki_head}" -m 'Sign wiki snapshot'
}

read_clean_wiki_head() {
    # Return the current wiki commit once the tracked files are clean and no merge is in progress.
    local wiki_source="$1"
    local wiki_head wiki_status

    # `HEAD^{commit}` requires a commit and `--verify --quiet` lets us provide the error message.
    if ! wiki_head="$(git -C "${wiki_source}" rev-parse --verify --quiet 'HEAD^{commit}')"; then
        echo "Expected a committed wiki checkout at ${wiki_source}" >&2
        return 1
    fi
    # Use Git's script-friendly status format and ignore files outside Git's tracking.
    wiki_status="$(git -C "${wiki_source}" status --porcelain --untracked-files=no)" || return
    if [[ -n "${wiki_status}" ]] \
        || git -C "${wiki_source}" rev-parse --verify --quiet MERGE_HEAD >/dev/null; then
        echo 'Resolve conflicts and commit local wiki changes before signing.' >&2
        return 1
    fi

    printf '%s\n' "${wiki_head}"
}

check_wiki_fast_forward() {
    # Allow publishing to an empty LAN branch or advancing a branch already in the local history.
    local wiki_source="$1"
    local wiki_head="$2"
    local wiki_remote="$3"
    local remote_ref remote_commit

    remote_ref="$(git -C "${wiki_source}" ls-remote --refs "${wiki_remote}" refs/heads/master)" || return
    # Git prints the object ID, a tab, and the ref name. Strip everything from the tab onward.
    remote_commit="${remote_ref%%$'\t'*}"
    if [[ -n "${remote_commit}" ]] \
        && ! git -C "${wiki_source}" merge-base --is-ancestor "${remote_commit}" "${wiki_head}" 2>/dev/null; then
        echo 'The LAN wiki is ahead or has diverged. Resolve the history locally before signing.' >&2
        return 1
    fi
}

sign_and_pack_wiki_bundle() {
    # Sign the manifest, pack the HTTP download, and return the wiki commit to publish.
    local wiki_source="$1"
    local wiki_head="$2"
    local bundle_dir="$3"
    local key_home="${bundle_dir}/keyring"
    local release_commit

    # Restrict the keyring to this user and export only the public key into the bundle.
    # Check each command explicitly because Bash can clear `-e` inside `$(...)`.
    mkdir -m 700 "${key_home}" || return
    gpg --no-options --homedir "${key_home}" --batch --import "${SCRIPT_DIR}/wiki-test-signing-key.asc" || return
    gpg --no-options --homedir "${key_home}" --batch --export > "${bundle_dir}/wiki-key.gpg" || return
    release_commit="$(commit_wiki_manifest "${wiki_source}" "${wiki_head}" "${bundle_dir}")" || return

    pack_wiki_bundle "${bundle_dir}" || return
    printf '%s\n' "${release_commit}"
}

pack_wiki_bundle() {
    local bundle_dir="$1"

    tar -cf "${bundle_dir}/wiki-bundle.tar" -C "${bundle_dir}" \
        wiki-key.gpg "${WIKI_MANIFEST}" "${WIKI_SIGNATURE}" wiki.tar.gz
}

build_github_wiki_bundle() {
    local wiki_source="$1"
    local bundle_dir="$2"
    local signing_key="$3"
    local wiki_head wiki_commit

    wiki_head="$(read_clean_wiki_head "${wiki_source}")" || return
    wiki_commit="$(wiki_content_commit "${wiki_source}" "${wiki_head}")" || return
    write_wiki_manifest "${wiki_source}" "${wiki_commit}" "${bundle_dir}" || return
    gpg --batch --export "${signing_key}" > "${bundle_dir}/wiki-key.gpg" || return
    [[ -s "${bundle_dir}/wiki-key.gpg" ]] || return
    gpg --local-user "${signing_key}" --armor --detach-sign \
        --output "${bundle_dir}/${WIKI_SIGNATURE}" "${bundle_dir}/${WIKI_MANIFEST}" || return
    mkdir -m 700 "${bundle_dir}/verify" || return
    gpgv --homedir "${bundle_dir}/verify" --keyring "${bundle_dir}/wiki-key.gpg" \
        "${bundle_dir}/${WIKI_SIGNATURE}" "${bundle_dir}/${WIKI_MANIFEST}" || return
    pack_wiki_bundle "${bundle_dir}"
}

publish_wiki_bundle() (
    # Stage the download, push the wiki commit, then make the matching download available.
    local target="$1"
    local server_home="$2"
    local wiki_repository="$3"
    local bundle_path="$4"
    local wiki_source="$5"
    local wiki_head="$6"
    local release_commit="$7"
    local remote_command
    local remote_stage=''

    # The subshell keeps this cleanup separate from the caller's EXIT trap.
    trap 'if [[ -n "${remote_stage}" ]]; then delete_remote_files "${target}" "${remote_stage}"; fi' EXIT
    # `printf -v` stores the command in a variable. `%q` quotes paths for the LAN server's shell.
    printf -v remote_command 'mktemp -d -- %q' "${server_home}/wiki-release.XXXXXXXX"
    remote_stage="$(ssh "${SSH_OPTIONS[@]}" "${target}" "${remote_command}")"
    scp "${SSH_OPTIONS[@]}" "${bundle_path}" "${target}:${remote_stage}/"

    if [[ "$(git -C "${wiki_source}" rev-parse HEAD)" != "${wiki_head}" ]]; then
        echo 'The local wiki branch changed during signing. Restart publication.' >&2
        return 1
    fi
    # Advance without a merge commit and protect ignored files that the commit would overwrite.
    git -C "${wiki_source}" merge --ff-only --no-overwrite-ignore "${release_commit}"
    # The `commit:ref` argument pushes this exact commit to the LAN wiki's master branch.
    git -C "${wiki_source}" push -- "${target}:${wiki_repository}" "${release_commit}:refs/heads/master"

    # Single quotes defer the ref check to the LAN server. `mv -T` treats the destination as a file.
    printf -v remote_command 'test "$(git --git-dir=%q rev-parse refs/heads/master)" = %q && mv -fT -- %q %q' \
        "${wiki_repository}" "${release_commit}" "${remote_stage}/wiki-bundle.tar" "${server_home}/wiki-bundle.tar"
    ssh "${SSH_OPTIONS[@]}" "${target}" "${remote_command}"
)

sign_wiki() (
    # Publish a signed snapshot of the local wiki to the LAN server.
    local target="$1"
    local server_home="${TFC_DEV_SERVER_HOME:-tfc_dev_server/git_server}"
    local wiki_source="${PROJECT_ROOT}.wiki"
    local wiki_repository="${server_home}/repos/${OWNER}/${WIKI_REPOSITORY}"
    local wiki_head wiki_commit release_commit bundle_dir

    check_ssh_target "${target}"

    wiki_head="$(read_clean_wiki_head "${wiki_source}")"

    check_wiki_fast_forward "${wiki_source}" "${wiki_head}" "${target}:${wiki_repository}"

    wiki_commit="$(wiki_content_commit "${wiki_source}" "${wiki_head}")"

    bundle_dir="$(mktemp -d -t tfc-wiki-release.XXXXXXXX)"
    # The subshell runs its EXIT trap on return. Stop GPG before deleting its temporary keyring.
    trap 'gpgconf --homedir "${bundle_dir}/keyring" --kill all; rm -rf -- "${bundle_dir}"' EXIT
    write_wiki_manifest "${wiki_source}" "${wiki_commit}" "${bundle_dir}"
    release_commit="$(sign_and_pack_wiki_bundle "${wiki_source}" "${wiki_head}" "${bundle_dir}")"

    publish_wiki_bundle "${target}" "${server_home}" "${wiki_repository}" "${bundle_dir}/wiki-bundle.tar" \
                        "${wiki_source}" "${wiki_head}" "${release_commit}"
    printf 'Published signed wiki bundle for %s\n' "${wiki_commit}"
)


# ┌──────┐
# │ Main │
# └──────┘

main() {
    if [[ $# == 4 && "$1" == --bundle ]]; then
        build_github_wiki_bundle "$2" "$3" "$4"
        return
    fi

    # Validate the command-line settings and publish to the requested LAN server.
    if (( $# > 1 )); then
        echo 'Usage: bash dev/dev_server/sign_wiki.sh [user@host]' >&2
        echo '       bash dev/dev_server/sign_wiki.sh --bundle WIKI_CHECKOUT OUTPUT_DIR KEY_FINGERPRINT' >&2
        return 1
    fi
    check_repository_settings "${OWNER}" "${REPOSITORY}" "${SERVER_PORT}" || return
    sign_wiki "${1:-${DEFAULT_SERVER}}"
}

# Run main with the original arguments only when Bash executes this file directly.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

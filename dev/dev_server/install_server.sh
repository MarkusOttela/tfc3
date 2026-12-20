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
# This script
#   1. Installs TFC's Dulwich-based LAN Git server on a secondary machine.
#   2. Uploads TFC's tracked working-tree files and publishes dev release.
#   3. Publishes a signed wiki bundle from the sibling tfc.wiki/ checkout.


# --local is used by the remote installation stage.
DEFAULT_SERVER='maqp@192.168.1.8'
SIGNING_KEY="${TFC_DEV_SIGNING_KEY:-}"

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"

OWNER="${GIT_MOCK_SERVER_OWNER:-maqp}"
REPOSITORY="${GIT_MOCK_SERVER_REPOSITORY:-tfc.git}"
WIKI_REPOSITORY="${REPOSITORY%.git}.wiki.git"
SERVER_HOST="${GIT_MOCK_SERVER_HOST:-0.0.0.0}"
SERVER_PORT="${GIT_MOCK_SERVER_PORT:-5002}"

UV_VERSION='0.14.0'
declare -A uv_archive_hashes=(
    ['uv-aarch64-unknown-linux-gnu.tar.gz']='8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef'
    ['uv-x86_64-unknown-linux-gnu.tar.gz']='5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9'
)
UV_BIN=''

# Use the same SSH settings for uploads, installation, and temporary-file cleanup.
SSH_OPTIONS=(-F /dev/null -o ConnectTimeout=10)


# ┌───────────┐
# │ Utilities │
# └───────────┘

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

require_file() {
    # Validate installation inputs before changing either machine.

    local file_path="$1"

    if [[ ! -f "${file_path}" ]]; then
        echo "Missing required file: ${file_path}" >&2
        return 1
    fi
}

check_repository_settings() {
    # Keep the owner and repository inside their intended directories.

    local owner="$1"
    local repository="$2"
    local port="$3"

    if [[ ! "${owner}" =~ ^[[:alnum:]][[:alnum:]_.-]*$ ]]; then
        echo "Invalid repository owner: ${owner}" >&2
        return 1
    fi
    if [[ ! "${repository}" =~ ^[[:alnum:]][[:alnum:]_.-]*\.git$ ]]; then
        echo "Repository name must end in .git and contain no directory separators." >&2
        return 1
    fi
    if [[ ! "${port}" =~ ^[1-9][0-9]{0,4}$ ]] || (( port > 65535 )); then
        echo "Server port must be a number from 1 to 65535." >&2
        return 1
    fi
}

check_ssh_target() {
    # Reject option-like targets before passing user input to SSH or Git.

    local target="$1"

    if [[ ! "${target}" =~ ^[[:alnum:]_][[:alnum:]_.-]*(@[[:alnum:]_][[:alnum:]_.-]*)?$ ]]; then
        echo 'SSH destination must be a hostname, IP address, or user@host.' >&2
        return 1
    fi
}

check_upload_files() {
    # Check the complete upload before allocating a remote temporary directory.

    local source_dir="$1"
    local project_root="$2"
    local file_name

    for file_name in server.py install_server.sh publish_release.sh; do
        require_file "${source_dir}/${file_name}"
    done
    require_file "${project_root}/install/requirements_files/requirements-dev-server.txt"
    require_file "${project_root}/dev/install_dev.sh"
    require_file "${project_root}/dev/platform_tester/test_platform.py"
}

delete_remote_files() {
    # Remove only the temporary upload directory returned by remote mktemp.

    local target="$1"
    local remote_stage="$2"
    local remote_command

    # SSH runs a remote shell, so quote the path before constructing its command.
    printf -v remote_command 'rm -rf -- %q' "${remote_stage}"
    ssh "${SSH_OPTIONS[@]}" "${target}" "${remote_command}"
}

print_server_commands() {
    # Print the launcher and Git URL to use after installation.

    local target="$1"
    local owner="$2"
    local repository="$3"
    local port="$4"
    local host="${target#*@}"

    printf '\nStart on %s: tfc_dev_server\n' "${target}"
    printf '\nServer: http://%s:%s/\nClone:  http://%s:%s/%s/%s\nWiki:   http://%s:%s/%s/%s\n' \
        "${host}" "${port}" "${host}" "${port}" "${owner}" "${repository}" \
        "${host}" "${port}" "${owner}" "${WIKI_REPOSITORY}"
    printf '\nRun the platform tester:\nwget http://%s:%s/apt.py && python3 apt.py\n' "${host}" "${port}"
    echo 'The initial release is published. Run deploy_tfc on the workstation to publish subsequent changes.'
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                            Server installation                            │
# └───────────────────────────────────────────────────────────────────────────┘

add_launcher_to_path() {
    # Register the launcher path and server alias for new Bash terminals.

    local bashrc="$1"
    local marker='# User commands, including tfc_launch_dev_git_server.'
    local alias_line="alias tfc_dev_server='tfc_launch_dev_git_server'"

    touch "${bashrc}"
    if ! grep -Fqx "${marker}" "${bashrc}"; then
        # Quoting the heredoc keeps HOME and PATH for the future terminal to expand.
        cat >> "${bashrc}" <<'BASHRC'

# User commands, including tfc_launch_dev_git_server.
# Colons delimit complete PATH entries, avoiding partial directory matches.
if [[ ":${PATH}:" != *":${HOME}/.local/bin:"* ]]; then
    export PATH="${HOME}/.local/bin:${PATH}"
fi
BASHRC
    fi

    if ! grep -Fqx "${alias_line}" "${bashrc}"; then
        printf '\n%s\n' "${alias_line}" >> "${bashrc}"
    fi
}

write_launcher() {
    # Write a terminal command that starts this server in the foreground.

    local server_home="$1"
    local launcher="$2"
    local owner="$3"
    local repository="$4"
    local listen_host="$5"
    local listen_port="$6"
    local staging_root="${7:-${server_home}/../tfc_rsynced}"

    # %q writes shell-safe values, including paths containing spaces.
    {
        printf '#!/usr/bin/env bash\nset -euo pipefail\n'
        printf 'export GIT_MOCK_SERVER_HOME=%q\n'         "${server_home}"
        printf 'export GIT_MOCK_SERVER_REPO_ROOT=%q\n'    "${server_home}/repos"
        printf 'export GIT_MOCK_SERVER_AUTORUN_PATH=%q\n' "${staging_root}/dev/platform_tester/test_platform.py"
        printf 'export GIT_MOCK_SERVER_OWNER=%q\n'        "${owner}"
        printf 'export GIT_MOCK_SERVER_REPOSITORY=%q\n'   "${repository}"
        printf 'export GIT_MOCK_SERVER_HOST=%q\n'         "${listen_host}"
        printf 'export GIT_MOCK_SERVER_PORT=%q\n'         "${listen_port}"
        printf 'exec %q %q\n' "${server_home}/venv/bin/python" "${server_home}/server.py"
    } > "${launcher}"
    chmod 755 "${launcher}"
}

install_python_packages() {
    # Reuse the server's virtual environment and install its declared dependencies.

    local server_home="$1"
    local venv_dir="${server_home}/venv"

    if [[ ! -x "${venv_dir}/bin/python" ]]; then
        "${UV_BIN}" venv --python /usr/bin/python3 --link-mode copy \
            --no-managed-python --no-python-downloads "${venv_dir}"
    fi
    "${UV_BIN}" pip install --python "${venv_dir}/bin/python" --no-managed-python --no-python-downloads \
        -r "${server_home}/requirements.txt"
    "${UV_BIN}" pip check --python "${venv_dir}/bin/python"
}

copy_server_files() {
    # Refresh the application files without overwriting repositories or signing keys.

    local source_dir="$1"
    local server_home="$2"
    local file_name

    for file_name in server.py requirements.txt publish_release.sh; do
        install -m 644 "${source_dir}/${file_name}" "${server_home}/${file_name}"
    done
}

write_publish_config() {
    # Record the remote checkout, local bare repository, and server GPG key.

    local staging_root="$1"
    local server_home="$2"
    local bare_repo="$3"
    local signing_key="$4"

    {
        printf 'SERVER_HOME=%q\n'    "${server_home}"
        printf 'STAGING_ROOT=%q\n'   "${staging_root}"
        printf 'BARE_REPO=%q\n'      "${bare_repo}"
        printf 'SIGNING_KEY=%q\n'    "${signing_key}"
        printf 'INSTALLER_HOME=%q\n' "${server_home}"
    } > "${server_home}/publish.conf"
}

prepare_checkout() {
    # Keep a separate remote checkout for committing the workstation's synced files.

    local staging_root="$1"
    local bare_repo="$2"

    if [[ ! -d "${staging_root}/.git" ]]; then
        mkdir -p "$(dirname -- "${staging_root}")"
        git clone "${bare_repo}" "${staging_root}"
    fi
    if git -C "${staging_root}" remote get-url origin >/dev/null 2>&1; then
        git -C "${staging_root}" remote set-url origin "${bare_repo}"
    else
        git -C "${staging_root}" remote add origin "${bare_repo}"
    fi
    if ! git -C "${staging_root}" config user.name >/dev/null; then
        git -C "${staging_root}" config user.name 'TFC development'
    fi
    if ! git -C "${staging_root}" config user.email >/dev/null; then
        git -C "${staging_root}" config user.email 'tfc-dev@local.invalid'
    fi
}

check_signing_key() {
    # Require the selected private key in the server user's normal GPG keyring.

    local signing_key="$1"

    if [[ ! "${signing_key}" =~ ^([A-F0-9]{40}|[A-F0-9]{64})$ ]]; then
        echo 'TFC_DEV_SIGNING_KEY must be the full uppercase GPG fingerprint.' >&2
        return 1
    fi
    if ! gpg --batch --list-secret-keys "${signing_key}" >/dev/null 2>&1; then
        echo "Server GPG private key is missing: ${signing_key}" >&2
        echo 'Generate or restore the key on the server, then set TFC_DEV_SIGNING_KEY to its fingerprint.' >&2
        return 1
    fi
}

ensure_signing_key() {
    # Retain the server's selected key across retries and subsequent installations.

    local server_home="$1"
    local key_file="${server_home}/signing-key.fingerprint"
    local key_name='TFC development server <tfc-dev@local.invalid>'
    local key_listing

    if [[ -z "${SIGNING_KEY}" ]]; then
        if [[ -f "${key_file}" ]]; then
            IFS= read -r SIGNING_KEY < "${key_file}" || return
        elif [[ -f "${server_home}/publish.conf" ]]; then
            SIGNING_KEY="$(source "${server_home}/publish.conf" && printf '%s' "${SIGNING_KEY}")" || return
        else
            # Reuse a generated key even if an earlier setup stopped before saving its fingerprint.
            key_listing="$(gpg --batch --with-colons --list-secret-keys "=${key_name}" 2>/dev/null || true)"
            SIGNING_KEY="$(awk -F: '$1 == "fpr" {print $10; exit}' <<< "${key_listing}")"
            if [[ -z "${SIGNING_KEY}" ]]; then
                # This dedicated LAN development key supports unattended release publishing.
                echo 'Creating an unencrypted signing key for the LAN development server.'
                gpg --batch --pinentry-mode loopback --passphrase '' \
                    --quick-generate-key "${key_name}" ed25519 sign 0 || return
                key_listing="$(gpg --batch --with-colons --list-secret-keys "=${key_name}")" || return
                SIGNING_KEY="$(awk -F: '$1 == "fpr" {print $10; exit}' <<< "${key_listing}")"
            fi
        fi
    fi

    # A missing explicit or saved key must fail rather than silently replacing the server identity.
    check_signing_key "${SIGNING_KEY}" || return
    printf '%s\n' "${SIGNING_KEY}" > "${key_file}"
}

prepare_repository() {
    # Copy the previous repositories once, or create a new empty bare repository.

    local server_home="$1"
    local previous_server_home="$2"
    local owner="$3"
    local repository="$4"
    local bare_repo="${server_home}/repos/${owner}/${repository}"

    # Keep the previous server intact while preserving its Git history.
    if [[ ! -e "${server_home}/repos" && -d "${previous_server_home}/repos" ]]; then
        cp -a "${previous_server_home}/repos" "${server_home}/repos"
    fi
    if [[ ! -e "${bare_repo}" ]]; then
        mkdir -p "$(dirname -- "${bare_repo}")"
        git init --bare "${bare_repo}"
    fi

    if [[ "$(git --git-dir="${bare_repo}" rev-parse --is-bare-repository)" != true ]]; then
        echo "Expected a bare Git repository: ${bare_repo}" >&2
        return 1
    fi
    git --git-dir="${bare_repo}" config http.receivepack true
}

install_system_packages() {
    # Install missing Ubuntu/Debian packages; sudo may prompt on a fresh OS.

    local package
    local package_status
    local missing_packages=()

    for package in python3 git gnupg curl rsync; do
        # An absent package is expected on a fresh machine, rather than an error.
        package_status="$(dpkg-query -W -f='${Status}' "${package}" 2>/dev/null || true)"
        if [[ "${package_status}" != 'install ok installed' ]]; then
            missing_packages+=("${package}")
        fi
    done
    if (( ${#missing_packages[@]} == 0 )); then
        return
    fi

    sudo apt-get update
    sudo apt-get install -y "${missing_packages[@]}"
}

install_local_server() (
    # Set up the uploaded server files on the destination machine.

    local source_dir="$1"
    local server_home="${TFC_DEV_SERVER_HOME:-${HOME}/tfc_dev_server/git_server}"
    local previous_server_home="${HOME}/TFCDevGitServer"
    local staging_root="${TFC_DEV_STAGING_ROOT:-${HOME}/tfc_dev_server/tfc_rsynced}"
    local bare_repo="${server_home}/repos/${OWNER}/${REPOSITORY}"
    local launcher="${HOME}/.local/bin/tfc_launch_dev_git_server"
    local bundle_dir
    local file_name

    for file_name in server.py requirements.txt publish_release.sh install.sh source.tar.gz; do
        require_file "${source_dir}/${file_name}"
    done

    install_system_packages
    mkdir -p "${server_home}" "$(dirname -- "${launcher}")"
    ensure_signing_key "${server_home}"
    source "${source_dir}/publish_release.sh"
    bundle_dir="$(mktemp -d "${server_home}/setup.XXXXXXXX")"
    trap 'rm -rf -- "${bundle_dir}"' EXIT
    sign_installer "${source_dir}/install.sh" "${bundle_dir}" "${SIGNING_KEY}"

    prepare_repository "${server_home}" "${previous_server_home}" "${OWNER}" "${REPOSITORY}"
    prepare_repository "${server_home}" "${previous_server_home}" "${OWNER}" "${WIKI_REPOSITORY}"
    git --git-dir="${server_home}/repos/${OWNER}/${WIKI_REPOSITORY}" symbolic-ref HEAD refs/heads/master
    prepare_checkout "${staging_root}" "${bare_repo}"
    mkdir "${bundle_dir}/checkout"
    tar -xzf "${source_dir}/source.tar.gz" -C "${bundle_dir}/checkout"
    require_file "${bundle_dir}/checkout/dev/install_dev.sh"
    require_file "${bundle_dir}/checkout/dev/dev_server/server.py"
    require_file "${bundle_dir}/checkout/dev/platform_tester/test_platform.py"
    rsync -a --delete --exclude='.git/' "${bundle_dir}/checkout/" "${staging_root}/"
    write_publish_config "${staging_root}" "${server_home}" "${bare_repo}" "${SIGNING_KEY}"
    copy_server_files "${source_dir}" "${server_home}"
    bash "${server_home}/publish_release.sh"
    ensure_uv "${server_home}/uv-bin"
    install_python_packages "${server_home}"

    write_launcher "${server_home}" "${launcher}" "${OWNER}" "${REPOSITORY}" "${SERVER_HOST}" "${SERVER_PORT}" "${staging_root}"
    add_launcher_to_path "${HOME}/.bashrc"

    echo "TFCDevGitServer installed in ${server_home}"
    echo "Synced source checkout: ${staging_root}"
    echo "Start it in a new terminal with: tfc_dev_server"
    b2sum "${server_home}/pubkey.asc"
)


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                              SSH installation                             │
# └───────────────────────────────────────────────────────────────────────────┘

run_remote_installer() {
    # Run the uploaded installer with the selected server configuration.

    local target="$1"
    local remote_stage="$2"
    local owner="$3"
    local repository="$4"
    local listen_host="$5"
    local listen_port="$6"
    local remote_command

    # Quote each value once before passing the command through SSH's remote shell.
    printf -v remote_command \
        'env GIT_MOCK_SERVER_OWNER=%q GIT_MOCK_SERVER_REPOSITORY=%q GIT_MOCK_SERVER_HOST=%q GIT_MOCK_SERVER_PORT=%q TFC_DEV_SIGNING_KEY=%q TFC_DEV_SERVER_HOME=%q bash %q --local' \
        "${owner}" "${repository}" "${listen_host}" "${listen_port}" "${SIGNING_KEY}" \
        "${TFC_DEV_SERVER_HOME:-}" "${remote_stage}/install_server.sh"

    # A terminal lets sudo prompt for missing system packages on a fresh OS.
    if [[ -t 0 ]]; then
        ssh -t "${SSH_OPTIONS[@]}" "${target}" "${remote_command}"
    else
        ssh "${SSH_OPTIONS[@]}" "${target}" "${remote_command}"
    fi
}

upload_server_files() (
    # Upload tracked working-tree files; keep private and ignored local files out.

    local target="$1"
    local remote_stage="$2"
    local source_dir="$3"
    local project_root="$4"
    local source_archive

    source_archive="$(mktemp -t tfc-dev-source.XXXXXXXX)"
    trap 'rm -f -- "${source_archive}"' EXIT
    git -C "${project_root}" ls-files -z \
        | tar -czf "${source_archive}" -C "${project_root}" --null -T -

    scp "${SSH_OPTIONS[@]}" "${source_dir}/server.py" "${source_dir}/install_server.sh" \
        "${source_dir}/publish_release.sh" "${target}:${remote_stage}/"
    scp "${SSH_OPTIONS[@]}" "${project_root}/install/requirements_files/requirements-dev-server.txt" \
        "${target}:${remote_stage}/requirements.txt"
    scp "${SSH_OPTIONS[@]}" "${project_root}/dev/install_dev.sh" "${target}:${remote_stage}/install.sh"
    scp "${SSH_OPTIONS[@]}" "${source_archive}" "${target}:${remote_stage}/source.tar.gz"
)

install_remote_server() (
    # Upload and install the server, cleaning temporary files even on failure.

    local target="$1"
    local remote_stage

    check_ssh_target "${target}"
    check_upload_files "${SCRIPT_DIR}" "${PROJECT_ROOT}"
    remote_stage="$(ssh "${SSH_OPTIONS[@]}" "${target}" 'mktemp -d /tmp/tfc-dev-git-server.XXXXXXXX')"
    if [[ ! "${remote_stage}" =~ ^/tmp/tfc-dev-git-server\.[[:alnum:]]{8}$ ]]; then
        echo "Unexpected remote upload directory: ${remote_stage}" >&2
        return 1
    fi

    # This function runs in a subshell; its EXIT trap cannot replace a caller's trap.
    trap 'delete_remote_files "${target}" "${remote_stage}"' EXIT
    upload_server_files "${target}" "${remote_stage}" "${SCRIPT_DIR}" "${PROJECT_ROOT}"
    run_remote_installer "${target}" "${remote_stage}" "${OWNER}" "${REPOSITORY}" "${SERVER_HOST}" "${SERVER_PORT}"
    bash "${SCRIPT_DIR}/sign_wiki.sh" "${target}"
    print_server_commands "${target}" "${OWNER}" "${REPOSITORY}" "${SERVER_PORT}"
)


# ┌──────┐
# │ Main │
# └──────┘

main() {
    # 1. Validate the arguments and repository settings
    # 2. Select remote installation or the internal destination-side setup.
    # 3. Upload the server, publisher, and unsigned installer over SSH.
    # 4. Install missing system packages on the destination machine.
    # 5. Select or create the server's signing key, then sign the installer.
    # 6. Preserve or create the bare repository and prepare its remote checkout.
    # 7. Sync the uploaded source, publish the first release, and install Python dependencies.
    # 8. Create the launcher and register its PATH entry and tfc_dev_server alias.
    # 9. Publish the wiki, clean up the temporary upload, and print the server commands.
    #
    # After installation you can launch the server by running this on the remote:
    #   $ tfc_dev_server

    local publish_wiki_only=false

    if [[ "${1:-}" == --publish-wiki ]]; then
        publish_wiki_only=true
        shift
    fi
    if (( $# > 1 )); then
        echo 'Usage: bash dev/dev_server/install_server.sh [--publish-wiki] [user@host]' >&2
        return 1
    fi
    check_repository_settings "${OWNER}" "${REPOSITORY}" "${SERVER_PORT}"

    if [[ "${publish_wiki_only}" == true ]]; then
        bash "${SCRIPT_DIR}/sign_wiki.sh" "${1:-${DEFAULT_SERVER}}"
    elif [[ "${1:-}" == --local ]]; then
        install_local_server "${SCRIPT_DIR}"
    else
        install_remote_server "${1:-${DEFAULT_SERVER}}"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

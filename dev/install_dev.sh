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


# ┌─────────────────────────┐
# │ Installer configuration │
# └─────────────────────────┘
INSTALL_DIR="/opt/tfc"
INSTALL_SUBDIR="install"
INSTALL_LAUNCHERS_SUBDIR="${INSTALL_SUBDIR}/launchers"
URL_REPOSITORY="http://192.168.1.8:5002/maqp/tfc.git"
URL_WIKI_BUNDLE="${URL_REPOSITORY%.git}.wiki.git/wiki-bundle.tar"
# Public-key digest for the deliberately insecure LAN wiki fixture.
WIKI_KEY_DIGEST='0c5b248c91d2a74354eb6b42018a299e8c9fcfbd4098627e5070b8d3cbb48aab9dc559eb9c1d081db2ef0d75afce6331ad90de3b11bbd3933276131c94b0c480'
UNATTENDED=false
TCB_ROLE=''


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                                                           │
# │                                                                           │
# │                          Pinned hash verification                         │
# │                                                                           │
# │                                                                           │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────────────────────────────────────────────────────────────────────┐
# │                               Pinned hashes                               │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌────┐
# │ UV │
# └────┘
UV_VERSION='0.14.0'
declare -A uv_archive_hashes=(
    ['uv-aarch64-unknown-linux-gnu.tar.gz']='8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef'
    ['uv-x86_64-unknown-linux-gnu.tar.gz']='5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9'
)
UV_BIN=''

# ┌──────────────────┐
# │ TFC source files │
# └──────────────────┘
PINNED_HASHES_FILE="${INSTALL_SUBDIR}/pinned_hashes.txt"
PINNED_HASHES_DIGEST='e7f546275da5627b41f5d53574c7501f4d2dcf0ce40f358420dd5e23d21c4a2dc5a23ac957c8901acb68eafb5cee446dae9b4e1c1b21c5d1f21854096dbb90f3'
declare -A tfc_file_hashes
pinned_hashes_loaded=false


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                          Pinned hash verification                         │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────┐
# │ Utils │
# └───────┘

function compare_hash {
    # Compare the BLAKE2b hash of a file against a pinned hash.
    local expected_hash="$1"
    local relative_path="$2"
    local purp_hash

    purp_hash=$(b2sum "${INSTALL_DIR}/${relative_path}" | awk '{print $1}')
    if [[ "${purp_hash}" == "${expected_hash}" ]]; then
        echo "OK - Pinned BLAKE2b hash matched file ${INSTALL_DIR}/${relative_path}"
    else
        echo "Error: ${INSTALL_DIR}/${relative_path} had an invalid BLAKE2b hash:"
        echo "${purp_hash}"
        echo "Expected following hash:"
        echo "${expected_hash}"
        exit 1
    fi
}

function load_pinned_hashes {
    # Load pinned source heshes from the hash file
    local expected_hash
    local relative_path

    if ${pinned_hashes_loaded}; then
        return
    fi

    # Verify the pinned hashes file itself first
    compare_hash "${PINNED_HASHES_DIGEST}" "${PINNED_HASHES_FILE}"

    while read -r expected_hash relative_path; do
        if [[ -z "${expected_hash}" || -z "${relative_path}" ]]; then
            continue
        fi
        tfc_file_hashes["${relative_path}"]="${expected_hash}"
    done < "${INSTALL_DIR}/${PINNED_HASHES_FILE}"

    pinned_hashes_loaded=true
}

function compare_pinned_hash {
    # Compare pinned digest against one in the pinned
    local relative_path="$1"
    local expected_hash

    load_pinned_hashes
    expected_hash="${tfc_file_hashes["${relative_path}"]}"

    if [[ -z "${expected_hash}" ]]; then
        echo "Error: Missing pinned hash for ${INSTALL_DIR}/${relative_path}"
        exit 1
    fi

    compare_hash "${expected_hash}" "${relative_path}"
}
# ┌───────────┐
# │ PIP files │
# └───────────┘

function verify_tcb_requirements_files {
    # To minimize the time TCB installer configuration stays online,
    # only the requirements.txt file is authenticated between downloads.
    compare_pinned_hash "${INSTALL_SUBDIR}/requirements_files/requirements.txt"
}

# ┌──────────────────┐
# │ TFC source files │
# └──────────────────┘

function verify_reed_solomon_source_files {
    # Authenticate vendored Rust source before prefetching cargo dependencies.
    compare_pinned_hash 'reed_solomon/Cargo.toml'
    compare_pinned_hash 'reed_solomon/Cargo.lock'
    compare_pinned_hash 'reed_solomon/src/lib.rs'
}

function verify_files {
    # Verify the authenticity of the rest of
    # the TFC files (i.e. non-Reed-Solomon).
    local expected_hash
    local relative_path

    load_pinned_hashes

    while read -r expected_hash relative_path; do
        if [[ -z "${expected_hash}" || -z "${relative_path}" ]]; then
            continue
        fi
        compare_hash "${expected_hash}" "${relative_path}"
    done < "${INSTALL_DIR}/${PINNED_HASHES_FILE}"
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                                                           │
# │                                                                           │
# │                           Installation Utilities                          │
# │                                                                           │
# │                                                                           │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────────────────────────────────────────────────────────────────────┐
# │                            Privilege escalation                           │
# └───────────────────────────────────────────────────────────────────────────┘

function t_sudo {
    # Execute command as root on Tails.
    echo "${sudo_pwd}" | sudo -S "${@}"
}

function read_sudo_pwd {
    # Cache the sudo password so that Debian doesn't keep asking
    # for it during the installation (it won't be stored on disk).
    read -r -s -p "[sudo] password for ${USER}: " sudo_pwd
    until (t_sudo echo '' 2>/dev/null)
    do
        echo -e '\nSorry, try again.'
        read -r -s -p "[sudo] password for ${USER}: " sudo_pwd
    done
    echo
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                   UV venv                                 │
# └───────────────────────────────────────────────────────────────────────────┘

function ensure_uv {
    # Keep the installer's uv binary inside the installation tree so the
    # launchers can continue to rely on a standard virtual environment layout.
    # The release tarballs are version-pinned and verified against hashes
    # embedded in this installer, unlike the mutable upstream install script.
    local uv_root="$1"
    local install_as="${2:-}"
    local arch
    local archive_name
    local archive_url
    local expected_hash
    local tmp_dir
    local archive_path

    UV_BIN="${uv_root}/uv"
    if [[ -x "${UV_BIN}" ]]; then
        return
    fi

    case "$(uname -m)" in
        x86_64|amd64 )
            arch='x86_64-unknown-linux-gnu'
            ;;
        aarch64|arm64 )
            arch='aarch64-unknown-linux-gnu'
            ;;
        * )
            echo "Error: Unsupported CPU architecture for uv bootstrap: $(uname -m)"
            exit 1
            ;;
    esac

    archive_name="uv-${arch}.tar.gz"
    archive_url="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/${archive_name}"
    expected_hash="${uv_archive_hashes["${archive_name}"]}"

    if [[ -z "${expected_hash}" ]]; then
        echo "Error: Missing pinned SHA256 hash for ${archive_name}"
        exit 1
    fi

    tmp_dir=$(mktemp -d)
    archive_path="${tmp_dir}/${archive_name}"

    wget -qO "${archive_path}" "${archive_url}"

    if ! echo "${expected_hash}  ${archive_path}" | sha256sum -c --status; then
        echo "Error: ${archive_name} had an invalid SHA256 hash."
        echo "Expected following hash:"
        echo "${expected_hash}"
        echo "Calculated following hash:"
        sha256sum "${archive_path}" | awk '{print $1}'
        rm -rf "${tmp_dir}"
        exit 1
    fi

    case "${install_as}" in
        t_sudo )
            t_sudo mkdir -p "${uv_root}"
            t_sudo tar -xzf "${archive_path}" -C "${uv_root}" --strip-components=1
            ;;
        sudo   )
            sudo mkdir -p "${uv_root}"
            sudo tar -xzf "${archive_path}" -C "${uv_root}" --strip-components=1
            ;;
        *      )
            mkdir -p "${uv_root}"
            tar -xzf "${archive_path}" -C "${uv_root}" --strip-components=1
            ;;
    esac

    rm -rf "${tmp_dir}"
}

function create_venv {
    # Create a standard virtual environment with uv without letting it fetch
    # a managed Python interpreter during installation.
    local venv_path="$1"
    local install_as="${2:-}"

    case "${install_as}" in
        t_sudo ) t_sudo "${UV_BIN}" venv --python python3 --link-mode copy --no-managed-python --no-python-downloads "${venv_path}" ;;
        sudo   ) sudo   "${UV_BIN}" venv --python python3 --link-mode copy --no-managed-python --no-python-downloads "${venv_path}" ;;
        *      )         "${UV_BIN}" venv --python python3 --link-mode copy --no-managed-python --no-python-downloads "${venv_path}" ;;
    esac
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                Directories                                │
# └───────────────────────────────────────────────────────────────────────────┘

function check_rm_existing_installation {
    # Remove TFC installation directory if TFC is already installed.

    # Guard against accidental changes in install dir
    # that could recursively delete data from device.
    if [[ "${INSTALL_DIR}" != "/opt/tfc" ]]; then
        exit_with_message "Refusing to remove unexpected install directory '${INSTALL_DIR}'."
    fi

    if [[ -d "${INSTALL_DIR}" ]]; then
        if [[ -n "${sudo_pwd:-}" ]]; then
            t_sudo rm -r -- "${INSTALL_DIR}"  # Tails
        else
            sudo rm -r -- "${INSTALL_DIR}"    # Debian etc.
        fi
    fi
}

function backup_user_data_dir {
    # Backup TFC user data directory if it exists and has files in it.
    local user_data_dir="${HOME}/.tfc"

    if [[ -d "${user_data_dir}" ]]; then
        if find "${user_data_dir}" -mindepth 1 -maxdepth 1 | read -r; then
            mv "${user_data_dir}" "${HOME}/.tfc_backup_at_$(date +%Y_%m_%d__%H_%M_%S)"
        fi
    fi
}

function create_user_data_dir {
    backup_user_data_dir
    mkdir -p "${HOME}/.tfc" 2>/dev/null
}

function prepare_clone_target_dir {
    # Let git clone create the checkout directory so failed clones do not
    # leave a new empty ~/tfc directory behind.
    backup_user_data_dir
    rmdir "${HOME}/tfc" 2>/dev/null || true
}

function download_wiki {
    # Stage the signed package and ensure offline verification is available.
    local download_dir="${1}/.wiki-download"
    shift

    if ! command -v gpgv >/dev/null 2>&1; then
        case "$(get_system_package_manager)" in
            apt    ) sudo apt install -y gpgv ;;
            pacman ) sudo pacman -S --needed --noconfirm gnupg ;;
            dnf    ) sudo dnf -y install gnupg2 ;;
            *      ) unsupported_system_error ;;
        esac
        command -v gpgv >/dev/null 2>&1 || exit_with_message 'The wiki signature verifier (gpgv) is unavailable.'
    fi

    "$@" mkdir -m 755 -- "${download_dir}" || return
    if ! "$@" wget -O "${download_dir}/wiki-bundle.tar" "${URL_WIKI_BUNDLE}"; then
        "$@" rm -f -- "${download_dir}/wiki-bundle.tar"
        "$@" rmdir -- "${download_dir}"
        return 1
    fi
    "$@" chmod 644 "${download_dir}/wiki-bundle.tar"
}

function install_downloaded_wiki {
    (
        # Verify the staged bundle locally and expose its files only after validation.
        local install_root="$1"
        shift
        local download_dir="${install_root}/.wiki-download"
        local bundle="${download_dir}/wiki-bundle.tar"
        local manifest='pinned_hashes_wiki.txt'
        local verify_dir
        local wiki_dir=''
        local key_hash archive_hash expected_archive expected_hash wiki_commit
        local -a cleanup_command=("$@")

        verify_dir="$(mktemp -d -t tfc-wiki-key.XXXXXXXX)" || return
        trap 'rm -rf -- "${verify_dir}"
              if [[ -n "${wiki_dir}" ]]; then "${cleanup_command[@]}" rm -rf -- "${wiki_dir}"; fi' EXIT
        tar -xOf "${bundle}" wiki-key.gpg > "${verify_dir}/wiki-key.gpg" || return
        key_hash="$(b2sum < "${verify_dir}/wiki-key.gpg")" || return
        if [[ "${key_hash%% *}" != "${WIKI_KEY_DIGEST}" ]]; then
            exit_with_message 'Invalid wiki public key hash.'
        fi

        tar -xOf "${bundle}" "${manifest}" > "${verify_dir}/${manifest}" || return
        tar -xOf "${bundle}" "${manifest}.asc" > "${verify_dir}/${manifest}.asc" || return
        if ! gpgv --homedir "${verify_dir}" --keyring "${verify_dir}/wiki-key.gpg" \
                  "${verify_dir}/${manifest}.asc" "${verify_dir}/${manifest}"; then
            exit_with_message 'Invalid wiki manifest signature.'
        fi
        if ! { IFS= read -r wiki_commit && IFS= read -r expected_archive; } < "${verify_dir}/${manifest}" \
            || [[ ! "${wiki_commit}" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ \
                  || ! "${expected_archive}" =~ ^([0-9a-f]{128})\ \ wiki\.tar\.gz$ ]]; then
            exit_with_message 'Invalid signed wiki manifest.'
        fi
        expected_hash="${BASH_REMATCH[1]}"
        archive_hash="$(tar -xOf "${bundle}" wiki.tar.gz | b2sum)" || return
        if [[ "${archive_hash%% *}" != "${expected_hash}" ]]; then
            exit_with_message 'Invalid wiki archive hash.'
        fi

        wiki_dir="$("$@" mktemp -d "${install_root}/.wiki-install.XXXXXXXX")" || return
        tar -xOf "${bundle}" wiki.tar.gz | "$@" tar -xzf - -C "${wiki_dir}" --no-same-owner --no-same-permissions || return
        "$@" bash -o pipefail -c 'cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r b2sum --' \
            bash "${wiki_dir}" > "${verify_dir}/installed-hashes" || return
        if ! tail -n +3 "${verify_dir}/${manifest}" | cmp -s "${verify_dir}/installed-hashes" -; then
            exit_with_message 'Installed wiki files do not match the signed hashes.'
        fi

        render_installed_wiki "${install_root}" "${wiki_dir}" "$@" || return
        "$@" rm -f -- "${wiki_dir}/.wiki-commit" || return
        printf '%s\n' "${wiki_commit}" | "$@" tee "${wiki_dir}/.wiki-commit" > /dev/null || return
        "$@" chmod 755 "${wiki_dir}" || return
        "$@" mv -T -- "${wiki_dir}" "${install_root}/wiki" || return
        "$@" rm -r -- "${download_dir}" || return
        echo "Installed HTML help for verified wiki commit ${wiki_commit}."
    )
}

function render_installed_wiki {
    (
        local install_root="$1"
        local wiki_dir="$2"
        shift 2
        local venv_python="${install_root}/venv/bin/python3"
        local -a wheel_options=()

        # System installs stage authenticated wheels before any network shutdown.
        if (( $# )); then
            wheel_options=(--offline --no-index --find-links "${install_root}/.wiki-download")
        fi

        cd "${install_root}" || return
        "$@" "${UV_BIN}" pip install --python "${venv_python}" --link-mode copy \
            --no-managed-python --no-python-downloads --require-hashes --no-deps \
            "${wheel_options[@]}" -r "${INSTALL_SUBDIR}/requirements_files/requirements-wiki.txt" || return
        "$@" "${venv_python}" -m src.gui.transmitter.help.render_wiki "${wiki_dir}" --transmitter
    )
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                           Package manager utils                           │
# └───────────────────────────────────────────────────────────────────────────┘

function get_os_release_field {
    local field="$1"
    local release_file='/etc/os-release'
    if [[ ! -r "${release_file}" ]]; then
        release_file='/usr/lib/os-release'
    fi
    if [[ -r "${release_file}" ]]; then
        sed -nE "s/^${field}=['\"]?([a-z0-9._-]+)['\"]?$/\1/p" "${release_file}" | tail -n 1
    fi
}

function get_system_package_manager {
    if command -v apt >/dev/null 2>&1; then
        echo 'apt'
        return
    fi

    if command -v pacman >/dev/null 2>&1; then
        echo 'pacman'
        return
    fi

    if command -v dnf >/dev/null 2>&1; then
        echo 'dnf'
        return
    fi

    echo ''
}

function print_wait_animation {
    # Print a simple waiting animation in-place.
    local frame_index
    local frames=('.' 'o' 'O' 'o')

    frame_index=$(( $1 % ${#frames[@]} ))
    printf "\rWaiting for %s to become available %s" "$2" "${frames[frame_index]}"
}

function wait_for_system_package_manager {
    # Wait until the detected system package manager is no longer busy.
    local package_manager
    local lock_files=()
    local pid_files=()
    local process_names=()
    local lock_found=false
    local waited=false
    local animation_tick=0
    local lock_file
    local pid_file
    local pid
    local process_name

    # Detect which package manager is installed on the system.
    package_manager="$(get_system_package_manager)"

    # Define the lock files, pid files, and process names that indicate
    # the package manager is currently busy.
    case "${package_manager}" in
        apt )
            lock_files=(/var/lib/dpkg/lock /var/lib/dpkg/lock-frontend)
            ;;
        pacman )
            lock_files=(/var/lib/pacman/db.lck)
            ;;
        dnf )
            pid_files=(/var/cache/dnf/metadata_lock.pid)
            process_names=(dnf)
            ;;
        * )
            return
            ;;
    esac

    # Keep checking until no lock, pid, or package-manager process remains.
    while true; do
        lock_found=false

        # Check known lock files and confirm they are actively held.
        for lock_file in "${lock_files[@]}"; do
            if [[ -e "${lock_file}" ]] && fuser "${lock_file}" >/dev/null 2>&1; then
                lock_found=true
                break
            fi
        done

        # If no active lock file was found, check pid files that point to
        # a currently running package-manager process.
        if [[ "${lock_found}" == false ]]; then
            for pid_file in "${pid_files[@]}"; do
                if [[ -s "${pid_file}" ]]; then
                    pid="$(tr -cd '0-9' < "${pid_file}")"

                    if [[ -n "${pid}" ]] && ps -p "${pid}" >/dev/null 2>&1; then
                        lock_found=true
                        break
                    fi
                fi
            done
        fi

        # If no lock or pid file indicates activity, fall back to checking
        # whether the package-manager process itself is still running.
        if [[ "${lock_found}" == false ]]; then
            for process_name in "${process_names[@]}"; do
                if pgrep -x "${process_name}" >/dev/null 2>&1; then
                    lock_found=true
                    break
                fi
            done
        fi

        # Exit once the package manager is no longer busy.
        if [[ "${lock_found}" == false ]]; then
            break
        fi

        # Show the waiting animation while the package manager remains busy.
        waited=true
        print_wait_animation "${animation_tick}" "${package_manager}"
        animation_tick=$((animation_tick + 1))
        sleep 0.3
    done

    # Print a completion message if the function had to wait.
    if [[ "${waited}" == true ]]; then
        printf "\r%s is now available.                      \n" "${package_manager}"
    fi
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                               I/O utilities                               │
# └───────────────────────────────────────────────────────────────────────────┘

function c_echo {
    # Justify printed text to the center of the terminal.
    printf "%*s\n" "$(( ( $(echo "${1}" | wc -c) + 80 ) / 2 ))" "${1}"
}

function exit_with_message {
    # Print error message and exit the installer with flag 1.
    if [[ "${UNATTENDED:-false}" != true ]]; then clear; fi
    echo ''
    c_echo "Error: $* Exiting." 1>&2
    echo ''
    exit 1
}

function install_complete {
    # Notify the user that the installation is complete.
    if [[ "${UNATTENDED:-false}" == true ]]; then
        c_echo "$*"
        exit 0
    fi
    clear
    c_echo ''
    c_echo "$*"
    c_echo ''
    c_echo "Press any key to close the installer."
    read -r -n 1 -s -p ''
    echo ''
    exit 0
}

function install_complete_qubes {
    # Notify the user that the installation for Qubes VM is complete.
    if [[ "${UNATTENDED:-false}" == true ]]; then
        c_echo 'Installation of TFC on this Qube is now complete.'
        exit 0
    fi
    clear
    c_echo ''
    c_echo "Installation of TFC on this Qube is now complete."
    c_echo ''
    c_echo "Press any key to close the installer."
    read -r -n 1 -s -p ''
    clear
    exit 0
}

function install_config_arg_error {
    # Print help message if the user launches the
    # installer with missing or invalid argument.
    clear
    echo -e "\nUsage: bash install_dev.sh CONFIGURATION [--unattended] [--transmitter|--receiver]\n"
    echo    "Mandatory arguments"
    echo    "  tcb      Install Transmitter/Receiver Program (Arch Linux, Debian/Ubuntu, PureOS Dawn, Fedora, CentOS)"
    echo    "  relay    Install Relay Program                (Arch Linux, Debian/Ubuntu, PureOS Dawn, Fedora, CentOS, Tails)"
    echo    "  local    Install insecure local testing mode  (Arch Linux, Debian/Ubuntu, PureOS Dawn, Fedora, CentOS)"
    echo -e "  dev      Install development configuration    (Arch Linux, Debian/Ubuntu, PureOS Dawn, Fedora, CentOS)\n"
    echo    "  qsrc     Install Transmitter Program          (Qubes)"
    echo    "  qdst     Install Receiver Program             (Qubes)"
    echo -e "  qnet     Install Relay Program                (Qubes)\n"
    echo '  --transmitter / --receiver  Select the TCB role and enable unattended installation.'
    echo '  --unattended               Skip keypress waits; require cached sudo credentials.'
    exit 1
}

function unsupported_system_error {
    exit_with_message 'Unsupported system. Supported systems are Arch Linux, Debian/Ubuntu, PureOS Dawn, Fedora, and CentOS.'
}

function select_tcb_computer_role {
    # Bash input works on all supported distributions without a UI dependency.
    local selection
    local unused_launcher

    if [[ "${TCB_ROLE:-}" == transmitter ]]; then
        unused_launcher='tfc-receiver.desktop'
    elif [[ "${TCB_ROLE:-}" == receiver ]]; then
        unused_launcher='tfc-transmitter.desktop'
    else
        clear
        echo ''
        echo 'Select the role of this computer:'
        echo '  1) Source Computer      (Transmitter)'
        echo '  2) Destination Computer (Receiver)'
        echo ''

        while true; do
            if ! read -r -p 'Enter 1 or 2: ' selection; then
                exit_with_message 'No computer role selected; both launchers have been kept.'
            fi

            case "${selection}" in
                1 )
                    unused_launcher='tfc-receiver.desktop'
                    break
                    ;;
                2 )
                    unused_launcher='tfc-transmitter.desktop'
                    break
                    ;;
                * )
                    echo 'Please enter 1 for Source or 2 for Destination.'
                    ;;
            esac
        done
    fi

    sudo rm -f -- "/usr/share/applications/${unused_launcher}"
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                                                           │
# │                                                                           │
# │                              System Packages                              │
# │                                                                           │
# │                                                                           │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────────┐
# │ Package lists │
# └───────────────┘
#
# The list must be ordered so that sub-dependencies are listed before packages
# that use them, and the list items must use the same capitalization as the
# dependency filename.
tcb_packages=("pycparser" "setuptools" "cffi" "argon2_cffi_bindings" "argon2_cffi-" "pynacl" "cryptography" "pyserial" "shiboken6" "pyside6_essentials")


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                             Bootstrap packages                            │
# └───────────────────────────────────────────────────────────────────────────┘

function ensure_apt_bootstrap_packages {
    # Ensure Tor bootstrap tools are installed for apt.
    if ! dpkg -s tor >/dev/null 2>&1; then
        sudo apt update
        sudo apt install -y tor
    fi

    if ! command -v wget >/dev/null 2>&1; then
        sudo apt update
        sudo apt install -y wget
    fi
}

function ensure_pacman_bootstrap_packages {
    # Ensure Tor bootstrap tools are installed for pacman.
    if ! pacman -Q tor >/dev/null 2>&1; then
        sudo pacman -Syu --noconfirm
        sudo pacman -S --needed --noconfirm tor
    fi

    if ! command -v wget >/dev/null 2>&1; then
        sudo pacman -S --needed --noconfirm wget
    fi
}

function ensure_dnf_bootstrap_packages {
    # Ensure Tor bootstrap tools are installed for dnf.
    if [[ "$(get_os_release_field ID)" == centos ]] && ! rpm -q epel-release >/dev/null 2>&1; then
        sudo dnf -y install epel-release
    fi

    if ! rpm -q tor >/dev/null 2>&1; then
        sudo dnf -y makecache
        sudo dnf -y install tor
    fi

    if ! command -v wget >/dev/null 2>&1; then
        sudo dnf -y install wget
    fi
}

function ensure_bootstrap_packages {
    # Ensure Tor bootstrap tools are installed.
    case "$(get_system_package_manager)" in
        apt    ) ensure_apt_bootstrap_packages ;;
        pacman ) ensure_pacman_bootstrap_packages ;;
        dnf    ) ensure_dnf_bootstrap_packages ;;
        *      ) unsupported_system_error ;;
    esac
}

# ┌───────────────────────────────────────────────────────────────────────────┐
# │                        System package installation                        │
# └───────────────────────────────────────────────────────────────────────────┘

CARGO_BIN='cargo'
CARGO_ENV=()

function select_apt_rust_toolchain {
    # PyO3 needs Rust 1.85. Older Ubuntu releases provide it as versioned packages.
    local minimum_version='1.85'
    local cargo_version
    cargo_version="$(LC_ALL=C apt-cache policy cargo | awk '$1 == "Candidate:" {print $2}')"
    if [[ -z "${cargo_version}" || "${cargo_version}" == '(none)' ]] ||
            ! dpkg --compare-versions "${cargo_version#*:}" ge "${minimum_version}"; then
        APT_RUST_PACKAGES=("cargo-${minimum_version}" "rustc-${minimum_version}")
    else
        APT_RUST_PACKAGES=(cargo rustc)
    fi

    CARGO_BIN="/usr/bin/${APT_RUST_PACKAGES[0]}"
    CARGO_ENV=("RUSTC=/usr/bin/${APT_RUST_PACKAGES[1]}")
}

# ┌──────────────────────────┐
# │ Data diode configuration │
# └──────────────────────────┘

function install_apt_system_dependencies {
    sudo apt update
    select_apt_rust_toolchain
    sudo apt install -y \
        "${APT_RUST_PACKAGES[@]}" \
        build-essential \
        git \
        libffi-dev \
        libssl-dev \
        libxcb-cursor0 \
        libxcb-icccm4 \
        libxcb-keysyms1 \
        libxkbcommon-x11-0 \
        python3-dev \
        python3-pip
}

function install_pacman_system_dependencies {
    sudo pacman -Syu --noconfirm
    sudo pacman -S --needed --noconfirm \
        base-devel \
        git \
        libffi \
        openssl \
        python \
        python-pip \
        rust \
        xcb-util-cursor
}

function install_dnf_system_dependencies {
    sudo dnf -y makecache
    sudo dnf -y install \
        cargo \
        gcc \
        gcc-c++ \
        git \
        libffi-devel \
        make \
        openssl-devel \
        python3-devel \
        python3-pip \
        rust \
        xcb-util-cursor
}

function install_system_dependencies {
    case "$(get_system_package_manager)" in
        apt    ) install_apt_system_dependencies ;;
        pacman ) install_pacman_system_dependencies ;;
        dnf    ) install_dnf_system_dependencies ;;
        *      ) unsupported_system_error ;;
    esac
}

# ┌───────────────────┐
# │ Dev configuration │
# └───────────────────┘

function install_apt_dev_mode_dependencies {
    sudo apt update
    select_apt_rust_toolchain
    sudo apt install -y \
        "${APT_RUST_PACKAGES[@]}" \
        build-essential \
        git \
        libffi-dev \
        libssl-dev \
        libxcb-cursor0 \
        libxcb-icccm4 \
        libxcb-keysyms1 \
        libxkbcommon-x11-0 \
        python3-dev \
        unzip
}

function install_pacman_dev_mode_dependencies {
    sudo pacman -Syu --noconfirm
    sudo pacman -S --needed --noconfirm \
        base-devel \
        git \
        libffi \
        openssl \
        python \
        rust \
        unzip \
        xcb-util-cursor
}

function install_dnf_dev_mode_dependencies {
    sudo dnf -y makecache
    sudo dnf -y install \
        cargo \
        gcc \
        gcc-c++ \
        git \
        libffi-devel \
        make \
        openssl-devel \
        python3-devel \
        rust \
        unzip \
        xcb-util-cursor
}

function install_dev_mode_system_dependencies {
    case "$(get_system_package_manager)" in
        apt    ) install_apt_dev_mode_dependencies ;;
        pacman ) install_pacman_dev_mode_dependencies ;;
        dnf    ) install_dnf_dev_mode_dependencies ;;
        *      ) unsupported_system_error ;;
    esac
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                        PIP dependency installation                        │
# └───────────────────────────────────────────────────────────────────────────┘

function find_dependency_file() {
    # Find downloaded dependency file
    local search_dir="$1"
    local dependency="$2"
    local dep_file_name
    local matched_files=()

    while IFS= read -r dep_file_name; do
        [[ ${dep_file_name} == "${dependency}"* ]] || continue
        matched_files+=("${dep_file_name}")
    done < <(find "${search_dir}" -maxdepth 1 -type f -printf '%f\n')

    if [[ ${#matched_files[@]} -eq 0 ]]; then
        echo "Error: Couldn't find dependency file matching '${dependency}' in ${search_dir}" >&2
        exit 1
    fi

    if [[ ${#matched_files[@]} -gt 1 ]]; then
        echo "Error: Dependency pattern '${dependency}' matched multiple files in ${search_dir}:" >&2
        printf ' - %s\n' "${matched_files[@]}" >&2
        exit 1
    fi

    echo "${matched_files[0]}"
}

function install_to_venv() {
    # Install list of verified packages to virtual environment
    local dependency_list=("$@")
    local dependency
    local dep_file_name
    local venv_python="${INSTALL_DIR}/venv/bin/python3"

    for dependency in "${dependency_list[@]}"; do
        dep_file_name="$(find_dependency_file "${INSTALL_DIR}" "${dependency}")"

        if [[ -n "${sudo_pwd:-}" ]]; then
            t_sudo "${UV_BIN}" pip install --python "${venv_python}" --link-mode copy --no-managed-python --no-python-downloads --offline --no-deps "${INSTALL_DIR}/${dep_file_name}"  # Tails
        else
            sudo "${UV_BIN}" pip install --python "${venv_python}" --link-mode copy --no-managed-python --no-python-downloads --offline --no-deps "${INSTALL_DIR}/${dep_file_name}"    # Debian etc.
        fi
    done
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                             Rust Reed-Solomon                             │
# └───────────────────────────────────────────────────────────────────────────┘

function prepare_reed_solomon_extension {
    # Fetch Rust crates needed for the later offline Reed-Solomon build.
    verify_reed_solomon_source_files
    sudo env "${CARGO_ENV[@]}" "${CARGO_BIN}" fetch --locked --manifest-path "${INSTALL_DIR}/reed_solomon/Cargo.toml"
}

function build_reed_solomon_extension {
    # Build and install the Rust Reed-Solomon extension for the selected Python.
    local project_root="$1"
    local python_bin="$2"
    local runner="$3"
    local manifest_path="${project_root}/reed_solomon/Cargo.toml"
    local output_path="${project_root}/reed_solomon/target/release/libreed_solomon.so"
    local runtime_path="${project_root}/reed_solomon/libreed_solomon.so"

    local command_prefix=()
    case "${runner}" in
        t_sudo | sudo ) command_prefix=("${runner}") ;;
    esac

    if ! "${command_prefix[@]}" env "${CARGO_ENV[@]}" PYO3_PYTHON="${python_bin}" \
            "${CARGO_BIN}" build --locked --offline --release --manifest-path "${manifest_path}" \
            --target-dir "${project_root}/reed_solomon/target"; then
        echo "Error: Reed-Solomon extension build failed" >&2
        exit 1
    fi

    if [[ ! -s "${output_path}" ]]; then
        echo "Error: Reed-Solomon extension build did not produce a non-empty ${output_path}" >&2
        exit 1
    fi

    if ! (
        # Keep the copy separate from Cargo's files and replace it atomically.
        staged_path="$("${command_prefix[@]}" mktemp -- "${runtime_path%/*}/.reed_solomon-XXXXXXXX")" || exit 1
        trap '"${command_prefix[@]}" rm -f -- "${staged_path}"' EXIT
        "${command_prefix[@]}" install -m 644 -- "${output_path}" "${staged_path}" &&
            "${command_prefix[@]}" sync -- "${staged_path}" &&
            "${command_prefix[@]}" mv -fT -- "${staged_path}" "${runtime_path}" &&
            "${command_prefix[@]}" sync -- "${runtime_path%/*}"
    ); then
        echo "Error: Reed-Solomon extension could not be installed" >&2
        exit 1
    fi
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                               Cleanup Utils                               │
# └───────────────────────────────────────────────────────────────────────────┘

function remove_packages() {
    # Remove the dependency installation files.
    local dependency_list=("$@")
    local dependency
    local dep_file_name
    local matched_files=()

    for dependency in "${dependency_list[@]}"; do
        matched_files=()

        while IFS= read -r dep_file_name; do
            [[ ${dep_file_name} == "${dependency}"* ]] || continue
            matched_files+=("${dep_file_name}")
        done < <(find "${INSTALL_DIR}" -maxdepth 1 -type f -printf '%f\n')

        if [[ ${#matched_files[@]} -eq 0 ]]; then
            continue
        fi

        for dep_file_name in "${matched_files[@]}"; do
            if [[ -n "${sudo_pwd:-}" ]]; then
                t_sudo rm -f "${INSTALL_DIR}/${dep_file_name}"  # Tails
            else
                sudo rm -f "${INSTALL_DIR}/${dep_file_name}"    # Debian etc.
            fi
        done
    done
}

function remove_unused_files {
    # Remove files that become unnecessary after installation.
    $1 mv "${INSTALL_DIR}/${INSTALL_SUBDIR}/uninstall.sh" "${INSTALL_DIR}/uninstall.sh"
    $1 rm -rf "${INSTALL_DIR}/.git"
    $1 rm -rf "${INSTALL_DIR}/.github"
    $1 rm -rf "${INSTALL_DIR}/dev"
    $1 rm -rf "${INSTALL_DIR}/scripts"
    $1 rm -rf "${INSTALL_DIR}/tests"
    $1 rm -rf "${INSTALL_DIR}/typings"
    $1 rm -rf "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}"
    $1 rm -f  "${INSTALL_DIR}/.coveragerc"
    $1 rm -f  "${INSTALL_DIR}/.importlinter"
    $1 rm -f  "${INSTALL_DIR}/.mypy.ini"
    $1 rm -f  "${INSTALL_DIR}/DOCS-README.md"
    $1 rm -f  "${INSTALL_DIR}/tracker_mypy.md"
    $1 rm -rf "${INSTALL_DIR}/${INSTALL_SUBDIR}"
    $1 rm -f  /opt/install.sh
    $1 rm -f  /opt/install.sh.asc
    $1 rm -f  /opt/pubkey.asc
    $1 rm -f  /opt/pubkey.gpg
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                                                           │
# │                                                                           │
# │                           Install configurations                          │
# │                                                                           │
# │                                                                           │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────────────────────────────────────────────────────────────────────┐
# │                       Install config security utils                       │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────┐
# │ Anonymity │
# └───────────┘

function wait_for_tor {
    # Dev installer skips Tor bootstrap and uses direct network access.
    return
}

# ┌────────────────────────┐
# │ Install config masking │
# └────────────────────────┘

function steps_before_network_kill {
    # Fetch the software and any Transmitter docs while LAN access is available.
    wait_for_system_package_manager
    check_rm_existing_installation

    ensure_bootstrap_packages
    wait_for_tor
    install_system_dependencies
    sudo git clone --depth 1 "${URL_REPOSITORY}" "${INSTALL_DIR}"
    case "${INSTALL_CONFIGURATION}" in
        tcb )
            if [[ "${TCB_ROLE}" != receiver ]]; then
                download_wiki "${INSTALL_DIR}" sudo
            fi
            ;;
        local|qsrc ) download_wiki "${INSTALL_DIR}" sudo ;;
    esac

    verify_tcb_requirements_files
    sudo python3 -m pip download -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements.txt" --require-hashes --no-deps --no-cache-dir -d "${INSTALL_DIR}/"
    if [[ -d "${INSTALL_DIR}/.wiki-download" ]]; then
        compare_pinned_hash "${INSTALL_SUBDIR}/requirements_files/requirements-wiki.txt"
        sudo python3 -m pip download -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements-wiki.txt" \
            --require-hashes --no-deps --no-cache-dir -d "${INSTALL_DIR}/.wiki-download"
    fi
    ensure_uv "${INSTALL_DIR}/uv-bin" "sudo"
    prepare_reed_solomon_extension
}

# ┌────────────────┐
# │ TCB airgapping │
# └────────────────┘

function disable_network_interface {
    local interface_name="$1"

    if command -v ip >/dev/null 2>&1; then
        if ! sudo ip link set "${interface_name}" down; then
            echo "Warning: Failed to disable network interface ${interface_name}; it may have already disappeared."
        fi
    elif command -v ifconfig >/dev/null 2>&1; then
        if ! sudo ifconfig "${interface_name}" down; then
            echo "Warning: Failed to disable network interface ${interface_name}; it may have already disappeared."
        fi
    else
        exit_with_message "Couldn't find iproute2 or ifconfig for disabling network interfaces."
    fi
}

function kill_network {
    # Pause for manual disconnection on interactive LAN test installs.
    local interface
    local name

    for interface in /sys/class/net/*; do
        name=$(basename "${interface}")

        if [[ ${name} == "lo" || ! -e "${interface}/device" ]]; then
            continue
        fi

        echo "Network interface: ${name}"
        #  disable_network_interface "${name}"  # Disabled for testing
    done

    if [[ "${UNATTENDED:-false}" == true ]]; then
        return
    fi
    sleep 1
    clear
    c_echo ''
    c_echo "Disconnect this computer from the network, then press any key to continue."
    read -r -n 1 -s -p ''
    echo -e '\n'
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                   Install config serial interface utils                   │
# └───────────────────────────────────────────────────────────────────────────┘

function get_serial_group {
    local group_name

    for group_name in dialout uucp; do
        if getent group "${group_name}" >/dev/null; then
            echo "${group_name}"
            return
        fi
    done

    echo ''
}

function add_serial_permissions {
    # Enable serial interface for user-level programs.
    local serial_group
    local serial_user

    if [[ "${UNATTENDED:-false}" != true ]]; then
        clear
        c_echo ''
        c_echo "Setting serial permissions. If available, please connect the"
        c_echo "USB-to-serial/TTL adapter now and press any key to continue."
        read -r -n 1 -s -p ''
        echo -e '\n'
        sleep 3  # Wait for USB serial interfaces to register
    fi

    serial_group="$(get_serial_group)"
    if [[ -z "${serial_group}" ]]; then
        exit_with_message "Couldn't find a serial device group. Tried 'dialout' and 'uucp'."
    fi

    # Persist access even when no adapter is connected during installation.
    # The installer runs as the desktop user and escalates individual commands.
    serial_user="$(id -un)"
    if ! sudo usermod -aG "${serial_group}" "${serial_user}"; then
        exit_with_message "Couldn't add ${serial_user} to the ${serial_group} group."
    fi
    c_echo "Added ${serial_user} to ${serial_group}. Restart this computer after installation."

    # Add temporary permissions for serial interfaces until reboot
    # Match currently present USB serial interfaces
    mapfile -t arr < <(ls /sys/class/tty | grep '^ttyUSB') || true
    for i in "${arr[@]}"; do
        # Move device to the serial-access group
        sudo chgrp "${serial_group}" "/dev/${i}"

        # Grant read/write to root and the serial group only
        sudo chmod 660         "/dev/${i}"
    done

    # Apply the same temporary fix to the built-in UART if present
    if [[ -e /dev/ttyS0 ]]; then
        sudo chgrp "${serial_group}" /dev/ttyS0
        sudo chmod 660         /dev/ttyS0
    fi
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                          Data diode configuration                         │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌────────────────┐
# │ Standard Linux │
# └────────────────┘

function install_tfc_configuration_tcb {
    # Install TFC for Source/Destination Computer.
    steps_before_network_kill
    kill_network

    verify_files
    create_user_data_dir

    create_venv "${INSTALL_DIR}/venv" "sudo"
    install_to_venv "${tcb_packages[@]}"
    if [[ "${TCB_ROLE:-}" != receiver ]]; then
        install_downloaded_wiki "${INSTALL_DIR}" sudo
    fi
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                       "/usr/share/pixmaps/tfc.png"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-transmitter.desktop"  "/usr/share/applications/"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-receiver.desktop"     "/usr/share/applications/"

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"
    sudo rm     "${INSTALL_DIR}/tfc-relay.py"

    add_serial_permissions

    select_tcb_computer_role
    install_complete "Installation of TFC on this device is now complete."
}

function install_tfc_configuration_relay {
    # Install TFC Relay configuration on Networked Computer.
    steps_before_network_kill

    verify_files
    create_user_data_dir

    create_venv "${INSTALL_DIR}/venv" "sudo"
    sudo "${UV_BIN}" pip install --python "${INSTALL_DIR}/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements-relay.txt" --require-hashes --no-deps
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                "/usr/share/pixmaps/tfc.png"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-relay.desktop" "/usr/share/applications/"

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"
    sudo rm     "${INSTALL_DIR}/tfc-receiver.py"
    sudo rm     "${INSTALL_DIR}/tfc-transmitter.py"

    add_serial_permissions

    install_complete "Installation of the TFC Relay configuration is now complete."
}

# ┌──────────┐
# │ Tails OS │
# └──────────┘

function update_onion_grater_profile_python_version {
    # This ensures the TFC installer remains compatible
    # with Tails release bumping Python version. Onion
    # grater does not work with /usr/bin/python3 but
    # for example /usr/bin/python3.13 works.
    local yaml_path="$1"
    local install_as="${2:-}"
    local python_version
    local versioned_python
    local -a runner=()

    if [[ ! -x /usr/bin/python3 ]]; then
        echo "Error: Missing /usr/bin/python3"
        exit 1
    fi

    if [[ ! -f "${yaml_path}" ]]; then
        echo "Error: Missing ${yaml_path}"
        exit 1
    fi

    python_version="$("/usr/bin/python3" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
    versioned_python="/usr/bin/python${python_version}"

    if [[ ! -x "${versioned_python}" ]]; then
        echo "Error: Missing ${versioned_python}"
        exit 1
    fi

    if [[ -n "${install_as}" ]]; then
        runner=("${install_as}")
    fi

    if ! "${runner[@]}" grep -Eq "^([[:space:]]*-[[:space:]]*')/usr/bin/python3(\\.[0-9]+)?('$)" "${yaml_path}"; then
        echo "Error: Could not find the AppArmor Python entry in ${yaml_path}"
        exit 1
    fi

    "${runner[@]}" sed -Ei "s|^([[:space:]]*-[[:space:]]*')/usr/bin/python3(\\.[0-9]+)?('$)|\\1${versioned_python}\\3|" "${yaml_path}"
}

function install_tfc_configuration_relay_tails {
    # Install TFC Relay configuration on Networked Computer
    # running Tails live distro (https://tails.boum.org/).
    read_sudo_pwd

    t_sudo apt update
    select_apt_rust_toolchain
    t_sudo apt install -y \
        "${APT_RUST_PACKAGES[@]}" \
        build-essential \
        git \
        libssl-dev \
        libxcb-cursor0 \
        python3-dev \
        python3-pyside6.qtprintsupport \
        python3-pyside6.qtwidgets

    prepare_clone_target_dir

    git clone --depth 1 "${URL_REPOSITORY}" "${HOME}/tfc"
    t_sudo mv "${HOME}/tfc/" "${INSTALL_DIR}/"
    t_sudo chown -R root "${INSTALL_DIR}/"

    verify_tcb_requirements_files
    verify_files

    ensure_uv "${INSTALL_DIR}/uv-bin" "t_sudo"
    create_venv "${INSTALL_DIR}/venv" "t_sudo"
    t_sudo "${UV_BIN}" pip install --python "${INSTALL_DIR}/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements-relay.txt" --require-hashes --no-deps
    t_sudo env "${CARGO_ENV[@]}" "${CARGO_BIN}" fetch --locked --manifest-path "${INSTALL_DIR}/reed_solomon/Cargo.toml"
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "t_sudo"

    local onion_grater_profile="${INSTALL_DIR}/${INSTALL_SUBDIR}/os_specific/tails/tfc.yml"
    update_onion_grater_profile_python_version "${onion_grater_profile}" "t_sudo"

    t_sudo mv "${INSTALL_DIR}/assets/tfc.png"                                      "/usr/share/pixmaps/tfc.png"
    t_sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-relay-tails.desktop" "/usr/share/applications/"
    t_sudo mv "${onion_grater_profile}"                                          "/etc/onion-grater.d/"

    # Remove unnecessary files
    remove_unused_files "t_sudo"
    t_sudo rm    "${INSTALL_DIR}/tfc-receiver.py"
    t_sudo rm    "${INSTALL_DIR}/tfc-transmitter.py"

    install_complete "Installation of the TFC Relay configuration is now complete."
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                            Qubes configuration                            │
# └───────────────────────────────────────────────────────────────────────────┘

function install_tfc_configuration_qubes_src {
    # Qubes Source VM installation configuration for Debian 10 domains.
    steps_before_network_kill

    verify_files
    create_user_data_dir

    create_venv "${INSTALL_DIR}/venv" "sudo"
    install_to_venv "${tcb_packages[@]}"
    install_downloaded_wiki "${INSTALL_DIR}" sudo
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                             "/usr/share/pixmaps/tfc.png"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-transmitter-qubes.desktop"  "/usr/share/applications/"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-qubes-transmitter"          "/usr/bin/tfc-transmitter"

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"
    sudo rm    "${INSTALL_DIR}/tfc-receiver.py"
    sudo rm    "${INSTALL_DIR}/tfc-relay.py"

    install_complete_qubes
}

function install_tfc_configuration_qubes_dst {
    # Qubes Destination VM installation configuration for Debian 10 domains.
    steps_before_network_kill

    verify_files
    create_user_data_dir

    # Configure listening service for qrexec RPC
    sudo mv -T "${INSTALL_DIR}/${INSTALL_SUBDIR}/os_specific/qubes" "${INSTALL_DIR}/qubes"
    sudo ln -sf "${INSTALL_DIR}/qubes/service.sh" /etc/qubes-rpc/tfc.NetworkerDestination
    sudo chmod a+x "${INSTALL_DIR}/qubes/writer.py"
    sudo chmod a+x "${INSTALL_DIR}/qubes/service.sh"

    create_venv "${INSTALL_DIR}/venv" "sudo"
    install_to_venv "${tcb_packages[@]}"
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                          "/usr/share/pixmaps/tfc.png"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-receiver-qubes.desktop"  "/usr/share/applications/"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-qubes-receiver"          "/usr/bin/tfc-receiver"

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"
    sudo rm "${INSTALL_DIR}/tfc-relay.py"
    sudo rm "${INSTALL_DIR}/tfc-transmitter.py"

    install_complete_qubes
}

function install_tfc_configuration_qubes_net {
    # Qubes Networked VM installation configuration for Debian 10 domains.
    steps_before_network_kill

    verify_files
    create_user_data_dir

    # Configure listening service for qrexec RPC
    sudo mv -T "${INSTALL_DIR}/${INSTALL_SUBDIR}/os_specific/qubes" "${INSTALL_DIR}/qubes"
    sudo ln -sf "${INSTALL_DIR}/qubes/service.sh" /etc/qubes-rpc/tfc.SourceNetworker
    sudo chmod a+x "${INSTALL_DIR}/qubes/writer.py"
    sudo chmod a+x "${INSTALL_DIR}/qubes/service.sh"

    create_venv "${INSTALL_DIR}/venv" "sudo"
    sudo "${UV_BIN}" pip install --python "${INSTALL_DIR}/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements-relay.txt" --require-hashes --no-deps
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                       "/usr/share/pixmaps/tfc.png"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-relay-qubes.desktop"  "/usr/share/applications/"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-qubes-relay"          "/usr/bin/tfc-relay"

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"
    sudo rm "${INSTALL_DIR}/tfc-receiver.py"
    sudo rm "${INSTALL_DIR}/tfc-transmitter.py"

    install_complete_qubes
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                        Local testing configurations                       │
# └───────────────────────────────────────────────────────────────────────────┘

# WARNING: These configurations do NOT provide any kind of endpoint security.

# ┌─────────────────┐
# │ Install configs │
# └─────────────────┘

function install_tfc_configuration_local_test {
    # Install TFC for local testing on a single computer.
    steps_before_network_kill

    verify_files
    # create_user_data_dir

    create_venv "${INSTALL_DIR}/venv" "sudo"
    sudo "${UV_BIN}" pip install --python "${INSTALL_DIR}/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements.txt"       --require-hashes --no-deps
    sudo "${UV_BIN}" pip install --python "${INSTALL_DIR}/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${INSTALL_DIR}/${INSTALL_SUBDIR}/requirements_files/requirements-relay.txt" --require-hashes --no-deps
    install_downloaded_wiki "${INSTALL_DIR}" sudo
    build_reed_solomon_extension "${INSTALL_DIR}" "${INSTALL_DIR}/venv/bin/python3" "sudo"

    sudo mv "${INSTALL_DIR}/assets/tfc.png"                                     "/usr/share/pixmaps/tfc.png"
    sudo rm -f                                                                  "/usr/share/applications/tfc-local-test.desktop"
    sudo mv "${INSTALL_DIR}/${INSTALL_LAUNCHERS_SUBDIR}/tfc-local-test.desktop" "/usr/share/applications/"
    if command -v update-desktop-database >/dev/null 2>&1; then
        sudo update-desktop-database "/usr/share/applications/"
    fi

    # Remove unnecessary files
    remove_packages "${tcb_packages[@]}"
    remove_unused_files "sudo"

    install_complete "Installation of TFC for local testing is now complete."
}

function install_tfc_configuration_developer {
    # Install TFC development configuration.
    #
    # This configuration will install TFC into `$HOME/tfc/`. This allows
    # you (the user) to easily make edits to the source between runs.
    # Note that it also means, that any malicious program with
    # user-level privileges is also able to modify the source files. For
    # more secure use on a single computer, select the local testing
    # install configuration, or preferably use the Qubes configuration.
    wait_for_system_package_manager
    ensure_bootstrap_packages

    wait_for_tor
    prepare_clone_target_dir

    install_dev_mode_system_dependencies

    git clone "${URL_REPOSITORY}" "${HOME}/tfc"
    download_wiki "${HOME}/tfc"
    ensure_uv "${HOME}/tfc/uv-bin"

    create_venv "${HOME}/tfc/venv"
    "${UV_BIN}" pip install --python "${HOME}/tfc/venv/bin/python3" --link-mode copy --no-managed-python --no-python-downloads -r "${HOME}/tfc/${INSTALL_SUBDIR}/requirements_files/requirements-dev.txt"
    env "${CARGO_ENV[@]}" "${CARGO_BIN}" fetch --locked --manifest-path "${HOME}/tfc/reed_solomon/Cargo.toml"
    build_reed_solomon_extension "${HOME}/tfc" "${HOME}/tfc/venv/bin/python3" ""
    install_downloaded_wiki "${HOME}/tfc"

    sudo cp "${HOME}/tfc/assets/tfc.png"                                               "/usr/share/pixmaps/tfc.png"
    sudo cp "${HOME}/tfc/${INSTALL_LAUNCHERS_SUBDIR}/tfc-dev.desktop"                  "/usr/share/applications/"
    sudo sed -i "s|/TFC_PROJECT_ROOT|${HOME}/tfc|g"                                    "/usr/share/applications/tfc-dev.desktop"

    # Set permissions
    chmod -R go-rwx "${HOME}/tfc"                                                       # Ensure no other user has access to the files
    find "${HOME}/tfc" -type d -exec chmod 700 {} +                                     # User has full access to directories
    find "${HOME}/tfc" -type f -exec chmod 600 {} +                                     # Give user read/write access to all files
    find "${HOME}/tfc" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod 700 {} +  # Give user execution rights to python/shell files

    # Remove unnecessary files
    sudo rm -f "/opt/install.sh"
    sudo rm -f "/opt/install.sh.asc"
    sudo rm -f "/opt/pubkey.asc"
    sudo rm -f "/opt/pubkey.gpg"

    add_serial_permissions

    install_complete "Installation of the TFC dev environment is now complete."
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                        Installer test configuration                       │
# └───────────────────────────────────────────────────────────────────────────┘

function test_installer {
    # Test that the installer's hashes match the files.
    # Note: This function is only used as part of the release pipeline.
    INSTALL_DIR='.'
    verify_tcb_requirements_files
    verify_files
}


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                                                                           │
# │                                                                           │
# │                                Main Routine                               │
# │                                                                           │
# │                                                                           │
# └───────────────────────────────────────────────────────────────────────────┘

# ┌───────────┐
# │ Utilities │
# └───────────┘

function parse_install_arguments {
    # Validate unattended options before any system changes or authentication.
    INSTALL_CONFIGURATION="${1-}"
    if (( $# == 0 )); then install_config_arg_error; fi
    shift

    case "${INSTALL_CONFIGURATION}" in
        tcb|relay|tails|local|qsrc|qdst|qnet|dev|test ) ;;
        * ) install_config_arg_error ;;
    esac

    while (( $# )); do
        case "$1" in
            --unattended ) UNATTENDED=true ;;
            --transmitter|--receiver )
                if [[ "${INSTALL_CONFIGURATION}" != tcb || -n "${TCB_ROLE}" ]]; then
                    exit_with_message 'Select exactly one TCB role, and only with the tcb configuration.'
                fi
                TCB_ROLE="${1#--}"
                UNATTENDED=true
                ;;
            * ) exit_with_message "Unknown installation option '$1'." ;;
        esac
        shift
    done

    if [[ "${UNATTENDED}" == true && "${INSTALL_CONFIGURATION}" == tcb && -z "${TCB_ROLE}" ]]; then
        exit_with_message 'Unattended TCB installation requires --transmitter or --receiver.'
    fi
    if [[ "${UNATTENDED}" == true && "${INSTALL_CONFIGURATION}" == tails ]]; then
        exit_with_message 'Unattended installation is unavailable for Tails.'
    fi
}

function sudo {
    # Keep unattended package installs and privilege checks from asking for input.
    if [[ "${UNATTENDED:-false}" == true ]]; then
        case "${1-}" in
            apt|apt-get )
                command sudo -n env DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none \
                    "$1" -o Dpkg::Options::=--force-confold "${@:2}"
                ;;
            * ) command sudo -n "$@" ;;
        esac
    else
        command sudo "$@"
    fi
}

function root_check {
    # Check that the installer was not launched as root.
    if [[ $EUID -eq 0 ]]; then
        exit_with_message "This installer must not be run as root."
    fi
}

function sudoer_check {
    # Check that the user who launched the installer can use sudo.

    # Tails allows sudo without the user `amnesia` being on sudoers list.
    if grep -q "Tails" /etc/os-release; then
        return
    fi

    # QubesOS also allows sudo without the user `user` being on sudoers list.
    if [ -d "/etc/qubes-rpc" ]; then
        return
    fi

    if sudo -n true 2>/dev/null; then
        return
    fi

    if [[ "${UNATTENDED}" == true ]]; then
        exit_with_message 'Unattended installation requires cached sudo credentials. Run sudo -v first.'
    fi
    if ! sudo -v; then
        exit_with_message "User ${USER} must be allowed to use sudo."
    fi
}

# ┌──────┐
# │ Main │
# └──────┘

set -euo pipefail

parse_install_arguments "$@"

if [[ "${INSTALL_CONFIGURATION}" == "test" ]]; then
    test_installer
    exit 0
fi

if [[ "$(get_os_release_field ID)" == pureos && "$(get_os_release_field VERSION_CODENAME)" != dawn ]]; then
    exit_with_message 'PureOS support requires the Dawn release.'
fi

root_check
sudoer_check
sudo_pwd=''

case "${INSTALL_CONFIGURATION}" in
    tcb    ) install_tfc_configuration_tcb;;
    relay  ) install_tfc_configuration_relay;;
    tails  ) install_tfc_configuration_relay_tails;;
    local  ) install_tfc_configuration_local_test;;
    qsrc   ) install_tfc_configuration_qubes_src;;
    qdst   ) install_tfc_configuration_qubes_dst;;
    qnet   ) install_tfc_configuration_qubes_net;;
    dev    ) install_tfc_configuration_developer;;
    *      ) install_config_arg_error;;
esac

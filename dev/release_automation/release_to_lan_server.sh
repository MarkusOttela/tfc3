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
# Publish a development release to the TFC LAN Git server.
#
# This file should have a .bashrc alias such as
# alias deploy_tfc='"$HOME/PycharmProjects/tfc/dev/release_automation/release_to_lan_server.sh"'


PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 1

get_tfc_release_items() {
    # List the checkout paths to clear and sync on the server.

    printf '%s\n' \
        assets \
        dev \
        install \
        reed_solomon \
        src \
        tests \
        scripts \
        .gitignore \
        .mypy.ini \
        pytest.ini \
        README.md \
        DEV-ONE-LINERS.md \
        LICENSE-3RD-PARTY.md \
        LICENSE.md \
        tfc-local-test.py \
        tfc-transmitter.py \
        tfc-relay.py \
        tfc-receiver.py
}

delete_tfc_files() {
    # Clear the release paths from the server's staging checkout.

    local remote_root="/home/maqp/tfc_dev_server/tfc_rsynced"
    local remote_command='rm -rf'
    local item

    # Remove retired release paths from existing staging checkouts.
    remote_command+=" $(printf '%q' "${remote_root}/qubes")"
    remote_command+=" $(printf '%q' "${remote_root}/DEVELOPMENT-ONE-LINERS.md")"
    while IFS= read -r item; do
        remote_command+=" $(printf '%q' "${remote_root}/${item}")"
    done < <(get_tfc_release_items)

    ssh -F /dev/null maqp@192.168.1.8 "${remote_command}"
}

update_tfc_files() {
    # Sync the selected paths to the server's staging checkout.

    local remote_root="maqp@192.168.1.8:/home/maqp/tfc_dev_server/tfc_rsynced/"

    ssh -F /dev/null maqp@192.168.1.8 'mkdir -p /home/maqp/tfc_dev_server/tfc_rsynced' || return 1

    get_tfc_release_items \
        | rsync -e 'ssh -F /dev/null' -avzr --progress --delete \
            --exclude='reed_solomon/target/' \
            --exclude='__pycache__/' \
            --exclude='*.pyc' \
            --exclude='.git/' \
            --exclude='dev/install_dev.sh.asc' \
            --exclude='dev/pubkey.asc' \
            --files-from=- "${PROJECT_ROOT}/" "${remote_root}"
}

run_pre_release_checks() (
    # Run the local pre-release checks from the checkout root.

    cd "${PROJECT_ROOT}" || return 1
    bash dev/release_automation/run_pre_release_checks.sh
)

push_to_tfc_repo() {
    # Commit, sign, and push on the server after the source files have been synced.

    ssh -F /dev/null maqp@192.168.1.8 '
        set -e
        install -m 644 /home/maqp/tfc_dev_server/tfc_rsynced/dev/dev_server/publish_release.sh \
            /home/maqp/tfc_dev_server/git_server/publish_release.sh
        bash /home/maqp/tfc_dev_server/git_server/publish_release.sh
    '
}

deploy_tfc() {
    # Generate and sign the wiki before publishing the development release.

    bash "${PROJECT_ROOT}_wiki/deploy_wiki.sh" || return 1
    bash "${PROJECT_ROOT}/dev/dev_server/sign_wiki.sh" maqp@192.168.1.8 || return 1
    run_pre_release_checks || return 1
    delete_tfc_files || return 1
    update_tfc_files || return 1
    push_to_tfc_repo || return 1
}

deploy_tfc

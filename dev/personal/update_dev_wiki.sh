#!/usr/bin/env bash

# TFC - Onion-routed, endpoint secure messaging system
# Copyright (C) 2013-2027  Markus Ottela
#
# This file is part of TFC.
# TFC is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# TFC is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
# PURPOSE. See the GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License along with TFC.
# If not, see <https://www.gnu.org/licenses/>.
#
# ---
#
# Render the master wiki for the local Transmitter Program's Help viewer.


set -euo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WIKI_SOURCE="${1:-${PROJECT_ROOT}_wiki}"
WIKI_DESTINATION="${PROJECT_ROOT}/wiki"
PYTHON_BIN="${PROJECT_ROOT}/venv/bin/python3"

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

if [[ ! -f "${WIKI_SOURCE}/Help.md" ]]; then
    printf 'Expected the wiki checkout at %s\n' "${WIKI_SOURCE}" >&2
    exit 1
fi
if [[ ! -x "${PYTHON_BIN}" ]]; then
    printf 'Expected the development Python environment at %s\n' "${PYTHON_BIN}" >&2
    exit 1
fi

# Serialize refreshes without leaving a lock file in the checkout.
exec {wiki_lock}<"${PROJECT_ROOT}"
flock "${wiki_lock}"

if ! "${PYTHON_BIN}" -c 'from markdown_it.main import MarkdownIt; MarkdownIt("gfm-like2", {"linkify": False})' >/dev/null 2>&1; then
    requirements="${PROJECT_ROOT}/install/requirements_files/requirements-wiki.txt"
    uv_bin="$(command -v uv || true)"
    if [[ -z "${uv_bin}" ]]; then
        uv_bin="${HOME}/.cache/tfc/uv-bin/uv"
    fi
    if [[ -x "${uv_bin}" ]]; then
        "${uv_bin}" pip install --python "${PYTHON_BIN}" --link-mode copy --no-managed-python --no-python-downloads \
            --require-hashes --no-deps -r "${requirements}"
    else
        "${PYTHON_BIN}" -m pip install --require-hashes --no-deps -r "${requirements}"
    fi
fi

preview="$(mktemp -d "${PROJECT_ROOT}/.wiki-preview.XXXXXXXX")"
cleanup() {
    # Restore the prior preview if the second rename did not complete.
    if [[ -e "${preview}/previous" || -L "${preview}/previous" ]] \
        && [[ ! -e "${WIKI_DESTINATION}" && ! -L "${WIKI_DESTINATION}" ]]; then
        mv -T -- "${preview}/previous" "${WIKI_DESTINATION}" || return
    fi
    rm -r -- "${preview}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -- "${preview}/wiki"
for article in "${WIKI_SOURCE}/"*.md; do
    if [[ "${article##*/}" != Home.md ]]; then
        cp -- "${article}" "${preview}/wiki/"
    fi
done
for directory in images files; do
    if [[ -d "${WIKI_SOURCE}/${directory}" ]]; then
        cp -a -- "${WIKI_SOURCE}/${directory}" "${preview}/wiki/"
    fi
done

cd -- "${PROJECT_ROOT}"
render_wiki_diagrams "${preview}/wiki"
"${PYTHON_BIN}" -m src.gui.transmitter.help.render_wiki "${preview}/wiki" --transmitter

if [[ -e "${WIKI_DESTINATION}" || -L "${WIKI_DESTINATION}" ]]; then
    mv -T -- "${WIKI_DESTINATION}" "${preview}/previous"
fi
mv -T -- "${preview}/wiki" "${WIKI_DESTINATION}"
printf 'Refreshed local Help in %s\n' "${WIKI_DESTINATION}"

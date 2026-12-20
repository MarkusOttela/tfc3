#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
TFC - Onion-routed, endpoint secure messaging system
Copyright (C) 2013-2027  Markus Ottela

This file is part of TFC.

TFC is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation,
either version 3 of the License, or (at your option) any later version.

TFC is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with TFC. If not, see <https://www.gnu.org/licenses/>.

---

This file updates TFC's endpoint, relay, development, and wiki requirements.

TCB configuration does not need networking related packets,
and the dev configuration has its own libraries like mypy.
"""

import hashlib
import json
import os
import shutil
import subprocess
import urllib.request

from enum import StrEnum
from pathlib import Path
from typing import Optional as O


SCRIPT_DIR    = Path(__file__).resolve().parent
PROJECT_ROOT  = SCRIPT_DIR.parent.parent
DOWNLOAD_ROOT = PROJECT_ROOT / '.dependency_downloads'

REQ_FILE_DEV  = str(PROJECT_ROOT / 'install' / 'requirements_files' / 'requirements-dev.txt')
REQ_FILE_NET  = str(PROJECT_ROOT / 'install' / 'requirements_files' / 'requirements-relay.txt')
REQ_FILE_TCB  = str(PROJECT_ROOT / 'install' / 'requirements_files' / 'requirements.txt')
REQ_FILE_WIKI = str(PROJECT_ROOT / 'install' / 'requirements_files' / 'requirements-wiki.txt')

persistent = False  # When True, uses cached dependencies.


class UID(StrEnum):
    """Identify dependencies by their pip package names."""

    ARGON2_CFFI          = 'argon2-cffi'
    ARGON2_CFFI_BINDINGS = 'argon2-cffi-bindings'
    BLINKER              = 'blinker'
    CERTIFI              = 'certifi'
    CFFI                 = 'cffi'
    CHARSET_NORMALIZER   = 'charset-normalizer'
    CLICK                = 'click'
    COVERAGE             = 'coverage'
    CRYPTOGRAPHY         = 'cryptography'
    EXECNET              = 'execnet'
    FLASK                = 'Flask'
    IDNA                 = 'idna'
    INICONFIG            = 'iniconfig'
    ITSDANGEROUS         = 'itsdangerous'
    JINJA2               = 'Jinja2'
    LIBRT                = 'librt'
    MARKDOWN_IT_PY       = 'markdown-it-py'
    MARKUPSAFE           = 'MarkupSafe'
    MCCABE               = 'mccabe'
    MDURL                = 'mdurl'
    MYPY                 = 'mypy'
    MYPY_EXTENSIONS      = 'mypy-extensions'
    PACKAGING            = 'packaging'
    PATHSPEC             = 'pathspec'
    PLUGGY               = 'pluggy'
    PYCODESTYLE          = 'pycodestyle'
    PYCPARSER            = 'pycparser'
    PYDOCSTYLE           = 'pydocstyle'
    PYFLAKES             = 'pyflakes'
    PYLAMA               = 'pylama'
    PYNACL               = 'PyNaCl'
    PYSIDE6_ESSENTIALS   = 'PySide6-Essentials'
    PYSERIAL             = 'pyserial'
    PYSOCKS              = 'PySocks'
    PYTEST               = 'pytest'
    PYTEST_COV           = 'pytest-cov'
    PYTEST_RERUNFAILURES = 'pytest-rerunfailures'
    PYTEST_XDIST         = 'pytest-xdist'
    REQUESTS             = 'requests'
    SETUPTOOLS           = 'setuptools'
    SHIBOKEN6            = 'shiboken6'
    SNOWBALLSTEMMER      = 'snowballstemmer'
    STEM                 = 'stem'
    TYPES_PYSERIAL       = 'types-pyserial'
    TYPING_EXTENSIONS    = 'typing-extensions'
    URLLIB3              = 'urllib3'
    WERKZEUG             = 'Werkzeug'


def create_file_digest(file_name: str) -> str:
    """Create the SHA512 digest of a dependency file."""
    with open(file_name, 'rb') as f:
        data = f.read()
    digest = hashlib.sha512(data).hexdigest()
    return digest


def create_and_change_to_download_directory() -> None:
    """Create download directory for the dependencies."""
    if DOWNLOAD_ROOT.exists() and not persistent:
        shutil.rmtree(DOWNLOAD_ROOT)

    DOWNLOAD_ROOT.mkdir(parents=True, exist_ok=True)
    os.chdir(DOWNLOAD_ROOT)


class Dependency(object):
    """A dependency object represents one dependency installed with PIP."""

    def __init__(self,
                 uid               : UID,
                 name              : str,
                 sub_dependencies  : O[list[UID]],
                 description_dict  : O[dict[str, str]] = None,
                 pinned_version    : O[str]            = None,
                 is_dev_dependency : bool              = False
                 ) -> None:
        """Create new Dependency object."""
        self.uid               = uid
        self.stylized_name     = name
        self.description_dict  = description_dict
        self.sub_dependencies  = sub_dependencies
        self.hash_dict         = dict()  # Filename : SHA512 hash
        self.pinned_version    = pinned_version  # type: O[str]
        self.latest_version    = None
        self.version_to_use    = None
        self.is_dev_dependency = is_dev_dependency

    @staticmethod
    def release_is_irrelevant(url: str) -> bool:
        """Return True if release file candidate is irrelevant."""
        if any(string in url for string in ['macosx', 'win', 'cp27', 'cpu310']):
            return True

        return False

    def fetch_attributes(self) -> None:
        """Download packages from PyPI and parse attributes."""
        self.setup()

        # Obtain dependency release data from PyPi JSON API
        req      = urllib.request.urlopen(f"https://pypi.org/pypi/{self.uid.value}/json")
        dep_data = json.loads(req.read())

        # Determine latest version
        self.latest_version = dep_data['info']['version']
        self.version_to_use = self.latest_version if self.pinned_version is None else self.pinned_version

        # Obtain SHA512 hash of every available Linux version for supported Python versions.
        for release_file in dep_data['releases'][self.version_to_use]:
            file_url  = release_file['url']
            file_name = file_url.split('/')[-1]

            if self.release_is_irrelevant(file_url):
                continue

            while True:
                subprocess.Popen(f"wget -T 30 {file_url} -q", shell=True).wait()
                if not os.path.isfile(file_name):
                    print("Download failed. Trying again.")
                    continue
                break
            self.hash_dict[file_name] = create_file_digest(file_name)
            print(f"{self.hash_dict[file_name]} - {file_name}")

        self.teardown()

    def generate_dev_string(self, file_name: str) -> str:
        """Return requirements-dev.txt string for the dependency.
        E.g. (for latest)
            MarkupSafe>=1.1.1
        or (for pinned)
            idna==2.10
        """
        requirements_string = ''

        # Add description for the dependency
        if self.description_dict is not None:
            if file_name in self.description_dict.keys():
                description = self.description_dict[file_name]
                requirements_string += f"\n# {description}\n"

        # Check of version needs to be pinned to some specific value
        if self.pinned_version is None:
            requirements_string += f"{self.uid.value}>={self.latest_version}\n"
        else:
            requirements_string += f"{self.uid.value}=={self.pinned_version}\n"

        return requirements_string

    def generate_production_string(self, file_name: str, max_spacing: int) -> str:
        """Generate requirements-file string for dependency."""
        requirements_string = ''

        # Add description for the dependency
        if self.description_dict is not None:
            if file_name in self.description_dict.keys():
                description         = self.description_dict[file_name]
                requirements_string = f"\n# {description}\n"

        # Parse string
        name_and_version = f"{self.uid.value}=={self.version_to_use}"
        spacing          = (max_spacing - len(name_and_version)) * ' '

        for i, file_name in enumerate(list(self.hash_dict.keys())):
            if i == 0:
                requirements_string += name_and_version
                requirements_string += spacing
                requirements_string += f'  --hash=sha512:{self.hash_dict[file_name]}'
            else:
                requirements_string += ' \\\n'
                requirements_string += max_spacing * ' '
                requirements_string += f'  --hash=sha512:{self.hash_dict[file_name]}'
        requirements_string += '\n'

        return requirements_string

    def setup(self):
        """Create new directory to download the dependency and its sub dependencies."""
        dependency_dir = DOWNLOAD_ROOT / self.uid.name
        if dependency_dir.exists() and not persistent:
            shutil.rmtree(dependency_dir)
        dependency_dir.mkdir(exist_ok=True)
        os.chdir(dependency_dir)

    def teardown(self):
        """Remove the download dir."""
        os.chdir(DOWNLOAD_ROOT)
        if not persistent:
            shutil.rmtree(DOWNLOAD_ROOT / self.uid.name, ignore_errors=True)


class RequirementsFile(object):
    """RequirementsFile object contains list of dependencies and their hashes."""

    def __init__(self,
                 file_name       : str,
                 dependency_dict : dict[UID, Dependency],
                 dependencies    : list[UID]
                 ) -> None:
        self.file_name       = file_name
        self.dependency_dict = dependency_dict
        self.dependencies    = dependencies

    def generate_file(self):
        """Generate the requirements-file."""
        with open(f'{self.file_name}', 'w+') as f:

            dependency_uid_list = []
            for dependency_uid in self.dependencies:
                dependency_uid_list.append(dependency_uid)
                dependency = self.dependency_dict[dependency_uid]
                self.check_sub_dependencies(dependency_uid_list, dependency)

            if len(dependency_uid_list) > 1:
                f.writelines('# Sub-dependencies are listed below dependencies\n')

            dependency_list = [self.dependency_dict[d] for d in dependency_uid_list]
            max_spacing     = max([len(f'{d.uid.value}=={d.version_to_use}') for d in dependency_list])

            for dependency_uid in dependency_uid_list:
                dependency = self.dependency_dict[dependency_uid]

                if self.file_name == REQ_FILE_DEV:
                    f.writelines(dependency.generate_dev_string(self.file_name))
                else:
                    f.writelines(dependency.generate_production_string(self.file_name, max_spacing))

    def check_sub_dependencies(self,
                               dependency_uid_list : list[UID],
                               dependency          : Dependency
                               ) -> None:
        """Add subdependencies of dependency to list of dependency UIDs."""
        if dependency.sub_dependencies is not None:
            for sub_dependency_uid in dependency.sub_dependencies:
                if sub_dependency_uid not in dependency_uid_list:
                    dependency_uid_list.append(sub_dependency_uid)

                sub_dependency = self.dependency_dict[sub_dependency_uid]

                # Recursive search of deeper sub-dependencies
                self.check_sub_dependencies(dependency_uid_list, sub_dependency)


def main() -> None:
    """Create new requirements-files with pinned hashes."""

    create_and_change_to_download_directory()

    argon2_dec              = {REQ_FILE_DEV : 'Argon2 Password Hashing Function (Derives keys that protect persistent user data)',
                               REQ_FILE_TCB : 'Argon2 Password Hashing Function (Derives keys that protect persistent user data)',
                               REQ_FILE_NET : 'Argon2 Password Hashing Function (Not needed but allows importing from src.common.crypto)'}

    cryptography_desc       = {REQ_FILE_DEV : 'cryptography (pyca) (Provides X448 key exchange)',
                               REQ_FILE_TCB : 'cryptography (pyca) (Handles TCB-side X448 key exchange)',
                               REQ_FILE_NET : 'cryptography (pyca) (Handles URL token derivation and and derives TFC account from Onion Service private key))'}

    flask_desc              = {REQ_FILE_DEV : 'Flask (Onion Service web server that serves TFC public keys and ciphertexts to contacts)',
                               REQ_FILE_NET : 'Flask (Onion Service web server that serves TFC public keys and ciphertexts to contacts)'}

    markdown_it_py_desc     = {REQ_FILE_WIKI : 'Markdown-it-py (Renders the signed wiki bundle during installation)'}

    mypy_desc               = {REQ_FILE_DEV : 'mypy (Static type checking tool)'}

    pylama_desc             = {REQ_FILE_DEV : 'PyLama (Code audit tool for Python)'}

    pynacl_desc             = {REQ_FILE_DEV : 'PyNaCl (pyca) (Handles TCB-side XChaCha20-Poly1305 symmetric encryption and Derives TFC account from Onion Service private key)',
                               REQ_FILE_NET : 'PyNaCl (pyca) (Derives TFC account from Onion Service private key)',
                               REQ_FILE_TCB : 'PyNaCl (pyca) (Handles TCB-side XChaCha20-Poly1305 symmetric encryption)'}

    pyside6_essentials_desc = {REQ_FILE_DEV : 'PySide6 Essentials (Provides the TFC GUI)',
                               REQ_FILE_NET : 'PySide6 Essentials (Provides the Relay Program GUI)',
                               REQ_FILE_TCB : 'PySide6 Essentials (Provides the Transmitter/Receiver Program GUI)'}

    pyserial_desc           = {REQ_FILE_DEV : 'pySerial (Connects the Source/Destination Computer to the Networked Computer)',
                               REQ_FILE_NET : 'pySerial (Connects the Source/Destination Computer to the Networked Computer)',
                               REQ_FILE_TCB : 'pySerial (Connects the Source/Destination Computer to the Networked Computer)'}

    pysocks_desc            = {REQ_FILE_DEV : 'PySocks (Routes Requests library through SOCKS5 proxy making Onion Service connections possible)',
                               REQ_FILE_NET : 'PySocks (Routes Requests library through SOCKS5 proxy making Onion Service connections possible)'}

    pytest_desc             = {REQ_FILE_DEV : 'pytest (Test framework)'}

    pytest_cov_desc         = {REQ_FILE_DEV : 'pytest-cov (Pytest plugin for measuring coverage)'}

    pytest_rerun_desc       = {REQ_FILE_DEV : 'pytest-rerunfailures (Retries failed end-to-end tests)'}

    pytest_xdist_desc       = {REQ_FILE_DEV : 'xdist (Pytest distributed testing plugin)'}

    requests_desc           = {REQ_FILE_DEV : "Requests (Connects to the contact's Tor Onion Service)",
                               REQ_FILE_NET : "Requests (Connects to the contact's Tor Onion Service)"}

    stem_desc               = {REQ_FILE_DEV : 'Stem (Connects to Tor and manages Onion Services)',
                               REQ_FILE_NET : 'Stem (Connects to Tor and manages Onion Services)'}

    argon2_cffi_deps          = [UID.ARGON2_CFFI_BINDINGS]
    argon2_cffi_bindings_deps = [UID.CFFI]
    cffi_deps                 = [UID.PYCPARSER]
    cryptography_deps         = [UID.CFFI]
    flask_deps                = [UID.BLINKER,
                                 UID.CLICK,
                                 UID.ITSDANGEROUS,
                                 UID.JINJA2,
                                 UID.WERKZEUG]
    jinja2_deps               = [UID.MARKUPSAFE]
    markdown_it_py_deps       = [UID.MDURL]
    mypy_deps                 = [UID.MYPY_EXTENSIONS,
                                 UID.TYPING_EXTENSIONS,
                                 UID.PATHSPEC, UID.LIBRT]
    pydocstyle_deps           = [UID.SNOWBALLSTEMMER]
    pylama_deps               = [UID.MCCABE,
                                 UID.PYCODESTYLE,
                                 UID.PYDOCSTYLE,
                                 UID.PYFLAKES]
    pynacl_deps               = [UID.CFFI]
    pyside6_essentials_deps   = [UID.SHIBOKEN6]
    pytest_deps               = [UID.INICONFIG,
                                 UID.PACKAGING,
                                 UID.PLUGGY]
    pytest_cov_deps           = [UID.COVERAGE,
                                 UID.PYTEST]
    pytest_rerun_deps         = [UID.PACKAGING,
                                 UID.PYTEST]
    pytest_xdist_deps         = [UID.EXECNET,
                                 UID.PYTEST]
    requests_deps             = [UID.CERTIFI,
                                 UID.CHARSET_NORMALIZER,
                                 UID.IDNA,
                                 UID.URLLIB3]

    dependency_dict = {
        UID.ARGON2_CFFI:          Dependency(UID.ARGON2_CFFI,          'argon2-cffi',          sub_dependencies=argon2_cffi_deps,         description_dict=argon2_dec                                     ),
        UID.ARGON2_CFFI_BINDINGS: Dependency(UID.ARGON2_CFFI_BINDINGS, 'Argon2 CFFI Bindings', sub_dependencies=argon2_cffi_bindings_deps                                                                 ),
        UID.BLINKER:              Dependency(UID.BLINKER,              'Blinker',              sub_dependencies=None                                                                                      ),
        UID.CERTIFI:              Dependency(UID.CERTIFI,              'Certifi',              sub_dependencies=None                                                                                      ),
        UID.CFFI:                 Dependency(UID.CFFI,                 'CFFI',                 sub_dependencies=cffi_deps                                                                                 ),
        UID.CHARSET_NORMALIZER:   Dependency(UID.CHARSET_NORMALIZER,   'Charset Normalizer',   sub_dependencies=None,                                                               pinned_version='2.1.1'),
        UID.CLICK:                Dependency(UID.CLICK,                'Click',                sub_dependencies=None                                                                                      ),
        UID.COVERAGE:             Dependency(UID.COVERAGE,             'Coverage.py',          sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.CRYPTOGRAPHY:         Dependency(UID.CRYPTOGRAPHY,         'cryptography',         sub_dependencies=cryptography_deps,        description_dict=cryptography_desc                              ),
        UID.EXECNET:              Dependency(UID.EXECNET,              'execnet',              sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.FLASK:                Dependency(UID.FLASK,                'Flask',                sub_dependencies=flask_deps,               description_dict=flask_desc                                     ),
        UID.IDNA:                 Dependency(UID.IDNA,                 'IDNA',                 sub_dependencies=None                                                                                      ),
        UID.INICONFIG:            Dependency(UID.INICONFIG,            'iniconfig',            sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.ITSDANGEROUS:         Dependency(UID.ITSDANGEROUS,         'ItsDangerous',         sub_dependencies=None                                                                                      ),
        UID.JINJA2:               Dependency(UID.JINJA2,               'Jinja2',               sub_dependencies=jinja2_deps                                                                               ),
        UID.LIBRT:                Dependency(UID.LIBRT,                'librt',                sub_dependencies=None                                                                                      ),
        UID.MARKDOWN_IT_PY:       Dependency(UID.MARKDOWN_IT_PY,       'Markdown-it-py',       sub_dependencies=markdown_it_py_deps,     description_dict=markdown_it_py_desc                            ),
        UID.MARKUPSAFE:           Dependency(UID.MARKUPSAFE,           'MarkupSafe',           sub_dependencies=None                                                                                      ),
        UID.MCCABE:               Dependency(UID.MCCABE,               'McCabe',               sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.MDURL:                Dependency(UID.MDURL,                'mdurl',                 sub_dependencies=None                                                                                      ),
        UID.MYPY:                 Dependency(UID.MYPY,                 'mypy',                 sub_dependencies=mypy_deps,                description_dict=mypy_desc,               is_dev_dependency=True),
        UID.MYPY_EXTENSIONS:      Dependency(UID.MYPY_EXTENSIONS,      'Mypy Extensions',      sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PACKAGING:            Dependency(UID.PACKAGING,            'packaging',            sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PATHSPEC:             Dependency(UID.PATHSPEC,             'pathspec',             sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PLUGGY:               Dependency(UID.PLUGGY,               'pluggy',               sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PYCODESTYLE:          Dependency(UID.PYCODESTYLE,          'pycodestyle',          sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PYCPARSER:            Dependency(UID.PYCPARSER,            'pycparser',            sub_dependencies=None                                                                                      ),
        UID.PYDOCSTYLE:           Dependency(UID.PYDOCSTYLE,           'pydocstyle',           sub_dependencies=pydocstyle_deps,                                                    is_dev_dependency=True),
        UID.PYFLAKES:             Dependency(UID.PYFLAKES,             'Pyflakes',             sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.PYLAMA:               Dependency(UID.PYLAMA,               'Pylama',               sub_dependencies=pylama_deps,              description_dict=pylama_desc,             is_dev_dependency=True),
        UID.PYNACL:               Dependency(UID.PYNACL,               'PyNaCl',               sub_dependencies=pynacl_deps,              description_dict=pynacl_desc                                    ),
        UID.PYSIDE6_ESSENTIALS:   Dependency(UID.PYSIDE6_ESSENTIALS,   'PySide6 Essentials',   sub_dependencies=pyside6_essentials_deps,  description_dict=pyside6_essentials_desc                        ),
        UID.PYSERIAL:             Dependency(UID.PYSERIAL,             'pySerial',             sub_dependencies=None,                     description_dict=pyserial_desc                                  ),
        UID.PYSOCKS:              Dependency(UID.PYSOCKS,              'PySocks',              sub_dependencies=None,                     description_dict=pysocks_desc                                   ),
        UID.PYTEST:               Dependency(UID.PYTEST,               'pytest',               sub_dependencies=pytest_deps,              description_dict=pytest_desc,             is_dev_dependency=True),
        UID.PYTEST_COV:           Dependency(UID.PYTEST_COV,           'pytest-cov',           sub_dependencies=pytest_cov_deps,          description_dict=pytest_cov_desc,         is_dev_dependency=True),
        UID.PYTEST_RERUNFAILURES: Dependency(UID.PYTEST_RERUNFAILURES, 'pytest-rerunfailures', sub_dependencies=pytest_rerun_deps,        description_dict=pytest_rerun_desc,       is_dev_dependency=True),
        UID.PYTEST_XDIST:         Dependency(UID.PYTEST_XDIST,         'xdist',                sub_dependencies=pytest_xdist_deps,        description_dict=pytest_xdist_desc,       is_dev_dependency=True),
        UID.REQUESTS:             Dependency(UID.REQUESTS,             'Requests',             sub_dependencies=requests_deps,            description_dict=requests_desc                                  ),
        UID.SETUPTOOLS:           Dependency(UID.SETUPTOOLS,           'Setuptools',           sub_dependencies=None                                                                                      ),
        UID.SHIBOKEN6:            Dependency(UID.SHIBOKEN6,            'Shiboken6',            sub_dependencies=None                                                                                      ),
        UID.SNOWBALLSTEMMER:      Dependency(UID.SNOWBALLSTEMMER,      'snowballstemmer',      sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.STEM:                 Dependency(UID.STEM,                 'Stem',                 sub_dependencies=None,                     description_dict=stem_desc                                      ),
        UID.TYPES_PYSERIAL:       Dependency(UID.TYPES_PYSERIAL,       'types-pyserial',        sub_dependencies=None,                                                               is_dev_dependency=True),
        UID.TYPING_EXTENSIONS:    Dependency(UID.TYPING_EXTENSIONS,    'Typing Extensions',    sub_dependencies=None                                                                                      ),
        UID.URLLIB3:              Dependency(UID.URLLIB3,              'urllib3',              sub_dependencies=None                                                                                      ),
        UID.WERKZEUG:             Dependency(UID.WERKZEUG,             'Werkzeug',             sub_dependencies=None                                                                                      ),
    }

    for d in dependency_dict.keys():
        if os.path.isdir(d.name):
            shutil.rmtree(f'{d.name}/')

    for dependency_uid in dependency_dict.keys():
        dependency = dependency_dict[dependency_uid]
        dependency.fetch_attributes()

    requirements     = RequirementsFile(file_name       = REQ_FILE_TCB,
                                        dependency_dict = dependency_dict,
                                        dependencies    = [UID.PYSIDE6_ESSENTIALS,
                                                           UID.PYSERIAL,
                                                           UID.ARGON2_CFFI,
                                                           UID.CRYPTOGRAPHY,
                                                           UID.PYNACL,
                                                           UID.SETUPTOOLS])

    requirements_r   = RequirementsFile(file_name       = REQ_FILE_NET,
                                        dependency_dict = dependency_dict,
                                        dependencies    = [UID.PYSIDE6_ESSENTIALS,
                                                           UID.PYSERIAL,
                                                           UID.STEM,
                                                           UID.PYSOCKS,
                                                           UID.REQUESTS,
                                                           UID.FLASK,
                                                           UID.CRYPTOGRAPHY,
                                                           UID.PYNACL,
                                                           UID.SETUPTOOLS,
                                                           UID.ARGON2_CFFI])

    requirements_dev = RequirementsFile(file_name       = REQ_FILE_DEV,
                                        dependency_dict = dependency_dict,
                                        dependencies    = [UID.PYSIDE6_ESSENTIALS,
                                                           UID.ARGON2_CFFI,
                                                           UID.CRYPTOGRAPHY,
                                                           UID.FLASK,
                                                           UID.MYPY,
                                                           UID.PYLAMA,
                                                           UID.PYNACL,
                                                           UID.PYSERIAL,
                                                           UID.TYPES_PYSERIAL,
                                                           UID.PYSOCKS,
                                                           UID.PYTEST,
                                                           UID.PYTEST_COV,
                                                           UID.PYTEST_RERUNFAILURES,
                                                           UID.PYTEST_XDIST,
                                                           UID.REQUESTS,
                                                           UID.SETUPTOOLS,
                                                           UID.STEM])

    requirements_wiki = RequirementsFile(file_name       = REQ_FILE_WIKI,
                                         dependency_dict = dependency_dict,
                                         dependencies    = [UID.MARKDOWN_IT_PY])

    for f in (requirements, requirements_r, requirements_dev, requirements_wiki):
        f.generate_file()


if __name__ == '__main__':
    main()

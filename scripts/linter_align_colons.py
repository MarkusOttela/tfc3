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
"""

import ast

from pathlib import Path
from typing import Optional as O


MAX_DIFF = 6
TABSIZE  = 4


def collect_annotation_colons(source: str) -> dict[int, tuple[int, int, O[ast.arguments]]]:
    """Return annotation colon positions, natural columns, and signature groups.

    AST target boundaries locate the annotation delimiter without confusing it
    with colons in defaults, strings, slices, dictionaries, or block headers.
    Lines with multiple annotations are excluded because they are inline layouts.
    """
    tree  = ast.parse(source)
    lines = source.splitlines()

    colons   : dict[int, tuple[int, int, O[ast.arguments]]] = {}
    multiple : set[int]                                     = set()

    def record(line_number : int,
               byte_offset : int,
               signature   : O[ast.arguments],
               ) -> None:
        """Record the colon immediately following an annotated name or target."""
        if line_number in multiple:
            return
        if line_number in colons:
            del colons[line_number]
            multiple.add(line_number)
            return

        line       = lines[line_number - 1]
        target_end = len(line.encode()[:byte_offset].decode())

        colon_index = target_end
        while colon_index < len(line) and line[colon_index].isspace():
            colon_index += 1

        if colon_index == len(line) or line[colon_index] != ':':
            return

        actual_column  = len(line[:colon_index].expandtabs(TABSIZE))
        natural_column = len(f'{line[:target_end]} '.expandtabs(TABSIZE))

        colons[line_number] = actual_column, natural_column, signature

    for node in ast.walk(tree):
        if isinstance(node, ast.arguments):
            parameters = node.posonlyargs + node.args + node.kwonlyargs
            if node.vararg is not None:
                parameters.append(node.vararg)
            if node.kwarg is not None:
                parameters.append(node.kwarg)

            for parameter in parameters:
                if parameter.annotation is not None:
                    name_end = parameter.col_offset + len(parameter.arg.encode())
                    record(parameter.lineno, name_end, node)

        elif isinstance(node, ast.AnnAssign):
            target = node.target
            if target.end_lineno is not None and target.end_col_offset is not None:
                record(target.end_lineno, target.end_col_offset, None)

    return colons


def lint_unaligned_colons(root: Path) -> int:
    """Print misaligned annotation lines without editing files.

    All annotated parameters in a signature must align regardless of name lengths,
    including across separators, comments, and multiline annotations or defaults.
    Assignment runs follow the equals linter's width heuristic: similar widths
    must align; widely different widths may use unpadded colons. Consistent grids
    always pass.
    Blank lines, comments, and unannotated lines end assignment runs.
    Single annotations are ignored because they have no vertical alignment peer.
    """
    findings = 0

    for py_file in sorted(root.rglob('*.py')):
        try:
            source = py_file.read_text(encoding='utf-8')
            colons = collect_annotation_colons(source)
        except (OSError, UnicodeError, SyntaxError) as error:
            findings += 1
            print(f'{py_file}: cannot check annotations: {error}')
            continue

        previous_line = 0

        run       : list[tuple[int, int, int]] = []
        signature : O[ast.arguments]           = None

        def flush_run() -> None:
            """Report a run that violates its parameter or assignment layout."""
            nonlocal findings
            if len(run) > 1:
                actual_columns  = [actual_  for _, actual_, _  in run]
                natural_columns = [natural_ for _, _, natural_ in run]

                aligned_grid   = len(set(actual_columns)) == 1
                natural_spread = max(natural_columns) - min(natural_columns)

                if not aligned_grid:
                    for line_number_, actual_, natural_ in run:
                        if signature is not None or natural_spread <= MAX_DIFF or actual_ > natural_:
                            findings += 1
                            print(f'{py_file}:{line_number_}')
            run.clear()

        for line_number, annotation in sorted(colons.items()):
            actual, natural, current_signature = annotation
            if (current_signature is not signature
                    or (current_signature is None and line_number != previous_line + 1)):
                flush_run()

            signature = current_signature
            run.append((line_number, actual, natural))
            previous_line = line_number

        flush_run()

    if findings == 0:
        print('\nalign_colons: OK')
    return findings


def run_linter_align_colons() -> int:
    """Check source annotation alignment using the equals linter's default root."""
    project_root = Path(__file__).resolve().parents[1]
    return int(lint_unaligned_colons(project_root / 'src') != 0)


if __name__ == '__main__':
    raise SystemExit(run_linter_align_colons())

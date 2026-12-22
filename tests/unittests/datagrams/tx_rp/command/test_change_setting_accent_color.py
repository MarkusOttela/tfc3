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

import unittest

from src.common.exceptions import ValidationError
from src.common.statics import DatagramHeader, RelayCommand
from src.datagrams.tx_rp.command.change_setting_accent_color import DatagramSetAccentColor
from tests.unittests.datagrams.helpers import TIMESTAMP, unchecked


class TestDatagramSetAccentColor(unittest.TestCase):
    """Test canonical accent colors, exact framing, and boundary validation."""

    def test_canonical_colors_have_exact_wire_format_and_parse(self) -> None:
        """Accept lowercase black, white, and a mixed hexadecimal color."""
        for color in ('#000000', '#ffffff', '#1a2b3c'):
            with self.subTest(color=color):
                datagram = DatagramSetAccentColor(color)
                restored = DatagramSetAccentColor.from_txp_rep_bytes(TIMESTAMP, color.encode())

                self.assertEqual(datagram.to_txp_rep_bytes(),
                                 DatagramHeader.RELAY_COMMAND + RelayCommand.SET_ACCENT_COLOR + color.encode())
                self.assertEqual(datagram.accent_color, color)
                self.assertEqual(restored.accent_color, color)
                self.assertIs(restored.ts, TIMESTAMP)

    def test_constructor_rejects_noncanonical_colors_and_metadata(self) -> None:
        """Reject wrong types, shapes, case, and characters before serialization."""
        cases = ((unchecked(b'#123456'), None,         'invalid type'),
                 ('123456',              None,         'canonical'),
                 ('#12345',              None,         'canonical'),
                 ('#1234567',            None,         'canonical'),
                 ('#ABCDEF',             None,         'canonical'),
                 ('#12gg34',             None,         'canonical'),
                 ('#123456',             unchecked(0), 'invalid timestamp'))

        for color, timestamp, message in cases:
            with self.subTest(color=color):
                with self.assertRaisesRegex(ValidationError, message):
                    DatagramSetAccentColor(color, timestamp)

    def test_parser_rejects_bad_length_and_non_ascii_bytes(self) -> None:
        """Validate encoded width and translate ASCII decoding failures."""
        for payload in (b'', b'#12345', b'#1234567'):
            with self.subTest(length=len(payload)):
                with self.assertRaisesRegex(ValidationError, 'accent_color'):
                    DatagramSetAccentColor.from_txp_rep_bytes(TIMESTAMP, payload)
        with self.assertRaisesRegex(ValidationError, 'was not ASCII'):
            DatagramSetAccentColor.from_txp_rep_bytes(TIMESTAMP, b'#12\xff456')

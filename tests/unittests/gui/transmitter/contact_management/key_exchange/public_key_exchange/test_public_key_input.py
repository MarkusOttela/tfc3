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

import os
import unittest

from typing import cast, ClassVar

os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')

from PySide6.QtCore import QCoreApplication, QEvent, Qt
from PySide6.QtGui import QValidator
from PySide6.QtTest import QSignalSpy, QTest
from PySide6.QtWidgets import QApplication, QWidget

from src.common.statics import CryptoVarLength, PublicKeyEncoding
from src.common.utils.encoding import bound_public_key_encoded_length, decode_bound_public_key, encode_bound_public_key
from src.gui.transmitter.contact_management.key_exchange.public_key_exchange.public_key_input import PublicKeyChunkBox, PublicKeyChunkInput
from src.gui.transmitter.statics import PUBLIC_KEY_CHUNK_SIZE, PUBLIC_KEY_GRID_COLUMNS


class TestPublicKeyChunkInput(unittest.TestCase):
    """Keep real chunk input and account-bound key conversion without mocking cryptography."""

    app: ClassVar[QApplication]

    @classmethod
    def setUpClass(cls) -> None:
        """Retain the application and clipboard for real paste/focus behavior."""
        cls.app = cast(QApplication, QApplication.instance() or QApplication([]))

    def setUp(self) -> None:
        """Prepare a grid with deliberately distinct ordered checksum accounts."""
        self.owner = QWidget()
        self.input = PublicKeyChunkInput()
        self.input.setParent(self.owner)
        self.input.set_checksum_addresses('a' * 56, 'b' * 56)
        self.key = (bytes(range(256)) * 7)[:CryptoVarLength.HYBRID_PUBLIC_KEY]
        self.encoded = encode_bound_public_key(self.key, bytes(PublicKeyEncoding.BASE32), 'a' * 56, 'b' * 56)

    def tearDown(self) -> None:
        """Destroy the grid and all deferred old fields with their owner."""
        self.owner.deleteLater()
        QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                           Styling / presentation                          │
    # └───────────────────────────────────────────────────────────────────────────┘

    def test_grid_uses_full_encoded_length_fixed_chunks_and_partial_tail(self) -> None:
        """Both encodings retain all key characters in the same four-column manual comparison grid."""
        self.assertEqual((PUBLIC_KEY_CHUNK_SIZE, PUBLIC_KEY_GRID_COLUMNS), (7, 4))
        for encoding in (bytes(PublicKeyEncoding.BASE32), bytes(PublicKeyEncoding.BASE58)):
            with self.subTest(encoding=encoding):
                self.input.set_encoding(encoding)
                self.assertEqual(self.input.encoding, encoding)
                length = bound_public_key_encoded_length(encoding)
                self.assertEqual(len(self.input._fields), (length + 6) // 7)
                self.assertTrue(all(isinstance(field, PublicKeyChunkBox) for field in self.input._fields))
                for field in self.input._fields[:-1]:
                    result = cast(tuple[QValidator.State, str, int], field.validator().validate('a' * 8, 0))
                    self.assertEqual(result[0], QValidator.State.Invalid)
                tail_result = cast(tuple[QValidator.State, str, int],
                                   self.input._fields[-1].validator().validate('a' * (length % 7 + 1), 0))
                self.assertEqual(tail_result[0], QValidator.State.Invalid)
                position = self.input._layout.getItemPosition(self.input._layout.indexOf(self.input._fields[4]))
                assert isinstance(position, tuple)
                self.assertEqual(position[:2], (3, 0))
                self.assertFalse(self.input.is_complete())

    def test_validation_feedback_applies_and_clears_for_every_real_chunk(self) -> None:
        """A validation verdict must style all current fields while preserving their key text."""
        self.input.set_public_key_text('abc2345')
        self.input.set_validation_color('#123456')
        self.assertTrue(all('color: #123456' in field.styleSheet() for field in self.input._fields))
        self.input.set_validation_color('#123456')
        self.assertTrue(all('color: #123456' in field.styleSheet() for field in self.input._fields))
        self.input.set_validation_color(None)
        self.assertTrue(all('color:' not in field.styleSheet() for field in self.input._fields))
        self.assertEqual(self.input.public_key_text(), 'abc2345')

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                  GUI interaction / state transitions                      │
    # └───────────────────────────────────────────────────────────────────────────┘

    def test_left_clicks_report_each_chunk_even_when_already_focused(self) -> None:
        """Report repeated left clicks through the grid without changing key text."""
        clicked = QSignalSpy(self.input.clicked)
        changed = QSignalSpy(self.input.text_changed)
        for encoding in (PublicKeyEncoding.BASE32, PublicKeyEncoding.BASE58):
            with self.subTest(encoding=encoding):
                self.input.set_encoding(bytes(encoding))
                previous_clicks = clicked.count()
                previous_changes = changed.count()
                for index in (0, 0, 1):
                    QTest.mouseClick(self.input._fields[index], Qt.MouseButton.LeftButton)
                self.assertEqual(clicked.count(), previous_clicks + 3)
                self.assertEqual(changed.count(), previous_changes)
                self.assertEqual(self.input.public_key_text(), '')

    def test_non_left_click_does_not_report_key_selection(self) -> None:
        """Keep other mouse buttons from selecting a public key on Relay."""
        clicked = QSignalSpy(self.input.clicked)
        QTest.mouseClick(self.input._fields[0], Qt.MouseButton.MiddleButton)
        self.assertEqual(clicked.count(), 0)

    def test_silent_restore_normalizes_or_preserves_chunk_positions_as_requested(self) -> None:
        """Cached partial input retains holes when requested, without mistaking restored text for a user notification."""
        changed = QSignalSpy(self.input.text_changed)
        self.input.set_public_key_text('AB! 23-z')
        self.assertEqual(self.input.public_key_text(), 'ab23z')
        self.assertEqual(changed.count(), 0)
        self.input.set_public_key_text('ABC    DEF', preserve_positions=True, emit_changed=True)
        self.assertEqual(self.input._fields[0].text(), 'abc')
        self.assertEqual(self.input._fields[1].text(), 'def')
        self.assertEqual(self.input.partial_public_key_text(), 'abc    def')
        self.assertEqual(changed.count(), 1)
        self.assertEqual(changed.at(0), ['abc    def'])

    def test_real_paste_spreads_full_key_once_and_focus_reports_exact_field(self) -> None:
        """Clipboard paste fills the complete grid and the focus callback identifies the actual chunk for scrolling."""
        clipboard = self.app.clipboard()
        previous = clipboard.text()
        self.addCleanup(clipboard.setText, previous)
        self.owner.resize(700, 600)
        self.owner.show()
        self.input.show()
        self.app.processEvents()
        self.input.setFocus()
        changed, focused = QSignalSpy(self.input.text_changed), QSignalSpy(self.input.focused_chunk_changed)
        self.input.set_public_key_text('abc2345')
        clipboard.setText(self.encoded)
        QTest.keyClick(self.input._fields[-1], Qt.Key.Key_V, Qt.KeyboardModifier.ControlModifier)
        self.assertEqual(self.input.public_key_text(), self.encoded)
        self.assertTrue(self.input.is_complete())
        self.assertEqual(changed.count(), 1)
        self.input._fields[4].setFocus()
        self.app.processEvents()
        self.assertTrue(self.input._fields[4].hasFocus())
        self.assertIs(focused.at(focused.count() - 1)[0], self.input._fields[4])

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                            Backend connection                             │
    # └───────────────────────────────────────────────────────────────────────────┘

    def test_overlong_paste_preserves_draft_without_emitting_change(self) -> None:
        """Reject a whole key that exceeds the encoded length before replacing input."""
        self.input.set_public_key_text('abc2345')
        changed  = QSignalSpy(self.input.text_changed)
        rejected = QSignalSpy(self.input.input_rejected)
        clipboard = self.app.clipboard()
        previous  = clipboard.text()
        self.addCleanup(clipboard.setText, previous)
        wrong_owner     = encode_bound_public_key(self.key, self.input.encoding, 'c' * 56, 'b' * 56)
        wrong_recipient = encode_bound_public_key(self.key, self.input.encoding, 'a' * 56, 'c' * 56)
        damaged         = ('b' if self.encoded[0] != 'b' else 'c') + self.encoded[1:]
        for index, value in enumerate((self.encoded + 'a', self.encoded[:-1], damaged, wrong_owner, wrong_recipient), 1):
            with self.subTest(index=index):
                clipboard.setText(value)
                QTest.keyClick(self.input._fields[-1], Qt.Key.Key_V, Qt.KeyboardModifier.ControlModifier)
                self.assertEqual(rejected.count(), index)
                self.assertEqual(changed.count(), 0)
                self.assertEqual(self.input.public_key_text(), 'abc2345')

    def test_complete_conversion_preserves_key_and_ordered_address_binding(self) -> None:
        """Switching encoding keeps the same key, while reversal of owner/recipient accounts still fails verification."""
        changed = QSignalSpy(self.input.text_changed)
        self.input.set_public_key_text(self.encoded)
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE58))
        converted = self.input.public_key_text()
        self.assertTrue(self.input.is_complete())
        self.assertEqual(decode_bound_public_key(converted, bytes(PublicKeyEncoding.BASE58), 'a' * 56, 'b' * 56), self.key)
        with self.assertRaises(ValueError):
            decode_bound_public_key(converted, bytes(PublicKeyEncoding.BASE58), 'b' * 56, 'a' * 56)
        self.assertEqual(changed.count(), 1)
        self.assertEqual(changed.at(0), [converted])
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE58))
        self.assertEqual(changed.count(), 1)
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE32))
        self.assertEqual(self.input.public_key_text(), self.encoded)
        self.assertEqual(changed.count(), 2)

    def test_empty_and_partial_conversion_emit_one_encoding_update(self) -> None:
        """Relay learns an encoding change even when no key survives; partial conversion must not invent a complete key."""
        changed = QSignalSpy(self.input.text_changed)
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE58))
        self.assertEqual(changed.at(0), [''])
        self.assertEqual(changed.count(), 1)
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE32))
        self.input.set_public_key_text(self.encoded[:80])
        self.input.set_encoding(bytes(PublicKeyEncoding.BASE58))
        self.assertTrue(self.input.public_key_text())
        self.assertFalse(self.input.is_complete())
        self.assertEqual(changed.count(), 3)

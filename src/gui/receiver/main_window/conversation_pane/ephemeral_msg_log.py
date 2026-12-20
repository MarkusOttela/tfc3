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

from PySide6.QtCore import Qt
from PySide6.QtGui import QResizeEvent
from PySide6.QtWidgets import QLabel

from src.gui.common.rounded_bubble_text_edit import RoundedBubbleTextEdit
from src.gui.common.theme.colors import TEXT_MUTED


class EphemeralMsgLog(RoundedBubbleTextEdit):
    """Receiver conversation transcript."""

    SESSION_PLACEHOLDER = 'Conversation for this session will appear here'

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                           Styling / presentation                          │
    # └───────────────────────────────────────────────────────────────────────────┘

    def __init__(self) -> None:
        """Create the transcript and its centered empty-session message."""
        super().__init__()
        self._session_placeholder = QLabel(self.SESSION_PLACEHOLDER, self.viewport())
        self._session_placeholder.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._session_placeholder.setWordWrap(True)
        self._session_placeholder.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self._session_placeholder.setStyleSheet(f'background: transparent; color: {TEXT_MUTED};')
        self._session_placeholder.hide()

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                     GUI interaction / state transitions                   │
    # └───────────────────────────────────────────────────────────────────────────┘

    def show_session_placeholder(self) -> None:
        """Show the muted message in the center of the conversation."""
        self._session_placeholder.show()
        self._session_placeholder.raise_()
        self._position_session_placeholder()

    def hide_session_placeholder(self) -> None:
        """Hide the empty-session message."""
        self._session_placeholder.hide()

    def resizeEvent(self, event: QResizeEvent) -> None:
        """Keep the empty-session message centered."""
        super().resizeEvent(event)
        self._position_session_placeholder()

    def _position_session_placeholder(self) -> None:
        """Fill the viewport with a centered overlay label."""
        viewport = self.viewport()
        self._session_placeholder.setGeometry(24, 0, max(0, viewport.width() - 48), viewport.height())

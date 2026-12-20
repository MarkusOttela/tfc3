"""Test Receiver transcript placeholder visibility and resizing.

Copyright (C) 2013-2027  Markus Ottela
Licensed under the GNU GPL v3 or later.
"""

import os
import unittest

os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')

from PySide6.QtCore import QCoreApplication, QEvent, QRect, Qt
from PySide6.QtWidgets import QApplication

from src.gui.receiver.main_window.conversation_pane.ephemeral_msg_log import EphemeralMsgLog


class TestEphemeralMsgLog(unittest.TestCase):
    """Use the actual transcript viewport and resize events."""

    @classmethod
    def setUpClass(cls) -> None:
        """Keep an application alive for transcript widgets."""
        cls.app = QApplication.instance() or QApplication([])

    def setUp(self) -> None:
        """Display an empty session transcript."""
        self.log = EphemeralMsgLog()
        self.log.resize(500, 350)
        self.log.show()
        self.app.processEvents()

    def tearDown(self) -> None:
        """Dispose of the transcript and its viewport child."""
        self.log.close()
        self.log.deleteLater()
        QCoreApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                           Styling / presentation                          │
    # └───────────────────────────────────────────────────────────────────────────┘

    def test_placeholder_is_hidden_centered_and_does_not_intercept_transcript_interaction(self) -> None:
        """An empty-session notice overlays the viewport without becoming message content or a mouse target."""
        label = self.log._session_placeholder
        self.assertIs(label.parentWidget(), self.log.viewport())
        self.assertEqual(label.text(), self.log.SESSION_PLACEHOLDER)
        self.assertEqual(label.alignment(), Qt.AlignmentFlag.AlignCenter)
        self.assertTrue(label.wordWrap())
        self.assertTrue(label.testAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents))
        self.assertTrue(label.isHidden())
        self.assertEqual(self.log.toPlainText(), '')

    # ┌───────────────────────────────────────────────────────────────────────────┐
    # │                     GUI interaction / state transitions                   │
    # └───────────────────────────────────────────────────────────────────────────┘

    def test_show_and_hide_placeholder_preserve_session_content(self) -> None:
        """The renderer can toggle the notice without inserting, clearing or replacing messages."""
        self.log.setPlainText('Alice private session message')
        self.log.show_session_placeholder()
        self.assertTrue(self.log._session_placeholder.isVisible())
        self.assertEqual(self.log.toPlainText(), 'Alice private session message')
        self.log.hide_session_placeholder()
        self.assertTrue(self.log._session_placeholder.isHidden())
        self.assertEqual(self.log.toPlainText(), 'Alice private session message')

    def test_resize_keeps_placeholder_in_viewport_with_nonnegative_width(self) -> None:
        """Both ordinary resizing and a viewport narrower than the label margins preserve safe geometry."""
        self.log.show_session_placeholder()
        for width, height in ((600, 400), (30, 120)):
            with self.subTest(size=(width, height)):
                self.log.resize(width, height)
                self.app.processEvents()
                viewport = self.log.viewport()
                self.assertEqual(self.log._session_placeholder.geometry(),
                                 QRect(24, 0, max(0, viewport.width() - 48), viewport.height()))
                self.assertTrue(self.log._session_placeholder.isVisible())
        self.assertEqual(self.log._session_placeholder.width(), 0)


if __name__ == '__main__':
    unittest.main()

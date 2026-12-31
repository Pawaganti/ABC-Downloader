"""ABC下载 macOS application shortcuts. No keyboard monitoring."""
from PySide6.QtCore import QObject, Signal, Qt
from PySide6.QtGui import QKeySequence, QShortcut

def parse(seq):
    candidate = QKeySequence.fromString(seq, QKeySequence.PortableText)
    if not candidate.isEmpty() and candidate[0].keyboardModifiers() and candidate[0].key() != Qt.Key_unknown:
        return candidate

class GlobalHotkey(QObject):
    activated = Signal()

    def __init__(self, app, parent=None):
        super().__init__(parent)
        self.current = ''
        self.shortcut = None

    def register(self, seq):
        self.unregister()
        key = parse(seq)
        if not key:
            return False
        self.shortcut = QShortcut(key, self.parent())
        self.shortcut.activated.connect(self.activated.emit)
        self.current = seq
        return True

    def unregister(self):
        if self.shortcut:
            self.shortcut.setEnabled(False)
            self.shortcut.deleteLater()
            self.shortcut = None
        self.current = ''

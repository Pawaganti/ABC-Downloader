"""Visual feedback for ABC下载. Decorative overlays never accept events."""
from PySide6.QtCore import QEvent, QObject, QRectF, Qt
from PySide6.QtGui import QPainter, QPen
from PySide6.QtWidgets import QAbstractButton, QComboBox, QLineEdit, QAbstractSpinBox, QWidget
from .theme import c

class Highlight(QWidget):
    def __init__(self, control):
        super().__init__(control)
        self.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.setAttribute(Qt.WA_NoSystemBackground)
        self.setFocusPolicy(Qt.NoFocus)
        self.hovered = self.down = self.focused = False

    def refresh(self):
        control = self.parentWidget()
        if not control.isEnabled() or not (self.hovered or self.down or self.focused):
            self.hide()
            return
        self.setGeometry(control.rect())
        self.raise_()
        self.show()
        self.update()

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        weight = 2 if self.focused else 1
        inset = weight / 2
        p.setPen(QPen(c('brand', .96 if self.focused else .60 if self.down else .38), weight))
        p.setBrush(c('brand', .22 if self.down else .08 if self.hovered else .025))
        radius = min(8, self.height() / 3)
        p.drawRoundedRect(QRectF(self.rect()).adjusted(inset,inset,-inset,-inset),radius,radius)
        p.end()

class Feedback(QObject):
    events = {QEvent.Show, QEvent.Enter, QEvent.Leave, QEvent.FocusIn, QEvent.FocusOut,
              QEvent.MouseButtonPress, QEvent.MouseButtonRelease, QEvent.KeyPress,
              QEvent.KeyRelease, QEvent.EnabledChange, QEvent.Hide, QEvent.Resize}
    def eventFilter(self, obj, event):
        kind = event.type()
        if kind not in self.events or not isinstance(obj,(QAbstractButton, QComboBox, QAbstractSpinBox, QLineEdit)):
            return False
        if kind == QEvent.Show and isinstance(obj, QAbstractButton) and obj.focusPolicy() == Qt.NoFocus:
            obj.setFocusPolicy(Qt.TabFocus)
        layer = getattr(obj, '_abc_feedback', None)
        if layer is None:
            if kind not in (QEvent.Enter,QEvent.FocusIn,QEvent.MouseButtonPress,QEvent.KeyPress):
                return False
            layer = obj._abc_feedback = Highlight(obj)
        if kind == QEvent.Enter:
            layer.hovered = True
        elif kind == QEvent.Leave:
            layer.hovered = layer.down = False
        elif kind == QEvent.FocusIn:
            layer.focused = True
        elif kind == QEvent.FocusOut:
            layer.focused = layer.down = False
        elif kind == QEvent.MouseButtonPress:
            layer.down = event.button() == Qt.LeftButton
        elif kind == QEvent.MouseButtonRelease:
            layer.down = False
        elif kind in (QEvent.KeyPress, QEvent.KeyRelease):
            if event.key() not in (Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return) or not isinstance(obj, QAbstractButton):
                return False
            layer.down = kind == QEvent.KeyPress
        elif kind in (QEvent.Hide,QEvent.EnabledChange):
            layer.down = layer.focused = layer.hovered = False
        layer.refresh()
        return False

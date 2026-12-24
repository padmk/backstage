"""The controls of the trial in Qt, logging to the file named by the last argument."""
import json, sys
from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QAction, QPainter
from PySide6.QtWidgets import (QApplication, QCheckBox, QComboBox, QDialog, QHBoxLayout, QLabel, QLineEdit, QListWidget, QMainWindow,
                               QPlainTextEdit, QPushButton, QRadioButton, QSlider, QTabWidget, QVBoxLayout, QWidget)


def log(event, detail=""):
    with open(sys.argv[-1], "a") as file:
        file.write(json.dumps({"event": event, "detail": str(detail)}) + "\n")


class Canvas(QWidget):
    def __init__(self):
        super().__init__()
        self.setFixedSize(150, 50)

    def paintEvent(self, _):
        painter = QPainter(self)
        painter.fillRect(self.rect(), Qt.GlobalColor.cyan)
        painter.drawText(14, 32, "Drawing")

    def mousePressEvent(self, _):
        log("canvas")


app = QApplication(sys.argv)
app.setApplicationName("Backstage Qt Trial")
window = QMainWindow()
window.setWindowTitle("Backstage Qt Trial")
body = QWidget()
column = QVBoxLayout(body)
window.setCentralWidget(body)


def button(title, action):
    made = QPushButton(title)
    made.clicked.connect(lambda: action())
    return made


def row(*widgets):
    line = QHBoxLayout()
    for widget in widgets:
        line.addWidget(widget)
    column.addLayout(line)


presses = [0]
count = QLabel("presses: 0")


def pressed():
    presses[0] += 1
    count.setText(f"presses: {presses[0]}")
    log("press", presses[0])


result = button("Take Result", lambda: log("result"))
result.hide()
row(button("Press Me", pressed), count, button("Load Later", lambda: QTimer.singleShot(1500, result.show)), result)
plain, secret, notes = QLineEdit(), QLineEdit(), QPlainTextEdit("first line\nsecond line")
secret.setEchoMode(QLineEdit.EchoMode.Password)
plain.textChanged.connect(lambda text: log("plain", text))
plain.returnPressed.connect(lambda: log("enter", plain.text()))
secret.textChanged.connect(lambda text: log("secret", text))
notes.textChanged.connect(lambda: log("notes", notes.toPlainText()))
for name, field in (("Plain", plain), ("Secret", secret), ("Notes", notes)):
    label = QLabel(name)
    label.setBuddy(field)
    row(label, field)
agree, first, second = QCheckBox("Agree"), QRadioButton("Option A"), QRadioButton("Option B")
first.setChecked(True)
agree.toggled.connect(lambda on: log("agree", str(on).lower()))
second.toggled.connect(lambda on: on and log("option", "B"))
row(agree, first, second)
colour, volume = QComboBox(), QSlider(Qt.Orientation.Horizontal)
colour.addItems(["Red", "Green", "Blue"])
colour.setAccessibleName("Colour")
colour.currentTextChanged.connect(lambda text: log("colour", text))
volume.setRange(0, 100)
volume.setValue(10)
volume.setAccessibleName("Volume")
volume.valueChanged.connect(lambda value: log("volume", value))
row(QLabel("Colour"), colour, QLabel("Volume"), volume)
row(*[widget for name in ("Alpha", "Beta", "Gamma") for widget in (QLabel(name), button("Remove", lambda name=name: log("removed", name)))])


def show_dialog():
    dialog = QDialog(window)
    layout = QVBoxLayout(dialog)
    layout.addWidget(QLabel("Trial Dialog"))
    layout.addWidget(button("Close Dialog", lambda: (dialog.close(), log("dialog", "closed"))))
    dialog.open()
    log("dialog", "open")


row(button("Open Dialog", show_dialog))
tabs = QTabWidget()
tabs.addTab(QLabel("Inside First"), "First")
tabs.addTab(button("Inside Second", lambda: log("second")), "Second")
column.addWidget(tabs)
items = QListWidget()
items.addItems([f"Row {n}" for n in range(1, 61)])
items.currentRowChanged.connect(lambda n: log("row", n + 1))
items.verticalScrollBar().valueChanged.connect(lambda value: log("scrolled", value))
column.addWidget(items)
column.addWidget(Canvas())
command = QAction("Run Command", window)
command.setShortcut("Ctrl+Shift+R")
command.triggered.connect(lambda: log("menu"))
window.menuBar().addMenu("Trial").addAction(command)
window.setGeometry(200, 150, 640, 720)
window.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
window.show()
QTimer.singleShot(500, lambda: log("ready"))
app.exec()

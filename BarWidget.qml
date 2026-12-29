import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Mouqot bar label: the running timer when a task is being worked on,
// otherwise what today still owes (sum of today's per-task per-day
// averages). Left click opens the panel, right click jumps straight to
// the partition editor, middle click pauses/resumes the timer. The
// Store child owns all state; PanelLoader hosts the popup (clock
// pattern) and forwards the open/close/opened contract the bar needs.
BarWidget {
  id: root
  moduleName: "ammar-omran.mouqot"

  Store {
    id: store
  }

  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  function open() {
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function togglePanel() {
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function openPartitions() {
    if (panelLoader.item && panelLoader.item.openPartitions) panelLoader.item.openPartitions()
    else root.open()
  }

  function refresh() {
    store.checkNow()
    if (panelLoader.item && panelLoader.item.refresh) panelLoader.item.refresh()
  }

  readonly property real openPanelIndicatorWidth: button.labelWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
    if ("store" in target) target.store = store
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  IpcHandler {
    target: "ammar-omran.mouqot"

    function refresh(): void { root.broadcast("refresh") }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function partitions(): void { root.broadcast("openPartitions") }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // Vertical bars get the clock glyph only; the label would not fit.
    text: root.vertical ? "\uf017" : store.barLabel
    active: store.activeRunning
    tooltipText: store.tooltipText

    onPressed: function(b) {
      if (!root.bar) return
      if (b === Qt.RightButton) root.openPartitions()
      else if (b === Qt.MiddleButton) {
        if (store.hasActive) store.pauseOrResume()
        else root.togglePanel()
      } else root.togglePanel()
    }
  }
}

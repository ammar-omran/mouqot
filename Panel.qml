import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "MouqotModel.js" as Model

// Mouqot popup: this week's remaining work per task, the live timer for
// the current task, and the editors for tasks and day partitions.
// BarWidget.qml owns the bar label and injects itself (hostWidget), the
// bar, and the shared Store; this panel is reloaded per monitor but all
// instances converge on the same state file through the store.
Panel {
  id: root
  moduleName: "ammar-omran.mouqot"
  ipcTarget: "ammar-omran.mouqot"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  property var store: null
  readonly property var barIdentity: hostWidget || root

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var views: store ? store.taskViews : []
  readonly property var prevViewsList: store ? store.prevViews : []
  readonly property var partitions: store ? store.partitions : []
  readonly property var overallV: store ? store.overall : Model.overallOf([])
  readonly property bool isLastDay: store ? store.isLastDay : false
  readonly property int todayIdx: store ? store.todayIdx : 0
  readonly property int todayJsDay: {
    var k = store ? store.todayKey : ""
    return new Date().getDay()
  }
  readonly property var activeView: {
    var all = root.views
    for (var i = 0; i < all.length; i++) if (all[i].isActive) return all[i]
    return null
  }
  readonly property var nowViews: {
    var cp = store ? store.currentPartition : null
    if (!cp) return []
    var out = []
    var all = root.views
    for (var i = 0; i < all.length; i++)
      if (all[i].partitionIdsToday.indexOf(cp.id) >= 0) out.push(all[i])
    return out
  }

  // ---- modes and drafts ---------------------------------------------------
  property string mode: "main" // main | task | partitions
  property bool fieldFocused: false

  property string editingId: ""
  property string dName: ""
  property string dTargetH: "2"
  property string dTargetM: "0"
  property string dConsumedH: "0"
  property string dConsumedM: "0"
  property int dColor: 0
  property var dSchedule: []
  property string formError: ""
  readonly property int draftTargetMins: {
    var h = root.parseFieldInt(root.dTargetH)
    var m = root.parseFieldInt(root.dTargetM)
    if (h < 0 || m < 0 || m > 59) return 0
    return h * 60 + m
  }

  property var pDrafts: []
  property string partError: ""

  readonly property var weekDays: [5, 6, 0, 1, 2, 3, 4] // Fri..Thu

  function parseFieldInt(text) {
    var s = String(text || "").trim()
    if (s === "") return 0
    if (!/^\d+$/.test(s)) return -1
    return parseInt(s, 10)
  }

  // ---- open/close (clock panel contract) ----------------------------------

  function open() {
    root.refresh()
    root.controller.show()
    Qt.callLater(function() {
      if (root.opened) root.setCenterHoverRevealSuppressed(true)
    })
  }

  function openPartitions() {
    root.open()
    root.startPartitions()
  }

  function close() {
    root.setCenterHoverRevealSuppressed(false)
    root.fieldFocused = false
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  function refresh() {
    if (root.store) root.store.checkNow()
  }

  function backToMain() {
    root.mode = "main"
    root.formError = ""
    root.partError = ""
    root.fieldFocused = false
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // ---- task form ----------------------------------------------------------

  function slotKey(day, pid) { return day + "|" + pid }
  function slotSelected(day, pid) {
    return root.dSchedule.indexOf(root.slotKey(day, pid)) >= 0
  }
  function toggleSlot(day, pid) {
    var key = root.slotKey(day, pid)
    var next = []
    var found = false
    for (var i = 0; i < root.dSchedule.length; i++) {
      if (root.dSchedule[i] === key) found = true
      else next.push(root.dSchedule[i])
    }
    if (!found) next.push(key)
    root.dSchedule = next
  }

  function startNewTask() {
    root.editingId = ""
    root.dName = ""
    root.dTargetH = "2"
    root.dTargetM = "0"
    root.dConsumedH = "0"
    root.dConsumedM = "0"
    root.dColor = root.views.length % Model.TASK_COLORS.length
    root.dSchedule = []
    root.formError = ""
    root.mode = "task"
    Qt.callLater(function() {
      nameField.forceActiveFocus()
      nameField.selectAll()
    })
  }

  function startEditTask(id) {
    var task = null
    var foundView = null
    if (root.store) {
      var tasks = root.store.state.tasks
      for (var i = 0; i < tasks.length; i++) if (tasks[i].id === id) task = tasks[i]
      var all = root.store.taskViews
      for (var j = 0; j < all.length; j++) if (all[j].id === id) foundView = all[j]
    }
    if (!task) return
    root.editingId = id
    root.dName = task.name
    root.dTargetH = String(Math.floor(task.weeklyMinutes / 60))
    root.dTargetM = String(task.weeklyMinutes % 60)
    root.dColor = task.colorIndex
    var consumed = foundView ? foundView.consumedSec : 0
    root.dConsumedH = String(Math.floor(consumed / 3600))
    root.dConsumedM = String(Math.floor((consumed % 3600) / 60))
    var schedule = []
    var raw = task.schedule || []
    for (var s = 0; s < raw.length; s++) schedule.push(root.slotKey(raw[s].day, raw[s].partitionId))
    root.dSchedule = schedule
    root.formError = ""
    root.mode = "task"
    Qt.callLater(function() {
      nameField.forceActiveFocus()
      nameField.selectAll()
    })
  }

  function saveTaskForm() {
    var name = String(root.dName || "").trim()
    if (name === "") { root.formError = "Give the task a name."; return }
    var hours = root.parseFieldInt(root.dTargetH)
    var mins = root.parseFieldInt(root.dTargetM)
    if (hours < 0 || mins < 0) { root.formError = "Weekly target must be whole hours and minutes."; return }
    if (mins > 59) { root.formError = "Minutes must be between 0 and 59."; return }
    var weekly = hours * 60 + mins
    if (weekly <= 0) { root.formError = "Weekly target must be above zero."; return }
    var consumedSec = null
    if (root.editingId !== "") {
      var ch = root.parseFieldInt(root.dConsumedH)
      var cm = root.parseFieldInt(root.dConsumedM)
      if (ch < 0 || cm < 0 || cm > 59) {
        root.formError = "Consumed time must be whole hours and minutes (minutes 0–59)."
        return
      }
      consumedSec = ch * 3600 + cm * 60
    }
    var schedule = []
    for (var i = 0; i < root.dSchedule.length; i++) {
      var parts = String(root.dSchedule[i]).split("|")
      schedule.push({ day: parseInt(parts[0], 10), partitionId: parts[1] })
    }
    var task = {
      id: root.editingId !== "" ? root.editingId : Model.newId("t"),
      name: name.slice(0, 80),
      weeklyMinutes: weekly,
      colorIndex: root.dColor,
      schedule: schedule
    }
    if (root.store) root.store.upsertTask(task, consumedSec)
    root.backToMain()
  }

  // ---- partitions form ----------------------------------------------------

  function startPartitions() {
    root.pDrafts = JSON.parse(JSON.stringify(root.partitions))
    root.partError = ""
    root.mode = "partitions"
  }

  function addPartitionRow() {
    root.pDrafts = root.pDrafts.concat([
      { id: "", name: "New partition", start: "09:00", end: "12:00" }
    ])
  }

  function removePartitionRow(index) {
    var next = []
    for (var i = 0; i < root.pDrafts.length; i++)
      if (i !== index) next.push(root.pDrafts[i])
    root.pDrafts = next
  }

  function savePartitionsForm() {
    if (root.pDrafts.length === 0) {
      root.partError = "Keep at least one partition."
      return
    }
    if (root.pDrafts.length > Model.MAX_PARTITIONS) {
      root.partError = "At most " + Model.MAX_PARTITIONS + " partitions."
      return
    }
    for (var i = 0; i < root.pDrafts.length; i++) {
      var p = root.pDrafts[i]
      if (String(p.name || "").trim() === "") {
        root.partError = "Every partition needs a name."
        return
      }
      if (Model.parseHM(p.start) < 0 || Model.parseHM(p.end) < 0) {
        root.partError = "“" + p.name + "” needs HH:MM times (24h), e.g. 05:00."
        return
      }
      p.name = String(p.name).trim()
    }
    if (root.store) root.store.savePartitions(root.pDrafts)
    root.backToMain()
  }

  function handleFormKey(event) {
    if (event.key === Qt.Key_Escape) {
      root.backToMain()
      event.accepted = true
    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (root.mode === "task") root.saveTaskForm()
      else if (root.mode === "partitions") root.savePartitionsForm()
      event.accepted = true
    }
  }

  // ---- panel --------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(580))
    contentHeight: panel.fittedContentHeight(col.implicitHeight, Style.space(640))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.fieldFocused
      onCloseRequested: {
        if (root.mode !== "main") root.backToMain()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (root.mode !== "main") return
        if (t === "n" || t === "N") root.startNewTask()
        else if (t === "p" || t === "P") root.startPartitions()
        else if (t === "r" || t === "R") root.refresh()
      }

      Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: col
          width: parent.width
          spacing: Style.spacing.sm

          // ======================= MAIN =======================
          Column {
            visible: root.mode === "main"
            width: parent.width
            spacing: Style.spacing.sm

            Row {
              width: parent.width
              spacing: Style.spacing.sm

              Column {
                id: mainTitleCol
                spacing: Style.space(1)
                Text {
                  textFormat: Text.PlainText
                  text: "Mouqot"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                }
                Text {
                  textFormat: Text.PlainText
                  text: root.store ? root.store.weekRange : ""
                    + "  ·  day " + (root.todayIdx + 1) + " of 7"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              Item { width: Math.max(0, parent.width - mainTitleCol.implicitWidth - partBtn.implicitWidth - newBtn.implicitWidth - Style.spacing.sm * 2); height: 1 }

              Button {
                id: partBtn
                text: "Partitions"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.startPartitions()
              }
              Button {
                id: newBtn
                text: "+ New task"
                bordered: true
                active: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.startNewTask()
              }
            }

            // State-file problem: the original is preserved and saving
            // is paused; Mouqot recovers automatically once the file
            // parses again (or is removed to start fresh).
            Rectangle {
              visible: root.store && root.store.corrupt
              width: parent.width
              implicitHeight: corruptText.implicitHeight + Style.space(12)
              height: implicitHeight
              radius: Style.cornerRadius
              color: Util.alpha(root.urgent, 0.14)
              Text {
                id: corruptText
                anchors.centerIn: parent
                width: parent.width - Style.space(20)
                textFormat: Text.PlainText
                text: "State file problem (" + (root.store ? root.store.corruptReason : "")
                  + ") — the original is preserved and changes are not being saved. "
                  + "Fix or replace the state file and Mouqot will recover automatically."
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
              }
            }

            // Week progress summary.
            Column {
              width: parent.width
              spacing: Style.space(3)

              Row {
                width: parent.width
                Text {
                  id: weekProgressLabel
                  textFormat: Text.PlainText
                  text: "WEEK PROGRESS"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                Item { width: Math.max(0, parent.width - weekProgressLabel.implicitWidth - weekPctText.implicitWidth); height: 1 }
                Text {
                  id: weekPctText
                  textFormat: Text.PlainText
                  text: Math.round(root.overallV.pct * 100) + "% · "
                    + Model.fmtDuration(root.overallV.remainingSec) + " remaining"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
              Rectangle {
                width: parent.width
                height: Style.space(6)
                radius: height / 2
                color: Util.alpha(root.foreground, 0.14)
                Rectangle {
                  width: parent.width * root.overallV.pct
                  height: parent.height
                  radius: height / 2
                  color: Commons.Color.accent
                }
              }
            }

            Rectangle {
              visible: root.isLastDay && root.overallV.remainingSec > 0
              width: parent.width
              implicitHeight: lastDayText.implicitHeight + Style.space(12)
              height: implicitHeight
              radius: Style.cornerRadius
              color: Util.alpha(root.urgent, 0.14)
              Text {
                id: lastDayText
                anchors.centerIn: parent
                width: parent.width - Style.space(20)
                textFormat: Text.PlainText
                text: "Final day of the week — " + Model.fmtDuration(root.overallV.remainingSec)
                  + " still remaining. Progress resets tomorrow (Friday)."
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
              }
            }

            // Live timer for the current holding task.
            Rectangle {
              visible: root.activeView !== null
              width: parent.width
              implicitHeight: activeCol.implicitHeight + Style.space(20)
              height: implicitHeight
              radius: Style.cornerRadius
              color: root.activeView && root.activeView.activeRunning
                ? Util.alpha(Commons.Color.accent, 0.14)
                : Util.alpha(root.foreground, 0.07)

              Column {
                id: activeCol
                anchors.fill: parent
                anchors.margins: Style.space(10)
                spacing: Style.space(6)

                Row {
                  width: parent.width
                  spacing: Style.spacing.sm

                  Rectangle {
                    id: activeDot
                    width: Style.space(10)
                    height: width
                    radius: width / 2
                    color: root.activeView ? root.activeView.color : "transparent"
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    id: activeNameText
                    textFormat: Text.PlainText
                    text: root.activeView ? root.activeView.name : ""
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                    elide: Text.ElideRight
                    width: Math.min(implicitWidth, Style.space(240))
                  }
                  Item { width: Math.max(0, parent.width - activeDot.width - activeNameText.implicitWidth - activeStateText.implicitWidth - elapsedText.implicitWidth - Style.spacing.sm * 3); height: 1 }
                  Text {
                    id: activeStateText
                    textFormat: Text.PlainText
                    text: root.activeView && root.activeView.activeRunning ? "RUNNING" : "PAUSED"
                    color: root.activeView && root.activeView.activeRunning ? Commons.Color.accent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                  Text {
                    id: elapsedText
                    textFormat: Text.PlainText
                    text: Model.fmtClock(root.store ? root.store.sessionElapsedSec : 0)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    font.bold: true
                  }
                }

                Row {
                  anchors.right: parent.right
                  spacing: Style.spacing.sm

                  Button {
                    text: root.activeView && root.activeView.activeRunning ? "Pause" : "Resume"
                    bordered: true
                    active: root.activeView && root.activeView.activeRunning
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    horizontalPadding: Style.spacing.sm
                    verticalPadding: Style.space(3)
                    onClicked: if (root.store) root.store.pauseOrResume()
                  }
                  Button {
                    text: "+15m"
                    tooltipText: "Log 15 minutes on this task"
                    bordered: true
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    horizontalPadding: Style.spacing.sm
                    verticalPadding: Style.space(3)
                    onClicked: if (root.store && root.activeView) root.store.logMinutes(root.activeView.id, 15)
                  }
                  Button {
                    text: "Stop"
                    bordered: true
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    horizontalPadding: Style.spacing.sm
                    verticalPadding: Style.space(3)
                    onClicked: if (root.store) root.store.stopActive()
                  }
                }
              }
            }

            // Where we are in the day right now.
            Column {
              width: parent.width
              spacing: Style.space(2)

              PanelSectionHeader {
                text: "NOW"
                foreground: root.dim
                fontFamily: root.fontFamily
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: {
                  var cp = root.store ? root.store.currentPartition : null
                  if (!cp)
                    return "No partition covers the current time — add one under Partitions."
                  if (root.nowViews.length === 0)
                    return cp.name + " (" + cp.start + "–" + cp.end + ") — nothing scheduled in this block today."
                  var names = []
                  for (var i = 0; i < root.nowViews.length; i++) names.push(root.nowViews[i].name)
                  return cp.name + " (" + cp.start + "–" + cp.end + "): " + names.join(", ")
                    + " · " + Model.fmtHoursShort(root.store.nowAvgSec) + " to do in this block"
                }
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
              }
            }

            PanelSeparator { foreground: root.foreground }

            // Tasks.
            PanelSectionHeader {
              text: "TASKS"
              foreground: root.dim
              fontFamily: root.fontFamily
            }

            Column {
              visible: root.views.length === 0
              width: parent.width
              spacing: Style.spacing.sm

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: "No tasks yet. Create one with a weekly time target, then schedule it into days and partitions."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
              }
              Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "+ New task"
                bordered: true
                active: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.startNewTask()
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(10)

              Repeater {
                model: root.views
                delegate: TaskRow {
                  required property var modelData
                  width: parent.width
                  view: modelData
                  foreground: root.foreground
                  dim: root.dim
                  urgent: root.urgent
                  fontFamily: root.fontFamily
                  sessionElapsedSec: root.store ? root.store.sessionElapsedSec : 0
                  onStartPauseClicked: function(id) { if (root.store) root.store.toggleTask(id) }
                  onLogClicked: function(id) { if (root.store) root.store.logMinutes(id, 15) }
                  onEditClicked: function(id) { root.startEditTask(id) }
                  onDeleteClicked: function(id) { if (root.store) root.store.deleteTask(id) }
                }
              }
            }

            // Previous week, frozen at Friday rollover.
            Column {
              visible: root.prevViewsList.length > 0
              width: parent.width
              spacing: Style.spacing.sm

              PanelSeparator { foreground: root.foreground }
              PanelSectionHeader {
                text: "LAST WEEK · " + (root.store ? root.store.prevWeekRange : "")
                foreground: root.dim
                fontFamily: root.fontFamily
              }
              Column {
                width: parent.width
                spacing: Style.space(4)

                Repeater {
                  model: root.prevViewsList
                  delegate: Row {
                    required property var modelData
                    width: parent.width
                    spacing: Style.spacing.sm

                    Rectangle {
                      width: Style.space(10)
                      height: width
                      radius: width / 2
                      color: modelData.color
                      anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                      id: prevNameText
                      textFormat: Text.PlainText
                      text: modelData.name
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                      width: Math.min(implicitWidth, Style.space(200))
                    }
                    Item { width: Math.max(0, parent.width - prevNameText.implicitWidth - prevStatsText.implicitWidth - Style.space(10) - Style.spacing.sm * 2); height: 1 }
                    Text {
                      id: prevStatsText
                      textFormat: Text.PlainText
                      text: Model.fmtDuration(modelData.consumedSec) + " of "
                        + Model.fmtDuration(modelData.targetSec) + " · "
                        + Model.fmtDuration(modelData.remainingSec) + " left at close"
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }
              }
            }
          }

          // ======================= TASK FORM =======================
          Column {
            visible: root.mode === "task"
            width: parent.width
            spacing: Style.spacing.sm

            Row {
              width: parent.width
              Text {
                id: taskFormTitle
                textFormat: Text.PlainText
                text: root.editingId === "" ? "New task" : "Edit task"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }
              Item { width: Math.max(0, parent.width - taskFormTitle.implicitWidth - taskCancelBtn.implicitWidth); height: 1 }
              Button {
                id: taskCancelBtn
                text: "Cancel"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.backToMain()
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(2)
              Text {
                textFormat: Text.PlainText
                text: "NAME"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
              TextField {
                id: nameField
                width: parent.width
                placeholderText: "e.g. Math revision"
                foreground: root.foreground
                font.family: root.fontFamily
                text: root.dName
                onTextChanged: root.dName = text
                onActiveFocusChanged: root.fieldFocused = activeFocus
                Keys.onPressed: function(event) { root.handleFormKey(event) }
              }
            }

            Row {
              spacing: Style.spacing.huge

              Column {
                spacing: Style.space(2)
                Text {
                  textFormat: Text.PlainText
                  text: "HOURS / WEEK"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                TextField {
                  width: Style.space(110)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  text: root.dTargetH
                  inputMethodHints: Qt.ImhDigitsOnly
                  onTextChanged: root.dTargetH = text
                  onActiveFocusChanged: root.fieldFocused = activeFocus
                  Keys.onPressed: function(event) { root.handleFormKey(event) }
                }
              }
              Column {
                spacing: Style.space(2)
                Text {
                  textFormat: Text.PlainText
                  text: "MINUTES"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                TextField {
                  width: Style.space(110)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  text: root.dTargetM
                  inputMethodHints: Qt.ImhDigitsOnly
                  onTextChanged: root.dTargetM = text
                  onActiveFocusChanged: root.fieldFocused = activeFocus
                  Keys.onPressed: function(event) { root.handleFormKey(event) }
                }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "= " + Model.fmtDuration(root.draftTargetMins * 60) + " per week (resets Friday)"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Row {
              visible: root.editingId !== ""
              spacing: Style.spacing.huge

              Column {
                spacing: Style.space(2)
                Text {
                  textFormat: Text.PlainText
                  text: "CONSUMED H"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                TextField {
                  width: Style.space(110)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  text: root.dConsumedH
                  inputMethodHints: Qt.ImhDigitsOnly
                  onTextChanged: root.dConsumedH = text
                  onActiveFocusChanged: root.fieldFocused = activeFocus
                  Keys.onPressed: function(event) { root.handleFormKey(event) }
                }
              }
              Column {
                spacing: Style.space(2)
                Text {
                  textFormat: Text.PlainText
                  text: "CONSUMED M"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                TextField {
                  width: Style.space(110)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  text: root.dConsumedM
                  inputMethodHints: Qt.ImhDigitsOnly
                  onTextChanged: root.dConsumedM = text
                  onActiveFocusChanged: root.fieldFocused = activeFocus
                  Keys.onPressed: function(event) { root.handleFormKey(event) }
                }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "this week; adjust if the timer missed time"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Row {
              spacing: Style.spacing.sm
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "COLOR"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
              Rectangle {
                width: Style.space(22)
                height: Style.space(22)
                radius: Style.cornerRadius
                color: Model.TASK_COLORS[root.dColor]
                anchors.verticalCenter: parent.verticalCenter
                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.dColor = (root.dColor + 1) % Model.TASK_COLORS.length
                }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: "tap the swatch to change"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(4)

              PanelSectionHeader {
                text: "SCHEDULE — DAY × PARTITION"
                foreground: root.dim
                fontFamily: root.fontFamily
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: "Tap a partition to place this task there on that day. The week runs Friday to Thursday."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
              Text {
                visible: root.partitions.length === 0
                textFormat: Text.PlainText
                text: "No partitions yet."
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              Button {
                visible: root.partitions.length === 0
                text: "Set up partitions"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.startPartitions()
              }

              Column {
                visible: root.partitions.length > 0
                width: parent.width
                spacing: Style.space(4)

                Repeater {
                  model: root.weekDays
                  delegate: Row {
                    id: dayRow
                    required property int modelData
                    readonly property int dayVal: modelData
                    width: parent.width
                    spacing: Style.spacing.sm

                    Text {
                      width: Style.space(72)
                      textFormat: Text.PlainText
                      text: Model.DAY_SHORT[dayRow.dayVal] + (dayRow.dayVal === root.todayJsDay ? " •" : "")
                      color: dayRow.dayVal === root.todayJsDay ? Commons.Color.accent : root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: true
                    }
                    Row {
                      spacing: Style.space(4)
                      Repeater {
                        model: root.partitions
                        delegate: Button {
                          required property var modelData
                          text: modelData.name
                          selected: root.slotSelected(dayRow.dayVal, modelData.id)
                          bordered: true
                          fontFamily: root.fontFamily
                          fontSize: Style.font.caption
                          foreground: root.foreground
                          horizontalPadding: Style.spacing.sm
                          verticalPadding: Style.space(3)
                          onClicked: root.toggleSlot(dayRow.dayVal, modelData.id)
                        }
                      }
                    }
                  }
                }
              }
            }

            Text {
              visible: root.formError !== ""
              width: parent.width
              textFormat: Text.PlainText
              text: root.formError
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Row {
              anchors.right: parent.right
              spacing: Style.spacing.sm

              Button {
                text: "Cancel"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.backToMain()
              }
              Button {
                text: root.editingId === "" ? "Add task" : "Save changes"
                bordered: true
                active: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.saveTaskForm()
              }
            }
          }

          // ======================= PARTITIONS =======================
          Column {
            visible: root.mode === "partitions"
            width: parent.width
            spacing: Style.spacing.sm

            Row {
              width: parent.width
              Text {
                id: partFormTitle
                textFormat: Text.PlainText
                text: "Day partitions"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
              }
              Item { width: Math.max(0, parent.width - partFormTitle.implicitWidth - partCancelBtn.implicitWidth); height: 1 }
              Button {
                id: partCancelBtn
                text: "Cancel"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.backToMain()
              }
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: "Times are 24h (HH:MM). If the end is earlier than the start, the partition wraps past midnight — e.g. Night 23:00–05:00. Saving prunes deleted partitions from every task schedule."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            Column {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: root.pDrafts
                delegate: Row {
                  id: partRow
                  required property var modelData
                  required property int index
                  width: parent.width
                  spacing: Style.spacing.sm

                  TextField {
                    width: Style.space(150)
                    foreground: root.foreground
                    font.family: root.fontFamily
                    placeholderText: "Name"
                    text: modelData.name
                    onTextChanged: modelData.name = text
                    onActiveFocusChanged: root.fieldFocused = activeFocus
                    Keys.onPressed: function(event) { root.handleFormKey(event) }
                  }
                  TextField {
                    width: Style.space(66)
                    foreground: root.foreground
                    font.family: root.fontFamily
                    placeholderText: "05:00"
                    text: modelData.start
                    inputMethodHints: Qt.ImhDigitsOnly
                    onTextChanged: modelData.start = text
                    onActiveFocusChanged: root.fieldFocused = activeFocus
                    Keys.onPressed: function(event) { root.handleFormKey(event) }
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: "–"
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                  TextField {
                    width: Style.space(66)
                    foreground: root.foreground
                    font.family: root.fontFamily
                    placeholderText: "12:00"
                    text: modelData.end
                    inputMethodHints: Qt.ImhDigitsOnly
                    onTextChanged: modelData.end = text
                    onActiveFocusChanged: root.fieldFocused = activeFocus
                    Keys.onPressed: function(event) { root.handleFormKey(event) }
                  }
                  Button {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Delete"
                    bordered: true
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    horizontalPadding: Style.spacing.sm
                    verticalPadding: Style.space(3)
                    onClicked: root.removePartitionRow(partRow.index)
                  }
                }
              }
            }

            Button {
              text: "+ Add partition"
              bordered: true
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              foreground: root.foreground
              onClicked: root.addPartitionRow()
            }

            Text {
              visible: root.partError !== ""
              width: parent.width
              textFormat: Text.PlainText
              text: root.partError
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Row {
              anchors.right: parent.right
              spacing: Style.spacing.sm

              Button {
                text: "Cancel"
                bordered: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.backToMain()
              }
              Button {
                text: "Save partitions"
                bordered: true
                active: true
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                foreground: root.foreground
                onClicked: root.savePartitionsForm()
              }
            }
          }
        }
      }
    }
  }
}

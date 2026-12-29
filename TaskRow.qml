import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "MouqotModel.js" as Model

// One task in the Mouqot panel: identity and schedule on the left, the
// numbers that matter (remaining, per-day average, progress) on the
// right, and the timer / log / edit / delete actions underneath. The
// view object is precomputed by MouqotModel.taskViews + Store.decorate.
Item {
  id: root

  required property var view
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.55)
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family
  property int sessionElapsedSec: 0
  property bool showActions: true

  signal startPauseClicked(string taskId)
  signal logClicked(string taskId)
  signal editClicked(string taskId)
  signal deleteClicked(string taskId)

  readonly property bool isActive: !!view.isActive
  readonly property bool overdueBad: !!view.overdue && view.remainingSec > 0
  readonly property string captionLeft:
    (view.hasSchedule
      ? (view.daysText + (view.partitionsText ? " · " + view.partitionsText : ""))
      : "No schedule")
    + " · " + Model.fmtDuration(view.consumedSec) + " done"
    + (root.isActive
       ? " · " + (view.activeRunning ? "running " : "paused ") + Model.fmtClock(root.sessionElapsedSec)
       : "")
  readonly property string captionRight:
    Math.round(view.pct * 100) + "% · " + Model.fmtHoursShort(view.avgPerDaySec) + "/day"
    + (view.remainingSec > 0 ? " · " + view.divisorCount + "d left" : "")
    + (root.overdueBad ? " · overdue" : "")

  property bool confirmingDelete: false
  Timer {
    id: confirmTimer
    interval: 2500
    onTriggered: root.confirmingDelete = false
  }

  implicitWidth: parent ? parent.width : Style.space(520)
  implicitHeight: col.implicitHeight
  width: parent ? parent.width : implicitWidth

  Rectangle {
    anchors.fill: parent
    radius: Style.cornerRadius
    color: hoverHandler.hovered ? Util.alpha(root.foreground, 0.05) : "transparent"
  }
  HoverHandler { id: hoverHandler }

  Column {
    id: col
    width: parent.width
    spacing: Style.space(4)

    Row {
      width: parent.width
      spacing: Style.spacing.sm

      Item {
        width: Style.space(14)
        height: Style.space(14)
        anchors.verticalCenter: parent.verticalCenter
        Rectangle {
          anchors.centerIn: parent
          width: Style.space(10)
          height: width
          radius: width / 2
          color: root.view.color
        }
      }

      Column {
        width: parent.width - Style.space(14) - Style.space(170) - Style.spacing.sm * 2
        spacing: Style.space(1)

        Row {
          spacing: Style.spacing.sm

          Text {
            textFormat: Text.PlainText
            text: root.view.name
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
            width: Math.min(implicitWidth, Style.space(320))
          }
          Rectangle {
            visible: root.view.scheduledToday
            width: todayLabel.implicitWidth + Style.space(10)
            height: todayLabel.implicitHeight + Style.space(3)
            radius: Style.cornerRadius
            color: Util.alpha(Commons.Color.accent, root.isActive ? 0.35 : 0.18)
            anchors.verticalCenter: parent.verticalCenter
            Text {
              id: todayLabel
              anchors.centerIn: parent
              text: "TODAY"
              color: Commons.Color.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.captionLeft
          color: root.overdueBad ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Column {
        width: Style.space(170)
        spacing: Style.space(1)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: Model.fmtDuration(root.view.remainingSec) + " left"
          color: root.view.remainingSec > 0 ? root.foreground : Commons.Color.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.subtitle
          font.bold: true
          horizontalAlignment: Text.AlignRight
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.captionRight
          color: root.overdueBad ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          horizontalAlignment: Text.AlignRight
          elide: Text.ElideRight
        }
      }
    }

    // Progress through this week's target.
    Rectangle {
      width: parent.width
      height: Style.space(4)
      radius: height / 2
      color: Util.alpha(root.foreground, 0.14)
      Rectangle {
        width: parent.width * root.view.pct
        height: parent.height
        radius: height / 2
        color: root.overdueBad ? root.urgent : Commons.Color.accent
      }
    }

    Row {
      visible: root.showActions
      anchors.right: parent.right
      spacing: Style.spacing.sm

      Button {
        text: root.isActive ? (root.view.activeRunning ? "Pause" : "Resume") : "Start"
        active: root.isActive && root.view.activeRunning
        bordered: true
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        foreground: root.foreground
        horizontalPadding: Style.spacing.sm
        verticalPadding: Style.space(3)
        onClicked: root.startPauseClicked(root.view.id)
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
        onClicked: root.logClicked(root.view.id)
      }
      Button {
        text: "Edit"
        bordered: true
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        foreground: root.foreground
        horizontalPadding: Style.spacing.sm
        verticalPadding: Style.space(3)
        onClicked: root.editClicked(root.view.id)
      }
      Button {
        text: root.confirmingDelete ? "Sure?" : "Delete"
        bordered: true
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        foreground: root.confirmingDelete ? root.urgent : root.foreground
        horizontalPadding: Style.spacing.sm
        verticalPadding: Style.space(3)
        onClicked: {
          if (root.confirmingDelete) {
            root.confirmingDelete = false
            confirmTimer.stop()
            root.deleteClicked(root.view.id)
          } else {
            root.confirmingDelete = true
            confirmTimer.restart()
          }
        }
      }
    }
  }
}

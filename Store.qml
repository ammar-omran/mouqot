import QtQuick
import Quickshell
import Quickshell.Io
import "MouqotModel.js" as Model

// Owns Mouqot state: one JSON file under XDG_STATE_HOME. A stat
// signature poll (size + mtime) notices external changes so every bar
// instance (one per monitor) converges on the same data; reads are
// capped at MAX_STATE_BYTES + 1 bytes via `head`, so a file that grows
// or is replaced after the stat check can never be buffered whole.
// Writes go to a scratch file that is atomically renamed over the
// state file. The running timer persists `startedAt` epoch ms, so
// elapsed time stays honest across shell restarts; the 1s tick only
// advances derived labels and performs the Friday rollover (commit the
// session to the old week, then clear it).
Item {
  id: root

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state")
    + "/omarchy/mouqot"
  readonly property string statePath: stateDir + "/state.json"
  readonly property string lockPath: stateDir + "/.state.lock"
  // Identity of this Store instance (one per monitor). Staging files
  // are private to an instance and to a single save, so concurrent
  // instances can never move or delete each other's pending writes.
  readonly property string instanceId: Model.newId("i")
  property int saveSeq: 0
  // Generation last loaded from (or successfully published to) disk.
  property int persistedGen: 0
  property bool publishBusy: false
  property bool saveAgain: false
  property var currentPublish: null
  property string verifyOutput: ""
  property int verifyAttempts: 0
  property var pendingRmList: []

  property var state: Model.defaultState()
  property int rev: 0
  property bool loaded: false
  property bool dirReady: false
  property string lastRaw: ""
  // Set when the on-disk state cannot be trusted (unparseable, wrong
  // shape, oversized, or the state directory could not be created).
  // While set, saves are blocked so recoverable data is never replaced
  // with defaults; the panel shows a banner. Cleared when a valid file
  // (or a genuinely missing one) is seen again.
  property bool corrupt: false
  property string corruptReason: ""
  property string statOutput: ""
  property string statErrOutput: ""
  property string readOutput: ""
  property string readErrOutput: ""
  // "size:mtime" signature of the last state content we acted on;
  // the poll re-reads only when it changes.
  property string lastSig: ""
  property string pendingSig: ""

  // Tick clock. `todayKey`/`minuteKey` are strings, so they only notify
  // when the value actually changes (midnight / next minute) — derived
  // views therefore do not rebuild every second.
  property real nowMs: Date.now()
  readonly property string todayKey: Model.dateKey(new Date(nowMs))
  readonly property string minuteKey: {
    var d = new Date(nowMs)
    return Model.fmtHM(d.getHours() * 60 + d.getMinutes())
  }
  readonly property int todayIdx: Model.weekIndexForDay(new Date(nowMs).getDay())
  readonly property bool isLastDay: todayIdx === 6

  // ---- derived views ------------------------------------------------------

  readonly property string weekKey: Model.weekKeyForDate(new Date(nowMs))
  readonly property string prevWeekKey: Model.prevWeekKey(weekKey)
  readonly property string weekRange: Model.weekRangeText(weekKey)
  readonly property string prevWeekRange: Model.weekRangeText(prevWeekKey)

  readonly property var partitions: { var r = root.rev; return root.state.partitions }
  readonly property var currentPartition: {
    var m = root.minuteKey; var r = root.rev
    return Model.currentPartition(root.state.partitions, new Date(root.nowMs))
  }

  function decorate(views) {
    var active = root.state.active
    for (var i = 0; i < views.length; i++) {
      views[i].isActive = !!active && views[i].id === active.taskId
      views[i].activeRunning = views[i].isActive && !!active.startedAt
      views[i].color = Model.TASK_COLORS[views[i].colorIndex]
    }
    return views
  }

  readonly property var taskViews: {
    var r = root.rev; var d = root.todayKey
    return root.decorate(Model.taskViews(root.state, new Date(root.nowMs)))
  }
  readonly property var prevViews: {
    var r = root.rev; var d = root.todayKey
    var archived = root.decorate(Model.taskViews(root.state, new Date(root.nowMs), root.prevWeekKey))
    var out = []
    for (var i = 0; i < archived.length; i++)
      if (archived[i].consumedSec > 0) out.push(archived[i])
    return out
  }
  readonly property var overall: {
    var r = root.rev; var d = root.todayKey
    return Model.overallOf(Model.taskViews(root.state, new Date(root.nowMs)))
  }
  readonly property var todayViews: {
    var out = []
    var all = root.taskViews
    for (var i = 0; i < all.length; i++) if (all[i].scheduledToday) out.push(all[i])
    return out
  }
  readonly property int todayAvgSec: {
    var r = root.rev; var d = root.todayKey
    return Model.todayAvgSec(Model.taskViews(root.state, new Date(root.nowMs)))
  }
  readonly property int nowAvgSec: {
    var r = root.rev; var d = root.todayKey; var cp = root.currentPartition
    if (!cp) return 0
    var sum = 0
    var views = Model.taskViews(root.state, new Date(root.nowMs))
    for (var i = 0; i < views.length; i++)
      if (views[i].partitionIdsToday.indexOf(cp.id) >= 0) sum += views[i].avgPerDaySec
    return sum
  }
  // Sum of every task's per-day average: the fallback bar figure on days
  // when nothing is scheduled.
  readonly property int overallAvgSec: {
    var r = root.rev; var d = root.todayKey
    var views = Model.taskViews(root.state, new Date(root.nowMs))
    var sum = 0
    for (var i = 0; i < views.length; i++) sum += views[i].avgPerDaySec
    return sum
  }

  readonly property string activeTaskId: root.state.active ? root.state.active.taskId : ""
  readonly property bool activeRunning: !!root.state.active && !!root.state.active.startedAt
  readonly property bool hasActive: !!root.state.active
  property int sessionElapsedSec: 0

  function activeView() {
    var views = root.taskViews
    for (var i = 0; i < views.length; i++)
      if (views[i].id === root.activeTaskId) return views[i]
    return null
  }

  function shortName(name, limit) {
    var s = String(name || "")
    return s.length > limit ? s.slice(0, limit - 1) + "…" : s
  }

  // Bar label (horizontal): running timer first, then what today owes. The
  // current-partition average takes precedence when we are inside a block
  // that has scheduled work. Vertical bars show only the glyph (BarWidget).
  readonly property string barLabel: {
    var elapsed = root.sessionElapsedSec
    var views = root.taskViews
    if (views.length === 0) return "Mouqot"
    var parts = []
    // Nerd Font private-use glyphs (fa-play / fa-pause / fa-clock): the
    // geometric shapes ▶ ❚ ◷ are not reliably in the bar font.
    var clockGlyph = "\uf017 "
    if (root.hasActive) {
      var view = root.activeView()
      var glyph = root.activeRunning ? "\uf04b " : "\uf04c "
      if (view) parts.push(glyph + root.shortName(view.name, 10) + " " + Model.fmtClock(elapsed))
    }
    if (root.todayAvgSec > 0) {
      var prefix = parts.length > 0 ? "" : clockGlyph
      parts.push(prefix + Model.fmtHoursShort(root.todayAvgSec) + " today")
    } else if (parts.length === 0 && root.currentPartition && root.nowAvgSec > 0) {
      parts.push(clockGlyph + Model.fmtHoursShort(root.nowAvgSec) + " left")
    } else if (parts.length === 0 && root.overallAvgSec > 0) {
      parts.push(clockGlyph + Model.fmtHoursShort(root.overallAvgSec) + "/day")
    }
    if (parts.length === 0) parts.push(root.currentPartition ? root.currentPartition.name : "Mouqot")
    return parts.join(" · ")
  }

  readonly property string tooltipText: {
    var r = root.rev; var el = root.sessionElapsedSec
    var lines = ["Mouqot — " + root.weekRange + " (day " + (root.todayIdx + 1) + "/7)"]
    if (root.hasActive) {
      var view = root.activeView()
      if (view) lines.push((root.activeRunning ? "Running: " : "Paused: ") + view.name
        + "  " + Model.fmtClock(el))
    }
    var today = root.todayViews
    if (today.length === 0) {
      lines.push("Nothing scheduled today")
    } else {
      for (var i = 0; i < today.length && i < 6; i++) {
        var t = today[i]
        lines.push(root.shortName(t.name, 18) + " — " + Model.fmtHoursShort(t.remainingSec)
          + " left (" + Model.fmtHoursShort(t.avgPerDaySec) + "/day)")
      }
      if (today.length > 6) lines.push("+" + (today.length - 6) + " more…")
    }
    return lines.join("\n")
  }

  // ---- persistence --------------------------------------------------------

  function cloneState() {
    return JSON.parse(JSON.stringify(root.state))
  }

  function applyState(state) {
    root.state = state
    root.persistedGen = Number(state.gen) || 0
    root.rev++
    root.sessionElapsedSec = root.elapsedNowSec()
  }

  // UTF-8 byte length of a JS string (the capped reader counts bytes,
  // and .length counts code units — overflow must be judged in bytes).
  function byteLength(s) {
    var n = 0
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i)
      if (c < 0x80) n += 1
      else if (c < 0x800) n += 2
      else if (c >= 0xD800 && c < 0xDC00 && i + 1 < s.length) { n += 4; i++ }
      else n += 3
    }
    return n
  }

  function applyRaw(raw) {
    var text = String(raw || "")
    if (text === root.lastRaw) return
    root.lastRaw = text
    // Backstop behind the capped reader: never parse an oversized
    // payload, and never let one reach the model.
    if (root.byteLength(text) > Model.MAX_STATE_BYTES) {
      root.markCorrupt("state file too large", false)
      return
    }
    if (text.trim() === "") {
      root.markCorrupt("state file is empty", true)
      return
    }
    var parsed = null
    try {
      parsed = JSON.parse(text)
    } catch (e) {
      root.markCorrupt("state file is not valid JSON", true)
      return
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      root.markCorrupt("state file has an unexpected shape", true)
      return
    }
    root.corrupt = false
    root.corruptReason = ""
    root.loaded = true
    root.applyState(Model.normalizeState(parsed))
  }

  // Enter (or stay in) the corrupt state: keep the last good in-memory
  // state, block saves, and — for bounded files — copy the original
  // aside first so recovery never depends on the file staying intact.
  // Oversized files are left exactly where they are (also untouched).
  function markCorrupt(reason, backup) {
    var transition = !root.corrupt
    root.corrupt = true
    root.corruptReason = String(reason || "state file problem")
    root.loaded = false
    console.warn("mouqot: " + root.corruptReason
      + " — original preserved, saving paused until the state file parses again")
    if (transition && backup) {
      // Bounded copy: the file may have grown since the capped read
      // that detected the corruption, so never copy it whole.
      backupProc.command = ["sh", "-c",
        "head -c " + (Model.MAX_STATE_BYTES + 1) + " -- \"$1\" > \"$2\"",
        "_", root.statePath, root.stateDir + "/state.json.corrupt.bak"]
      backupProc.running = true
    }
  }

  // The one case where defaults may be written: the file genuinely does
  // not exist (stat/read reported ENOENT). Every other read failure
  // preserves the existing state and blocks saving instead.
  function handleMissing() {
    root.corrupt = false
    root.corruptReason = ""
    root.loaded = true
    root.lastRaw = ""
    root.lastSig = ""
    root.applyState(Model.normalizeState(null))
    root.scheduleSave()
  }

  function startStat() {
    if (!root.dirReady || statProc.running || readProc.running) return
    root.statOutput = ""
    root.statErrOutput = ""
    statProc.command = ["stat", "-c", "%s:%Y", root.statePath]
    statProc.running = true
  }

  function onStatResult(exitCode) {
    if (!root.dirReady) return
    if (exitCode !== 0) {
      // Only a genuine ENOENT is a fresh install. Any other stat
      // failure (permissions, IO errors) must not seed defaults.
      if (String(root.statErrOutput || "").indexOf("No such file") >= 0)
        root.handleMissing()
      else
        root.markCorrupt("cannot read state file", false)
      return
    }
    var sig = String(root.statOutput || "").trim()
    var size = parseInt(sig.split(":")[0], 10)
    if (!isFinite(size)) {
      root.markCorrupt("cannot read state file", false)
      return
    }
    if (sig === root.lastSig) return
    if (size > Model.MAX_STATE_BYTES) {
      root.lastSig = sig
      root.markCorrupt("state file too large", false)
      return
    }
    root.startRead(sig)
  }

  // Bounded read: `head` stops after MAX_STATE_BYTES + 1 bytes, so the
  // collector can never buffer more than that no matter how the file
  // changed after the stat check. Overflow (more than the limit) is
  // rejected here, before the payload reaches the parser.
  function startRead(sig) {
    if (readProc.running) return
    root.pendingSig = sig
    root.readOutput = ""
    root.readErrOutput = ""
    readProc.command = ["head", "-c", String(Model.MAX_STATE_BYTES + 1), "--", root.statePath]
    readProc.running = true
  }

  function onReadResult(exitCode) {
    if (exitCode !== 0) {
      // ENOENT here means the file vanished between stat and read —
      // genuinely missing. Anything else is a read error: preserve
      // state, never seed defaults over it.
      if (String(root.readErrOutput || "").indexOf("No such file") >= 0) {
        root.handleMissing()
      } else {
        root.lastSig = root.pendingSig
        root.markCorrupt("cannot read state file", false)
      }
      return
    }
    if (root.byteLength(root.readOutput) > Model.MAX_STATE_BYTES) {
      root.lastSig = root.pendingSig
      root.markCorrupt("state file too large", false)
      return
    }
    root.lastSig = root.pendingSig
    root.applyRaw(root.readOutput)
  }

  function scheduleSave() {
    if (!root.loaded || !root.dirReady || root.corrupt) return
    saveTimer.restart()
  }

  function flushSave() {
    if (!root.loaded || !root.dirReady || root.corrupt) return
    saveTimer.stop()
    if (root.publishBusy) {
      // One publish in flight per instance: coalesce into a single
      // follow-up save of the then-current state (fresh base gen).
      root.saveAgain = true
      return
    }
    var out = root.cloneState()
    var item = {
      staging: root.stateDir + "/.state.tmp-" + root.instanceId + "-" + (++root.saveSeq),
      baseGen: root.persistedGen,
      newGen: root.persistedGen + 1,
      bytes: 0
    }
    out.gen = item.newGen
    var text = JSON.stringify(out, null, 2) + "\n"
    item.bytes = root.byteLength(text)
    root.lastRaw = text
    if (item.bytes > Model.MAX_STATE_BYTES) {
      // Never publish a state our own reader would reject as oversized.
      console.warn("mouqot: serialized state exceeds size cap — not publishing")
      return
    }
    root.startPublish(item, text)
  }

  // Publish pipeline: stage the bytes, verify the staged write landed
  // complete, then rename under an exclusive flock only if the on-disk
  // generation is still the base this save was built on. A stale
  // instance (another monitor saved first) aborts instead of
  // clobbering newer state; the stat poll resyncs it afterwards.
  function startPublish(item, text) {
    root.publishBusy = true
    root.currentPublish = item
    root.verifyAttempts = 0
    writeView.path = item.staging
    writeView.setText(text)
    root.verifyStaging()
  }

  // setText lands asynchronously, so poll the staging size until the
  // full expected byte count is on disk (or attempts run out).
  function verifyStaging() {
    root.verifyOutput = ""
    verifyProc.command = ["stat", "-c", "%s", "--", root.currentPublish.staging]
    verifyProc.running = true
  }

  function discardPublish(item) {
    if (rmProc.running) {
      root.pendingRmList.push(item.staging)
      return
    }
    rmProc.command = ["rm", "-f", "--", item.staging]
    rmProc.running = true
  }

  function onVerifyResult(exitCode) {
    var item = root.currentPublish
    if (!item) return
    var size = parseInt(String(root.verifyOutput || "").trim(), 10)
    if (exitCode !== 0 || size !== item.bytes) {
      if (root.verifyAttempts < 25) {
        root.verifyAttempts++
        verifyTimer.restart()
        return
      }
      console.warn("mouqot: staged write incomplete (expected " + item.bytes
        + " bytes, exit " + exitCode + ") — not publishing")
      root.discardPublish(item)
      root.finishPublish()
      return
    }
    // Under the lock: a missing file publishes freely; an existing
    // file must first validate — one bounded read of at most the byte
    // cap (overflow rejected by size, before parsing), containing
    // exactly one JSON object (jq -s fails closed on any parse error
    // anywhere in the stream, so a gen printed before a later failure
    // never counts). Only then is its gen (legacy files without one
    // count as 0) compared to the base. Anything else aborts with
    // exit 4 and leaves the file exactly as found.
    publishProc.command = ["flock", "-x", root.lockPath, "sh", "-c",
      "if [ ! -e \"$1\" ]; then mv -- \"$2\" \"$1\"; else "
      + "tmp=$(mktemp) || { rm -f -- \"$2\"; exit 4; }; "
      + "head -c " + (Model.MAX_STATE_BYTES + 1) + " -- \"$1\" > \"$tmp\" 2>/dev/null || { rm -f -- \"$tmp\" \"$2\"; exit 4; }; "
      + "n=$(wc -c < \"$tmp\"); "
      + "if [ \"$n\" -gt " + Model.MAX_STATE_BYTES + " ]; then rm -f -- \"$tmp\" \"$2\"; exit 4; fi; "
      + "cur=$(jq -se -r 'if length==1 and (.[0]|type==\"object\") then (.[0].gen // 0) else empty end' \"$tmp\" 2>/dev/null); st=$?; "
      + "rm -f -- \"$tmp\"; "
      + "if [ $st -ne 0 ] || [ -z \"$cur\" ]; then rm -f -- \"$2\"; exit 4; fi; "
      + "if [ \"$cur\" = \"$3\" ]; then mv -- \"$2\" \"$1\"; else rm -f -- \"$2\"; exit 3; fi; fi",
      "_", root.statePath, item.staging, String(item.baseGen)]
    publishProc.running = true
  }

  function onPublishResult(exitCode) {
    var item = root.currentPublish
    if (exitCode === 0) {
      if (item) {
        root.persistedGen = item.newGen
        if (root.state) root.state.gen = item.newGen
      }
    } else if (exitCode === 4) {
      // Current on-disk state failed validation (unreadable, malformed,
      // wrong shape, or oversized): the publish script left it and the
      // staging file untouched-aside; the poll marks it corrupt.
      console.warn("mouqot: current state file failed validation — not publishing (original preserved)")
    } else if (exitCode !== 3) {
      // exit 3 = stale base generation: another instance won the race
      // and the poll will reload its content — no warning needed.
      console.warn("mouqot: could not publish state file (exit " + exitCode + ")")
      if (item) root.discardPublish(item)
    }
    root.finishPublish()
  }

  function finishPublish() {
    root.currentPublish = null
    root.publishBusy = false
    if (root.saveAgain) {
      root.saveAgain = false
      root.flushSave()
    }
  }

  // Assign a mutated clone, bump the revision, persist. `now` flushes
  // immediately (timer transitions and deletes should survive a crash).
  function commitState(next, immediate) {
    root.state = next
    root.rev++
    root.sessionElapsedSec = root.elapsedNowSec()
    if (immediate) root.flushSave()
    else root.scheduleSave()
  }

  Timer {
    id: saveTimer
    interval: 300
    repeat: false
    onTriggered: root.flushSave()
  }

  // Write-only FileView used to stage each save into that save's
  // private staging file (path assigned per publish). It never points
  // at the state file itself, so it can never buffer that file; the
  // flock publish in onVerifyResult renames the staging file over it.
  FileView {
    id: writeView
    path: ""
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  Process {
    id: mkdirProc
    command: ["mkdir", "-p", root.stateDir]
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        // A failed mkdir is not a fresh install: block saves and say so
        // instead of seeding defaults over whatever may be there.
        root.markCorrupt("cannot create state directory", false)
        return
      }
      root.dirReady = true
      root.startStat()
    }
  }

  Process {
    id: statProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.statOutput = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.statErrOutput = text
    }
    onExited: function(exitCode) { root.onStatResult(exitCode) }
  }

  Process {
    id: readProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readOutput = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.readErrOutput = text
    }
    onExited: function(exitCode) { root.onReadResult(exitCode) }
  }

  Process {
    id: backupProc
    onExited: function(exitCode) {
      if (exitCode !== 0)
        console.warn("mouqot: could not back up corrupt state file (exit " + exitCode + ")")
    }
  }

  Process {
    id: verifyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.verifyOutput = text
    }
    onExited: function(exitCode) { root.onVerifyResult(exitCode) }
  }

  Timer {
    id: verifyTimer
    interval: 100
    repeat: false
    onTriggered: if (root.currentPublish) root.verifyStaging()
  }

  Process {
    id: publishProc
    onExited: function(exitCode) { root.onPublishResult(exitCode) }
  }

  Process {
    id: rmProc
    onExited: function(exitCode) {
      if (exitCode !== 0)
        console.warn("mouqot: could not remove staging file (exit " + exitCode + ")")
      if (root.pendingRmList.length > 0) {
        var staging = root.pendingRmList.shift()
        rmProc.command = ["rm", "-f", "--", staging]
        rmProc.running = true
      }
    }
  }

  // Poll the stat signature: external edits, our own atomic publishes,
  // and recovery from oversized/corrupt states are all picked up here
  // (unchanged signatures short-circuit in onStatResult).
  Timer {
    interval: 2000
    running: true
    repeat: true
    onTriggered: root.startStat()
  }

  // ---- tick / rollover ----------------------------------------------------

  Timer {
    id: tickTimer
    interval: 1000
    running: true
    repeat: true
    onTriggered: {
      root.nowMs = Date.now()
      root.checkRollover()
      root.sessionElapsedSec = root.elapsedNowSec()
    }
  }

  function checkNow() {
    root.nowMs = Date.now()
    root.checkRollover()
    root.sessionElapsedSec = root.elapsedNowSec()
  }

  function elapsedNowSec() {
    var a = root.state.active
    if (!a) return 0
    var sec = a.accumulatedSec || 0
    if (a.startedAt) sec += Math.max(0, Math.floor((Date.now() - a.startedAt) / 1000))
    return sec
  }

  function creditSession(state, active) {
    var sec = active.accumulatedSec || 0
    if (active.startedAt)
      sec += Math.max(0, Math.floor((Date.now() - active.startedAt) / 1000))
    if (sec <= 0 || !active.taskId) return
    var weekKey = active.weekKey || Model.weekKeyForDate(new Date())
    if (!state.weeks[weekKey]) state.weeks[weekKey] = {}
    state.weeks[weekKey][active.taskId] = (state.weeks[weekKey][active.taskId] || 0) + sec
  }

  function checkRollover() {
    var a = root.state.active
    var key = Model.weekKeyForDate(new Date())
    if (a && a.weekKey && a.weekKey !== key) {
      var next = root.cloneState()
      root.creditSession(next, next.active)
      next.active = null
      root.commitState(next, true)
    } else if (a && !a.weekKey) {
      var stamped = root.cloneState()
      stamped.active.weekKey = key
      root.commitState(stamped, false)
    }
  }

  // ---- operations ---------------------------------------------------------

  function taskExists(state, id) {
    for (var i = 0; i < state.tasks.length; i++)
      if (state.tasks[i].id === id) return true
    return false
  }

  function upsertTask(task, consumedSec) {
    var next = root.cloneState()
    var found = -1
    for (var i = 0; i < next.tasks.length; i++)
      if (next.tasks[i].id === task.id) found = i
    if (found < 0 && next.tasks.length >= Model.MAX_TASKS) {
      console.warn("mouqot: task cap reached — not adding another task")
      return
    }
    var cleanTask = {
      id: String(task.id).slice(0, Model.MAX_ID_LEN),
      name: String(task.name || "").slice(0, 80),
      weeklyMinutes: Model.clampInt(task.weeklyMinutes, 0, 60480, 0),
      colorIndex: Model.clampInt(task.colorIndex, 0, Model.TASK_COLORS.length - 1, 0),
      schedule: (task.schedule || []).slice(0, Model.MAX_SCHEDULE_SLOTS)
    }
    if (found >= 0) next.tasks[found] = cleanTask
    else next.tasks.push(cleanTask)
    if (consumedSec !== undefined && consumedSec !== null && consumedSec >= 0) {
      var key = Model.weekKeyForDate(new Date())
      if (!next.weeks[key]) next.weeks[key] = {}
      var clamped = Math.min(Model.MAX_WEEKLY_SEC, Math.floor(consumedSec))
      if (clamped > 0) next.weeks[key][cleanTask.id] = clamped
      else delete next.weeks[key][cleanTask.id]
    }
    root.commitState(next, false)
  }

  function deleteTask(id) {
    var next = root.cloneState()
    if (next.active && next.active.taskId === id) next.active = null
    next.tasks = next.tasks.filter(function(t) { return t.id !== id })
    for (var key in next.weeks) delete next.weeks[key][id]
    root.commitState(next, true)
  }

  function savePartitions(list) {
    var next = root.cloneState()
    var clean = []
    var ids = {}
    var limit = Math.min(list.length, Model.MAX_PARTITIONS)
    for (var i = 0; i < limit; i++) {
      var p = list[i]
      var id = String(p.id || Model.newId("p"))
      var entry = {
        id: id,
        name: String(p.name || "Partition").slice(0, 40),
        start: String(p.start),
        end: String(p.end)
      }
      clean.push(entry)
      ids[id] = true
    }
    next.partitions = clean
    for (var j = 0; j < next.tasks.length; j++) {
      var schedule = next.tasks[j].schedule || []
      next.tasks[j].schedule = schedule.filter(function(s) { return ids[s.partitionId] })
    }
    root.commitState(next, true)
  }

  // Start, pause, resume, or switch the holding task. Switching credits
  // the outgoing session to its week before the new one begins.
  function toggleTask(id) {
    if (!root.taskExists(root.state, id)) return
    var key = Model.weekKeyForDate(new Date())
    var next = root.cloneState()
    var a = next.active
    if (a && a.taskId === id && a.weekKey === key) {
      if (a.startedAt) {
        a.accumulatedSec = root.elapsedNowSec()
        a.startedAt = null
      } else {
        a.startedAt = Date.now()
      }
    } else {
      if (a) root.creditSession(next, a)
      next.active = {
        taskId: id,
        startedAt: Date.now(),
        accumulatedSec: 0,
        weekKey: key
      }
    }
    root.commitState(next, true)
  }

  function pauseOrResume() {
    if (!root.state.active) return
    root.toggleTask(root.state.active.taskId)
  }

  function stopActive() {
    if (!root.state.active) return
    var next = root.cloneState()
    root.creditSession(next, next.active)
    next.active = null
    root.commitState(next, true)
  }

  function logMinutes(id, minutes) {
    if (!root.taskExists(root.state, id)) return
    var next = root.cloneState()
    var key = Model.weekKeyForDate(new Date())
    if (!next.weeks[key]) next.weeks[key] = {}
    var value = Math.min(Model.MAX_WEEKLY_SEC,
      Math.max(0, (next.weeks[key][id] || 0) + Math.round(minutes) * 60))
    if (value > 0) next.weeks[key][id] = value
    else delete next.weeks[key][id]
    root.commitState(next, false)
  }

  Component.onCompleted: mkdirProc.running = true
}

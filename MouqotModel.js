// Pure logic for Mouqot: Friday-start weeks, custom day partitions,
// per-task remaining / per-day averages. Locale- and Qt-free so it can be
// unit tested under node; the QML owns rendering and file IO.
//
// Week model: a Mouqot week runs Friday..Thursday (JS day 5 .. 4).
// `weeks[weekKey][taskId]` holds consumed seconds, where weekKey is the
// Friday date (yyyy-mm-dd) that starts that week. Old weeks stay in the
// map, which is what makes the "last week" archive view trivial: the
// previous Friday's entry is the frozen result of the finished week.
//
// Partition model: each partition is { id, name, start, end } with
// "HH:MM" 24h times. end <= start means the partition wraps past
// midnight (e.g. a Night block 23:00-05:00). end == start covers the
// whole day.

var WEEK_START_DAY = 5 // Friday, JS Date.getDay() numbering
var WEEK_ORDER = [5, 6, 0, 1, 2, 3, 4] // Fri..Thu in JS day numbers
var DAY_SHORT = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
var MONTH_SHORT = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                   "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
var TASK_COLORS = ["#7aa2f7", "#9ece6a", "#e0af68", "#bb9af7", "#f7768e", "#7dcfff"]

// Aggregate bounds for retained state. The store reads at most
// MAX_STATE_BYTES + 1 bytes from disk and rejects anything larger
// before parsing; normalizeState additionally caps every collection so
// a hand-edited or runaway file cannot grow the in-memory model (or the
// next save) without limit. The byte cap sits comfortably above the
// largest state the collection caps below can serialize. History
// retention is the most recent MAX_WEEKS_RETAINED Friday-keyed weeks
// (about 2 years).
var MAX_STATE_BYTES = 8388608
var MAX_PARTITIONS = 32
var MAX_TASKS = 256
var MAX_SCHEDULE_SLOTS = 224
var MAX_WEEK_ENTRIES = 256
var MAX_WEEKS_RETAINED = 104
var MAX_WEEKLY_SEC = 60480 * 60
var MAX_ID_LEN = 64

function newId(prefix) {
  return String(prefix || "id") + "-" + Date.now().toString(36)
    + Math.floor(Math.random() * 1e9).toString(36)
}

function pad2(n) {
  return (n < 10 ? "0" : "") + n
}

function dateKey(date) {
  return date.getFullYear() + "-" + pad2(date.getMonth() + 1) + "-" + pad2(date.getDate())
}

function parseKey(key) {
  var parts = String(key || "").split("-")
  if (parts.length !== 3) return null
  var y = parseInt(parts[0], 10), m = parseInt(parts[1], 10), d = parseInt(parts[2], 10)
  if (!isFinite(y) || !isFinite(m) || !isFinite(d)) return null
  return new Date(y, m - 1, d)
}

// Position inside the Mouqot week: Fri=0, Sat=1, ..., Thu=6.
function weekIndexForDay(jsDay) {
  return ((jsDay - WEEK_START_DAY) % 7 + 7) % 7
}

function weekKeyForDate(date) {
  var d = new Date(date.getFullYear(), date.getMonth(), date.getDate())
  d.setDate(d.getDate() - weekIndexForDay(d.getDay()))
  return dateKey(d)
}

function prevWeekKey(key) {
  var d = parseKey(key)
  if (!d) return ""
  d.setDate(d.getDate() - 7)
  return dateKey(d)
}

function weekRangeText(key) {
  var fri = parseKey(key)
  if (!fri) return ""
  var thu = new Date(fri.getFullYear(), fri.getMonth(), fri.getDate())
  thu.setDate(thu.getDate() + 6)
  return DAY_SHORT[fri.getDay()] + " " + fri.getDate() + " " + MONTH_SHORT[fri.getMonth()]
    + " – " + DAY_SHORT[thu.getDay()] + " " + thu.getDate() + " " + MONTH_SHORT[thu.getMonth()]
}

// ---- times of day ---------------------------------------------------------

function parseHM(value) {
  var m = String(value || "").match(/^([01]\d|2[0-3]):([0-5]\d)$/)
  if (!m) return -1
  return parseInt(m[1], 10) * 60 + parseInt(m[2], 10)
}

function fmtHM(minutes) {
  var m = ((Math.round(minutes) % 1440) + 1440) % 1440
  return pad2(Math.floor(m / 60)) + ":" + pad2(m % 60)
}

function minuteOfDay(date) {
  return date.getHours() * 60 + date.getMinutes()
}

function partitionContains(partition, minute) {
  var start = parseHM(partition.start)
  var end = parseHM(partition.end)
  if (start < 0 || end < 0) return false
  if (end <= start) return minute >= start || minute < end // wraps midnight
  return minute >= start && minute < end
}

function currentPartition(partitions, date) {
  var minute = minuteOfDay(date)
  var list = partitions || []
  for (var i = 0; i < list.length; i++) {
    if (partitionContains(list[i], minute)) return list[i]
  }
  return null
}

// ---- duration formatting --------------------------------------------------

function fmtDuration(sec) {
  var s = Math.max(0, Math.round(Number(sec) || 0))
  var h = Math.floor(s / 3600)
  var m = Math.round((s % 3600) / 60)
  if (m === 60) { h += 1; m = 0 }
  if (h > 0) return h + "h " + m + "m"
  if (m > 0) return m + "m"
  return s > 0 ? "1m" : "0m"
}

// Live clock for the running timer: "mm:ss" under an hour, else "h:mm:ss".
function fmtClock(sec) {
  var s = Math.max(0, Math.floor(Number(sec) || 0))
  var h = Math.floor(s / 3600)
  var m = Math.floor((s % 3600) / 60)
  var r = s % 60
  if (h > 0) return h + ":" + pad2(m) + ":" + pad2(r)
  return pad2(m) + ":" + pad2(r)
}

// Compact hours for the bar label: "45m" under an hour, else "1.5h".
function fmtHoursShort(sec) {
  var s = Math.max(0, Number(sec) || 0)
  if (s < 3600) return fmtDuration(s)
  var h = s / 3600
  if (h >= 10) return Math.round(h) + "h"
  var text = h.toFixed(1)
  if (text.slice(-2) === ".0") text = text.slice(0, -2)
  return text + "h"
}

// ---- scheduling math ------------------------------------------------------

// How many days the remaining work should be spread over, from today to
// the end of the week (Thursday). For a scheduled task that is the number
// of its scheduled weekdays still ahead (today included). A task whose
// scheduled days have all passed is "overdue": everything left is due in
// one day. An unscheduled task spreads over the remaining calendar days.
function scheduledDivisor(task, todayJsDay) {
  var todayIdx = weekIndexForDay(todayJsDay)
  var seen = {}
  var total = 0
  var ahead = 0
  var schedule = (task && task.schedule) || []
  for (var i = 0; i < schedule.length; i++) {
    var day = schedule[i].day
    if (seen[day]) continue
    seen[day] = true
    total++
    if (weekIndexForDay(day) >= todayIdx) ahead++
  }
  if (ahead > 0) return { count: ahead, overdue: false }
  if (total > 0) return { count: 1, overdue: true }
  return { count: 7 - todayIdx, overdue: false }
}

// ---- task views -----------------------------------------------------------
// One plain object per task with every number the UI needs precomputed.
// `weekKeyOverride` reads a different week than "now" (last-week archive).

function taskViews(state, now, weekKeyOverride) {
  var weekKey = weekKeyOverride || weekKeyForDate(now)
  var weekMap = ((state && state.weeks) || {})[weekKey] || {}
  var partitions = (state && state.partitions) || []
  var partitionById = {}
  for (var p = 0; p < partitions.length; p++) partitionById[partitions[p].id] = partitions[p]

  var views = []
  var tasks = (state && state.tasks) || []
  for (var i = 0; i < tasks.length; i++) {
    var task = tasks[i]
    var targetSec = Math.max(0, Number(task.weeklyMinutes) || 0) * 60
    var consumedSec = Math.max(0, Number(weekMap[task.id]) || 0)
    var remainingSec = Math.max(0, targetSec - consumedSec)
    var divisor = scheduledDivisor(task, now.getDay())

    var partitionIdsToday = []
    var daySeen = {}
    var partSeen = {}
    var schedule = task.schedule || []
    for (var j = 0; j < schedule.length; j++) {
      if (!daySeen[schedule[j].day]) {
        daySeen[schedule[j].day] = true
        if (schedule[j].day === now.getDay() && partitionById[schedule[j].partitionId]
            && partitionIdsToday.indexOf(schedule[j].partitionId) < 0)
          partitionIdsToday.push(schedule[j].partitionId)
      }
      if (!partSeen[schedule[j].partitionId]) partSeen[schedule[j].partitionId] = true
    }
    // Days/partitions in display order (week order, then partition order).
    var daysText = []
    for (var d = 0; d < WEEK_ORDER.length; d++) {
      if (daySeen[WEEK_ORDER[d]]) daysText.push(DAY_SHORT[WEEK_ORDER[d]])
    }
    var partsText = []
    for (var q = 0; q < partitions.length; q++) {
      if (partSeen[partitions[q].id]) partsText.push(partitions[q].name)
    }

    views.push({
      id: task.id,
      name: task.name,
      colorIndex: Math.min(Math.max(0, Number(task.colorIndex) || 0), TASK_COLORS.length - 1),
      targetSec: targetSec,
      consumedSec: consumedSec,
      remainingSec: remainingSec,
      rawRemainingSec: targetSec - consumedSec,
      pct: targetSec > 0 ? Math.min(1, consumedSec / targetSec)
        : (consumedSec > 0 ? 1 : 0),
      divisorCount: divisor.count,
      overdue: divisor.overdue,
      avgPerDaySec: Math.round(remainingSec / divisor.count),
      scheduledToday: partitionIdsToday.length > 0,
      partitionIdsToday: partitionIdsToday,
      daysText: daysText.join(", "),
      partitionsText: partsText.join(", "),
      hasSchedule: daysText.length > 0
    })
  }

  views.sort(function(a, b) {
    if (a.scheduledToday !== b.scheduledToday) return a.scheduledToday ? -1 : 1
    if (a.remainingSec !== b.remainingSec) return b.remainingSec - a.remainingSec
    return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0)
  })
  return views
}

// Sum of per-day averages for tasks scheduled today: what today owes.
function todayAvgSec(views) {
  var sum = 0
  for (var i = 0; i < views.length; i++)
    if (views[i].scheduledToday) sum += views[i].avgPerDaySec
  return sum
}

function overdueViews(views) {
  var out = []
  for (var i = 0; i < views.length; i++)
    if (views[i].overdue && views[i].remainingSec > 0) out.push(views[i])
  return out
}

function overallOf(views) {
  var target = 0, consumed = 0
  for (var i = 0; i < views.length; i++) {
    target += views[i].targetSec
    consumed += views[i].consumedSec
  }
  return {
    targetSec: target,
    consumedSec: consumed,
    remainingSec: Math.max(0, target - consumed),
    pct: target > 0 ? Math.min(1, consumed / target) : 0
  }
}

// ---- state ----------------------------------------------------------------

function seedPartitions() {
  return [
    { id: "p-morning", name: "Morning", start: "05:00", end: "12:00" },
    { id: "p-afternoon", name: "Afternoon", start: "12:00", end: "18:00" },
    { id: "p-evening", name: "Evening", start: "18:00", end: "23:00" },
    { id: "p-night", name: "Night", start: "23:00", end: "05:00" }
  ]
}

function defaultState() {
  return {
    version: 1,
    gen: 0,
    weekStartDay: WEEK_START_DAY,
    partitions: seedPartitions(),
    tasks: [],
    weeks: {},
    active: null
  }
}

function clampInt(value, lo, hi, fallback) {
  var n = parseInt(value, 10)
  if (!isFinite(n)) return fallback
  return Math.max(lo, Math.min(hi, n))
}

// Defensive coercion of whatever is on disk (hand-edited, older version,
// truncated write) into a state the UI can trust without branching.
function normalizeState(raw) {
  var state = defaultState()
  if (!raw || typeof raw !== "object") return state

  if (Array.isArray(raw.partitions)) {
    state.partitions = []
    var seenPartitionIds = {}
    var partitionLimit = Math.min(raw.partitions.length, MAX_PARTITIONS)
    for (var i = 0; i < partitionLimit; i++) {
      var p = raw.partitions[i] || {}
      var pid = String(p.id || newId("p")).slice(0, MAX_ID_LEN)
      if (seenPartitionIds[pid]) continue
      seenPartitionIds[pid] = true
      state.partitions.push({
        id: pid,
        name: String(p.name || "Partition").slice(0, 40),
        start: parseHM(p.start) >= 0 ? String(p.start) : "06:00",
        end: parseHM(p.end) >= 0 ? String(p.end) : "12:00"
      })
    }
  }
  var partitionIds = {}
  for (var q = 0; q < state.partitions.length; q++) partitionIds[state.partitions[q].id] = true

  state.tasks = []
  if (Array.isArray(raw.tasks)) {
    var seenTaskIds = {}
    for (var j = 0; j < raw.tasks.length && state.tasks.length < MAX_TASKS; j++) {
      var t = raw.tasks[j] || {}
      if (!t.id || !String(t.name || "").trim()) continue
      var taskId = String(t.id).slice(0, MAX_ID_LEN)
      if (seenTaskIds[taskId]) continue
      seenTaskIds[taskId] = true
      var schedule = []
      var seenSlot = {}
      var rawSchedule = Array.isArray(t.schedule) ? t.schedule : []
      var scheduleLimit = Math.min(rawSchedule.length, MAX_SCHEDULE_SLOTS * 2)
      for (var s = 0; s < scheduleLimit && schedule.length < MAX_SCHEDULE_SLOTS; s++) {
        var slot = rawSchedule[s] || {}
        var day = clampInt(slot.day, 0, 6, -1)
        var pid = String(slot.partitionId || "").slice(0, MAX_ID_LEN)
        var key = day + "|" + pid
        if (day < 0 || !partitionIds[pid] || seenSlot[key]) continue
        seenSlot[key] = true
        schedule.push({ day: day, partitionId: pid })
      }
      state.tasks.push({
        id: taskId,
        name: String(t.name).slice(0, 80),
        weeklyMinutes: clampInt(t.weeklyMinutes, 0, 60480, 0),
        colorIndex: clampInt(t.colorIndex, 0, TASK_COLORS.length - 1, 0),
        schedule: schedule
      })
    }
  }

  state.weeks = {}
  if (raw.weeks && typeof raw.weeks === "object") {
    // Retain only the most recent weeks: yyyy-mm-dd keys sort
    // chronologically as plain strings.
    var weekKeys = []
    for (var candidateKey in raw.weeks) {
      if (parseKey(candidateKey)) weekKeys.push(candidateKey)
    }
    weekKeys.sort()
    var retainedKeys = weekKeys.slice(Math.max(0, weekKeys.length - MAX_WEEKS_RETAINED))
    for (var w = 0; w < retainedKeys.length; w++) {
      var weekKey = retainedKeys[w]
      var week = raw.weeks[weekKey]
      if (!week || typeof week !== "object") continue
      var clean = {}
      var entryCount = 0
      for (var taskId in week) {
        if (entryCount >= MAX_WEEK_ENTRIES) break
        var secs = Math.min(MAX_WEEKLY_SEC,
          Math.max(0, Math.floor(Number(week[taskId]) || 0)))
        if (secs > 0) {
          clean[String(taskId).slice(0, MAX_ID_LEN)] = secs
          entryCount++
        }
      }
      state.weeks[weekKey] = clean
    }
  }

  // Persisted generation, bumped on every successful publish. The
  // store's flock publish compares it against the base generation a
  // save was built on, so a stale instance cannot clobber newer state.
  state.gen = clampInt(raw.gen, 0, 2147483647, 0)

  state.active = null
  var a = raw.active
  if (a && a.taskId) {
    var known = false
    for (var k = 0; k < state.tasks.length; k++)
      if (state.tasks[k].id === String(a.taskId).slice(0, MAX_ID_LEN)) known = true
    if (known) {
      state.active = {
        taskId: String(a.taskId).slice(0, MAX_ID_LEN),
        startedAt: isFinite(Number(a.startedAt)) && Number(a.startedAt) > 0
          ? Math.floor(Number(a.startedAt)) : null,
        accumulatedSec: Math.max(0, Math.floor(Number(a.accumulatedSec) || 0)),
        weekKey: String(a.weekKey || "")
      }
    }
  }
  return state
}

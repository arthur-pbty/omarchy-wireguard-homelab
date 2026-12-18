import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Wg.js" as Wg

// WireGuard tunnels managed through NetworkManager profiles, for reaching a
// homelab. No root: bin/status.sh reads nmcli and /sys/class/net and pings a
// host behind the tunnel; actions are `nmcli connection up/down/import`.
BarWidget {
  id: root
  moduleName: "arthur-pbty.wireguard"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------------------------------------------------------------- settings
  readonly property string wantedName: String(setting("connection", ""))
  readonly property string probeHost: {
    var h = String(setting("probeHost", "")).trim()
    return /^[A-Za-z0-9.:-]{0,128}$/.test(h) ? h : ""
  }
  readonly property int refreshSec: Math.max(5, Math.min(600, Number(setting("refreshIntervalSec", 15)) || 15))
  readonly property bool notify: setting("notifications", "On") === "On"
  readonly property string barLabel: String(setting("barLabel", "none"))
  readonly property bool autoConnect: setting("autoConnect", "On") === "On"
  readonly property int recoverSec: {
    var n = Number(setting("recoverAfterSec", 90))
    return isFinite(n) ? Math.max(0, Math.min(1800, Math.round(n))) : 90
  }
  readonly property int historyMs: 5 * 60 * 1000
  readonly property string home: Quickshell.env("HOME") || ""
  function script(name) { return Qt.resolvedUrl("bin/" + name).toString().replace(/^file:\/\//, "") }

  // ---------------------------------------------------------------- state
  property var snap: Wg.empty()
  property bool everLoaded: false
  property bool popupOpen: false
  property string busyUuid: ""
  property string errorText: ""
  property var rate: ({ rx: 0, tx: 0 })
  property var history: []
  property var prevPrimary: null
  property double prevTime: 0
  property double connectedSince: 0
  property bool userAction: false
  property string lastActiveUuid: ""
  property string prevName: ""
  property bool unreachableNotified: false
  // Set when the user disconnects by hand: auto-connect then waits until they
  // connect again (or the next session).
  property bool manualOff: false
  property double lastAutoTry: 0
  // Dead-tunnel recovery.
  property double unreachableSince: 0
  property double lastRecover: 0
  property int recoverAttempts: 0
  property bool recovering: false
  // Import.
  property var confs: ({ picker: false, files: [] })
  property string importing: ""

  readonly property var primary: Wg.primary(snap, wantedName)
  readonly property bool connected: primary !== null && primary.active
  readonly property bool degraded: connected && snap.reachable === false
  readonly property var others: snap.connections.filter(function(c) { return primary === null || c.uuid !== primary.uuid })

  function close() { popupOpen = false }

  function refresh() {
    if (poll.running || previewFile !== "") return
    poll.command = ["timeout", "30", script("status.sh"), probeHost, wantedName]
    poll.running = true
  }

  function run(conn, command, auto) {
    busyUuid = conn.uuid
    userAction = true            // expected change: no "on its own" notification
    act.label = conn.name
    act.auto = auto
    act.command = command
    act.running = true
  }

  function setActive(conn, on) {
    if (!conn || !Wg.validUuid(conn.uuid) || act.running) return
    manualOff = !on
    run(conn, ["nmcli", "--wait", "20", "connection", on ? "up" : "down", "uuid", conn.uuid], false)
  }

  function toggle(conn) { if (conn) setActive(conn, !conn.active) }

  function maybeAutoConnect(s) {
    var p = Wg.primary(s, wantedName)
    if (!Wg.shouldAutoConnect(s, p, { enabled: autoConnect && previewFile === "", manualOff: manualOff,
        busy: act.running, now: Date.now(), lastTry: lastAutoTry, retryMs: 30000 })) return
    lastAutoTry = Date.now()
    run(p, ["nmcli", "--wait", "20", "connection", "up", "uuid", p.uuid], true)
  }

  // A peer's endpoint name is resolved only when the profile comes up, so a
  // dynamic-DNS change leaves the tunnel "connected" to an old address.
  // Restarting the profile resolves it again.
  function maybeRecover(s) {
    var p = Wg.primary(s, wantedName)
    var t = Date.now()
    if (!Wg.shouldRecover(s, p, { afterMs: recoverSec * 1000, unreachableSince: unreachableSince,
        lastRecover: lastRecover, attempts: recoverAttempts, busy: act.running || previewFile !== "", now: t })) return
    lastRecover = t
    recoverAttempts++
    recovering = true
    if (notify) notifyUser(strings.t("notify.recoverTitle").arg(p.name),
                           strings.t("notify.recoverBody").arg(s.probe).arg(Math.round((t - unreachableSince) / 1000)))
    run(p, ["sh", "-c", 'nmcli connection down uuid "$1" >/dev/null 2>&1; exec nmcli --wait 20 connection up uuid "$1"',
            "sh", p.uuid], true)
  }

  function scanConfs() {
    if (scan.running || previewFile !== "") return
    scan.command = ["timeout", "20", script("find-confs.sh")]
    scan.running = true
  }

  function importConf(path) {
    if (imp.running) return
    if (path !== "--pick" && Wg.parseConfs(JSON.stringify({ files: [path] })).files.length !== 1) return
    importing = path
    imp.command = path === "--pick" ? [script("import.sh"), "--pick"] : ["timeout", "60", script("import.sh"), path]
    imp.running = true
  }

  function copy(text) {
    Quickshell.execDetached(["wl-copy", "--", String(text)])
    notifyUser(strings.t("notify.copied"), String(text))
  }

  function plain(s) { return String(s).replace(/[<>&]/g, "") }
  function notifyUser(title, body) {
    Quickshell.execDetached(["omarchy-notification-send", plain(title), plain(body)])
  }

  function fmtBytes(n) {
    var b = Wg.bytes(n)
    return strings.t("unit.bytes").arg(Commons.I18n.formatNumber(b.value, b.decimals)).arg(b.unit)
  }
  function fmtRate(n) {
    var b = Wg.bytes(n)
    return strings.t("unit.rate").arg(Commons.I18n.formatNumber(b.value, b.decimals)).arg(b.unit)
  }
  function fmtLatency() {
    return snap.latencyMs === null ? "" : strings.t("unit.ms").arg(Commons.I18n.formatNumber(snap.latencyMs, snap.latencyMs < 10 ? 1 : 0))
  }
  property double now: Date.now()
  function fmtSince() {
    if (connectedSince <= 0) return ""
    var d = Wg.duration((now - connectedSince) / 1000)
    if (d.hours > 0) return strings.t("since.hours").arg(d.hours).arg(d.minutes)
    if (d.minutes < 1) return strings.t("since.justNow")
    return strings.t("since.minutes").arg(d.minutes)
  }
  function fmtAgo(ms) {
    var s = Math.round(ms / 1000)
    if (s < 5) return strings.t("graph.now")
    if (s < 60) return strings.t("graph.secondsAgo").arg(s)
    return strings.t("graph.minutesAgo").arg(Math.floor(s / 60))
  }

  function onSnapshot(s) {
    var t = Date.now()
    var p = Wg.primary(s, wantedName)
    var hadPrev = prevPrimary !== null && prevPrimary.active && p !== null && p.active && prevPrimary.uuid === p.uuid
    rate = Wg.rates(prevPrimary, p, (t - prevTime) / 1000)
    if (hadPrev) history = Wg.pushHistory(history, { t: t, rx: rate.rx, tx: rate.tx }, historyMs)
    else if (!p || !p.active) history = []
    prevPrimary = p
    prevTime = t

    var activeUuid = p && p.active ? p.uuid : ""
    if (everLoaded && activeUuid !== lastActiveUuid) {
      connectedSince = activeUuid !== "" ? t : 0
      history = []
      // Tell the user about changes they did not ask for (drop, external connect).
      if (notify && !userAction && !recovering) {
        if (activeUuid === "") notifyUser(strings.t("notify.droppedTitle"), strings.t("notify.droppedBody").arg(prevName))
        else notifyUser(strings.t("notify.upTitle").arg(p.name), "")
      }
    }
    lastActiveUuid = activeUuid
    prevName = p ? p.name : ""
    userAction = false

    if (activeUuid !== "" && s.reachable === false) {
      if (!unreachableSince) unreachableSince = t
      if (notify && !unreachableNotified && recoverSec === 0) {
        unreachableNotified = true
        notifyUser(strings.t("notify.unreachableTitle"), strings.t("notify.unreachableBody").arg(s.probe))
      }
    } else {
      if (s.reachable === true && recoverAttempts > 0 && notify && recovering === false)
        notifyUser(strings.t("notify.recoveredTitle").arg(p ? p.name : ""), "")
      unreachableSince = 0
      unreachableNotified = false
      if (s.reachable === true) recoverAttempts = 0
    }

    snap = s
    everLoaded = true
    errorText = ""
    maybeAutoConnect(s)
    maybeRecover(s)
  }

  // ---------------------------------------------------------------- processes
  // Preview: `omarchy agent look plugin <dir> --set previewFile=test/connected.json`
  // The file may carry "previewHistory": [[secondsAgo, rxBytesPerSec, txBytesPerSec], ...].
  property string previewFile: String(setting("previewFile", ""))
  FileView {
    path: root.previewFile === "" ? "" : Qt.resolvedUrl(root.previewFile)
    printErrors: false
    onLoaded: {
      var raw = text()
      root.onSnapshot(Wg.parse(raw))
      try {
        var j = JSON.parse(raw), t = Date.now(), h = []
        if (Array.isArray(j.previewHistory)) {
          j.previewHistory.slice(0, 400).forEach(function(r) { h.push({ t: t - Number(r[0]) * 1000, rx: Number(r[1]) || 0, tx: Number(r[2]) || 0 }) })
          root.history = h
          if (h.length) root.rate = { rx: h[h.length - 1].rx, tx: h[h.length - 1].tx }
        }
        if (j.previewConfs) root.confs = Wg.parseConfs(JSON.stringify(j.previewConfs))
      } catch (e) {}
    }
  }

  Process {
    id: poll
    stdout: StdioCollector { id: pollOut; waitForEnd: true }
    stderr: StdioCollector { id: pollErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (root.previewFile !== "") return
      var s = Wg.parse(String(pollOut.text).slice(0, 262144))
      if (exitCode === 0 && s.ok) root.onSnapshot(s)
      else root.errorText = String(pollErr.text).trim().slice(0, 200) || ("exit " + exitCode)
    }
  }

  Process {
    id: act
    property string label: ""
    property bool auto: false
    stderr: StdioCollector { id: actErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.busyUuid = ""
      root.recovering = false
      var wasAuto = act.auto
      act.auto = false
      if (exitCode !== 0) {
        root.userAction = false
        // A failed automatic attempt retries quietly with its backoff.
        if (!wasAuto) root.notifyUser(strings.t("notify.failed").arg(act.label),
          String(actErr.text).replace(/^Error: /, "").trim().slice(0, 200))
      }
      root.refresh()
    }
  }

  Process {
    id: scan
    stdout: StdioCollector { id: scanOut; waitForEnd: true }
    onExited: root.confs = Wg.parseConfs(String(scanOut.text).slice(0, 65536))
  }

  Process {
    id: imp
    stdout: StdioCollector { id: impOut; waitForEnd: true }
    stderr: StdioCollector { id: impErr; waitForEnd: true }
    onExited: function(exitCode) {
      var name = String(impOut.text).trim().slice(0, 64)
      root.importing = ""
      if (exitCode === 0) root.notifyUser(strings.t("notify.importedTitle").arg(name), strings.t("notify.importedBody"))
      else if (exitCode !== 3)   // 3: file chooser cancelled
        root.notifyUser(strings.t("notify.importFailed"), String(impErr.text).trim().slice(0, 200))
      root.refresh()
      root.scanConfs()
    }
  }

  Timer {
    interval: (root.popupOpen ? 2 : root.refreshSec) * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: { root.now = Date.now(); root.refresh() }
  }

  // React to network changes right away instead of waiting for the next poll:
  // Wi-Fi coming up should bring the tunnel up within a second or two.
  Process {
    id: netWatch
    running: root.autoConnect && root.previewFile === ""
    command: ["nmcli", "monitor"]
    environment: ({ LC_ALL: "C" })
    stdout: SplitParser {
      onRead: function(line) { if (/connected|disconnected|connectivity/i.test(line)) netDebounce.restart() }
    }
    onExited: if (root.autoConnect) netRestart.restart()
  }
  Timer { id: netDebounce; interval: 1500; onTriggered: root.refresh() }
  Timer { id: netRestart; interval: 5000; onTriggered: netWatch.running = root.autoConnect && root.previewFile === "" }

  onPopupOpenChanged: if (popupOpen) { now = Date.now(); refresh(); scanConfs() }

  IpcHandler {
    target: "arthur-pbty.wireguard"
    function toggle(): void { root.toggle(root.primary) }
    function up(): void { root.setActive(root.primary, true) }
    function down(): void { root.setActive(root.primary, false) }
    function open(): void { root.popupOpen = true }
    function close(): void { root.close() }
    function status(): string {
      if (!root.primary) return "no wireguard profile"
      if (!root.connected) return root.primary.name + ": down"
      return root.primary.name + ": up"
        + (root.snap.reachable === true ? ", " + root.snap.probe + " " + root.snap.latencyMs + " ms"
           : root.snap.reachable === false ? ", " + root.snap.probe + " unreachable" : "")
    }
  }

  // ---------------------------------------------------------------- bar
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // nf-md-shield_home / shield_home_outline / shield_alert
    readonly property string glyph: root.degraded ? "\u{F0ECC}" : root.connected ? "\u{F068A}" : "\u{F0CCB}"
    readonly property string label: {
      if (!root.connected || root.vertical) return ""
      if (root.barLabel === "name") return " " + root.primary.name
      if (root.barLabel === "latency" && root.snap.latencyMs !== null) return " " + root.fmtLatency()
      return ""
    }
    text: glyph + label
    active: root.degraded
    dimmed: !root.connected && !root.degraded
    foreground: root.connected ? Commons.Color.accent : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
    tooltipText: {
      if (!root.everLoaded) return strings.t("tooltip.loading")
      if (!root.primary) return strings.t("tooltip.none")
      if (!root.connected) return strings.t("tooltip.down").arg(root.primary.name) + "\n" + strings.t("hint.clicksDown")
      var t = strings.t("tooltip.up").arg(root.primary.name)
      if (root.snap.reachable === true) t += "\n" + strings.t("tooltip.reachable").arg(root.snap.probe).arg(root.fmtLatency())
      else if (root.snap.reachable === false) t += "\n" + strings.t("tooltip.unreachable").arg(root.snap.probe)
      t += "\n" + strings.t("hint.clicks")
      return t
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggle(root.primary)
      else root.popupOpen = !root.popupOpen
    }
  }

  // ---------------------------------------------------------------- popup
  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.5)
  readonly property color okColor: Commons.Color.accent
  readonly property color critColor: Commons.Color.urgent

  component Label: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  // "Title ........ value" with an optional copy action on click.
  component InfoRow: Item {
    id: info
    property string title: ""
    property string value: ""
    property color valueColor: root.fg
    property string copyText: ""
    width: parent ? parent.width : 0
    implicitHeight: Math.max(infoTitle.implicitHeight, infoValue.implicitHeight)
    visible: value !== ""
    Label { id: infoTitle; text: info.title; color: root.dim; elide: Text.ElideNone }
    Label {
      id: infoValue
      anchors.left: infoTitle.right
      anchors.right: parent.right
      anchors.leftMargin: Style.space(12)
      horizontalAlignment: Text.AlignRight
      text: info.value
      color: infoMouse.containsMouse && info.copyText !== "" ? Commons.Color.accent : info.valueColor
    }
    MouseArea {
      id: infoMouse
      anchors.fill: infoValue
      enabled: info.copyText !== ""
      hoverEnabled: enabled
      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: root.copy(info.copyText)
    }
  }

  component ConnRow: Item {
    id: row
    property var conn: null
    width: parent ? parent.width : 0
    implicitHeight: Math.max(rowLabel.implicitHeight, rowSwitch.implicitHeight)
    Label {
      id: rowLabel
      anchors.left: parent.left
      anchors.right: rowSwitch.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      text: (row.conn && row.conn.active ? "\u{F068A}  " : "\u{F0CCB}  ") + (row.conn ? row.conn.name : "")
      color: row.conn && row.conn.active ? root.okColor : root.fg
    }
    ToggleSwitch {
      id: rowSwitch
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: row.conn !== null && row.conn.active
      busy: row.conn !== null && root.busyUuid === row.conn.uuid
      onToggled: root.toggle(row.conn)
    }
  }

  component ActionChip: Button {
    property string glyph: ""
    property string label: ""
    iconText: glyph
    text: label
    bordered: true
    foreground: root.fg
    accent: Commons.Color.accent
    fontSize: Style.font.bodySmall
  }

  // A line-style legend key: solid for download, dashed for upload, so the two
  // series differ by more than color.
  component LegendKey: Item {
    id: key
    property color color: root.fg
    property bool dashed: false
    implicitWidth: Style.space(14)
    implicitHeight: Style.space(2)
    Row {
      anchors.verticalCenter: parent.verticalCenter
      spacing: key.dashed ? Style.space(2) : 0
      Repeater {
        model: key.dashed ? 3 : 1
        Rectangle {
          width: key.dashed ? Style.space(3) : key.implicitWidth
          height: Math.max(2, Style.space(2))
          radius: height / 2
          color: key.color
        }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(8)

      // Header: name + main switch
      Item {
        width: parent.width
        implicitHeight: Math.max(headCol.implicitHeight, mainSwitch.implicitHeight)
        Column {
          id: headCol
          anchors.left: parent.left
          anchors.right: mainSwitch.left
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          Label {
            width: parent.width
            text: root.primary ? root.primary.name : strings.t("title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }
          Label {
            width: parent.width
            font.pixelSize: Style.font.bodySmall
            color: root.degraded ? root.critColor : root.connected ? root.okColor : root.dim
            text: {
              if (!root.everLoaded) return strings.t("state.loading")
              if (!root.primary) return strings.t("state.none")
              if (root.recovering) return strings.t("state.recovering")
              if (root.busyUuid === root.primary.uuid) return strings.t(root.connected ? "state.disconnecting" : "state.connecting")
              if (root.degraded) return strings.t("state.degraded")
              if (root.connected) return root.fmtSince() !== "" ? strings.t("state.upSince").arg(root.fmtSince()) : strings.t("state.up")
              return strings.t("state.down")
            }
          }
        }
        ToggleSwitch {
          id: mainSwitch
          visible: root.primary !== null
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          checked: root.connected
          busy: root.primary !== null && root.busyUuid === root.primary.uuid
          onToggled: root.toggle(root.primary)
        }
      }

      Label {
        visible: root.everLoaded && !root.primary
        width: parent.width
        wrapMode: Text.WordWrap
        color: root.dim
        font.pixelSize: Style.font.bodySmall
        text: strings.t("help.none")
      }

      PanelSeparator { visible: root.connected; width: parent.width }

      Column {
        visible: root.connected
        width: parent.width
        spacing: Style.space(4)

        InfoRow {
          title: strings.t("info.homelab")
          value: root.snap.reachable === true ? strings.t("info.reachable").arg(root.snap.probe).arg(root.fmtLatency())
               : root.snap.reachable === false ? strings.t("info.unreachable").arg(root.snap.probe) : ""
          valueColor: root.snap.reachable === false ? root.critColor : root.okColor
        }
        InfoRow {
          title: strings.t("info.address")
          value: root.primary ? root.primary.address.join(", ") : ""
          copyText: root.primary && root.primary.address.length ? root.primary.address[0].replace(/\/.*$/, "") : ""
        }
        InfoRow {
          title: strings.t("info.endpoint")
          value: root.primary ? root.primary.endpoint : ""
          copyText: value
        }
        InfoRow { title: strings.t("info.networks"); value: root.primary ? root.primary.allowedIps.join(", ") : "" }
        InfoRow { title: strings.t("info.dns"); value: root.primary ? root.primary.dns.join(", ") : "" }
        InfoRow {
          title: strings.t("info.traffic")
          value: root.primary ? strings.t("info.trafficValue").arg(root.fmtBytes(root.primary.rx)).arg(root.fmtBytes(root.primary.tx)) : ""
        }
      }

      // ------------------------------------------------ rate sparkline
      Column {
        id: graphBlock
        visible: root.connected
        width: parent.width
        spacing: Style.space(4)

        // Hovered sample, or the latest one.
        readonly property int hoverIndex: graphMouse.containsMouse && root.history.length > 0
          ? Wg.nearest(root.history, root.now - root.historyMs + (graphMouse.mouseX / Math.max(1, graph.width)) * root.historyMs)
          : -1
        readonly property var shown: hoverIndex >= 0 ? root.history[hoverIndex] : { t: root.now, rx: root.rate.rx, tx: root.rate.tx }

        Item {
          width: parent.width
          implicitHeight: rateTitle.implicitHeight
          Label {
            id: rateTitle
            text: graphBlock.hoverIndex >= 0 ? root.fmtAgo(root.now - graphBlock.shown.t) : strings.t("info.rate")
            color: root.dim
            elide: Text.ElideNone
          }
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            LegendKey { anchors.verticalCenter: parent.verticalCenter; color: root.okColor }
            Label { text: "↓ " + root.fmtRate(graphBlock.shown.rx) }
            Item { width: Style.space(4); height: 1 }
            LegendKey { anchors.verticalCenter: parent.verticalCenter; color: root.fg; dashed: true }
            Label { text: "↑ " + root.fmtRate(graphBlock.shown.tx) }
          }
        }

        Canvas {
          id: graph
          width: parent.width
          height: Style.space(56)
          renderStrategy: Canvas.Cooperative
          property var samples: root.history
          property real nowMs: root.now
          property int hover: graphBlock.hoverIndex
          onSamplesChanged: requestPaint()
          onNowMsChanged: requestPaint()
          onHoverChanged: requestPaint()
          onWidthChanged: requestPaint()
          onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            var w = width, h = height, pad = 2
            // Recessive baseline.
            ctx.strokeStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.15)
            ctx.lineWidth = 1
            ctx.beginPath(); ctx.moveTo(0, h - 0.5); ctx.lineTo(w, h - 0.5); ctx.stroke()
            var pts = samples
            if (!pts || pts.length < 2) return
            var max = Wg.historyMax(pts) * 1.1
            var t0 = nowMs - root.historyMs
            function x(p) { return Math.max(0, Math.min(w, (p.t - t0) / root.historyMs * w)) }
            function y(v) { return h - pad - (v / max) * (h - 2 * pad) }
            function line(key, color, dashed) {
              ctx.strokeStyle = color
              ctx.lineWidth = 2
              ctx.lineJoin = "round"
              ctx.lineCap = "round"
              ctx.setLineDash(dashed ? [4, 3] : [])
              ctx.beginPath()
              for (var i = 0; i < pts.length; i++) {
                if (i === 0) ctx.moveTo(x(pts[i]), y(pts[i][key])); else ctx.lineTo(x(pts[i]), y(pts[i][key]))
              }
              ctx.stroke()
            }
            line("tx", root.fg, true)
            line("rx", root.okColor, false)
            ctx.setLineDash([])
            if (hover >= 0 && hover < pts.length) {
              var hx = x(pts[hover])
              ctx.strokeStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.35)
              ctx.lineWidth = 1
              ctx.beginPath(); ctx.moveTo(hx, 0); ctx.lineTo(hx, h); ctx.stroke()
              ctx.fillStyle = root.okColor
              ctx.beginPath(); ctx.arc(hx, y(pts[hover].rx), 4, 0, 2 * Math.PI); ctx.fill()
              ctx.fillStyle = root.fg
              ctx.beginPath(); ctx.arc(hx, y(pts[hover].tx), 4, 0, 2 * Math.PI); ctx.fill()
            }
          }
          MouseArea {
            id: graphMouse
            anchors.fill: parent
            anchors.topMargin: -Style.space(6)
            anchors.bottomMargin: -Style.space(6)
            hoverEnabled: true
          }
        }

        Item {
          width: parent.width
          implicitHeight: axisLeft.implicitHeight
          Label { id: axisLeft; text: strings.t("graph.minutesAgo").arg(5); color: root.dim; font.pixelSize: Style.font.caption }
          Label { anchors.right: parent.right; text: strings.t("graph.now"); color: root.dim; font.pixelSize: Style.font.caption }
        }
      }

      PanelSeparator { visible: root.others.length > 0; width: parent.width }

      Label {
        visible: root.others.length > 0
        text: strings.t("section.others")
        color: root.dim
        font.pixelSize: Style.font.bodySmall
      }
      Repeater {
        model: root.others
        delegate: ConnRow { conn: modelData }
      }

      // ------------------------------------------------ import
      PanelSeparator { visible: root.confs.files.length > 0 || root.confs.picker; width: parent.width }

      Label {
        visible: root.confs.files.length > 0 || root.confs.picker
        text: strings.t("section.import")
        color: root.dim
        font.pixelSize: Style.font.bodySmall
      }
      Repeater {
        model: root.confs.files
        delegate: Item {
          width: column.width
          implicitHeight: Math.max(confCol.implicitHeight, confButton.implicitHeight)
          Column {
            id: confCol
            anchors.left: parent.left
            anchors.right: confButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            Label { width: parent.width; text: "\u{F1185}  " + Wg.baseName(modelData) }
            Label { width: parent.width; text: Wg.dirName(modelData, root.home); color: root.dim; font.pixelSize: Style.font.caption }
          }
          ActionChip {
            id: confButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            glyph: root.importing === modelData ? "\u{F0450}" : "\u{F02FA}"
            label: strings.t("action.import")
            enabled: !imp.running
            onClicked: root.importConf(modelData)
          }
        }
      }
      ActionChip {
        visible: root.confs.picker
        glyph: "\u{F0770}"
        label: strings.t("action.browse")
        enabled: !imp.running
        onClicked: { root.close(); root.importConf("--pick") }
      }

      Label {
        visible: root.errorText !== ""
        width: parent.width
        wrapMode: Text.WordWrap
        color: root.critColor
        font.pixelSize: Style.font.bodySmall
        text: root.errorText
      }
    }
  }
}

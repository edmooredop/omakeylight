import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// Stand-in for Service.qml when the host won't give the bar widget the real
// service.
//
// Omarchy 4.5+ only hands a service-capable facade to widgets hosted by the
// stock bar. Under a replacement bar (`bar.id` naming a clone of omarchy.bar)
// `bar.shell.serviceFor()` returns null, and the light can't be reached from
// the bar at all. The service is still running, though, with its IPC
// target. So this object has the same shape as the service (properties,
// setters, `changed()`), which means the widget and Panel.qml don't need to
// know which one they've got:
//
//   - commands go out over IPC (`qs ipc call keylight ...`), and
//   - live values come back from the state file the service publishes in
//     $XDG_RUNTIME_DIR, watched rather than polled.
//
// Setters update the local value straight away so the panel doesn't lag
// behind the click. The service's published state is the source of truth and
// overwrites the local value when it lands.
Item {
  id: proxy
  visible: false

  // Only does any work while the widget actually depends on it.
  property bool active: true

  property bool on: false
  property int kelvin: 4300
  property int brightness: 80
  property int coverage: 100
  property int falloffDepth: 0
  property int falloffSize: 70
  property int falloffCenter: 50
  property string falloffDirection: "left"
  property bool spanMonitors: true

  // Written by the widget for the real service. Kept so that assignment is harmless.
  property bool hydrated: false

  // True once the service's state file has been read at least once.
  property bool connected: false

  signal changed()

  readonly property color lightColor: Model.lightColor(proxy.kelvin, proxy.brightness)
  readonly property string summary: Model.summaryText(proxy.on, proxy.kelvin, proxy.brightness)
  readonly property var falloffStops: Model.falloffStops(
    proxy.falloffDepth, proxy.falloffSize, proxy.falloffCenter, proxy.falloffDirection, 14)
  readonly property bool falloffActive: proxy.falloffDepth > 0

  // Same as the service's: the panel draws bezel markers from it.
  readonly property var screenRects: {
    var out = []
    var list = Quickshell.screens
    for (var i = 0; i < list.length; i++) {
      var s = list[i]
      out.push({ name: s.name, x: s.x, width: s.width })
    }
    return out
  }

  function state() {
    return {
      on: proxy.on,
      kelvin: proxy.kelvin,
      brightness: proxy.brightness,
      coverage: proxy.coverage,
      falloffDepth: proxy.falloffDepth,
      falloffSize: proxy.falloffSize,
      falloffCenter: proxy.falloffCenter,
      falloffDirection: proxy.falloffDirection,
      spanMonitors: proxy.spanMonitors
    }
  }

  // ---- outbound: IPC ------------------------------------------------------

  readonly property string shellPath: {
    var base = Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"
    return base + "/shell"
  }

  function call(method, arg) {
    if (!proxy.active) return
    var command = ["qs", "-p", proxy.shellPath, "ipc", "call", "keylight", method]
    if (arg !== undefined) command.push(String(arg))
    Quickshell.execDetached(command)
  }

  // shell.json -> service. Not a mutation, so it doesn't emit changed().
  function adopt(settings) {
    if (!settings) return
    call("adopt", JSON.stringify(Model.normalizeSettings(settings, null)))
  }

  function setOn(value) {
    proxy.on = value === true
    call(proxy.on ? "on" : "off")
  }

  function toggle() { setOn(!proxy.on) }

  function setKelvin(value) {
    proxy.kelvin = Model.clampKelvin(value, proxy.kelvin)
    call("setTemperature", proxy.kelvin)
  }

  function setBrightness(value) {
    proxy.brightness = Model.clampBrightness(value, proxy.brightness)
    call("setBrightness", proxy.brightness)
  }

  function setCoverage(value) {
    proxy.coverage = Model.clampCoverage(value, proxy.coverage)
    call("setCoverage", proxy.coverage)
  }

  function nudgeKelvin(delta) { setKelvin(Model.stepKelvin(proxy.kelvin, delta)) }
  function nudgeBrightness(delta) { setBrightness(Model.stepBrightness(proxy.brightness, delta)) }

  function setFalloffDepth(value) {
    proxy.falloffDepth = Model.clampFalloffDepth(value, proxy.falloffDepth)
    call("setFalloff", proxy.falloffDepth)
  }

  function setFalloffSize(value) {
    proxy.falloffSize = Model.clampFalloffSize(value, proxy.falloffSize)
    call("setFalloffSize", proxy.falloffSize)
  }

  function setFalloffCenter(value) {
    proxy.falloffCenter = Model.clampFalloffCenter(value, proxy.falloffCenter)
    call("setFalloffCenter", proxy.falloffCenter)
  }

  function setFalloffDirection(value) {
    proxy.falloffDirection = Model.clampDirection(value, proxy.falloffDirection)
    call("setFalloffDirection", proxy.falloffDirection)
  }

  function flipFalloff() { setFalloffDirection(Model.flipDirection(proxy.falloffDirection)) }

  function setSpanMonitors(value) {
    proxy.spanMonitors = Model.clampSpanMonitors(value, proxy.spanMonitors)
    call("setSpanMonitors", proxy.spanMonitors ? "true" : "false")
  }

  function toggleSpanMonitors() { setSpanMonitors(!proxy.spanMonitors) }

  // ---- inbound: the service's published state ----------------------------

  property string seenInstance: ""
  property int seenSeq: -1

  function ingest(raw) {
    var data
    try { data = JSON.parse(raw) } catch (e) { return }
    if (!data || typeof data !== "object") return

    var next = Model.normalizeSettings(data, null)
    proxy.on = next.on
    proxy.kelvin = next.kelvin
    proxy.brightness = next.brightness
    proxy.coverage = next.coverage
    proxy.falloffDepth = next.falloffDepth
    proxy.falloffSize = next.falloffSize
    proxy.falloffCenter = next.falloffCenter
    proxy.falloffDirection = next.falloffDirection
    proxy.spanMonitors = next.spanMonitors
    proxy.connected = true

    // A new service instance gives us a baseline, not a change. After that,
    // only a rising mutation counter means "something changed the light",
    // whether that was this panel, a keybinding, or another monitor's widget.
    var instance = String(data.instance || "")
    var seq = Number(data.seq) || 0
    if (instance !== proxy.seenInstance) {
      proxy.seenInstance = instance
      proxy.seenSeq = seq
      return
    }
    if (seq > proxy.seenSeq) {
      proxy.seenSeq = seq
      proxy.changed()
    }
  }

  FileView {
    id: stateFile
    path: {
      if (!proxy.active) return ""
      var dir = Quickshell.env("XDG_RUNTIME_DIR")
      return dir ? dir + "/omakeylight-state.json" : ""
    }
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: proxy.ingest(text())
  }

  // The file only exists once the service has written it. A watch may not
  // pick up a file that didn't exist yet, so retry until the first read lands.
  Timer {
    interval: 1500
    repeat: true
    running: proxy.active && !proxy.connected
    onTriggered: stateFile.reload()
  }
}

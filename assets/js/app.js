// We import the CSS which is extracted to its own file by esbuild.
// Remove this line if you add a your own CSS build pipeline (e.g postcss).
//
// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "./vendor/some-package.js"
//
// Alternatively, you can `npm install some-package` and import
// them using a path starting with the package name:
//
//     import "some-package"
//

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "topbar"
import Alpine from "alpinejs"

window.Alpine = Alpine
Alpine.start()

let Hooks = {}

// Camera barcode scanner for the cashier. Uses the native BarcodeDetector API
// (Android Chrome / recent desktop Chrome). On detection it pushes a "scan"
// event with the decoded value, reusing the same server handler as the text box.
// Requires a secure context (https) or localhost to access the camera.
Hooks.BarcodeScanner = {
  mounted() {
    this.active = true
    this.lastCode = null
    this.lastAt = 0

    if (!("BarcodeDetector" in window)) {
      this.pushEvent("camera_unsupported", {})
      return
    }

    this.detector = new window.BarcodeDetector({
      formats: ["ean_13", "ean_8", "upc_a", "upc_e", "code_128", "code_39", "itf", "qr_code"]
    })

    navigator.mediaDevices
      .getUserMedia({ video: { facingMode: "environment" } })
      .then((stream) => {
        this.stream = stream
        this.el.srcObject = stream
        this.el.setAttribute("playsinline", "true")
        this.el.play()
        this.tick()
      })
      .catch((err) => this.pushEvent("camera_error", { message: String(err) }))
  },

  tick() {
    if (!this.active || !this.detector) return

    this.detector
      .detect(this.el)
      .then((codes) => {
        if (codes && codes.length) {
          const code = codes[0].rawValue
          const now = Date.now()
          // Debounce the same code for 1.5s so one item isn't added repeatedly.
          if (code && (code !== this.lastCode || now - this.lastAt > 1500)) {
            this.lastCode = code
            this.lastAt = now
            this.pushEvent("scan", { q: code })
          }
        }
      })
      .catch(() => {})
      .finally(() => {
        if (this.active) setTimeout(() => this.tick(), 350)
      })
  },

  destroyed() {
    this.active = false
    if (this.stream) this.stream.getTracks().forEach((t) => t.stop())
  }
}

// Camera barcode scanner for an input field (e.g. the product form). On a single
// detection it fills the target <input> (data-target=input id), notifies LiveView
// via an "input" event, then auto-closes by clicking the toggle button.
Hooks.BarcodeInput = {
  mounted() {
    this.active = true
    const input = document.getElementById(this.el.dataset.target)
    const status = this.el.parentElement.querySelector("[data-scan-status]")
    const setStatus = (t) => { if (status) status.textContent = t }

    if (!("BarcodeDetector" in window)) {
      setStatus("Camera scanning isn't supported on this browser.")
      return
    }

    this.detector = new window.BarcodeDetector({
      formats: ["ean_13", "ean_8", "upc_a", "upc_e", "code_128", "code_39", "itf", "qr_code"]
    })

    navigator.mediaDevices
      .getUserMedia({ video: { facingMode: "environment" } })
      .then((stream) => {
        this.stream = stream
        this.el.srcObject = stream
        this.el.setAttribute("playsinline", "true")
        this.el.play()
        this.tick(input, setStatus)
      })
      .catch((err) => setStatus("Could not start the camera: " + err))
  },

  tick(input, setStatus) {
    if (!this.active || !this.detector) return

    this.detector
      .detect(this.el)
      .then((codes) => {
        if (codes && codes.length && codes[0].rawValue) {
          const code = codes[0].rawValue
          if (input) {
            input.value = code
            input.dispatchEvent(new Event("input", { bubbles: true }))
          }
          setStatus("Scanned: " + code)
          this.active = false
          if (this.stream) this.stream.getTracks().forEach((t) => t.stop())
          const toggle = document.getElementById("barcode-scan-toggle")
          if (toggle) toggle.click()
        }
      })
      .catch(() => {})
      .finally(() => {
        if (this.active) setTimeout(() => this.tick(input, setStatus), 350)
      })
  },

  destroyed() {
    this.active = false
    if (this.stream) this.stream.getTracks().forEach((t) => t.stop())
  }
}

// Short "beep" feedback when an item is added/scanned at the cashier.
// Generated with the Web Audio API (no audio file needed).
Hooks.Beeper = {
  mounted() {
    this.handleEvent("beep", (payload) => this.beep(payload && payload.type))
  },
  beep(type) {
    try {
      this.ctx = this.ctx || new (window.AudioContext || window.webkitAudioContext)()
      if (this.ctx.state === "suspended") this.ctx.resume()

      const ok = type !== "error"
      const t = this.ctx.currentTime
      const dur = ok ? 0.15 : 0.35

      const osc = this.ctx.createOscillator()
      const gain = this.ctx.createGain()
      osc.connect(gain)
      gain.connect(this.ctx.destination)
      osc.type = ok ? "square" : "sawtooth"
      // High, short beep on success; low, longer buzz on error.
      osc.frequency.value = ok ? 880 : 200
      gain.gain.setValueAtTime(0.2, t)
      gain.gain.exponentialRampToValueAtTime(0.001, t + dur)
      osc.start(t)
      osc.stop(t + dur)
    } catch (e) {
      // ignore (e.g. autoplay policy before any user gesture)
    }
  }
}

// Keeps a copy of the cashier's cart on this tablet, one slot per cashier. The
// server sends it after every change ("cart_saved", no items = nothing to keep);
// a new screen, after a reload or a lost connection, is given it back and works
// out what still holds. Without storage (private mode, full) nothing is kept.
Hooks.CartKeeper = {
  mounted() {
    this.slot = `zahlungs:cart:${this.el.dataset.userId}`
    this.handleEvent("cart_saved", copy => this.keep(copy))
    this.giveBack()
  },
  reconnected() {
    this.giveBack()
  },
  keep(copy) {
    try {
      if (copy.items.length === 0) window.localStorage.removeItem(this.slot)
      else window.localStorage.setItem(this.slot, JSON.stringify(copy))
    } catch (e) {
      // no storage: the screen works as before, without a copy
    }
  },
  giveBack() {
    let cart = null
    try {
      cart = JSON.parse(window.localStorage.getItem(this.slot))
    } catch (e) {
      // no storage, or not one of our copies
    }
    this.pushEvent("restore_cart", { cart })
  }
}

// A screen that must be heard without being touched (the barista's, the
// customers'): beeps like Beeper, and shows its button while the browser still
// holds the sound back. Safari starts sound only inside a tap, so any tap on the
// page tries it.
Hooks.SoundButton = {
  ...Hooks.Beeper,
  mounted() {
    this.handleEvent("beep", () => this.sound())
    try {
      this.ctx = new (window.AudioContext || window.webkitAudioContext)()
    } catch (e) {
      return // no sound on this device: no button either
    }
    this.show = () => this.el.classList.toggle("hidden", this.ctx.state === "running")
    this.ctx.addEventListener("statechange", this.show)
    // A context that may play is "running" only a moment after it was made.
    this.timer = setTimeout(this.show, 500)
    this.tap = (e) => {
      const pressed = this.el.contains(e.target)
      // Whatever holds it back: iOS also interrupts sound, by locking the screen.
      const ready = this.ctx.state === "running" ? Promise.resolve() : this.ctx.resume()
      ready.then(() => pressed && this.sound()).catch(() => {})
    }
    document.addEventListener("click", this.tap)
  },
  // Beeps held back would wait, and all sound at once at the next tap.
  sound() {
    if (this.ctx && this.ctx.state === "running") this.beep("ok")
  },
  // To the server a reconnect is a page just opened, which is silent: what came
  // while the connection was down is noticed here. An element with `data-order`
  // is known; a new one with `data-beeps` sounds.
  disconnected() {
    this.known = this.known || this.orders("[data-order]")
  },
  reconnected() {
    const known = this.known
    this.known = null
    if (known && this.orders("[data-beeps]").some((id) => !known.includes(id))) this.sound()
  },
  orders(selector) {
    return [...document.querySelectorAll(selector)].map((el) => el.dataset.order)
  },
  destroyed() {
    clearTimeout(this.timer)
    document.removeEventListener("click", this.tap)
    if (this.ctx) this.ctx.close().catch(() => {})
  }
}

// Formats a money input as the user types (e.g. 12500 -> "12.500") while pushing
// the clean integer to the server via "set_amount_paid". It is drawn with the
// server's value, so nothing is pushed until somebody types.
Hooks.CurrencyInput = {
  mounted() {
    this.el.addEventListener("input", () => this.reformat())
    this.handleEvent("reset_amount_paid", () => {
      this.el.value = ""
      this.pushEvent("set_amount_paid", { value: "" })
    })
    // Quick-cash buttons: show the amount the server already recorded.
    this.handleEvent("set_amount_paid_input", ({ value }) => {
      this.el.value = String(value).replace(/\B(?=(\d{3})+(?!\d))/g, ".")
    })
  },
  reformat() {
    const digits = this.el.value.replace(/\D/g, "")
    this.el.value = digits === "" ? "" : digits.replace(/\B(?=(\d{3})+(?!\d))/g, ".")
    this.pushEvent("set_amount_paid", { value: digits })
  }
}

// Thousands-separator formatting for a form money field (integer Rupiah). The
// field keeps its form name, so the formatted value is submitted and the server
// strips the separators. Server-computed values are pushed back via "money_set".
// With data-strict, text that dropping non-digits would turn into another amount
// (a pasted "1.500.000,00" or "1500000.00", a minus) is left for the server to
// read or refuse.
Hooks.MoneyInput = {
  mounted() {
    this.fmt()
    this.el.addEventListener("input", e => this.fmt(e.inputType))
    this.handleEvent("money_set", ({ id, value }) => {
      if (id === this.el.id) this.el.value = this.group(String(value).replace(/\D/g, ""))
    })
  },
  fmt(inputType) {
    if (this.el.dataset.strict !== undefined && this.keep(inputType)) return
    const digits = this.el.value.replace(/\D/g, "")
    this.el.value = digits === "" ? "" : this.group(digits)
  },
  // Dots out of place are normal while typing, but not in pasted text; once
  // kept, that text stays as it is until it reads as an amount again.
  keep(inputType) {
    const value = this.el.value.trim()
    const grouped = /^(\d*|\d{1,3}(\.\d{3})+)$/.test(value)
    const pasted = inputType === "insertFromPaste" || inputType === "insertFromDrop"
    this.kept = !grouped && (this.kept || pasted)
    return this.kept || /[-,]/.test(value)
  },
  group(digits) {
    return digits === "" ? "" : digits.replace(/\B(?=(\d{3})+(?!\d))/g, ".")
  }
}

// Store form: "use my current location" fills the latitude/longitude inputs.
// Product photo: the picked image is drawn on a canvas, its longest side at
// most 800 px, or the hook element's data-max-side (never enlarged), saved as JPEG quality 0.85 and handed to the
// LiveView upload named in data-upload. If anything fails the original file
// goes instead; the server checks size and type either way.
const PHOTO_MAX_SIDE = 800

const shrinkPhoto = (file, maxSide) => new Promise((resolve, reject) => {
  const url = URL.createObjectURL(file)
  const img = new Image()

  // What goes wrong in here must settle the promise: a form waits for it.
  const draw = () => {
    const scale = Math.min(1, maxSide / Math.max(img.width, img.height))
    const canvas = document.createElement("canvas")
    canvas.width = Math.round(img.width * scale)
    canvas.height = Math.round(img.height * scale)
    const ctx = canvas.getContext("2d")
    // JPEG has no transparency: a white background instead of black.
    ctx.fillStyle = "#fff"
    ctx.fillRect(0, 0, canvas.width, canvas.height)
    ctx.drawImage(img, 0, 0, canvas.width, canvas.height)
    canvas.toBlob(blob => {
      if (!blob) return reject(new Error("toBlob failed"))
      resolve(new File([blob], "photo.jpg", {type: "image/jpeg"}))
    }, "image/jpeg", 0.85)
  }

  img.onload = () => {
    URL.revokeObjectURL(url)
    try { draw() } catch (error) { reject(error) }
  }

  img.onerror = () => {
    URL.revokeObjectURL(url)
    reject(new Error("not an image"))
  }

  img.src = url
})

// While a photo is being shrunk its form can't be sent: LiveView only waits for
// photos it already has, so the form would go without this one. The submit
// buttons say so (CSS on data-preparing); the marks are set through js(), which
// keeps them when the server redraws the button meanwhile.
Hooks.PhotoResize = {
  mounted() {
    this.picker = this.el.querySelector("[data-photo-picker]")
    if (!this.picker) return

    this.preparing = 0
    this.form = this.el.closest("form")

    this.onSubmit = event => {
      if (this.preparing === 0) return
      event.preventDefault()
      event.stopImmediatePropagation()
    }

    this.onPick = () => {
      const file = this.picker.files && this.picker.files[0]
      if (!file) return

      this.prepare(1)

      shrinkPhoto(file, Number(this.el.dataset.maxSide) || PHOTO_MAX_SIDE)
        .catch(() => file)
        .then(photo => this.upload(this.el.dataset.upload, [photo]))
        .finally(() => {
          this.picker.value = ""
          this.prepare(-1)
        })
    }

    this.picker.addEventListener("change", this.onPick)
    if (this.form) this.form.addEventListener("submit", this.onSubmit, true)
  },

  prepare(change) {
    this.preparing += change
    if (!this.form) return

    // Also the buttons outside the form that name it (form="...").
    Array.from(this.form.elements).filter(el => el.type === "submit").forEach(button => {
      if (this.preparing > 0) {
        this.js().setAttribute(button, "data-preparing", "Menyiapkan foto...")
        this.js().setAttribute(button, "aria-disabled", "true")
      } else {
        this.js().removeAttribute(button, "data-preparing")
        this.js().removeAttribute(button, "aria-disabled")
      }
    })
  },

  destroyed() {
    if (!this.picker) return
    this.picker.removeEventListener("change", this.onPick)
    if (this.form) this.form.removeEventListener("submit", this.onSubmit, true)
  }
}

Hooks.StoreLocation = {
  mounted() {
    this.el.querySelector("[data-use-my-location]").addEventListener("click", () => {
      if (!navigator.geolocation) return
      navigator.geolocation.getCurrentPosition(({coords}) => {
        const set = (name, value) => {
          const input = this.el.querySelector(`[name="store[${name}]"]`)
          input.value = value
          input.dispatchEvent(new Event("input", {bubbles: true}))
        }
        set("latitude", coords.latitude)
        set("longitude", coords.longitude)
      })
    })
  }
}

let csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute('content')

let liveSocket = new LiveSocket('/live', Socket, {
  hooks: Hooks,
  params: { _csrf_token: csrfToken },
  dom: {
    onBeforeElUpdated(from, to) {
      if (from._x_dataStack) {
        window.Alpine.clone(from, to);
      }
    }
  }
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", info => topbar.show())
window.addEventListener("phx:page-loading-stop", info => topbar.hide())

// A live navigation swaps the page but not the top bar: mark its link again
// (the server does it on a full load, Layouts.primary_nav/1).
window.addEventListener("phx:page-loading-stop", () => {
  const here = window.location.pathname

  document.querySelectorAll("#primary-nav a").forEach(link => {
    const path = link.pathname
    if (here === path || here.startsWith(path + "/")) link.setAttribute("aria-current", "page")
    else link.removeAttribute("aria-current")
  })
})

// Copy button (JS.dispatch("zahlungs:copy") on an element with data-copy):
// puts the value on the clipboard and shows a check mark for a moment.
// navigator.clipboard needs a secure context (HTTPS or localhost); on plain
// HTTP in the shop's LAN fall back to a hidden textarea + execCommand.
const CHECK_PATH = "M9 16.17 4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z"

const copyText = text => {
  if (navigator.clipboard && window.isSecureContext) {
    return navigator.clipboard.writeText(text)
  }

  return new Promise((resolve, reject) => {
    const area = document.createElement("textarea")
    area.value = text
    area.setAttribute("readonly", "")
    area.style.position = "fixed"
    area.style.opacity = "0"
    document.body.appendChild(area)
    area.select()
    const ok = document.execCommand("copy")
    document.body.removeChild(area)
    ok ? resolve() : reject(new Error("copy failed"))
  })
}

window.addEventListener("zahlungs:copy", event => {
  const button = event.target
  const value = button.dataset.copy
  if (!value) return

  copyText(value).then(() => {
    const path = button.querySelector("svg path")
    const original = path && path.getAttribute("d")
    const title = button.getAttribute("title")

    if (path) path.setAttribute("d", CHECK_PATH)
    button.setAttribute("title", "Tersalin")
    button.classList.add("text-primary")

    clearTimeout(button._copyTimer)
    button._copyTimer = setTimeout(() => {
      if (path && original) path.setAttribute("d", original)
      button.setAttribute("title", title === "Tersalin" ? "Salin nomor" : title)
      button.classList.remove("text-primary")
    }, 1500)
  }).catch(() => {
    button.setAttribute("title", "Gagal menyalin")
  })
})

// A form with data-submit-once goes out once: the answer to a second click
// would replace the session the first one made. Back restores the page as it was.
window.addEventListener("submit", event => {
  const form = event.target
  if (!form.hasAttribute("data-submit-once")) return
  if (form._sent) return event.preventDefault()
  form._sent = true
})

window.addEventListener("pageshow", () => {
  document.querySelectorAll("form[data-submit-once]").forEach(form => { form._sent = false })
})

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// Login location (audit only): ask the browser where the device is and send it
// along with the login form. Never blocks logging in: if permission is denied,
// unavailable, or slow, the form goes out without a position.
const loginForm = document.getElementById("login-form")

if (loginForm && navigator.geolocation) {
  let settled = false
  let waitingToSubmit = false
  // The form goes out once. A second POST would carry the CSRF token of the
  // session the first one just replaced, and fail after a successful login.
  let sent = false

  const finish = () => {
    settled = true

    if (waitingToSubmit && !sent) {
      sent = true
      loginForm.submit()
    }
  }

  navigator.geolocation.getCurrentPosition(
    ({coords}) => {
      document.getElementById("login-latitude").value = coords.latitude
      document.getElementById("login-longitude").value = coords.longitude
      document.getElementById("login-accuracy").value = coords.accuracy
      finish()
    },
    finish,
    {enableHighAccuracy: true, timeout: 5000, maximumAge: 60000}
  )

  // If the user submits before the position arrived, give it a moment.
  loginForm.addEventListener("submit", (event) => {
    if (sent || waitingToSubmit) return event.preventDefault()

    if (settled) {
      sent = true
      return
    }

    event.preventDefault()
    waitingToSubmit = true
    setTimeout(finish, 3000)
  })

  // Coming back with the browser's Back button restores this page as it was.
  window.addEventListener("pageshow", (event) => {
    if (event.persisted) {
      sent = false
      waitingToSubmit = false
    }
  })
}

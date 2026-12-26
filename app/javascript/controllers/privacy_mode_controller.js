import { Controller } from "@hotwired/stimulus"

// Privacy Mode Controller
// Toggles visibility of financial numbers across the page.
// Elements with class "privacy-sensitive" are blurred when active.
// State persists in localStorage so it survives page navigations.
// A synchronous inline script in <head> pre-applies the class -- and already
// removes stashed titles -- before the first paint (see
// _privacy_mode_check.html.erb).
export default class extends Controller {
  static targets = ["toggle", "iconOn", "iconOff"]

  connect() {
    this.active = localStorage.getItem("privacyMode") === "true"
    this._apply()
  }

  toggle() {
    this.active = !this.active
    localStorage.setItem("privacyMode", this.active.toString())
    this._apply()
  }

  _apply() {
    document.documentElement.classList.toggle("privacy-mode", this.active)

    // A `title` tooltip is drawn by the browser, not by the page's CSS, so
    // the blur above never hides it: while privacy mode is on the amounts
    // a titled element carries (the money strip's bucket figures) would
    // still surface on hover. Remove the attribute instead, stashing it so
    // it can be restored on deactivation.
    this.active ? this._hideTitles() : this._restoreTitles()

    // Update button state
    this.toggleTargets.forEach((el) => {
      el.setAttribute("aria-pressed", this.active.toString())
    })

    // Toggle icon visibility: show eye when active (click to reveal), eye-off when inactive
    this.iconOnTargets.forEach((el) => {
      el.classList.toggle("hidden", !this.active)
    })
    this.iconOffTargets.forEach((el) => {
      el.classList.toggle("hidden", this.active)
    })
  }

  // Hide the title of every privacy-sensitive element that carries one. The
  // head-level guard already did the same for the first paint when privacy
  // mode was enabled in a previous session, so this covers the interaction
  // path and elements rendered into the page after activation.
  _hideTitles() {
    document.querySelectorAll(".privacy-sensitive[title]").forEach((element) => {
      element.dataset.privacyTitle = element.title
      element.removeAttribute("title")
    })
  }

  // Put every stashed title back -- by looking up the stash attribute, not
  // the class, so elements that lost the class mid-way are restored too.
  _restoreTitles() {
    document.querySelectorAll("[data-privacy-title]").forEach((element) => {
      element.title = element.dataset.privacyTitle
      element.removeAttribute("data-privacy-title")
    })
  }
}

import { Controller } from "@hotwired/stimulus"

// Switches the 2FA verification field from a 6-digit OTP to accept a longer
// recovery code, and hides the "use a recovery code" prompt.
export default class extends Controller {
  static targets = ["heading", "subtitle", "label", "field", "mode", "prompt", "backPrompt"]
  static values = {
    otpHeading: String,
    otpSubtitle: String,
    otpLabel: String,
    recoveryHeading: String,
    recoverySubtitle: String,
    recoveryLabel: String
  }

  reveal() {
    this.headingTarget.textContent = this.recoveryHeadingValue
    this.subtitleTarget.textContent = this.recoverySubtitleValue
    this.labelTarget.textContent = this.recoveryLabelValue
    this.fieldTarget.removeAttribute("inputmode")
    this.fieldTarget.setAttribute("maxlength", "40")
    this.fieldTarget.setAttribute("placeholder", "xxxx-xxxx-xxxx-xxxx-xxxx")
    this.fieldTarget.setAttribute("autocomplete", "off")
    this.fieldTarget.value = ""
    this.fieldTarget.focus()
    this.modeTarget.value = "recovery"
    this.promptTarget.classList.add("hidden")
    this.backPromptTarget.classList.remove("hidden")
  }

  useAuthenticator() {
    this.headingTarget.textContent = this.otpHeadingValue
    this.subtitleTarget.textContent = this.otpSubtitleValue
    this.labelTarget.textContent = this.otpLabelValue
    this.fieldTarget.setAttribute("inputmode", "numeric")
    this.fieldTarget.setAttribute("maxlength", "8")
    this.fieldTarget.setAttribute("placeholder", "000 000")
    this.fieldTarget.setAttribute("autocomplete", "one-time-code")
    this.fieldTarget.value = ""
    this.fieldTarget.focus()
    this.modeTarget.value = "otp"
    this.backPromptTarget.classList.add("hidden")
    this.promptTarget.classList.remove("hidden")
  }
}

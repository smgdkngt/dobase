import { Controller } from "@hotwired/stimulus"
import { _, intlLocale } from "services/i18n"
import { formatTime, formatDay } from "services/date_time_format"

const DAY = 24 * 60 * 60 * 1000

// Redraws a <time> in the viewer's time zone, which the page names in <meta name="time-zone">.
// The server writes it in the zone of whoever's request rendered it, which for a broadcast
// chat message is the sender's.
export default class extends Controller {
  static values = { period: { type: Boolean, default: true }, day: { type: Boolean, default: false } }

  connect() {
    const date = new Date(this.element.getAttribute("datetime"))
    if (isNaN(date)) return

    const timeZone = document.querySelector('meta[name="time-zone"]')?.content || undefined
    const time = formatTime(date, { timeZone, period: this.periodValue })
    this.element.textContent = this.dayValue ? this.withDay(date, time, timeZone) : time
  }

  withDay(date, time, timeZone) {
    const elapsed = Date.now() - date.getTime()
    if (elapsed < DAY) return time
    if (elapsed < 2 * DAY) return _("Yesterday, %{time}", { time })

    const year = (moment) => new Intl.DateTimeFormat(intlLocale(), { year: "numeric", timeZone }).format(moment)
    const day = formatDay(date, { timeZone, year: year(date) !== year(new Date()) })
    return _("%{date}, %{time}", { date: day, time })
  }
}

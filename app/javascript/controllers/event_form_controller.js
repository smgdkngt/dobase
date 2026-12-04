import { Controller } from "@hotwired/stimulus"
import {
  clockOf,
  durationDays,
  durationMinutes,
  shiftEndDate,
  shiftEndTime,
  toAllDayValues,
  toTimedValues
} from "services/event_form"

export default class extends Controller {
  static targets = ["start", "end", "allDay"]

  connect() {
    this.timedDuration = 60
    this.allDayDuration = 0
    this.startClock = "09:00"
    this.endClock = "10:00"
    this.syncFromInputs()
  }

  syncFromInputs() {
    if (!this.hasStartTarget || !this.hasEndTarget) return

    if (this.isAllDay()) {
      const days = durationDays(this.startTarget.value, this.endTarget.value)
      if (days !== null) this.allDayDuration = days
    } else {
      const minutes = durationMinutes(this.startTarget.value, this.endTarget.value)
      if (minutes !== null) this.timedDuration = minutes
      this.startClock = clockOf(this.startTarget.value) || this.startClock
      this.endClock = clockOf(this.endTarget.value) || this.endClock
    }
  }

  startChanged() {
    if (!this.hasStartTarget || !this.hasEndTarget) return

    if (this.isAllDay()) {
      const nextEnd = shiftEndDate(this.startTarget.value, this.allDayDuration)
      if (nextEnd) this.endTarget.value = nextEnd
    } else {
      const nextEnd = shiftEndTime(this.startTarget.value, this.timedDuration)
      if (nextEnd) this.endTarget.value = nextEnd
      this.startClock = clockOf(this.startTarget.value) || this.startClock
      this.endClock = clockOf(this.endTarget.value) || this.endClock
    }
  }

  endChanged() {
    if (!this.hasStartTarget || !this.hasEndTarget) return

    if (this.isAllDay()) {
      const days = durationDays(this.startTarget.value, this.endTarget.value)
      if (days !== null) this.allDayDuration = days
    } else {
      const minutes = durationMinutes(this.startTarget.value, this.endTarget.value)
      if (minutes !== null) this.timedDuration = minutes
      this.endClock = clockOf(this.endTarget.value) || this.endClock
    }
  }

  allDayChanged() {
    if (!this.hasStartTarget || !this.hasEndTarget || !this.hasAllDayTarget) return

    if (this.allDayTarget.checked) {
      const { start, end, startClock, endClock } = toAllDayValues(this.startTarget.value, this.endTarget.value)
      this.startClock = startClock
      this.endClock = endClock
      this.startTarget.type = "date"
      this.endTarget.type = "date"
      this.startTarget.value = start
      this.endTarget.value = end
      this.allDayDuration = durationDays(start, end) ?? 0
    } else {
      const { start, end } = toTimedValues(this.startTarget.value, this.endTarget.value, this.startClock, this.endClock)
      this.startTarget.type = "datetime-local"
      this.endTarget.type = "datetime-local"
      this.startTarget.value = start
      this.endTarget.value = end
      this.timedDuration = durationMinutes(start, end) ?? 60
    }
  }

  setRange(startValue, endValue) {
    if (!this.hasStartTarget || !this.hasEndTarget) return

    if (this.hasAllDayTarget) this.allDayTarget.checked = false
    this.startTarget.type = "datetime-local"
    this.endTarget.type = "datetime-local"
    this.startTarget.value = startValue
    this.endTarget.value = endValue
    this.syncFromInputs()
    this.startTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }

  isAllDay() {
    return this.startTarget.type === "date" || (this.hasAllDayTarget && this.allDayTarget.checked)
  }
}

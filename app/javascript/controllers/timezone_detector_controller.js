import { Controller } from "stimulus"
import { detectBrowserTimezone, sameDayBoundaries, describeTimeZone } from "../utils/timezone"

// On the preferences page: when this device's days end at a different moment from the account's
// time zone, offers to use the device's. The server matches it to one of the zones in the list
// (any IANA zone works, not only ones with a name there) and saves it as the writer's choice.
export default class extends Controller {
    static targets = ["detected"]
    static values = { currentIana: String, updateUrl: String }

    connect() {
        try {
            this.device = detectBrowserTimezone()
        } catch (e) {
            return
        }
        if (!this.device || sameDayBoundaries(this.device, this.currentIanaValue)) return

        this.detectedTarget.textContent = describeTimeZone(this.device)
        this.element.classList.remove('hidden')
    }

    async apply(event) {
        event.preventDefault()

        try {
            const token = document.querySelector('meta[name="csrf-token"]')
            const response = await fetch(this.updateUrlValue, {
                method: 'PATCH',
                headers: {
                    'Content-Type': 'application/json',
                    'Accept': 'application/json',
                    'X-CSRF-Token': token ? token.content : ''
                },
                body: JSON.stringify({ iana: this.device, chosen: true })
            })
            if (!response.ok) return

            const result = await response.json()
            const select = document.getElementById('user_time_zone')
            if (select) {
                select.value = result.time_zone
                select.dispatchEvent(new Event('change', { bubbles: true }))
            }
            this.element.classList.add('hidden')
        } catch (e) {
            console.warn('Could not use this device\'s time zone:', e)
        }
    }
}

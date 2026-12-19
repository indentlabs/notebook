import { Controller } from "stimulus"
import { detectBrowserTimezone, sameDayBoundaries, describeTimeZone } from "../utils/timezone"

// Keeps writing days ending at the writer's own midnight. Compares the device's time zone with the
// account's (see app/views/shared/_time_zone_check.html.erb):
// - An account still on the UTC default it started with follows the device, and says so.
// - Otherwise, if the device's days end at a different moment (travelling, moved, a new computer),
//   it offers to switch, once per account zone and device zone, rather than switching silently in
//   the middle of someone's writing day.
export default class extends Controller {
    static targets = ["followed", "followedZone", "offer", "offerDeviceZone", "switched", "switchedZone"]
    static values = { zone: String, zoneIana: String, automatic: Boolean, updateUrl: String }

    connect() {
        let device
        try {
            device = detectBrowserTimezone()
        } catch (e) {
            return
        }
        this.device = device
        if (!device || !this.zoneIanaValue || sameDayBoundaries(device, this.zoneIanaValue)) return

        if (this.automaticValue && this.zoneValue === 'UTC') {
            this.followDevice()
        } else if (!this.kept()) {
            this.offerDeviceZoneTargets.forEach((el) => { el.textContent = describeTimeZone(device) })
            this.show(this.offerTarget)
        }
    }

    async followDevice() {
        if (this.storage(sessionStorage, 'get', 'notebook.timeZone.followed') === this.device) return
        this.storage(sessionStorage, 'set', 'notebook.timeZone.followed', this.device)

        if (await this.save(false)) {
            this.followedZoneTarget.textContent = describeTimeZone(this.device)
            this.show(this.followedTarget)
        }
    }

    async switch() {
        if (await this.save(true)) {
            this.switchedZoneTarget.textContent = describeTimeZone(this.device)
            this.offerTarget.classList.add('hidden')
            this.show(this.switchedTarget)
        }
    }

    keep() {
        this.storage(localStorage, 'set', this.keptKey(), '1')
        this.dismiss()
    }

    dismiss() {
        this.element.classList.add('hidden')
    }

    // -- helpers --

    async save(chosen) {
        try {
            const token = document.querySelector('meta[name="csrf-token"]')
            const response = await fetch(this.updateUrlValue, {
                method: 'PATCH',
                headers: {
                    'Content-Type': 'application/json',
                    'Accept': 'application/json',
                    'X-CSRF-Token': token ? token.content : ''
                },
                body: JSON.stringify({ iana: this.device, chosen: chosen })
            })
            if (!response.ok) return false
            const result = await response.json()
            return result.updated
        } catch (e) {
            return false
        }
    }

    show(target) {
        target.classList.remove('hidden')
        this.element.classList.remove('hidden')
    }

    kept() {
        return this.storage(localStorage, 'get', this.keptKey()) === '1'
    }

    keptKey() {
        return `notebook.timeZone.kept:${this.zoneIanaValue}:${this.device}`
    }

    // Storage can be unavailable (private windows, blocked site data)
    storage(store, action, key, value) {
        try {
            return action === 'get' ? store.getItem(key) : store.setItem(key, value)
        } catch (e) {
            return null
        }
    }
}

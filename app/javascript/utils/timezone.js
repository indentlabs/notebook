// Shared timezone utility - single source of truth for Rails <-> IANA conversions
// Rails ActiveSupport::TimeZone uses names like "Pacific Time (US & Canada)"
// JavaScript Intl API uses IANA identifiers like "America/Los_Angeles"

export const IANA_TO_RAILS = {
    'America/New_York': 'Eastern Time (US & Canada)',
    'America/Chicago': 'Central Time (US & Canada)',
    'America/Denver': 'Mountain Time (US & Canada)',
    'America/Los_Angeles': 'Pacific Time (US & Canada)',
    'America/Anchorage': 'Alaska',
    'Pacific/Honolulu': 'Hawaii',
    'America/Phoenix': 'Arizona',
    'America/Indiana/Indianapolis': 'Indiana (East)',
    'America/Puerto_Rico': 'Atlantic Time (Canada)',
    'Europe/London': 'London',
    'Europe/Paris': 'Paris',
    'Europe/Berlin': 'Berlin',
    'Europe/Amsterdam': 'Amsterdam',
    'Europe/Madrid': 'Madrid',
    'Europe/Rome': 'Rome',
    'Europe/Vienna': 'Vienna',
    'Europe/Brussels': 'Brussels',
    'Europe/Stockholm': 'Stockholm',
    'Europe/Helsinki': 'Helsinki',
    'Europe/Athens': 'Athens',
    'Europe/Moscow': 'Moscow',
    'Asia/Tokyo': 'Tokyo',
    'Asia/Seoul': 'Seoul',
    'Asia/Shanghai': 'Beijing',
    'Asia/Hong_Kong': 'Hong Kong',
    'Asia/Singapore': 'Singapore',
    'Asia/Kolkata': 'Kolkata',
    'Asia/Mumbai': 'Mumbai',
    'Asia/Bangkok': 'Bangkok',
    'Asia/Jakarta': 'Jakarta',
    'Asia/Dubai': 'Abu Dhabi',
    'Asia/Jerusalem': 'Jerusalem',
    'Australia/Sydney': 'Sydney',
    'Australia/Melbourne': 'Melbourne',
    'Australia/Brisbane': 'Brisbane',
    'Australia/Perth': 'Perth',
    'Australia/Adelaide': 'Adelaide',
    'Australia/Darwin': 'Darwin',
    'Australia/Hobart': 'Hobart',
    'Pacific/Auckland': 'Auckland',
    'Pacific/Fiji': 'Fiji',
    'America/Sao_Paulo': 'Brasilia',
    'America/Buenos_Aires': 'Buenos Aires',
    'America/Santiago': 'Santiago',
    'America/Lima': 'Lima',
    'America/Bogota': 'Bogota',
    'America/Mexico_City': 'Mexico City',
    'America/Toronto': 'Eastern Time (US & Canada)',
    'America/Vancouver': 'Pacific Time (US & Canada)',
    'Africa/Cairo': 'Cairo',
    'Africa/Johannesburg': 'Pretoria',
    'Africa/Lagos': 'West Central Africa',
    'UTC': 'UTC'
}

// Build reverse mapping (Rails -> IANA) programmatically
export const RAILS_TO_IANA = Object.fromEntries(
    Object.entries(IANA_TO_RAILS).map(([iana, rails]) => [rails, iana])
)

/**
 * Convert Rails timezone name to IANA identifier for use with JavaScript Intl API
 * @param {string} railsTimezone - Rails timezone name like "Pacific Time (US & Canada)"
 * @returns {string} IANA identifier like "America/Los_Angeles", or original value if not found
 */
export function railsToIana(railsTimezone) {
    return RAILS_TO_IANA[railsTimezone] || railsTimezone
}

/**
 * Detect the browser's timezone
 * @returns {string} IANA timezone identifier
 */
export function detectBrowserTimezone() {
    return Intl.DateTimeFormat().resolvedOptions().timeZone
}

/**
 * How far a time zone's clocks are from UTC at a moment, in minutes
 * @param {string} timeZone - IANA identifier
 * @param {Date} date
 * @returns {number}
 */
export function offsetMinutes(timeZone, date) {
    const parts = new Intl.DateTimeFormat('en-US', {
        timeZone, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric'
    }).formatToParts(date)
    const part = (type) => Number(parts.find((p) => p.type === type).value)
    const wallClockAsUtc = Date.UTC(part('year'), part('month') - 1, part('day'), part('hour') % 24, part('minute'))
    return Math.round((wallClockAsUtc - date.getTime()) / 60000)
}

/**
 * Whether two time zones' days start and end at the same moments: the same offset now and in
 * January and July, so the same daylight saving rules ("America/Toronto" and "America/New_York")
 * @returns {boolean} true also when either zone can't be read, so callers don't act on a guess
 */
export function sameDayBoundaries(zoneA, zoneB, now = new Date()) {
    if (!zoneA || !zoneB || zoneA === zoneB) return true
    try {
        const year = now.getUTCFullYear()
        return [now, new Date(Date.UTC(year, 0, 15)), new Date(Date.UTC(year, 6, 15))]
            .every((moment) => offsetMinutes(zoneA, moment) === offsetMinutes(zoneB, moment))
    } catch (e) {
        return true
    }
}

/**
 * A time zone's name for people, like "Japan Standard Time", falling back to its city
 */
export function describeTimeZone(timeZone, now = new Date()) {
    try {
        const name = new Intl.DateTimeFormat('en-US', { timeZone, timeZoneName: 'long' })
            .formatToParts(now).find((p) => p.type === 'timeZoneName')
        if (name && !/^GMT[+-]/.test(name.value)) return name.value
    } catch (e) { /* fall through */ }
    return (timeZone.split('/').pop() || timeZone).replace(/_/g, ' ') + ' time'
}

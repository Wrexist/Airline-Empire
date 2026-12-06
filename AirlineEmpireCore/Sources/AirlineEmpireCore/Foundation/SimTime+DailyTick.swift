/// When something released by a daily-cadence system actually happens.
///
/// Deliveries and maintenance completions are released by `FleetSystem`,
/// which runs once per day boundary and lets go of anything whose target is
/// at or before that boundary. A delivery due at 14:00 tomorrow therefore
/// arrives at the midnight after it, not at 14:00 — and screens that divided
/// the remaining minutes by a day's length said "today" for it, and kept
/// saying "today" after the target time passed (MGMT-09). One definition, so
/// every "in N days" the player reads counts the same boundaries the engine
/// does.
extension SimTime {
    /// The day index of the first daily tick at or after this time: this
    /// day when the time is exactly midnight, otherwise the next one.
    public var dailyTickDayIndex: Int64 {
        let intoDay = rawMinutes - dayIndex * GameCalendar.minutesPerDay
        return intoDay == 0 ? dayIndex : dayIndex + 1
    }

    /// Whole calendar days from `self` (now) until the daily tick that
    /// releases something targeted at `target`: 1 means the coming midnight
    /// ("tomorrow"), 0 means today's tick (a target at today's 00:00 that
    /// the tick has not yet run for). Never negative.
    public func daysUntilDailyTick(of target: SimTime) -> Int {
        max(0, Int(target.dailyTickDayIndex - dayIndex))
    }
}

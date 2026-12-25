import Foundation
import Testing
@testable import MetricsKit

@Suite struct EngineTests {
    let now = utc("2026-09-29T20:00")

    @Test func fullPipelineOnSyntheticData() throws {
        // Los mismos días que el modo demostración.
        let input = SyntheticData.generate(days: 90, endingAt: now)
        let out = MetricsEngine.run(input)
        #expect(out.cycles.count >= 88)
        let scored = out.cycles.compactMap(\.recovery.score)
        #expect(scored.count >= 50)
        #expect(scored.allSatisfy { (0...100).contains($0) })
        #expect(out.cycles.allSatisfy { $0.strain.strain >= 0 && $0.strain.strain <= 21 })
        // Cada carrera del Watch aparece en exactamente una actividad fusionada con las dos fuentes;
        // las sesiones de fuerza (solo del Watch) quedan como actividades propias.
        let watchRuns = input.activities.filter { $0.source == .appleHealth && $0.kind.isRun }
        for w in watchRuns {
            let owners = out.fusedActivities.filter { $0.members.contains { $0.id == w.id } }
            #expect(owners.count == 1)
            #expect(owners.first?.sources == [.appleHealth, .googleHealth])
        }
        let gym = input.activities.filter { $0.kind.isStrength }
        #expect(!gym.isEmpty)
        for g in gym {
            #expect(out.fusedActivities.filter { $0.members.contains { $0.id == g.id } }.map(\.sources) == [[.appleHealth]])
        }
        #expect(out.physioAge?.factors.contains { $0.key == "strength" } == true)
        #expect(out.agreementSummary != nil)
        #expect(out.tonightNeed != nil)
        // Beber se paga a la mañana siguiente, y no el día que se apunta.
        let alcohol = try #require(out.habitImpacts.first { $0.questionKey == "alcohol" }?.effect)
        #expect(alcohol < -5 && alcohol > -45)
    }

    /// Quitar los datos del Watch da exactamente el resultado de la Fitbit sola (RNF-DIS-09).
    @Test func strippingWatchEqualsFitbitOnly() {
        var stripped = SyntheticData.generate(days: 30, endingAt: now, withWatch: true)
        stripped.hrWatch = []
        stripped.activities.removeAll { $0.source == .appleHealth }
        stripped.vo2max.removeAll { $0.source == .appleHealth }
        let a = MetricsEngine.run(stripped)
        let b = MetricsEngine.run(SyntheticData.generate(days: 30, endingAt: now, withWatch: false))
        #expect(a.cycles == b.cycles)
    }

    /// Las líneas base (noches) no cambian con el Watch; la recuperación solo puede variar a través
    /// de la necesidad de sueño, que depende de la carga del día anterior.
    @Test func baselinesDoNotDependOnWatch() {
        let with = MetricsEngine.run(SyntheticData.generate(days: 40, endingAt: now, withWatch: true))
        let without = MetricsEngine.run(SyntheticData.generate(days: 40, endingAt: now, withWatch: false))
        #expect(with.nights == without.nights)
        let hrvWith = with.cycles.map { $0.recovery.components.first { $0.kind == .hrv }?.z }
        let hrvWithout = without.cycles.map { $0.recovery.components.first { $0.kind == .hrv }?.z }
        #expect(hrvWith == hrvWithout)
    }

    /// Un día sin la pulsera no cuenta como descanso: ni en la carga aguda y crónica ni en la media con la que se calcula el objetivo.
    @Test func daysWithoutTheBandDoNotLowerTheAverages() throws {
        let input = SyntheticData.generate(days: 40, endingAt: now)
        let full = MetricsEngine.run(input)
        var gaps = input
        let off = full.cycles.suffix(8).prefix(3)
        for c in off {
            let r = c.cycle.range(now: now)
            let minutes = Int(r.start.timeIntervalSince1970)...Int(r.end.timeIntervalSince1970)
            gaps.hrFitbit.removeAll { minutes.contains($0.minute) }
            gaps.hrWatch.removeAll { minutes.contains($0.minute) }
            gaps.activities.removeAll { r.contains($0.start) }
        }
        let out = MetricsEngine.run(gaps)
        let empty = out.cycles.filter { c in off.contains { $0.date == c.date } }
        #expect(empty.count == 3 && empty.allSatisfy { !$0.hasLoadData && $0.strain.strain == 0 })
        let chronic = try #require(out.chronicLoad), before = try #require(full.chronicLoad)
        #expect(abs(chronic - before) / before < 0.12)
        let target = try #require(out.current?.target), usual = try #require(full.current?.target)
        #expect(abs(target.center - usual.center) < 0.7)
    }

    /// 21 días válidos en el último mes para dar una edad fisiológica y 90 en los últimos 180 para darla por buena.
    @Test func physiologicalAgeCalibratesWithTheWholeWindow() throws {
        func age(month: Int, window: Int) -> PhysioAgeResult? {
            PhysioAgeCalculator.estimate(PhysioAgeInputs(chronologicalAge: 30, sex: .female, vo2max: 40, vo2maxSource: .appleHealth, stepsPerDay: 9000,
                                                         restingHR: 55, moderateMinPerWeek: 100, vigorousMinPerWeek: 30, strengthMinPerWeek: nil,
                                                         sleepHours: 7.5, sri: 80, validDays: month, validDaysInWindow: window), params: .default)
        }
        #expect(age(month: 20, window: 150) == nil)
        #expect(age(month: 25, window: 60)?.calibrated == false && age(month: 25, window: 95)?.calibrated == true)
        #expect(age(month: 25, window: 95)?.factors.first { $0.key == "steps" }?.value == "9000")
        #expect(PhysioAgeCalculator.grouped(10_042.6) == "10.043" && PhysioAgeCalculator.grouped(9999.6) == "10.000")
    }

    @Test func deterministic() {
        let a = MetricsEngine.run(SyntheticData.generate(days: 20, endingAt: now))
        let b = MetricsEngine.run(SyntheticData.generate(days: 20, endingAt: now))
        #expect(a.cycles == b.cycles)
    }

    @Test func fusedHRNeverHasTwoSourcesPerMinute() {
        let out = MetricsEngine.run(SyntheticData.generate(days: 10, endingAt: now))
        #expect(Set(out.fusedHR.map(\.minute)).count == out.fusedHR.count)
    }

    @Test func cyclesAreContiguous() {
        let out = MetricsEngine.run(SyntheticData.generate(days: 15, endingAt: now))
        for (a, b) in zip(out.cycles, out.cycles.dropFirst()) {
            #expect(a.cycle.end == b.cycle.start)
        }
        #expect(out.cycles.last?.isOpen == true)
    }
}

/// Por la mañana, hasta que llega la noche, lo de ayer no puede pasar por lo de hoy.
@Suite struct MorningTests {
    /// Noche de 23:00 a 07:00 que acaba el día `day` de septiembre, en hora local (UTC+2).
    func night(_ day: Int, wake: String = "07:00", offset: Int = 7200) -> SleepSession {
        let end = utc("2026-09-\(String(format: "%02d", day))T\(wake)").addingTimeInterval(-Double(offset))
        return SleepSession(id: "n\(day)", start: end.addingTimeInterval(-8 * 3600), end: end, utcOffsetSeconds: offset, isMainFromSource: true,
                            stages: [SleepStageSegment(start: end.addingTimeInterval(-8 * 3600), end: end, stage: .light)])
    }

    func cycles(_ sleeps: [SleepSession], at now: String, offset: Int = 7200) -> [Cycle] {
        CycleBuilder.cycles(mainSleeps: sleeps, firstDay: LocalDate(year: 2026, month: 9, day: 20), now: utc(now), utcOffsetSeconds: offset)
    }

    @Test func yesterdayClosesAtFour() throws {
        let sleeps = [night(28), night(29)]
        // Las 03:59 del 30: sigue siendo el día 29.
        let before = cycles(sleeps, at: "2026-09-30T01:59")
        #expect(before.count == 2 && before[1].end == nil && before[1].date == LocalDate(year: 2026, month: 9, day: 29))
        // Las 04:00: el 29 se cierra y empieza el 30, sin noche todavía.
        let after = cycles(sleeps, at: "2026-09-30T02:00")
        #expect(after.count == 3 && after[1].end == utc("2026-09-30T02:00") && after[1].sleepSessionID == "n29")
        #expect(after[2].isFallback && after[2].end == nil && after[2].start == utc("2026-09-30T02:00"))
        #expect(after[2].date == LocalDate(year: 2026, month: 9, day: 30))
        // Llega la noche del 30: el 29 llega hasta que te despertaste y no queda rastro del día provisional.
        let arrived = cycles(sleeps + [night(30)], at: "2026-09-30T06:00")
        #expect(arrived.count == 3 && arrived[1].end == night(30).end && arrived[2].start == night(30).end && !arrived[2].isFallback)
        #expect(arrived[2].date == LocalDate(year: 2026, month: 9, day: 30))
    }

    @Test func severalDaysWithoutTheBand() {
        let out = cycles([night(26)], at: "2026-09-29T10:00")
        #expect(out.map(\.date.day) == [26, 27, 28, 29])
        #expect(out.map(\.isFallback) == [false, true, true, true])
        for (a, b) in zip(out, out.dropFirst()) { #expect(a.end == b.start) }
        #expect(out.last?.end == nil && out.dropLast().allSatisfy { $0.end != nil })
        // Y si luego llega la del 29, los días de en medio siguen sin noche: el 28 dura hasta que te despiertas, sin un trozo de día más.
        let later = cycles([night(26), night(29)], at: "2026-09-29T10:00")
        #expect(later.map(\.date.day) == [26, 27, 28, 29] && later.map(\.isFallback) == [false, true, true, false])
        for (a, b) in zip(later, later.dropFirst()) { #expect(a.end == b.start) }
        #expect(later[2].end == night(29).end)
        // Una sola noche sin la pulsera, y una noche en blanco que acaba a las 14:00 (31 h despierto): ni un día de más.
        #expect(cycles([night(26), night(28)], at: "2026-09-28T10:00").map(\.date.day) == [26, 27, 28])
        #expect(cycles([night(26), night(27, wake: "14:00")], at: "2026-09-27T15:00").map(\.date.day) == [26, 27])
        // Si te despertaste ya por la tarde, ese día sí cuenta aparte.
        #expect(cycles([night(26), night(28, wake: "17:00")], at: "2026-09-28T16:00").map(\.date.day) == [26, 27, 28, 28])
    }

    /// Te levantas a las 16:30: ese día también se cierra a las 04:00, cuando caducan las cifras de los *widgets* y las esferas.
    @Test func lateWakeUp() {
        let late = night(29, wake: "16:30")
        #expect(cycles([late], at: "2026-09-30T01:59").count == 1)
        let next = cycles([late], at: "2026-09-30T02:00")
        #expect(next.map(\.date.day) == [29, 30] && next[0].end == utc("2026-09-30T02:00") && next[1].isFallback)
        // Con la noche siguiente, sin días de más ni de menos: duermes de 23:00 a 07:00, o te acuestas otra vez de día.
        #expect(cycles([late, night(30)], at: "2026-09-30T06:00").map(\.date.day) == [29, 30])
        #expect(cycles([late, night(30, wake: "17:00")], at: "2026-09-30T16:00").map(\.date.day) == [29, 30])
    }

    /// Has volado a Nueva York: el día se cierra a las 04:00 de allí.
    @Test func travelling() {
        let ny = -4 * 3600
        #expect(cycles([night(29)], at: "2026-09-30T07:59", offset: ny).count == 1)
        let after = cycles([night(29)], at: "2026-09-30T08:00", offset: ny)
        #expect(after.count == 2 && after[1].date == LocalDate(year: 2026, month: 9, day: 30) && after[1].utcOffsetSeconds == ny)
        // De vuelta: te levantas allí a las 10:15 (16:15 en Madrid) y vuelas de noche. A la mañana siguiente, Hoy ya no es aquel día.
        let home = cycles([night(29, wake: "10:15", offset: ny)], at: "2026-09-30T06:30")
        #expect(home.map(\.date.day) == [29, 30] && home[1].start == utc("2026-09-30T02:00"))
        // De Tokio a Honolulu repites fecha: el día no dura los casi dos que tarda en llegar el siguiente.
        let pacific = Cycle(id: "c", start: utc("2026-09-28T22:00"), end: nil, sleepSessionID: "n", isFallback: false, utcOffsetSeconds: 9 * 3600)
        #expect(pacific.date.day == 29 && CycleBuilder.closing(pacific, offset: -10 * 3600) == utc("2026-09-29T14:00"))
        // Y de Madrid a Tokio, despertándote de noche, el cierre nunca queda antes de empezar.
        let late = Cycle(id: "c", start: utc("2026-09-28T21:30"), end: nil, sleepSessionID: "n", isFallback: false, utcOffsetSeconds: 7200)
        #expect(CycleBuilder.closing(late, offset: 9 * 3600) > late.start)
    }

    /// El motor de principio a fin: sin la noche de hoy, hoy no tiene cifras y ayer queda cerrado con las suyas.
    @Test func engineWaitsForTheNight() throws {
        let now = utc("2026-09-29T06:10")   // las 08:10 en UTC+2
        var input = SyntheticData.generate(days: 40, endingAt: now)
        let whole = MetricsEngine.run(input)
        #expect(whole.current?.missingNight == nil && whole.current?.recovery.score != nil && whole.current?.totals != nil)
        let today = LocalDate(year: 2026, month: 9, day: 29)
        input.sleepSessions.removeAll { $0.wakeDate == today }
        input.vitals.removeAll { $0.date == today }
        input.hrFitbit.removeAll { $0.minute > utc("2026-09-28T22:00").minuteEpoch }
        input.fitbitMinutes.removeAll { $0.minute > utc("2026-09-28T22:00").minuteEpoch }
        input.dailyFitbitTotals[today] = nil
        let out = MetricsEngine.run(input)
        let cur = try #require(out.current)
        #expect(cur.cycle.date == today && cur.cycle.isFallback && cur.isOpen)
        #expect(cur.missingNight == .all && cur.recovery.score == nil && cur.sleep == nil && cur.shownStrain == nil && cur.target == nil)
        #expect(cur.totals == nil)   // ni «0 pasos»
        #expect(cur.isWaitingForNight(now: now) && !cur.isWaitingForNight(now: utc("2026-09-29T11:00")))   // hasta las 13:00
        let yesterday = try #require(out.cycle(on: today.adding(days: -1)))
        #expect(!yesterday.isOpen && yesterday.recovery.score != nil && yesterday.missingNight == nil)
        #expect(yesterday.recovery == whole.cycle(on: today.adding(days: -1))?.recovery)
        // Llega el sueño antes que los vitales: se esperan 3 h desde que te despiertas.
        var partial = SyntheticData.generate(days: 40, endingAt: now)
        partial.vitals.removeAll { $0.date == today }
        let half = try #require(MetricsEngine.run(partial).current)
        #expect(half.missingNight == .vitals && half.sleep != nil && half.shownStrain != nil)
        #expect(half.isWaitingForNight(now: half.cycle.start.addingTimeInterval(2.9 * 3600)))
        #expect(!half.isWaitingForNight(now: half.cycle.start.addingTimeInterval(3 * 3600)))
        // Y si el sueño ha llegado a media mañana, 3 h desde entonces.
        let late = half.cycle.start.addingTimeInterval(4 * 3600)
        let index = try #require(partial.sleepSessions.firstIndex { $0.wakeDate == today })
        partial.sleepSessions[index].arrivedAt = late
        let arrived = try #require(MetricsEngine.run(partial).current)
        #expect(arrived.isWaitingForNight(now: late) && arrived.isWaitingForNight(now: late.addingTimeInterval(2.9 * 3600)))
        #expect(!arrived.isWaitingForNight(now: late.addingTimeInterval(3 * 3600)))
    }

    /// Un día del que no llegó nada no tiene carga cero ni cero pasos: no se sabe.
    @Test func aDayWithoutDataHasNoStrain() throws {
        let now = utc("2026-09-29T19:00")
        var input = SyntheticData.generate(days: 20, endingAt: now)
        let whole = MetricsEngine.run(input)
        #expect(whole.cycles.allSatisfy { $0.shownStrain == $0.strain.strain })
        let off = whole.cycles[whole.cycles.count - 5]
        let r = off.cycle.range(now: now)
        input.hrFitbit.removeAll { $0.minute >= r.start.minuteEpoch && $0.minute <= r.end.minuteEpoch }
        input.hrWatch.removeAll { $0.minute >= r.start.minuteEpoch && $0.minute <= r.end.minuteEpoch }
        input.activities.removeAll { r.contains($0.start) }
        // Los pasos de ese día sí han llegado: se enseñan.
        input.dailyFitbitTotals[off.date] = DailySourceTotals(steps: 4200, distanceM: 3000, caloriesKcal: 1900)
        #expect(MetricsEngine.run(input).cycle(on: off.date)?.totals?.steps == 4200)
        input.dailyFitbitTotals[off.date] = nil
        let gone = try #require(MetricsEngine.run(input).cycle(on: off.date))
        #expect(!gone.isOpen && gone.shownStrain == nil && gone.strain.strain == 0 && gone.totals == nil && !gone.isPartial)
    }

    /// Con la pulsera puesta solo para dormir (y, como mucho, un rato de la mañana) no se sabe la carga del día: ni 0,0 ni la de ese rato.
    @Test(arguments: [0, 12, 240]) func wearingItOnlyToSleepSaysNothingAboutTheDay(awake: Int) throws {
        let now = utc("2026-09-29T19:00")
        var input = SyntheticData.generate(days: 20, endingAt: now)
        let whole = MetricsEngine.run(input), off = whole.cycles[whole.cycles.count - 5], r = off.cycle.range(now: now)
        let nights = input.sleepSessions.map { TimeRange(start: $0.start, end: $0.end) }
        let day = Set(input.hrFitbit.map(\.minute).filter { minute in
            let t = Date(timeIntervalSince1970: TimeInterval(minute))
            return r.contains(t) && !nights.contains { $0.contains(t) }
        }.sorted().dropFirst(awake))
        input.hrFitbit.removeAll { day.contains($0.minute) }
        input.hrWatch.removeAll { day.contains($0.minute) }
        input.activities.removeAll { r.contains($0.start) }
        let cut = try #require(MetricsEngine.run(input).cycle(on: off.date))
        #expect(cut.strain.zoneMinutes.reduce(0, +) > 300 && Int((cut.strain.validHours * 60).rounded()) == awake)
        #expect(cut.isPartial && cut.shownStrain == nil && cut.targetStatus == nil && cut.recovery == off.recovery)
        // Con un entreno del reloj sí: es lo que se sabe de ese día.
        let run = try #require(whole.cycles.last { !$0.activities.isEmpty }?.activities.first)
        var trained = cut
        trained.activities = [run]
        #expect(!trained.isPartial && trained.shownStrain == cut.strain.strain)
        // Y hoy se enseña la que llevas, por poca que sea.
        var open = cut
        open.isOpen = true
        #expect(!open.isPartial && (open.shownStrain != nil) == (awake > 0))
    }

    /// Te acuestas a las 8:00, te levantas a las 15:30 y a las 21:15 ya duermes: el día es corto, pero con la pulsera puesta se sabe entero.
    /// Un rato suelto entre dos sueños (aquí, hasta las 18:00) no pasa por un día.
    @Test(arguments: [("2026-09-25T19:15", true), ("2026-09-25T16:00", false)]) func aShortDayWithTheBandOnIsKnown(bedtime: String, isDay: Bool) throws {
        var input = SyntheticData.generate(days: 20, endingAt: utc("2026-09-29T19:00"))
        for (day, start, end) in [(25, "2026-09-25T06:00", "2026-09-25T13:30"), (26, bedtime, "2026-09-26T05:30")] {
            let i = try #require(input.sleepSessions.firstIndex { $0.wakeDate.day == day && $0.minutesAsleep > 180 })
            input.sleepSessions[i].start = utc(start)
            input.sleepSessions[i].end = utc(end)
            input.sleepSessions[i].stages = [SleepStageSegment(start: utc(start), end: utc(end), stage: .light)]
        }
        input.activities = []
        let date = LocalDate(year: 2026, month: 9, day: 25)
        let short = try #require(MetricsEngine.run(input).cycle(on: date))
        #expect(!short.isOpen && abs(short.strain.validHours - utc(bedtime).timeIntervalSince(utc("2026-09-25T13:30")) / 3600) < 0.2)
        #expect((short.strain.confidence == .high) == isDay && (short.shownStrain != nil) == isDay && short.isPartial == !isDay)
        // Con ella puesta solo dos de esas seis horas, no.
        let off = utc("2026-09-25T15:30").minuteEpoch..<utc("2026-09-25T19:15").minuteEpoch
        input.hrFitbit.removeAll { off.contains($0.minute) }
        input.hrWatch.removeAll { off.contains($0.minute) }
        #expect(try #require(MetricsEngine.run(input).cycle(on: date)).isPartial)
    }

    /// Un día a medias no cuenta como día con la pulsera, así que sus minutos en zonas tampoco: si no, cuanto menos la llevas, más te salen.
    @Test func partialDaysDoNotAddZoneMinutesToThePhysiologicalAge() throws {
        let now = utc("2026-09-29T19:00")
        let input = SyntheticData.generate(days: 40, endingAt: now), out = MetricsEngine.run(input)
        var days = out.cycles
        func zoneMinutes() throws -> String {
            let age = MetricsEngine.physioAge(input: input, results: days, today: LocalDate(now, utcOffsetSeconds: 7200), fused: out.fusedActivities)
            return try #require(age?.factors.first { $0.key == "zones" }).value
        }
        let i = days.count - 5
        days[i].activities = []
        days[i].strain.confidence = .low
        days[i].strain.zoneMinutes = [0, 0, 0, 0, 0, 0]
        let without = try zoneMinutes()
        days[i].strain.zoneMinutes = [200, 0, 300, 0, 90, 0]
        #expect(try days[i].isPartial && zoneMinutes() == without)
        days[i].strain.confidence = .high
        #expect(try zoneMinutes() != without)
    }

    /// Con la app dormida desde anoche: al abrirla, lo calculado se lleva al día de hoy igual que lo haría el motor.
    @Test func rollingMatchesTheEngine() throws {
        let night = utc("2026-09-28T21:30")   // las 23:30
        let saved = MetricsEngine.run(SyntheticData.generate(days: 30, endingAt: night))
        #expect(saved.rolled(to: utc("2026-09-29T01:59"), utcOffsetSeconds: 7200).cycles == saved.cycles)
        let morning = utc("2026-09-29T05:40")
        let rolled = saved.rolled(to: morning, utcOffsetSeconds: 7200)
        var input = SyntheticData.generate(days: 30, endingAt: night)
        input.now = morning
        let engine = MetricsEngine.run(input)
        #expect(rolled.cycles.map(\.cycle) == engine.cycles.map(\.cycle))
        let cur = try #require(rolled.current)
        #expect(cur.missingNight == .all && cur.isWaitingForNight(now: morning) && cur.shownStrain == nil)
        #expect(cur.recovery.status == .insufficient(reason: "Aún no ha llegado tu noche"))
        #expect(rolled.cycle(on: LocalDate(year: 2026, month: 9, day: 28))?.recovery == saved.current?.recovery)
        // Tres días sin abrirla: los de en medio, cerrados y sin noche.
        let away = saved.rolled(to: utc("2026-10-01T05:40"), utcOffsetSeconds: 7200)
        #expect(away.cycles.suffix(4).map(\.cycle.date.day) == [28, 29, 30, 1])
        #expect(away.cycles.suffix(4).map(\.isOpen) == [false, false, false, true])
    }
}

@Suite struct WidgetSnapshotTests {
    var madrid: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return c
    }

    @Test func figuresAreOnlyForTheirDay() throws {
        let s = WidgetSnapshot(date: "2026-09-29", updatedAt: utc("2026-09-29T20:00"), sleepPerformance: 92, recovery: 72, recoveryZone: "high",
                               strain: 8.4, targetLow: 12, targetHigh: 15, recommendation: "Buen día para apretar.", bedtime: "23:10",
                               showValuesOnLockScreen: true)
        #expect(s.expires(calendar: madrid) == utc("2026-09-30T02:00"))
        #expect(s.current(at: utc("2026-09-30T01:59"), calendar: madrid) == s)
        let morning = s.current(at: utc("2026-09-30T02:00"), calendar: madrid)
        #expect(morning.recovery == nil && morning.sleepPerformance == nil && morning.strain == nil && morning.bedtime == nil)
        #expect(morning.recommendation.contains("Aún no ha llegado tu noche") && morning.showValuesOnLockScreen == true)
        // Fin de mes, y sin fecha (antes de la primera noche) no caduca.
        var end = s
        end.date = "2026-12-31"
        #expect(end.expires(calendar: madrid) == utc("2027-01-01T03:00"))
        #expect(WidgetSnapshot.empty("x").expires(calendar: madrid) == nil)
    }

    /// Lo que guardó la versión anterior sigue valiendo.
    @Test func oldSnapshotsStillOpen() throws {
        let old = #"{"date":"2026-09-29","updatedAt":1790000000,"strain":8.4,"recommendation":"Hoy toca recuperar.","recovery":40}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let s = try decoder.decode(WidgetSnapshot.self, from: Data(old.utf8))
        #expect(s.strain == 8.4 && s.recovery == 40 && s.sleepPerformance == nil)
    }
}

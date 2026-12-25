import Foundation
import Testing
@testable import MetricsKit

@Suite struct StrainTests {
    let p = AlgorithmParams.default

    /// Anclaje del doc. 05: carrera de 45 min a 150 lpm (FCR 55, FCmáx 185, hombre) ⇒ TRIMP ≈ 85, carga ≈ 12,3.
    @Test func runAnchor() {
        let zones = StrainCalculator.zones(hrMax: 185, restingRef: 55)
        let run = minutes(from: utc("2026-09-01T18:00"), count: 45, bpm: 150, source: .googleHealth)
        let r = StrainCalculator.compute(minutes: run, zones: zones, sex: .male, params: p)
        #expect(abs(r.loadRaw - 85.6) < 1)
        #expect(r.strain == 12.3)
    }

    @Test func sedentaryDoesNotAccumulate() {
        let zones = StrainCalculator.zones(hrMax: 185, restingRef: 55)
        // 60 lpm ⇒ x ≈ 0,04 < 0,30 ⇒ sin carga.
        let r = StrainCalculator.compute(minutes: minutes(from: utc("2026-09-01T09:00"), count: 600, bpm: 60, source: .googleHealth),
                                         zones: zones, sex: .male, params: p)
        #expect(r.strain == 0)
    }

    @Test func strainIsBoundedAndMonotonic() {
        let zones = StrainCalculator.zones(hrMax: 185, restingRef: 55)
        var last = 0.0
        for n in stride(from: 0, through: 600, by: 60) {
            let r = StrainCalculator.compute(minutes: minutes(from: utc("2026-09-01T08:00"), count: n, bpm: 170, source: .googleHealth),
                                             zones: zones, sex: .male, params: p)
            #expect(r.strain >= last && r.strain <= 21)
            last = r.strain
        }
    }

    @Test func targetBand() {
        let band = StrainCalculator.target(recovery: 90, recentStrains: Array(repeating: 11, count: 28), mode: .maintain, params: p)!
        #expect(band.low == 11.9 && band.high == 14.9)
        let low = StrainCalculator.target(recovery: 20, recentStrains: Array(repeating: 11, count: 28), mode: .maintain, params: p)!
        #expect(low.low == 7.7 && low.high == 10.7)
    }
}

@Suite struct ObservedMaximumTests {
    let p = AlgorithmParams.default

    /// Un entreno de 20 min a 150 con un final a `top` durante `hold` segundos, con una muestra cada `every` segundos.
    func samples(_ start: Date, top: Double, hold: Double = 60, every: Double = 5, source: DataSourceKind) -> [HRSample] {
        stride(from: 0.0, to: 1200, by: every).map { t in
            HRSample(time: start.addingTimeInterval(t), bpm: t >= 1200 - hold ? top : 150, source: source)
        }
    }

    func run(_ id: String, _ day: String, source: DataSourceKind) -> ActivitySession {
        ActivitySession(source: source, sourceRecordID: id, kind: .running, start: utc("\(day)T18:00"), end: utc("\(day)T18:20"), utcOffsetSeconds: 0,
                        distanceM: 4000)
    }

    func peaks(_ workouts: [(ActivitySession, [HRSample])]) -> [HRPeak] {
        StrainCalculator.heartRatePeaks(fused: Fusion.fuseActivities(workouts.map(\.0), params: p),
                                        samples: Dictionary(uniqueKeysWithValues: workouts.map { ($0.0.id, $0.1) }), params: p)
    }

    /// La misma carrera en la muñeca izquierda y en la derecha es una sola: no vale por dos.
    @Test func aRunWithBothDevicesCountsOnce() {
        let watch = run("w1", "2026-12-03", source: .appleHealth), fitbit = run("f1", "2026-12-03", source: .googleHealth)
        let one = peaks([(watch, samples(watch.start, top: 193, source: .appleHealth)),
                         (fitbit, samples(fitbit.start, top: 199, every: 1, source: .googleHealth))])
        #expect(one == [HRPeak(date: LocalDate(year: 2026, month: 12, day: 3), bpm: 193, source: .appleHealth)])
        #expect(StrainCalculator.observedHRMax(peaks: one) == nil)
        let other = run("w2", "2026-11-12", source: .appleHealth)
        let two = peaks([(watch, samples(watch.start, top: 193, source: .appleHealth)), (other, samples(other.start, top: 190, source: .appleHealth))])
        #expect(StrainCalculator.observedHRMax(peaks: two) == 190 && two.map(\.bpm) == [193, 190])
    }

    /// Un pico de unos segundos o la primera lectura al ponerse el reloj no son el máximo.
    @Test func shortSpikesDoNotCount() {
        let a = run("w1", "2026-12-03", source: .appleHealth)
        #expect(peaks([(a, samples(a.start, top: 210, hold: 10, source: .appleHealth))]).map(\.bpm) == [150])
        var first = samples(a.start, top: 180, source: .appleHealth)
        first[0].bpm = 215
        #expect(peaks([(a, first)]).map(\.bpm) == [180])
        // Tampoco las tres o cuatro primeras, ni las que llegan al recuperar el contacto: hacen falta 20 s seguidos.
        for i in 0..<4 { first[i].bpm = 215 }
        #expect(peaks([(a, first)]).map(\.bpm) == [180])
        for gap in [15.0, 25, 60] {
            var after = samples(a.start, top: 180, source: .appleHealth).filter {
                let t = $0.time.timeIntervalSince(a.start)
                return t <= 600 || t > 600 + gap
            }
            for i in after.indices where after[i].time > a.start.addingTimeInterval(600) && after[i].time <= a.start.addingTimeInterval(615 + gap) {
                after[i].bpm = 212
            }
            #expect(peaks([(a, after)]).map(\.bpm) == [180], "hueco de \(gap) s")
        }
        // Sostenido 20 s, sí: con una lectura cada segundo, cada 5 o cada 10.
        for every in [1.0, 5, 10] {
            #expect(peaks([(a, samples(a.start, top: 192, hold: 40, every: every, source: .appleHealth))]).map(\.bpm) == [192], "cada \(every) s")
        }
    }

    /// Una salida partida en dos, o dos entrenos del mismo día, es una sola prueba: si el sensor falla en uno, suele fallar en el otro.
    @Test func twoWorkoutsOnTheSameDayCountOnce() {
        func part(_ id: String, _ time: String) -> ActivitySession {
            ActivitySession(source: .appleHealth, sourceRecordID: id, kind: .running, start: utc(time), end: utc(time).addingTimeInterval(1200),
                            utcOffsetSeconds: 0, distanceM: 4000)
        }
        let a = part("w1", "2026-12-03T18:00"), b = part("w2", "2026-12-03T18:25")
        let both = peaks([(a, samples(a.start, top: 200, source: .appleHealth)), (b, samples(b.start, top: 198, source: .appleHealth))])
        #expect(both.map(\.bpm) == [200])
        #expect(StrainCalculator.observedHRMax(peaks: both) == nil)
    }

    /// Solo lo que cambia la carga o el sueño de los días pasados obliga a rehacer el historial.
    @Test func onlySomeOfYourDataChangesThePast() {
        let day = LocalDate(year: 2026, month: 12, day: 3)
        let me = UserProfile(birthDate: LocalDate(year: 1990, month: 5, day: 12), sex: .male, heightCm: 178, weightKg: 74)
        func changes(_ edit: (inout UserProfile) -> Void) -> Bool {
            var p = me
            edit(&p)
            return p.changesPastDays(from: me, on: day)
        }
        #expect(!changes { _ in })
        #expect(!changes { $0.weightKg = 76; $0.waistCm = 82; $0.sports = ["Fuerza"]; $0.usualWakeMinutes = 390 })
        // Escribir a mano lo mismo que ya se usaba no cambia nada.
        #expect(!changes { $0.sleepBaseOverrideMin = 480 })
        #expect(changes { $0.hrMaxOverride = 193 })
        #expect(changes { $0.observedHRMaxConfirmed = 193 })
        #expect(changes { $0.sleepBaseOverrideMin = 450 })
        #expect(changes { $0.sex = .female })
        #expect(changes { $0.birthDate = LocalDate(year: 1988, month: 5, day: 12) })
    }
}

@Suite struct RecoveryTests {
    let p = AlgorithmParams.default

    func nights(_ n: Int, rmssd: Double = 50, rhr: Double = 55) -> [NightValues] {
        let start = LocalDate(year: 2026, month: 8, day: 1)
        return (0..<n).map { i in
            let wiggle = Double(i % 5) - 2
            return NightValues(date: start.adding(days: i), lnRmssd: log(rmssd + wiggle), restingHR: rhr + wiggle * 0.5,
                               respiratoryRate: 14, skinTemp: 34, spo2: 96, valid: true)
        }
    }

    /// La VFC que se enseña es la media de la noche: su rango y si te sales de él tienen que salir de las medias, aunque se calcule con la profunda.
    @Test func theHRVRangeMatchesTheHRVYouSee() throws {
        func night(_ i: Int, average: Double, deep: Double) -> NightValues {
            NightValues(date: LocalDate(year: 2026, month: 8, day: 1).adding(days: i), lnRmssd: log(deep), lnRmssdAverage: log(average), restingHR: 55,
                        respiratoryRate: 14, skinTemp: 34, spo2: 96, valid: true)
        }
        let past = (0..<20).map { night($0, average: 48 + Double($0 % 5), deep: 60 + Double($0 % 5)) }
        func hrv(_ average: Double, _ deep: Double) throws -> VitalStatus {
            let tonight = night(20, average: average, deep: deep)
            let check = try #require(HealthMonitor.check(date: tonight.date, tonight: tonight, nights: past, params: p))
            return try #require(check.vitals.first { $0.kind == .hrv })
        }
        let usual = try hrv(50, 62)
        #expect(abs(usual.value - 50) < 0.01 && usual.rangeLow < 50 && usual.rangeHigh > 50 && usual.rangeHigh < 60)
        #expect(usual.place == .inside && !usual.outOfRange)
        // La media se ha hundido, aunque la de sueño profundo siga igual: fuera de tu rango.
        let low = try hrv(38, 62)
        #expect(low.place == .below && low.outOfRange)
        // Por arriba no es un aviso, pero tampoco está dentro.
        let high = try hrv(70, 62)
        #expect(high.place == .above && !high.outOfRange)
    }

    @Test func calibratingUntilFourNights() {
        let input = RecoveryInput(date: LocalDate(year: 2026, month: 8, day: 4), rmssd: 50, restingHR: 55, sleepSufficiency: 90,
                                  respiratoryRate: 14, skinTemp: 34, spo2: 96, nightCoverage: 0.9, minutesAsleep: 450)
        let r = RecoveryCalculator.compute(input, nights: nights(3), history: [], params: p)
        #expect(r.score == nil)
        #expect(r.status == .calibrating(nights: 3, needed: 4))
    }

    @Test func normalDayIsAroundFiftySeven() {
        let hist = nights(20)
        let med = exp(Stats.median(hist.compactMap(\.lnRmssd))!)
        let rhrMed = Stats.median(hist.compactMap(\.restingHR))!
        let input = RecoveryInput(date: LocalDate(year: 2026, month: 8, day: 21), rmssd: med, restingHR: rhrMed, sleepSufficiency: 85,
                                  respiratoryRate: 14, skinTemp: 34, spo2: 96, nightCoverage: 0.9, minutesAsleep: 450)
        let r = RecoveryCalculator.compute(input, nights: hist, history: [], params: p)
        #expect(r.score == 57)
        #expect(r.zone == .medium)
        #expect(r.confidence == .high)
    }

    @Test func monotonicInHRV() {
        let hist = nights(20)
        var last = -1
        for rmssd in stride(from: 30.0, through: 80, by: 5) {
            let input = RecoveryInput(date: LocalDate(year: 2026, month: 8, day: 21), rmssd: rmssd, restingHR: 55, sleepSufficiency: 85,
                                      respiratoryRate: 14, skinTemp: 34, spo2: 96, nightCoverage: 0.9, minutesAsleep: 450)
            let s = RecoveryCalculator.compute(input, nights: hist, history: [], params: p).score!
            #expect(s >= last && (0...100).contains(s))
            last = s
        }
    }

    @Test func noHRVMeansNoScore() {
        let input = RecoveryInput(date: LocalDate(year: 2026, month: 8, day: 21), rmssd: nil, restingHR: 55, sleepSufficiency: 85,
                                  respiratoryRate: 14, skinTemp: 34, spo2: 96, nightCoverage: 0.9, minutesAsleep: 450)
        #expect(RecoveryCalculator.compute(input, nights: nights(20), history: [], params: p).score == nil)
    }
}

@Suite struct SleepTests {
    let p = AlgorithmParams.default

    @Test func sufficiencyAndDebt() {
        #expect(SleepCalculator.sufficiency(asleep: 420, need: 480) == 87.5)
        #expect(SleepCalculator.sufficiency(asleep: 600, need: 480) == 100)
        let d = SleepCalculator.debt(previous: 100, needWithoutDebt: 480, asleep: 420, params: p)
        #expect(abs(d - (0.85 * 100 + 60)) < 1e-9)
        #expect(SleepCalculator.debt(previous: 0, needWithoutDebt: 480, asleep: 600, params: p) == 0)
    }

    @Test func plannerMatchesAcceptanceCriterion() {
        // Necesidad 8 h 20 min, eficiencia 90 %, despertar 07:00, objetivo 100 %, latencia 15 min.
        let bed = SleepCalculator.bedtime(wakeMinutes: 7 * 60, needMin: 500, goal: .peak, usualEfficiency: 90, usualLatency: 15, params: p)
        #expect(bed == Int(((420.0 - 500 / 0.9 - 15) / 5).rounded()) * 5)
    }

    @Test func perfectRegularityGivesSRI100() {
        var asleep = Set<Int>()
        var days: [LocalDate] = []
        for d in 0..<7 {
            let day = LocalDate(year: 2026, month: 9, day: 1 + d)
            days.append(day)
            let midnight = day.startDate(utcOffsetSeconds: 0)
            for m in 0..<(7 * 60) { asleep.insert(Int(midnight.timeIntervalSince1970) + m * 60) }
        }
        let sri = SleepCalculator.sri(asleepMinutes: asleep, coveredDays: days, until: LocalDate(year: 2026, month: 9, day: 7), utcOffset: 0)
        #expect(sri == 100)
    }
}

@Suite struct HabitTests {
    /// Días seguidos con un hábito que pesa `effect` puntos y ruido de ± 15 que se parece de un día a otro, como la recuperación.
    func days(_ n: Int, effect: Double, chance: Double, seed: UInt64) -> [HabitDay] {
        var rng = SeededGenerator(seed: seed)
        func normal() -> Double {
            (-2 * log(Double.random(in: 1e-9...1, using: &rng))).squareRoot() * cos(2 * .pi * Double.random(in: 0...1, using: &rng))
        }
        var noise = normal()
        return (0..<n).map { i in
            noise = 0.4 * noise + 0.84.squareRoot() * normal()
            let habit = Double.random(in: 0...1, using: &rng) < chance, strain = max(0, min(21, 10 + 4 * normal()))
            return HabitDay(date: LocalDate(year: 2026, month: 7, day: 1).adding(days: i), habit: habit, strain: strain,
                            nextDayRecovery: 60 + (habit ? effect : 0) - 0.8 * (strain - 10) + 15 * noise)
        }
    }

    @Test func detectsNegativeEffect() throws {
        var days: [HabitDay] = []
        for i in 0..<40 {
            let habit = i % 3 == 0
            days.append(HabitDay(date: LocalDate(year: 2026, month: 7, day: 1).adding(days: i), habit: habit,
                                 strain: Double(10 + i % 4), nextDayRecovery: (habit ? 50 : 65) + Double(i % 5)))
        }
        let r = HabitImpactCalculator.impact(questionKey: "alcohol", days: days)
        #expect(r.status == .effect)
        #expect(try #require(r.effect) < -10 && #require(r.ciLow) < #require(r.effect) && #require(r.ciHigh) < 0)
    }

    /// Diez días de cada y cuatro semanas en total.
    @Test func needsEnoughDays() {
        let all = days(60, effect: -20, chance: 0.5, seed: 3)
        #expect(HabitImpactCalculator.impact(questionKey: "x", days: Array(all.prefix(27))).status == .needMoreData)
        #expect(HabitImpactCalculator.impact(questionKey: "x", days: all).status == .effect)
        let few = all.filter { !$0.habit } + all.filter(\.habit).prefix(9)
        let r = HabitImpactCalculator.impact(questionKey: "x", days: few)
        #expect(r.status == .needMoreData && r.nYes == 9 && r.effect == nil)
    }

    /// Hábitos que no hacen nada: casi nunca se dice que sí (con el método anterior, uno de cada siete a las seis semanas).
    @Test func habitsThatDoNothingStayQuiet() {
        let results = (0..<400).map { HabitImpactCalculator.impact(questionKey: "x", days: days(42, effect: 0, chance: 0.45, seed: UInt64($0) &* 7919 &+ 11)).status }
        let known = results.filter { $0 != .needMoreData }
        #expect(known.count > 350)
        #expect(known.filter { $0 == .effect }.count <= known.count / 40)
        #expect(known.filter { $0 != .noClearEffect }.count <= known.count / 12)
    }

    /// Y uno que resta 12 puntos se ve en unos meses, con el valor real dentro del intervalo.
    @Test func realEffectsShowUp() {
        let results = (0..<100).map { HabitImpactCalculator.impact(questionKey: "x", days: days(120, effect: -12, chance: 0.35, seed: UInt64($0) &* 104_729 &+ 5)) }
        #expect(results.filter { $0.status == .effect }.count >= 80)
        #expect(results.filter { ($0.ciLow ?? 0) <= -12 && ($0.ciHigh ?? 0) >= -12 }.count >= 88)
    }

    /// Si solo bebes los fines de semana, no se puede separar una cosa de la otra: mejor callar.
    @Test func aHabitThatIsTheWeekendSaysNothing() {
        let weekend = days(60, effect: -15, chance: 0.5, seed: 9).map {
            HabitDay(date: $0.date, habit: $0.date.isWeekend, strain: $0.strain, nextDayRecovery: $0.nextDayRecovery)
        }
        #expect(HabitImpactCalculator.impact(questionKey: "x", days: weekend).status == .notSeparable)
    }
}

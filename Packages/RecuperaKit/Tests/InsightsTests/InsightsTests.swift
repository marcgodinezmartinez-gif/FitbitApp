import Foundation
import Testing
@testable import Insights
@testable import MetricsKit

private func utc(_ s: String) -> Date {
    let f = ISO8601DateFormatter()
    return f.date(from: s + ":00Z")!
}

/// El plan de esta noche, como lo piden la app y los *widgets*.
private func plan(_ input: MetricsInput, _ out: MetricsOutput, goal: SleepCalculator.PlannerGoal = .peak, at now: Date? = nil) -> BedtimePlan? {
    out.bedtimePlan(profile: input.profile, goal: goal, now: now ?? input.now)
}

@Suite struct InsightsTests {
    let now = utc("2026-09-29T21:00")

    @Test func theAmountUnderEachFigure() {
        func amount(_ kind: RecoveryComponent.Kind, _ value: Double?, _ baseline: Double?, z: Double = -1) -> String? {
            TodayRecommendation.amount(RecoveryComponent(kind: kind, z: z, weight: 0.5, value: value, baseline: baseline))
        }
        #expect(amount(.hrv, 44, 50) == "12\u{00A0}% bajo tu media" && amount(.hrv, 50.5, 50) == "en tu media" && amount(.hrv, 50, nil) == nil)
        // La cifra que se enseña es la de la noche entera: si la cuenta sale de otra, se dice.
        let deep = RecoveryComponent(kind: .hrv, z: -1, weight: 0.5, value: 40, baseline: 47)
        #expect(TodayRecommendation.amount(deep, night: 52) == "la del sueño profundo, 15\u{00A0}% bajo tu media")
        #expect(TodayRecommendation.amount(deep, night: 40.2) == "15\u{00A0}% bajo tu media")
        #expect(amount(.restingHR, 58, 55) == "3\u{00A0}lpm sobre tu media")
        #expect(amount(.sleep, 85, nil) == "85\u{00A0}% de lo que necesitabas")
        #expect(amount(.spo2, 93, 96) == "algo baja" && amount(.skinTemp, 34, 34, z: 0) == "lo habitual en ti")
        #expect(amount(.skinTemp, 35, 34, z: -2.4) == "alta")
        // Manda el rango que se ve en Constantes, no la puntuación de la recuperación.
        let breathing = RecoveryComponent(kind: .respiratoryRate, z: -1.5, weight: 0.5, value: 14.9, baseline: 14.3)
        func check(out: Bool) -> HealthCheck {
            HealthCheck(date: LocalDate(year: 2026, month: 9, day: 29),
                        vitals: [VitalStatus(kind: .respiratoryRate, value: 14.9, rangeLow: 13.2, rangeHigh: 14.8, z: 2.2, outOfRange: out)],
                        signals: [], combinedAlert: false)
        }
        #expect(TodayRecommendation.amount(breathing, health: check(out: true)) == "alta")
        #expect(TodayRecommendation.amount(breathing, health: check(out: false)) == "algo alta")
        #expect(TodayRecommendation.explain(breathing, health: check(out: true)) == "Tu frecuencia respiratoria está alta.")
    }

    @Test func formatting() {
        #expect((21...27).map { Format.weekdayLetter(LocalDate(year: 2026, month: 12, day: $0)) }.joined() == "LMXJVSD")
        #expect(Format.duration(minutes: 461) == "7\u{00A0}h\u{00A0}41\u{00A0}min")
        #expect(Format.duration(minutes: 45) == "45\u{00A0}min")
        #expect(Format.clock(minutes: -50) == "23:10")
        #expect(Format.pace(secondsPerKm: 312) == "5:12")
        #expect(Format.km(8200) == "8,2\u{00A0}km")
    }

    @Test func deterministicAnalysisHasThreeToFiveKeys() throws {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        for cycle in out.cycles.suffix(10) {
            let facts = DayAnalyzer.facts(for: cycle, output: out, bedtime: plan(input, out), now: now, utcOffsetSeconds: 7200,
                                          journalLabels: JournalCatalog.labels, journal: input.journal)
            let a = DayAnalyzer.analyze(facts)
            #expect(a.validated())
            // El JSON respeta los nombres del esquema de ALG-ANA-01.
            let json = String(data: try JSONEncoder().encode(a), encoding: .utf8)!
            for key in ["titular", "datos_hasta", "claves", "actividades", "esta_noche", "manana", "datos_usados"] {
                #expect(json.contains("\"\(key)\""))
            }
            let back = try JSONDecoder().decode(DayAnalysis.self, from: Data(json.utf8))
            #expect(back == a)
        }
    }

    @Test func runDayMentionsWatchSource() {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        let runDay = out.cycles.last { c in c.activities.contains { $0.activity.kind.isRun && !c.isOpen } }!
        let a = DayAnalyzer.analyze(DayAnalyzer.facts(for: runDay, output: out, bedtime: plan(input, out), now: now, utcOffsetSeconds: 7200))
        #expect(a.actividades.contains { $0.fuentes.contains("apple_watch") && $0.distanciaKm != nil && $0.ritmoMinKm != nil })
        #expect(a.datosUsados.contains { $0.fuente == "apple_watch" })
    }

    /// La hora de acostarse es la misma en Hoy y en el análisis del día, con el objetivo elegido y sin contar dos veces la carga ni la deuda.
    @Test func oneBedtimeEverywhere() throws {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        var out = MetricsEngine.run(input)
        let cur = try #require(out.current)
        out.tonightNeed = SleepNeedBreakdown(baseMin: 480, strainAdjMin: 20, debtAdjMin: 30, napCreditMin: 0)
        out.usualEfficiency = 90
        out.usualLatency = 15
        func facts(_ goal: SleepCalculator.PlannerGoal, at time: Date) -> DayFacts {
            DayAnalyzer.facts(for: cur, output: out, bedtime: plan(input, out, goal: goal, at: time), now: time, utcOffsetSeconds: 7200)
        }
        let evening = utc("2026-09-29T17:00")   // 19:00 en Madrid
        // 530 min de necesidad al 90 % de eficiencia y 15 min de latencia, para despertarse a las 7:00.
        #expect(facts(.peak, at: evening).tonight == "Acuéstate a las 20:55 para dormir 8\u{00A0}h\u{00A0}50\u{00A0}min. "
            + "Tu necesidad de esta noche incluye 20 min por la carga de hoy y 30 min por tu deuda de sueño.")
        #expect(facts(.perform, at: evening).tonight.hasPrefix("Acuéstate a las 22:25 para dormir 7\u{00A0}h\u{00A0}31\u{00A0}min, tu objetivo (necesitas 8\u{00A0}h\u{00A0}50\u{00A0}min)."))
        #expect(TodayRecommendation.text(for: cur, bedtime: plan(input, out, goal: .perform, at: evening), nowMinutes: 19 * 60)
            .contains("Acuéstate a las 22:25."))
        // Pasada la hora, se dice en los dos sitios.
        #expect(facts(.peak, at: now).tonight.hasPrefix("Lo ideal era acostarte a las 20:55: acuéstate en cuanto puedas."))
        #expect(DayAnalyzer.tonightRecommendation(nil, nowMinutes: 0) == "Intenta acostarte a tu hora habitual.")
        // Has volado a Nueva York: allí son las 17:00 y aún no ha pasado, aunque en Madrid sean las 23:00.
        let there = DayAnalyzer.facts(for: cur, output: out, bedtime: plan(input, out, at: now), now: now, utcOffsetSeconds: -4 * 3600)
        #expect(there.tonight.hasPrefix("Acuéstate a las 20:55") && there.dataUntilLocal == "17:00")
    }

    /// En un día pasado no se recomienda nada para «esta noche»: se cuenta lo que vino después.
    @Test func pastDaysTellWhatCameNext() throws {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        let past = out.cycles[out.cycles.count - 4], next = out.cycles[out.cycles.count - 3]
        let f = DayAnalyzer.facts(for: past, output: out, bedtime: plan(input, out), now: now, utcOffsetSeconds: 7200)
        let sleep = try #require(next.sleep), score = try #require(next.recovery.score)
        #expect(f.isPast && f.tonight.hasPrefix("Dormiste \(Format.duration(minutes: sleep.asleepMin)) de las "))
        #expect(f.tomorrow.hasPrefix("Tu recuperación fue del \(score)\u{00A0}% ("))
        // Y el consejo del día se cuenta en pasado: ni «hoy», ni «buen día para apretar», ni la hora de acostarse.
        var day = past
        func text() -> String { TodayRecommendation.text(for: day, bedtime: plan(input, out), nowMinutes: 480) }
        day.recovery.score = 88
        day.recovery.zone = .high
        day.strain.strain = 10.4
        day.target = TargetBand(low: 10, high: 14, center: 12)
        #expect(text() == "Recuperación alta. Tu carga fue de 10,4, dentro de tu objetivo (10,0–14,0).")
        day.recovery.zone = .low
        day.target = TargetBand(low: 4, high: 8, center: 6)
        #expect(text() == "Recuperación baja. Tu carga fue de 10,4, por encima de tu objetivo (4,0–8,0).")
        day.recovery = .insufficient("No se detectó sueño principal", nights: 20)
        day.target = nil
        day.sleepSession = nil
        #expect(text() == "Ese día no hubo recuperación: no llegó la noche. Tu carga fue de 10,4.")
        day.strain = .empty
        day.activities = []
        #expect(text() == "Ese día no hubo recuperación: no llegó la noche.")
        // Sin pulso no se inventa una carga cero.
        let blank = DayAnalyzer.facts(for: day, output: out, bedtime: nil, now: now, utcOffsetSeconds: 7200)
        #expect(blank.facts.first { $0.block == .strain }?.text == "No hay pulso de ese día: no se sabe su carga.")
        #expect(DayMetric.strain.value(day) == nil && DayMetric.zoneMinutes.value(day) == nil && DayMetric.strain.value(past) == past.strain.strain)
        // Ni sobra energía ni mañana hay margen para apretar: no se sabe lo que hiciste.
        day.recovery = past.recovery
        day.recovery.zone = .high
        day.target = TargetBand(low: 10, high: 14, center: 12)
        #expect(DayAnalyzer.headline(cycle: day) == "Tu día en claro" && !DayAnalyzer.tomorrowRecommendation(cycle: day).contains("apretar"))
        // Con la pulsera solo para dormir, o un rato, se dice lo que hay; y sus pasos no son los del día.
        day.strain.zoneMinutes[0] = 470
        #expect(day.isPartial && DayAnalyzer.unknownLoad(day) == "Solo hay pulso de mientras dormías: no se sabe la carga de ese día.")
        day.strain.validHours = 2.5
        #expect(DayAnalyzer.unknownLoad(day) == "Solo hay pulso de 2\u{00A0}h\u{00A0}30\u{00A0}min de ese día: no llega para saber su carga.")
        #expect(past.totals != nil && day.totals == past.totals && DayMetric.steps.value(past) != nil && DayMetric.steps.value(day) == nil)
        #expect(DayAnalyzer.headline(cycle: day) == "Tu día en claro")
        let today = DayAnalyzer.facts(for: out.current!, output: out, bedtime: plan(input, out), now: now, utcOffsetSeconds: 7200)
        #expect(!today.isPast && today.tomorrow.contains("añana"))
    }

    /// De una noche de hace días se cuenta cómo estabas, no cómo estás.
    @Test func pastNightsAreToldInThePast() throws {
        let out = MetricsEngine.run(SyntheticData.generate(days: 45, endingAt: now))
        func texts(_ cycle: CycleMetrics) throws -> [String] {
            var c = cycle
            c.sleep?.debtMin = 100
            var health = try #require(c.health)
            health.vitals = health.vitals.filter { $0.kind == .restingHR }
            try #require(health.vitals.count == 1)
            health.vitals[0].outOfRange = true
            health.combinedAlert = false
            c.health = health
            var alert = c
            alert.health?.combinedAlert = true
            return [c, alert].flatMap { DayAnalyzer.facts(for: $0, output: out, bedtime: nil, now: now, utcOffsetSeconds: 7200).facts.map(\.text) }
        }
        let today = try texts(#require(out.current)).joined(separator: " "), past = try texts(out.cycles[out.cycles.count - 4]).joined(separator: " ")
        for s in ["Llevas 1\u{00A0}h\u{00A0}40\u{00A0}min de deuda", "Esta noche tu FC en reposo quedó fuera", "Tus métricas nocturnas están fuera", " está "] {
            #expect(today.contains(s) && !past.contains(s), "\(s)")
        }
        for s in ["Llevabas 1\u{00A0}h\u{00A0}40\u{00A0}min de deuda", "Tu FC en reposo estaba fuera", "Tus métricas nocturnas estaban fuera", " estaba "] {
            #expect(past.contains(s) && !today.contains(s), "\(s)")
        }
        // Varias a la vez, en plural.
        var cycle = try #require(out.current), health = try #require(cycle.health)
        for i in health.vitals.indices { health.vitals[i].outOfRange = [.hrv, .respiratoryRate, .spo2].contains(health.vitals[i].kind) }
        health.combinedAlert = false
        cycle.health = health
        let several = DayAnalyzer.facts(for: cycle, output: out, bedtime: nil, now: now, utcOffsetSeconds: 7200).facts.map(\.text)
        #expect(several.contains("Esta noche tu VFC, tu frecuencia respiratoria y tu SpO₂ quedaron fuera de tu rango habitual."), "\(several)")
        #expect(["HIIT", "Bici estática", "SpO₂", "FC en reposo", ""].map(Format.inSentence) == ["HIIT", "bici estática", "SpO₂", "FC en reposo", ""])
        #expect(["estilo de vida", "árbol", "FC", ""].map(Format.sentenceStart) == ["Estilo de vida", "Árbol", "FC", ""])
        let breathing = RecoveryComponent(kind: .respiratoryRate, z: 0.1, weight: 0.1, value: 14, baseline: 14)
        #expect(TodayRecommendation.explain(breathing) == "Tu frecuencia respiratoria está en tu rango habitual.")
        #expect(TodayRecommendation.explain(breathing, isPast: true) == "Tu frecuencia respiratoria estaba en tu rango habitual.")
    }

    @Test func todayRecommendationAndWeeklyReport() {
        let input = SyntheticData.generate(days: 30, endingAt: now)
        let out = MetricsEngine.run(input)
        let bedtime = plan(input, out)!
        let text = TodayRecommendation.text(for: out.current!, bedtime: bedtime)
        #expect(text.contains("Acuéstate a las \(Format.clock(minutes: bedtime.minutes))."))
        // Pasada la hora de acostarse, se dice que ya toca dormir.
        let bed = bedtime.minutes
        let late = TodayRecommendation.text(for: out.current!, bedtime: bedtime, nowMinutes: (bed + 73) % 1440)
        #expect(late.contains("Lo ideal era acostarte a las \(Format.clock(minutes: bed))") && !late.contains("Acuéstate a las"))
        let earlier = TodayRecommendation.text(for: out.current!, bedtime: bedtime, nowMinutes: (bed + 1440 - 90) % 1440)
        #expect(earlier.contains("Acuéstate a las"))
        func passed(_ bed: Int, _ now: Int) -> Bool {
            BedtimePlan(minutes: bed, goal: .peak, sleepMin: 480, need: out.tonightNeed!).hasPassed(nowMinutes: now)
        }
        #expect(passed(22 * 60 + 35, 23 * 60 + 48) && passed(-85, 23 * 60 + 48))
        #expect(!passed(30, 23 * 60 + 48) && passed(23 * 60 + 30, 60) && !passed(22 * 60 + 35, 12 * 60))
        let report = WeeklyReportBuilder.build(output: out, weekStart: LocalDate(year: 2026, month: 9, day: 21))
        #expect(report.recommendations.count >= 1 && report.recommendations.count <= 3)
        #expect(report.runs >= 2)
        // De una semana sin datos no se dice nada.
        #expect(WeeklyReportBuilder.build(output: out, weekStart: LocalDate(year: 2025, month: 1, day: 6)).recommendations.isEmpty)
    }

    /// Hoy enseña por separado el titular y lo que hay que hacer; los *widgets* y los avisos, todo seguido.
    @Test func todayInPieces() throws {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        var day = try #require(out.current)
        let bed = try #require(plan(input, out))
        day.recovery.score = 88
        day.recovery.zone = .high
        day.strain.strain = 4
        day.target = TargetBand(low: 10, high: 14, center: 12)
        let focus = TodayRecommendation.focus(for: day, bedtime: bed, nowMinutes: 480)
        #expect(focus.headline == "Buen día para apretar")
        #expect(focus.details.map(\.kind) == [.load, .bedtime])
        #expect(focus.details.map(\.title) == ["Objetivo de carga 10–14", "Acuéstate a las \(Format.clock(minutes: bed.minutes))"])
        #expect(focus.text == TodayRecommendation.text(for: day, bedtime: bed, nowMinutes: 480))
        #expect(focus.text == "Buen día para apretar. Objetivo de carga 10–14. Acuéstate a las \(Format.clock(minutes: bed.minutes)).")
        // De un día pasado, solo cómo fue.
        var past = out.cycles[out.cycles.count - 4]
        past.recovery.zone = .low
        #expect(TodayRecommendation.focus(for: past, bedtime: bed).headline == "Recuperación baja")
        #expect(TodayRecommendation.focus(for: past, bedtime: bed).details.allSatisfy { $0.kind == .load })
    }

    /// Debajo de la recuperación, una frase con lo que más la explica.
    @Test func reasonForTheRecovery() throws {
        let out = MetricsEngine.run(SyntheticData.generate(days: 45, endingAt: now))
        var day = try #require(out.current), past = out.cycles[out.cycles.count - 4]
        func set(_ zone: RecoveryZone, _ components: [RecoveryComponent], asleep: Double = 435, need: Double = 547) {
            day.recovery.zone = zone
            past.recovery.zone = zone
            day.recovery.components = components
            past.recovery.components = components
            day.sleep?.asleepMin = asleep
            day.sleep?.need = SleepNeedBreakdown(baseMin: need, strainAdjMin: 0, debtAdjMin: 0, napCreditMin: 0)
            past.sleep = day.sleep
            // Las cifras son inventadas: sin el rango de esa noche, decide la puntuación.
            (day.health, past.health) = (nil, nil)
        }
        func reasons() -> [String?] { [TodayRecommendation.reason(for: day), TodayRecommendation.reason(for: past)] }
        let hrv = RecoveryComponent(kind: .hrv, z: -1.4, weight: 0.5, value: 44, baseline: 50)
        let pulse = RecoveryComponent(kind: .restingHR, z: -1.2, weight: 0.25, value: 55, baseline: 52)
        let short = RecoveryComponent(kind: .sleep, z: -1, weight: 0.25, value: 79, baseline: 85)
        let breathing = RecoveryComponent(kind: .respiratoryRate, z: -2.6, weight: 0.35, value: 16.4, baseline: 14.6)
        set(.low, [hrv, pulse, short])
        #expect(reasons() == ["Tu VFC está un 12\u{00A0}% más baja de lo habitual y tu pulso en reposo, 3 lpm más alto",
                              "Tu VFC estaba un 12\u{00A0}% más baja de lo habitual y tu pulso en reposo, 3 lpm más alto"])
        set(.low, [breathing, short])
        #expect(reasons() == ["Respiras más rápido de lo habitual y te han faltado 1\u{00A0}h\u{00A0}52\u{00A0}min de sueño",
                              "Respirabas más rápido de lo habitual y te faltaron 1\u{00A0}h\u{00A0}52\u{00A0}min de sueño"])
        set(.low, [short, RecoveryComponent(kind: .skinTemp, z: -0.6, weight: 0.3, value: 34, baseline: 33)])
        #expect(reasons()[0] == "Te han faltado 1\u{00A0}h\u{00A0}52\u{00A0}min de sueño y tu temperatura está algo más alta de lo habitual")
        // En un día alto no se cuenta lo que resta, ni en uno bajo lo que suma; y si nada se sale de lo normal, nada.
        let good = RecoveryComponent(kind: .hrv, z: 1.1, weight: 0.5, value: 57, baseline: 50)
        let rested = RecoveryComponent(kind: .sleep, z: 1.5, weight: 0.25, value: 100, baseline: 85)
        set(.high, [good, pulse, rested])
        #expect(reasons() == ["Tu VFC está un 14\u{00A0}% más alta de lo habitual y has dormido lo que necesitabas",
                              "Tu VFC estaba un 14\u{00A0}% más alta de lo habitual y dormiste lo que necesitabas"])
        set(.low, [good, rested])
        #expect(reasons() == [nil, nil])
        set(.medium, [RecoveryComponent(kind: .hrv, z: 0.1, weight: 0.5, value: 50.5, baseline: 50)])
        #expect(reasons() == [nil, nil])
        day.recovery.zone = nil
        #expect(TodayRecommendation.reason(for: day) == nil)
        // Con los datos de ejemplo nunca sale un hueco ni una frase larguísima.
        for cycle in out.cycles {
            guard let text = TodayRecommendation.reason(for: cycle) else { continue }
            #expect(text.count <= 95 && !text.contains("nil") && !text.hasSuffix("."), "\(text)")
        }
    }

    @Test func catalogHasAboutThirtyQuestions() {
        #expect(JournalCatalog.questions.count >= 28)
        #expect(Set(JournalCatalog.questions.map(\.key)).count == JournalCatalog.questions.count)
    }
}

/// Por la mañana, hasta que llega la noche.
@Suite struct MissingNightTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T06:10:00Z")!   // martes, las 08:10 en UTC+2

    func output(vitalsOnly: Bool = false) -> (MetricsInput, MetricsOutput) {
        var input = SyntheticData.generate(days: 30, endingAt: now)
        let today = LocalDate(year: 2026, month: 9, day: 29)
        input.vitals.removeAll { $0.date == today }
        if !vitalsOnly {
            input.sleepSessions.removeAll { $0.wakeDate == today }
            input.hrFitbit.removeAll { $0.minute > Int(now.timeIntervalSince1970) - 8 * 3600 }
        }
        return (input, MetricsEngine.run(input))
    }

    func note(_ cycle: CycleMetrics, last: String?, at date: Date? = nil) -> MissingNightNote? {
        MissingNightNote.make(for: cycle, lastUpload: last.map { ISO8601DateFormatter().date(from: $0)! }, now: date ?? now, utcOffsetSeconds: 7200)
    }

    @Test func saysWhatIsMissingAndWhatToDo() throws {
        let cur = try #require(output().1.current)
        let stale = try #require(note(cur, last: "2026-09-28T21:10:00Z"))
        #expect(stale.title == "Aún no ha llegado tu noche" && stale.offersGoogleHealth)
        #expect(stale.message == "La pulsera envió datos por última vez ayer a las 23:10. Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.")
        // Hace un momento ya ha enviado: lo que falta es que Google calcule el sueño.
        let fresh = try #require(note(cur, last: "2026-09-29T05:58:00Z"))
        #expect(fresh.message.contains("ha enviado datos a las 07:58"))
        // Envió por la mañana, pero hace ya rato: se vuelve a proponer abrir Google Health.
        #expect(note(cur, last: "2026-09-29T03:30:00Z")?.message.hasPrefix("La pulsera envió datos por última vez a las 05:30.") == true)
        #expect(note(cur, last: "2026-09-26T05:58:00Z")?.message.hasPrefix("La pulsera envió datos por última vez el sábado a las 07:58.") == true)
        #expect(note(cur, last: "2026-09-10T05:58:00Z")?.message.hasPrefix("La pulsera envió datos por última vez el 10 de septiembre.") == true)
        #expect(note(cur, last: nil)?.message == "Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.")
        // A partir de la una ya no se da por hecho que vaya a llegar.
        #expect(note(cur, last: nil, at: now.addingTimeInterval(5 * 3600))?.title == "Hoy no ha llegado tu noche")
    }

    @Test func sleepWithoutVitals() throws {
        let cur = try #require(output(vitalsOnly: true).1.current)
        #expect(note(cur, last: nil)?.title == "Falta lo último de tu noche" && note(cur, last: nil)?.offersGoogleHealth == false)
        let late = note(cur, last: nil, at: now.addingTimeInterval(4 * 3600))
        #expect(late?.title == "Sin recuperación hoy" && late?.message.contains("no la VFC de la noche") == true)
        // Con todo, o en un día pasado, no hay nada que decir.
        let whole = MetricsEngine.run(SyntheticData.generate(days: 30, endingAt: now))
        #expect(note(whole.current!, last: nil) == nil)
        #expect(output().1.cycles.dropLast().allSatisfy { note($0, last: nil) == nil })
    }

    @Test func theDailyTextWaitsToo() throws {
        let (input, out) = output()
        let cur = try #require(out.current)
        func text(_ minutes: Int) -> String { TodayRecommendation.text(for: cur, bedtime: plan(input, out), nowMinutes: minutes) }
        #expect(text(8 * 60 + 10) == "Aún no ha llegado tu noche: abre Google Health para que la pulsera la envíe.")
        #expect(text(12 * 60 + 59).hasPrefix("Aún no ha llegado") && text(13 * 60).hasPrefix("Hoy no hay recuperación."))
        // Pasada la medianoche de un día sin noche, tampoco se espera.
        #expect(text(30).hasPrefix("Hoy no hay recuperación."))
        let (partialInput, partial) = output(vitalsOnly: true)
        #expect(TodayRecommendation.text(for: partial.current!, bedtime: plan(partialInput, partial), nowMinutes: 490)
            .hasPrefix("Tu sueño ya está; faltan la VFC"))
        // Pasado el plazo, el consejo dice lo mismo que la tarjeta de encima.
        #expect(TodayRecommendation.text(for: partial.current!, bedtime: plan(partialInput, partial), nowMinutes: 14 * 60)
            .hasPrefix("Hoy no hay recuperación: no ha llegado la VFC de la noche."))
    }

    /// El informe de la semana pasada se redacta una vez: el lunes se espera a que la pulsera envíe lo que faltaba del domingo y a haberlo
    /// descargado entero.
    @Test func lastWeekIsCompleteWhenSundayArrives() throws {
        func out(_ iso: String, night: Bool) -> MetricsOutput {
            let now = ISO8601DateFormatter().date(from: iso)!
            var input = SyntheticData.generate(days: 20, endingAt: now)
            if !night { input.sleepSessions.removeAll { $0.end > now.addingTimeInterval(-9 * 3600) } }
            return MetricsEngine.run(input)
        }
        func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let monday = out("2026-09-28T05:45:00Z", night: false)   // las 07:45
        #expect(monday.current?.date.isoWeekday == 1 && monday.current?.missingNight == .all)
        let sunday = date("2026-09-27T20:00:00Z"), now = date("2026-09-28T05:44:00Z")
        #expect(!WeeklyReportBuilder.isLastWeekComplete(output: monday, lastUpload: sunday, lastDownload: now))
        #expect(!WeeklyReportBuilder.isLastWeekComplete(output: monday, lastUpload: nil, lastDownload: now))
        #expect(WeeklyReportBuilder.isLastWeekComplete(output: monday, lastUpload: date("2026-09-28T05:40:00Z"), lastDownload: now))
        let withNight = out("2026-09-28T05:45:00Z", night: true)
        #expect(WeeklyReportBuilder.isLastWeekComplete(output: withNight, lastUpload: nil, lastDownload: now))
        // La noche llega antes que el pulso del domingo: si la descarga se ha quedado a medias, falta.
        #expect(!WeeklyReportBuilder.isLastWeekComplete(output: withNight, lastUpload: now, lastDownload: sunday))
        #expect(!WeeklyReportBuilder.isLastWeekComplete(output: withNight, lastUpload: now, lastDownload: nil))
        #expect(WeeklyReportBuilder.isLastWeekComplete(output: out("2026-09-29T05:45:00Z", night: false), lastUpload: nil, lastDownload: nil))
    }

    /// La media de la semana es de los días con datos: uno sin la pulsera no baja la carga.
    @Test func weeklyAverageSkipsDaysWithoutData() throws {
        let end = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!
        var out = MetricsEngine.run(SyntheticData.generate(days: 20, endingAt: end))
        let week = LocalDate(year: 2026, month: 9, day: 21)
        let index = try #require(out.cycles.firstIndex { $0.date == week.adding(days: 2) })
        out.cycles[index].strain = .empty
        out.cycles[index].activities = []
        let shown = out.cycles.filter { $0.date >= week && $0.date < week.adding(days: 7) && $0.date != week.adding(days: 2) }.map(\.strain.strain)
        let mean = try #require(WeeklyReportBuilder.build(output: out, weekStart: week).avgStrain)
        #expect(shown.count == 6 && abs(mean - shown.reduce(0, +) / 6) < 0.001)
    }

    @Test func datesOfOldFigures() {
        let today = LocalDate(year: 2026, month: 9, day: 29)
        #expect(Format.when(today.adding(days: -1), today: today) == "de ayer")
        #expect(Format.when(today.adding(days: -3), today: today) == "del sábado")
        #expect(Format.when(today.adding(days: -20), today: today) == "del 9 de septiembre")
    }
}

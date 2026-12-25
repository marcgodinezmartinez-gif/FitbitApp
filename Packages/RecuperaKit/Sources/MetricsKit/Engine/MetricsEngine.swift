import Foundation

/// Totales diarios de la Fitbit tal como los da Google (`dailyRollUp`).
public struct DailySourceTotals: Hashable, Codable, Sendable {
    public var steps: Int?
    public var distanceM: Double?
    public var caloriesKcal: Double?

    public init(steps: Int? = nil, distanceM: Double? = nil, caloriesKcal: Double? = nil) {
        self.steps = steps
        self.distanceM = distanceM
        self.caloriesKcal = caloriesKcal
    }
}

/// Todo lo que necesita el motor. Se construye desde la BD local (SyncKit).
public struct MetricsInput: Sendable {
    public var profile: UserProfile
    public var params: AlgorithmParams
    public var now: Date
    public var utcOffsetSeconds: Int
    public var sleepSessions: [SleepSession]
    public var vitals: [NightlyVitals]
    public var hrFitbit: [HRMinute]
    public var hrWatch: [HRMinute]
    public var fitbitMinutes: [ActivityMinute]
    public var activities: [ActivitySession]
    public var dailyFitbitTotals: [LocalDate: DailySourceTotals]
    public var vo2max: [VO2MaxValue]
    public var journal: [JournalAnswer]
    public var strainModes: [LocalDate: StrainMode]
    public var workoutSamples: [String: [HRSample]]

    public init(profile: UserProfile, params: AlgorithmParams = .default, now: Date, utcOffsetSeconds: Int,
                sleepSessions: [SleepSession] = [], vitals: [NightlyVitals] = [], hrFitbit: [HRMinute] = [],
                hrWatch: [HRMinute] = [], fitbitMinutes: [ActivityMinute] = [], activities: [ActivitySession] = [],
                dailyFitbitTotals: [LocalDate: DailySourceTotals] = [:], vo2max: [VO2MaxValue] = [],
                journal: [JournalAnswer] = [], strainModes: [LocalDate: StrainMode] = [:],
                workoutSamples: [String: [HRSample]] = [:]) {
        self.profile = profile
        self.params = params
        self.now = now
        self.utcOffsetSeconds = utcOffsetSeconds
        self.sleepSessions = sleepSessions
        self.vitals = vitals
        self.hrFitbit = hrFitbit
        self.hrWatch = hrWatch
        self.fitbitMinutes = fitbitMinutes
        self.activities = activities
        self.dailyFitbitTotals = dailyFitbitTotals
        self.vo2max = vo2max
        self.journal = journal
        self.strainModes = strainModes
        self.workoutSamples = workoutSamples
    }
}

public struct ActivityMetrics: Hashable, Codable, Sendable, Identifiable {
    public var activity: FusedActivity
    public var strain: StrainResult
    public var id: String { activity.id }

    /// La carga, si llegó tu pulso: sin él, un 0,0 parecería un dato.
    public var knownStrain: Double? { strain.validHours > 0 ? strain.strain : nil }
}

public struct CycleMetrics: Hashable, Codable, Sendable, Identifiable {
    public var cycle: Cycle
    public var sleepSession: SleepSession?
    public var sleep: SleepResult?
    public var naps: [SleepSession]
    public var vitals: NightlyVitals?
    public var night: NightValues?
    public var recovery: RecoveryResult
    public var strain: StrainResult
    public var target: TargetBand?
    public var strainMode: StrainMode
    public var stress: StressDay
    public var health: HealthCheck?
    public var activities: [ActivityMetrics]
    public var totals: DailyTotals?
    public var zones: HRZones
    public var isOpen: Bool

    public var id: String { cycle.id }
    public var date: LocalDate { cycle.date }

    /// Lo que falta por llegar de la noche de hoy.
    public enum MissingNight: Sendable, Hashable {
        /// La noche entera: la pulsera aún no la ha enviado (o no la llevabas).
        case all
        /// Ha llegado el sueño, pero no los vitales con los que se calcula la recuperación.
        case vitals
    }

    /// `nil` si no falta nada o si el día ya ha terminado.
    public var missingNight: MissingNight? {
        guard isOpen else { return nil }
        if sleepSession == nil { return .all }
        if case .insufficient = recovery.status { return .vitals }
        return nil
    }

    /// Falta la noche (o los vitales) y aún es pronto para darla por perdida: sin noche, el día empieza a las 04:00 y se espera hasta la
    /// una de la tarde; los vitales, 3 h desde que te despiertas o, si el sueño ha llegado más tarde, desde que llegó.
    public func isWaitingForNight(now: Date) -> Bool {
        switch missingNight {
        case nil: return false
        case .all: return now.timeIntervalSince(cycle.start) < 9 * 3600
        case .vitals: return now.timeIntervalSince(max(cycle.start, sleepSession?.arrivedAt ?? cycle.start)) < 3 * 3600
        }
    }

    /// Carga que se puede enseñar: la de hoy hasta ahora, o la de un día del que se sabe lo bastante. Si no, `nil`: un 0,0 parecería un dato.
    public var shownStrain: Double? {
        (isOpen ? strain.validHours > 0 || !activities.isEmpty : hasLoadData) ? strain.strain : nil
    }

    /// Si su carga dice algo: hay pulso de buena parte del día o, al menos, algún entreno. Un día sin la pulsera no es un día de descanso.
    public var hasLoadData: Bool { strain.confidence >= .medium || !activities.isEmpty }

    /// Ya ha terminado y solo hay pulso de un rato, o de la noche que lo cierra: sus pasos tampoco son los del día, y no cuentan en las medias.
    public var isPartial: Bool { !isOpen && !hasLoadData && strain.zoneMinutes.contains { $0 > 0 } }

    /// Cómo va la carga (o cómo quedó) frente al objetivo. `nil` si no hay objetivo o no se sabe la carga.
    public var targetStatus: TargetBand.Status? { shownStrain.flatMap { target?.status(of: $0) } }

    /// Un día sin nada todavía.
    static func empty(_ cycle: Cycle, zones: HRZones) -> CycleMetrics {
        CycleMetrics(cycle: cycle, sleepSession: nil, sleep: nil, naps: [], vitals: nil, night: nil,
                     recovery: .insufficient(cycle.end == nil ? waitingReason : "No se detectó sueño principal", nights: 0), strain: .empty,
                     target: nil, strainMode: .maintain, stress: .empty, health: nil, activities: [], totals: nil, zones: zones,
                     isOpen: cycle.end == nil)
    }

    static let waitingReason = "Aún no ha llegado tu noche"
}

public struct MetricsOutput: Sendable {
    public var algorithmVersion: String
    public var cycles: [CycleMetrics]
    public var fusedHR: [FusedHRMinute]
    public var fusedActivities: [FusedActivity]
    public var nights: [NightValues]
    public var hrMax: Double
    /// La que has alcanzado en entrenamientos de dos días distintos (ALG-CAR-06) y esos dos picos.
    public var observedHRMax: Double?
    public var observedHRPeaks: [HRPeak]
    public var acuteLoad: Double?
    public var chronicLoad: Double?
    public var habitImpacts: [HabitImpact]
    public var physioAge: PhysioAgeResult?
    public var primaryVO2: VO2MaxValue?
    /// VO₂ máx. estimado sin ejercicio (ALG-EDA-02); solo si no hay ninguno medido en la ventana de la edad fisiológica.
    public var estimatedVO2: Double?
    public var agreementSummary: HRAgreement?
    /// Necesidad de sueño estimada para esta noche (según la carga y la deuda actuales).
    public var tonightNeed: SleepNeedBreakdown?
    public var usualEfficiency: Double?
    public var usualLatency: Double?
    /// Qué número de cálculo es: dos pueden llegar a la pantalla desordenados, y vale el último.
    public var order = 0

    public init(algorithmVersion: String, cycles: [CycleMetrics], fusedHR: [FusedHRMinute] = [], fusedActivities: [FusedActivity] = [],
                nights: [NightValues] = [], hrMax: Double, observedHRMax: Double? = nil, observedHRPeaks: [HRPeak] = [], acuteLoad: Double? = nil, chronicLoad: Double? = nil,
                habitImpacts: [HabitImpact] = [], physioAge: PhysioAgeResult? = nil, primaryVO2: VO2MaxValue? = nil, estimatedVO2: Double? = nil,
                agreementSummary: HRAgreement? = nil, tonightNeed: SleepNeedBreakdown? = nil, usualEfficiency: Double? = nil,
                usualLatency: Double? = nil) {
        self.algorithmVersion = algorithmVersion
        self.cycles = cycles
        self.fusedHR = fusedHR
        self.fusedActivities = fusedActivities
        self.nights = nights
        self.hrMax = hrMax
        self.observedHRMax = observedHRMax
        self.observedHRPeaks = observedHRPeaks
        self.acuteLoad = acuteLoad
        self.chronicLoad = chronicLoad
        self.habitImpacts = habitImpacts
        self.physioAge = physioAge
        self.primaryVO2 = primaryVO2
        self.estimatedVO2 = estimatedVO2
        self.agreementSummary = agreementSummary
        self.tonightNeed = tonightNeed
        self.usualEfficiency = usualEfficiency
        self.usualLatency = usualLatency
    }

    public var current: CycleMetrics? { cycles.last }
    public func cycle(on date: LocalDate) -> CycleMetrics? { cycles.last { $0.date == date } }

    /// Hora de acostarte esta noche con el objetivo que has elegido en el planificador. Mientras se espera la noche de hoy no hay:
    /// saldría sin contar con lo que has dormido. `evenIfWaiting`: con lo que se sabe hasta ahora, para dejar puesto el aviso.
    public func bedtimePlan(profile: UserProfile, goal: SleepCalculator.PlannerGoal, now: Date, evenIfWaiting: Bool = false,
                            params: AlgorithmParams = .default) -> BedtimePlan? {
        guard let need = tonightNeed, let current else { return nil }
        guard evenIfWaiting || current.missingNight != .all || !current.isWaitingForNight(now: now) else { return nil }
        let minutes = SleepCalculator.bedtime(wakeMinutes: profile.usualWakeMinutes, needMin: need.totalMin, goal: goal,
                                              usualEfficiency: usualEfficiency, usualLatency: usualLatency, params: params)
        return BedtimePlan(minutes: minutes, goal: goal, sleepMin: need.totalMin * goal.factor(params), need: need)
    }

    /// Solo lo que hay desde `start`. Lo de antes es rodaje: está para que los primeros días se calculen con sus referencias.
    public func since(_ start: Date) -> MetricsOutput {
        var out = self
        out.cycles.removeAll { !$0.isOpen && $0.cycle.start < start }
        out.fusedHR.removeAll { TimeInterval($0.minute) < start.timeIntervalSince1970 }
        out.fusedActivities.removeAll { $0.members.allSatisfy { $0.end < start } }
        return out
    }

    /// Lo mismo, visto en `now`: si el último día ya ha terminado (a las 04:00), lo cierra y empieza el de hoy sin su noche, igual que
    /// hará el motor al recalcular. Así, mientras se recalcula, lo de ayer no pasa por lo de hoy.
    public func rolled(to now: Date, utcOffsetSeconds: Int) -> MetricsOutput {
        guard let last = cycles.last, last.isOpen else { return self }
        let close = CycleBuilder.closing(last.cycle, offset: utcOffsetSeconds)
        guard now >= close else { return self }
        var out = self
        out.cycles[cycles.count - 1].cycle.end = close
        out.cycles[cycles.count - 1].isOpen = false
        out.cycles += CycleBuilder.fallbacks(from: close, until: nil, now: now, offset: utcOffsetSeconds).map { .empty($0, zones: last.zones) }
        return out
    }
}

public enum MetricsEngine {
    public static func run(_ input: MetricsInput) -> MetricsOutput {
        let p = input.params
        let profile = input.profile

        // Sueño principal y siestas (ALG-SUE-00).
        let mainIDs = SleepClassifier.mainSessions(input.sleepSessions)
        let mainSleeps = input.sleepSessions.filter { mainIDs.contains($0.id) }.sorted { $0.end < $1.end }
        let naps = SleepClassifier.naps(input.sleepSessions, mainIDs: mainIDs)

        // Fusión (ALG-FUS).
        var fused = Fusion.fuseActivities(input.activities, params: p)
        let watchRanges = input.activities.filter { $0.source == .appleHealth }.map(\.range)
        let fusedHR = Fusion.fuseHeartRate(fitbit: input.hrFitbit, watch: input.hrWatch, watchWorkouts: watchRanges, params: p)
        let hr = Dictionary(fusedHR.map { ($0.minute, $0.bpm) }, uniquingKeysWith: { a, _ in a })
        let hrSourceByMinute = Dictionary(fusedHR.map { ($0.minute, $0.source) }, uniquingKeysWith: { a, _ in a })
        let fitbitHR = Dictionary(input.hrFitbit.map { ($0.minute, $0.bpmAvg) }, uniquingKeysWith: { a, _ in a })
        let watchHR = Dictionary(input.hrWatch.map { ($0.minute, $0.bpmAvg) }, uniquingKeysWith: { a, _ in a })
        let fitbitMinutes = Dictionary(input.fitbitMinutes.map { ($0.minute, $0) }, uniquingKeysWith: { a, _ in a })
        let steps = fitbitMinutes.mapValues(\.steps)
        for i in fused.indices where fused[i].watchMember != nil && fused[i].fitbitMember != nil {
            fused[i].sourcesDisagree = Fusion.sourcesDisagree(fitbit: fitbitHR, watch: watchHR, range: fused[i].range, params: p)
            fused[i].agreement = Fusion.agreement(fitbit: fitbitHR, watch: watchHR, range: fused[i].range)
        }
        for i in fused.indices {
            var counts: [DataSourceKind: Int] = [:]
            for m in Fusion.minuteSet([fused[i].range]) { if let s = hrSourceByMinute[m] { counts[s, default: 0] += 1 } }
            fused[i].hrSource = counts.max { $0.value < $1.value }?.key
        }

        // Noches (ALG-BAS-01).
        let vitalsByDate = Dictionary(input.vitals.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        var nights: [NightValues] = []
        for s in mainSleeps {
            let v = vitalsByDate[s.wakeDate]
            let rmssd = v.flatMap { Baselines.nightlyRMSSD(vitals: $0, deepMinutes: s.minutes(in: .deep), params: p) }
            nights.append(NightValues(date: s.wakeDate, lnRmssd: rmssd.map { log($0) },
                                      lnRmssdAverage: v?.hrvRmssdAvg.flatMap { $0 > 0 ? log($0) : nil }, restingHR: v?.restingHR,
                                      respiratoryRate: v?.respiratoryRate, skinTemp: v?.skinTempC, spo2: v?.spo2Avg,
                                      valid: Validity.isValidNight(sleep: s, vitals: v)))
        }
        let nightByDate = Dictionary(nights.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })

        // Ciclos (ALG-CIC-01).
        let firstDay = (mainSleeps.first?.wakeDate ?? LocalDate(input.now, utcOffsetSeconds: input.utcOffsetSeconds))
        let cycles = CycleBuilder.cycles(mainSleeps: mainSleeps, firstDay: firstDay, now: input.now,
                                         utcOffsetSeconds: input.utcOffsetSeconds)

        // FC máxima (ALG-CAR-06, ALG-FUS-07).
        let today = LocalDate(input.now, utcOffsetSeconds: input.utcOffsetSeconds)
        let hrMax = StrainCalculator.hrMax(profile: profile, on: today)
        let peaks = StrainCalculator.heartRatePeaks(fused: fused, samples: input.workoutSamples, params: p)

        // Conjunto de minutos dormidos para el SRI.
        var asleepMinutes = Set<Int>()
        var sleepDays = Set<LocalDate>()
        for s in input.sleepSessions {
            sleepDays.insert(s.wakeDate)
            let segments = s.stages.isEmpty ? [SleepStageSegment(start: s.start, end: s.end, stage: .asleep)] : s.stages
            for seg in segments where seg.stage.isAsleep {
                var m = seg.start.minuteEpoch
                while TimeInterval(m) < seg.end.timeIntervalSince1970 { asleepMinutes.insert(m); m += 60 }
            }
        }
        let sleepRanges = input.sleepSessions.map(\.range)
        let workoutRanges = fused.map(\.range)

        var results: [CycleMetrics] = []
        var debt = 0.0
        var zHistory: [RecoveryHistoryPoint] = []
        var closedStrains: [Double] = []
        var dailyLoads: [Double] = []
        var eligibleHistory: [(day: LocalDate, medians: [Double])] = []
        var sleepResults: [SleepResult] = []

        for (idx, cycle) in cycles.enumerated() {
            let isOpen = cycle.end == nil
            let range = cycle.range(now: input.now)
            let date = cycle.date
            let prev = results.last
            let recentRHR = input.vitals.filter { $0.date <= date && $0.date > date.adding(days: -7) }.compactMap(\.restingHR)
            let restingRef = Stats.mean(recentRHR) ?? 60
            let zones = StrainCalculator.zones(hrMax: hrMax, restingRef: restingRef)

            // Sueño que inicia el ciclo.
            let session = cycle.sleepSessionID.flatMap { id in mainSleeps.first { $0.id == id } }
            var sleepResult: SleepResult?
            if let session {
                let prevNaps = prev.map { $0.naps.reduce(0) { $0 + $1.minutesAsleep } } ?? 0
                let mean28 = Stats.mean(Array(closedStrains.suffix(28)))
                let need = SleepCalculator.need(base: SleepCalculator.baseNeed(profile: profile, date: date, params: p),
                                                previousCycleStrain: prev?.strain.strain, strainMean28: closedStrains.count >= 7 ? mean28 : nil,
                                                currentDebt: debt, napMinutes: prevNaps, params: p)
                let sri = SleepCalculator.sri(asleepMinutes: asleepMinutes, coveredDays: Array(sleepDays), until: date,
                                              utcOffset: session.utcOffsetSeconds)
                debt = SleepCalculator.debt(previous: debt, needWithoutDebt: need.withoutDebtMin, asleep: session.minutesAsleep, params: p)
                sleepResult = SleepCalculator.evaluate(session: session, need: need, debt: debt, consistency: sri, params: p)
                if let r = sleepResult { sleepResults.append(r) }
            }

            // Recuperación.
            let v = vitalsByDate[date]
            let night = session != nil ? nightByDate[date] : nil
            var recovery: RecoveryResult
            if let session, let v {
                let rmssd = Baselines.nightlyRMSSD(vitals: v, deepMinutes: session.minutes(in: .deep), params: p)
                let input = RecoveryInput(date: date, rmssd: rmssd, restingHR: v.restingHR, sleepSufficiency: sleepResult?.sufficiency,
                                          respiratoryRate: v.respiratoryRate, skinTemp: v.skinTempC, spo2: v.spo2Avg,
                                          nightCoverage: Validity.nightCoverage(sleep: session, hr: hr), minutesAsleep: session.minutesAsleep)
                recovery = RecoveryCalculator.compute(input, nights: nights, history: zHistory, params: p)
                if recovery.status == .ok {
                    let z = { (k: RecoveryComponent.Kind) in recovery.components.first { $0.kind == k }?.z ?? 0 }
                    zHistory.append(RecoveryHistoryPoint(date: date, zHRV: z(.hrv), zRHR: z(.restingHR), zSleep: z(.sleep)))
                }
            } else if session == nil {
                let reason = isOpen ? CycleMetrics.waitingReason : (cycle.isFallback ? "No se detectó sueño principal" : "Sin sueño")
                recovery = .insufficient(reason, nights: nights.filter { $0.valid && $0.date < date }.count)
            } else {
                recovery = .insufficient(isOpen ? "Aún no han llegado los datos de la noche" : "No llegaron los datos de la noche",
                                         nights: nights.filter { $0.valid && $0.date < date }.count)
            }

            // Actividades del ciclo y su carga.
            let cycleActivities = fused.filter { range.contains($0.start) }
            var activityMetrics: [ActivityMetrics] = []
            var extraLoad = 0.0
            for a in cycleActivities {
                let minutes = minutesIn(a.range, hr: hr)
                let s = StrainCalculator.compute(minutes: minutes, zones: zones, sex: profile.sex, params: p)
                if a.kind.isStrength {
                    extraLoad += StrainCalculator.strengthExtraLoad(cardioLoad: s.loadRaw, rpe: a.rpe, minutes: a.durationMinutes, params: p)
                }
                activityMetrics.append(ActivityMetrics(activity: a, strain: s))
            }

            // Carga del ciclo.
            let awake = range.subtracting(sleepRanges.filter { $0.intersects(range) })
            let awakeHours = awake.reduce(0) { $0 + $1.duration } / 3600
            // Por corto que sea el día, se piden al menos 3 h de pulso (el 60 % de 5): un rato suelto entre dos sueños no es un día.
            let strain = StrainCalculator.compute(minutes: minutesIn(range, hr: hr), zones: zones, sex: profile.sex, params: p, awake: awake,
                                                  expectedHours: isOpen ? nil : max(awakeHours, 5), extraLoad: extraLoad)
            let mode = input.strainModes[date] ?? .maintain
            let target = StrainCalculator.target(recovery: recovery.score, recentStrains: closedStrains, mode: mode, params: p)

            // Estrés (ventanas de la vigilia del ciclo).
            let windows = StressCalculator.eligibleWindows(range: range, hr: hr, steps: steps, sleep: sleepRanges,
                                                           workouts: workoutRanges, params: p)
            let recentMedians = eligibleHistory.filter { date.days(since: $0.day) <= p.stress.baselineDays && $0.day < date }
                .flatMap(\.medians)
            let calm = StressCalculator.calmHR(eligibleMedians: recentMedians, params: p)
            let stress = StressCalculator.day(windows: windows, calmHR: calm, hrMax: hrMax, restingRef: restingRef, params: p)
            eligibleHistory.append((date, windows.compactMap(\.median)))

            // Monitor de salud.
            let health = night.flatMap { HealthMonitor.check(date: date, tonight: $0, nights: nights, params: p) }

            // Totales del día (ALG-FUS-04). Si no ha llegado nada, ninguno: «0 pasos» parecería un dato.
            let dayTotals = input.dailyFitbitTotals[date]
            let sums = Fusion.dailyTotals(date: date, fitbitSteps: dayTotals?.steps, fitbitDistanceM: dayTotals?.distanceM,
                                          fitbitCaloriesKcal: dayTotals?.caloriesKcal, fitbitMinutes: fitbitMinutes,
                                          fitbitHR: fitbitHR, activities: cycleActivities, params: p)
            let totals = sums.steps == 0 && strain.validHours == 0 && activityMetrics.isEmpty ? nil : sums

            let cycleNaps = naps.filter { range.contains($0.start) }
            results.append(CycleMetrics(cycle: cycle, sleepSession: session, sleep: sleepResult, naps: cycleNaps, vitals: v,
                                        night: night, recovery: recovery, strain: strain, target: target, strainMode: mode,
                                        stress: stress, health: health, activities: activityMetrics, totals: totals,
                                        zones: zones, isOpen: isOpen))
            if !isOpen, results[results.count - 1].hasLoadData {
                closedStrains.append(strain.strain)
                dailyLoads.append(strain.loadRaw)
            }
            _ = idx
        }

        // Carga aguda y crónica (ALG-CAR-04).
        let acute = StrainCalculator.ewma(dailyLoads, days: p.strain.ewmaAcuteDays)
        let chronic = dailyLoads.count >= 28 ? StrainCalculator.ewma(dailyLoads, days: p.strain.ewmaChronicDays) : nil

        // Impacto de hábitos (ALG-DIA-01).
        let recoveryByDate = Dictionary(results.compactMap { r in r.recovery.score.map { (r.date, Double($0)) } }, uniquingKeysWith: { a, _ in a })
        // La de un día sin pulso no se sabe: cuenta como un día normal, no como uno de descanso.
        let strainByDate = Dictionary(results.compactMap { r in r.shownStrain.map { (r.date, $0) } }, uniquingKeysWith: { a, _ in a })
        let usualStrain = Stats.mean(closedStrains) ?? 0
        var impacts: [HabitImpact] = []
        let byQuestion = Dictionary(grouping: input.journal.filter { $0.yes != nil }, by: \.questionKey)
        for (key, answers) in byQuestion {
            let days: [HabitDay] = answers.compactMap { a in
                guard let next = recoveryByDate[a.date.adding(days: 1)], today.days(since: a.date) <= 180 else { return nil }
                return HabitDay(date: a.date, habit: a.yes ?? false, strain: strainByDate[a.date] ?? usualStrain, nextDayRecovery: next)
            }
            impacts.append(HabitImpactCalculator.impact(questionKey: key, days: days))
        }

        // VO₂ máx. principal y edad fisiológica.
        let primaryVO2 = Fusion.primaryVO2(input.vo2max, today: today, params: p)
        let estimatedVO2 = estimatedVO2(input: input, results: results, today: today)
        let physio = physioAge(input: input, results: results, today: today, fused: fused, estimatedVO2: estimatedVO2)

        // Necesidad de sueño para esta noche.
        var tonight: SleepNeedBreakdown?
        if let cur = results.last {
            let mean28 = closedStrains.count >= 7 ? Stats.mean(Array(closedStrains.suffix(28))) : nil
            tonight = SleepCalculator.need(base: SleepCalculator.baseNeed(profile: profile, date: today, params: p),
                                           previousCycleStrain: cur.strain.strain, strainMean28: mean28, currentDebt: debt,
                                           napMinutes: cur.naps.reduce(0) { $0 + $1.minutesAsleep }, params: p)
        }
        let last30 = sleepResults.suffix(30)
        return MetricsOutput(algorithmVersion: AlgorithmParams.currentVersion, cycles: results, fusedHR: fusedHR,
                             fusedActivities: fused, nights: nights, hrMax: hrMax, observedHRMax: StrainCalculator.observedHRMax(peaks: peaks),
                             observedHRPeaks: Array(peaks.prefix(2)),
                             acuteLoad: acute, chronicLoad: chronic, habitImpacts: impacts.sorted { $0.questionKey < $1.questionKey },
                             physioAge: physio, primaryVO2: primaryVO2, estimatedVO2: estimatedVO2,
                             agreementSummary: Fusion.agreementSummary(fused, params: p), tonightNeed: tonight,
                             usualEfficiency: Stats.median(last30.map(\.efficiency)),
                             usualLatency: Stats.median(last30.compactMap(\.latencyMin)))
    }

    static func minutesIn(_ range: TimeRange, hr: [Int: Double]) -> [HRMinute] {
        var out: [HRMinute] = []
        var m = range.start.minuteEpoch
        while TimeInterval(m) < range.end.timeIntervalSince1970 {
            if let v = hr[m] { out.append(HRMinute(minute: m, bpmAvg: v, source: .googleHealth)) }
            m += 60
        }
        return out
    }

    /// ALG-EDA-02: sin VO₂ máx. del Apple Watch ni de Google en la ventana, se estima con el perfil y la FC en reposo de 30 días.
    static func estimatedVO2(input: MetricsInput, results: [CycleMetrics], today: LocalDate) -> Double? {
        let p = input.params
        guard Fusion.vo2SourceForPhysioAge(input.vo2max, today: today, windowDays: p.physioAge.windowDays) == nil else { return nil }
        let profile = input.profile
        guard let age = profile.age(on: today), let waist = profile.waistCm, let q = profile.activityQuestionnaire else { return nil }
        let rhr = Stats.mean(input.vitals.filter { today.days(since: $0.date) < 30 && $0.date <= today }.compactMap(\.restingHR))
        guard let rhr else { return nil }
        return NonExerciseVO2.estimate(age: age, sex: profile.sex, waistCm: waist, restingHR: rhr, activityIndex: q.index)
    }

    static func physioAge(input: MetricsInput, results: [CycleMetrics], today: LocalDate, fused: [FusedActivity],
                          estimatedVO2: Double? = nil) -> PhysioAgeResult? {
        let p = input.params
        guard let age = input.profile.age(on: today) else { return nil }
        let window = results.filter { today.days(since: $0.date) < p.physioAge.windowDays && !$0.isOpen }
        // Con pulso de buena parte del día y con sueño: 21 en el último mes para dar una cifra, y 90 en toda la ventana para darla por buena.
        let valid = window.filter { $0.strain.confidence >= .medium && $0.sleep != nil }
        let validDays = valid.filter { today.days(since: $0.date) <= 31 }.count
        let weeks = max(1, Double(window.count) / 7)
        // Los minutos en zonas, por semana con la pulsera puesta: un día a medias ni cuenta como día ni suma los suyos.
        let worn = window.filter(\.hasLoadData), weeksWorn = max(1, Double(worn.count) / 7)
        let vo2Source = Fusion.vo2SourceForPhysioAge(input.vo2max, today: today, windowDays: p.physioAge.windowDays)
        let vo2Values = input.vo2max.filter { $0.source == vo2Source && today.days(since: $0.date) < p.physioAge.windowDays }.map(\.value)
        let moderate = worn.reduce(0) { $0 + $1.strain.zoneMinutes[1] + $1.strain.zoneMinutes[2] + $1.strain.zoneMinutes[3] }
        let vigorous = worn.reduce(0) { $0 + $1.strain.zoneMinutes[4] + $1.strain.zoneMinutes[5] }
        let strength = fused.filter { $0.kind.isStrength && today.days(since: LocalDate($0.start, utcOffsetSeconds: $0.primary.utcOffsetSeconds)) < p.physioAge.windowDays }
            .reduce(0) { $0 + $1.durationMinutes }
        let inputs = PhysioAgeInputs(
            chronologicalAge: age, sex: input.profile.sex, vo2max: Stats.mean(vo2Values) ?? estimatedVO2, vo2maxSource: vo2Source,
            stepsPerDay: Stats.mean(window.filter { !$0.isPartial }.compactMap { $0.totals.map { Double($0.steps) } }.filter { $0 > 0 }),
            restingHR: Stats.mean(window.compactMap { $0.vitals?.restingHR }),
            moderateMinPerWeek: window.isEmpty ? nil : Double(moderate) / weeksWorn,
            vigorousMinPerWeek: window.isEmpty ? nil : Double(vigorous) / weeksWorn,
            strengthMinPerWeek: strength > 0 ? strength / weeks : nil,
            sleepHours: Stats.mean(window.compactMap { $0.sleep.map { $0.asleepMin / 60 } }),
            sri: Stats.mean(window.compactMap { $0.sleep?.consistency }),
            validDays: validDays, validDaysInWindow: valid.count, vo2maxEstimated: vo2Values.isEmpty && estimatedVO2 != nil)
        return PhysioAgeCalculator.estimate(inputs, params: p)
    }
}

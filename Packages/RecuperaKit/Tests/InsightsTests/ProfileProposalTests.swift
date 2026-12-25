import Foundation
import Testing
import MetricsKit
@testable import Insights

@Suite struct ProfileProposalTests {
    let today = LocalDate(year: 2026, month: 12, day: 24)

    func peaks(_ a: Double, _ b: Double, source: DataSourceKind = .appleHealth) -> [HRPeak] {
        [HRPeak(date: LocalDate(year: 2026, month: 12, day: 3), bpm: a, source: .appleHealth),
         HRPeak(date: LocalDate(year: 2026, month: 11, day: 12), bpm: b, source: source)]
    }

    /// Con 35 años la fórmula da 183. Se propone la que se ha alcanzado dos veces, no la más alta.
    @Test func proposesTheMaximumReachedTwice() throws {
        let profile = UserProfile(birthDate: LocalDate(year: 1991, month: 12, day: 24))
        let p = try #require(HRMaxProposal.make(peaks: peaks(195.4, 192.6), profile: profile, dismissed: nil, today: today))
        #expect(p.bpm == 193 && p.title == "Tu pulso ha llegado a 193 lpm")
        #expect(p.message.contains("el 3 de diciembre (195) y el 12 de noviembre (193), con el Apple Watch"))
        #expect(p.message.contains("por tu edad se cuenta con 183"))
        let two = try #require(HRMaxProposal.make(peaks: peaks(195, 193, source: .googleHealth), profile: profile, dismissed: nil, today: today))
        #expect(two.message.contains("(195, con el Apple Watch) y el 12 de noviembre (193, con la Fitbit)"))
        // Si ya la usas, si no la superas o si dijiste que no, silencio; si después subes 2 lpm más, vuelve.
        var using = profile
        using.observedHRMaxConfirmed = 193
        #expect(HRMaxProposal.make(peaks: peaks(195.4, 192.6), profile: using, dismissed: nil, today: today) == nil)
        #expect(HRMaxProposal.make(peaks: peaks(190, 180), profile: profile, dismissed: nil, today: today) == nil)
        #expect(HRMaxProposal.make(peaks: Array(peaks(195, 193).prefix(1)), profile: profile, dismissed: nil, today: today) == nil)
        #expect(HRMaxProposal.make(peaks: peaks(195.4, 192.6), profile: profile, dismissed: 193, today: today) == nil)
        #expect(HRMaxProposal.make(peaks: peaks(197, 195.2), profile: profile, dismissed: 193, today: today)?.bpm == 195)
        #expect(HRMaxProposal.make(peaks: peaks(197, 195.2), profile: using, dismissed: nil, today: today)?.bpm == 195)
        var manual = profile
        manual.hrMaxOverride = 188
        #expect(HRMaxProposal.make(peaks: peaks(195.4, 192.6), profile: manual, dismissed: nil, today: today)?.message
            .contains("el máximo que pusiste es 188") == true)
    }

    @Test func saysWhereTheMaximumComesFrom() {
        var p = UserProfile()
        #expect(HRMaxProposal.origin(profile: p, on: today).hasPrefix("184 lpm, la media a los 35 años"))
        p.birthDate = LocalDate(year: 1981, month: 12, day: 24)
        #expect(HRMaxProposal.origin(profile: p, on: today).hasPrefix("177 lpm, calculada con tu edad"))
        p.observedHRMaxConfirmed = 186
        #expect(HRMaxProposal.origin(profile: p, on: today) == "186 lpm: la has alcanzado en dos entrenos")
        p.hrMaxOverride = 190
        #expect(HRMaxProposal.origin(profile: p, on: today) == "190 lpm: la que has puesto tú")
    }

    /// `weeks` semanas con `workday` minutos entre semana y `weekend` los sábados y domingos.
    func cycles(weeks: Int, workday: Double, weekend: Double) -> [CycleMetrics] {
        let input = SyntheticData.generate(days: weeks * 7, endingAt: today.startDate(utcOffsetSeconds: 3600).addingTimeInterval(20 * 3600))
        var out = MetricsEngine.run(input).cycles
        for i in out.indices {
            let minutes = out[i].date.isoWeekday >= 6 ? weekend : workday
            out[i].naps = []
            out[i].sleep?.asleepMin = minutes
        }
        return out
    }

    @Test func proposesTheHoursYouSleepOnWeekends() throws {
        let c = cycles(weeks: 8, workday: 390, weekend: 425)
        let p = try #require(SleepBaseProposal.make(cycles: c, profile: UserProfile(), dismissed: nil, today: today))
        #expect(p.minutes == 450 && p.title == "Puede que necesites 7\u{00A0}h\u{00A0}30\u{00A0}min")
        #expect(p.message.contains("7\u{00A0}h\u{00A0}5\u{00A0}min") && p.message.contains("las 8\u{00A0}h que se recomiendan"))
        // Dormir más los fines de semana sube la cifra, sin pasar de 9 h 30.
        #expect(SleepBaseProposal.make(cycles: cycles(weeks: 8, workday: 390, weekend: 560), profile: UserProfile(), dismissed: nil, today: today)?
            .minutes == 525)
        #expect(SleepBaseProposal.make(cycles: cycles(weeks: 8, workday: 390, weekend: 900), profile: UserProfile(), dismissed: nil, today: today)?
            .minutes == 570)
        // Con pocas noches, con la misma cifra o si ya dijiste que no, silencio.
        #expect(SleepBaseProposal.make(cycles: cycles(weeks: 3, workday: 390, weekend: 425), profile: UserProfile(), dismissed: nil, today: today) == nil)
        #expect(SleepBaseProposal.make(cycles: cycles(weeks: 8, workday: 390, weekend: 480), profile: UserProfile(), dismissed: nil, today: today) == nil)
        #expect(SleepBaseProposal.make(cycles: c, profile: UserProfile(sleepBaseOverrideMin: 450), dismissed: nil, today: today) == nil)
        #expect(SleepBaseProposal.make(cycles: c, profile: UserProfile(), dismissed: 450, today: today) == nil)
        // Aceptadas 7 h 30, un cuarto de hora más tampoco es para preguntar otra vez; más de media hora, sí.
        let mine = UserProfile(sleepBaseOverrideMin: 450)
        let later = cycles(weeks: 8, workday: 390, weekend: 450)
        #expect(SleepBaseProposal.make(cycles: later, profile: mine, dismissed: nil, today: today)?.minutes == 465)
        #expect(SleepBaseProposal.make(cycles: later, profile: mine, dismissed: 450, today: today) == nil)
        #expect(SleepBaseProposal.make(cycles: cycles(weeks: 8, workday: 390, weekend: 560), profile: mine, dismissed: 450, today: today)?.minutes == 525)
    }

    /// Con menos horas de base, menos deuda y una hora de acostarse más tarde.
    @Test func yourHoursChangeNeedAndBedtime() throws {
        var input = SyntheticData.generate(days: 40, endingAt: today.startDate(utcOffsetSeconds: 3600).addingTimeInterval(20 * 3600))
        let before = MetricsEngine.run(input)
        input.profile.sleepBaseOverrideMin = 420
        let after = MetricsEngine.run(input)
        let a = try #require(before.tonightNeed), b = try #require(after.tonightNeed)
        #expect(b.baseMin == 420 && b.totalMin <= a.totalMin - 60)
        #expect(try #require(after.current?.sleep).debtMin <= #require(before.current?.sleep).debtMin)
        let now = input.now
        let early = try #require(before.bedtimePlan(profile: input.profile, goal: .peak, now: now))
        let late = try #require(after.bedtimePlan(profile: input.profile, goal: .peak, now: now))
        #expect(late.minutes > early.minutes)
    }
}

/// TestFlight deja de abrir una versión a los 90 días: se avisa las dos últimas semanas.
@Suite struct BuildExpiryTests {
    @Test func warnsTheLastTwoWeeks() throws {
        // Fuera de TestFlight no hay fecha, y no caduca.
        #expect(BuildExpiry(builtOn: nil) == nil && BuildExpiry(builtOn: "") == nil && BuildExpiry(builtOn: "$(RECUPERA_BUILT_ON)") == nil)
        #expect(BuildExpiry.current == nil)
        let e = try #require(BuildExpiry(builtOn: "2026-12-24"))
        #expect(e.lastDay == LocalDate(year: 2027, month: 3, day: 23))
        #expect(e.notice(today: LocalDate(year: 2027, month: 3, day: 8)) == nil)
        let first = try #require(e.notice(today: LocalDate(year: 2027, month: 3, day: 9)))
        #expect(first.title == "Esta versión se abre hasta el 23 de marzo" && first.message.contains("No borres la app"))
        #expect(e.notice(today: e.lastDay)?.title == "Esta versión deja de abrirse hoy")
    }
}

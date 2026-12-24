import Foundation
import Testing
@testable import MetricsKit
@testable import Store

@Suite struct StoreTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func settingsDefaultsAndMerge() throws {
        let db = try AppDatabase.inMemory()
        var s = try db.settings()
        #expect(s.coachModel["anthropic"] == "claude-opus-5-5")
        s.coachEnabled = true
        try db.saveSettings(s)
        #expect(try db.settings().coachEnabled)
        // Un JSON antiguo, sin las claves nuevas y con otras que ya no existen, sigue decodificando con los valores por defecto.
        try db.writer.write { try $0.execute(sql: "UPDATE app_state SET json = '{\"coachEnabled\":true,\"units\":\"imperial\",\"eveningAnalysis\":true}' WHERE key = 'settings'") }
        let merged = try db.settings()
        #expect(merged.coachEnabled && merged.theme == .dark && merged.coachDailyLimit == 20)
    }

    @Test func journalRangesAndExport() throws {
        let db = try AppDatabase.inMemory()
        let d1 = LocalDate(year: 2026, month: 9, day: 27), d2 = LocalDate(year: 2026, month: 9, day: 28)
        try db.saveJournalAnswer(JournalAnswer(date: d1, questionKey: "alcohol", yes: true))
        try db.saveJournalAnswer(JournalAnswer(date: d2, questionKey: "alcohol", yes: false))
        try db.saveJournalAnswer(JournalAnswer(date: d2, questionKey: "note"), note: "Día largo")
        #expect(try db.journalAnswers(from: d1, to: d2).map(\.yes) == [true, false])
        #expect(try db.journalAnswers(from: d2, to: d2).count == 1)
        #expect(try db.journalNotes(from: d1, to: d2) == ["2026-09-28": "Día largo"])
        try db.addCoachSpend(day: "2026-09-28", questions: 1, costUSD: 0.05)
        try db.addCoachSpend(day: "2026-09-28", questions: 1, costUSD: 0.02)
        let spend = try db.coachSpend(fromDay: "2026-09-01")
        #expect(spend.questions == 2 && abs(spend.costUSD - 0.07) < 1e-9)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recupera-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try db.upsertHRMinutes([HRMinute(minute: 1_790_000_040, bpmAvg: 61.5, samples: 3, source: .googleHealth)])
        try db.export(to: folder)
        #expect(try String(contentsOf: folder.appendingPathComponent("journal_answer.json"), encoding: .utf8).contains("Día largo"))
        let pulse = try String(contentsOf: folder.appendingPathComponent("hr_minute.csv"), encoding: .utf8)
        #expect(pulse == "source,minute,bpm_avg,bpm_min,bpm_max,samples\ngoogle_health,1790000040,61.5,,,3\n")
    }

    /// Una fila en cada tabla de la base de datos: ninguna se queda sin exportar ni sin borrar, tampoco las que se añadan.
    @Test func everyTableIsExportedAndWiped() throws {
        let db = try AppDatabase.inMemory()
        let tables = try db.writer.write { db -> [String] in
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            let tables = try AppDatabase.tables(db)
            for t in tables {
                let values = try db.columns(in: t).map { $0.type == "TEXT" ? "'a, \"b\"'" : $0.type == "BLOB" ? "x'01'" : "1" }
                try db.execute(sql: "INSERT INTO \(t) VALUES (\(values.joined(separator: ",")))")
            }
            return tables
        }
        #expect(tables.count >= 32 && tables.contains("day_extras"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recupera-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try db.export(to: folder)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let exported = Set(files.map { ($0 as NSString).deletingPathExtension })
        #expect(exported == Set(tables).subtracting(["hk_anchor", "sync_state", "segment_scan"]))
        #expect(files.filter { $0.hasSuffix(".csv") }.count == 5)
        let hr = try String(contentsOf: folder.appendingPathComponent("hr_minute.csv"), encoding: .utf8)
        #expect(hr.split(separator: "\n").last == "\"a, \"\"b\"\"\",1,1.0,1.0,1.0,1")

        try db.wipeAll()
        for t in tables {
            let left = try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(t)") }
            #expect(left == 0, "\(t)")
        }
    }

    @Test func idempotentIngestion() throws {
        let db = try AppDatabase.inMemory()
        let mins = (0..<10).map { HRMinute(minute: 1_790_000_000 + $0 * 60, bpmAvg: 60, source: .googleHealth) }
        for _ in 0..<3 { try db.upsertHRMinutes(mins) }
        let count = try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM hr_minute") }
        #expect(count == 10)
    }

    @Test func vitalsMergePartialFields() throws {
        let db = try AppDatabase.inMemory()
        let d = LocalDate(year: 2026, month: 9, day: 28)
        try db.mergeVitals([NightlyVitals(date: d, restingHR: 52)])
        try db.mergeVitals([NightlyVitals(date: d, hrvRmssdAvg: 48)])
        let input = try db.metricsInput(now: d.adding(days: 1).startDate(utcOffsetSeconds: 0), utcOffsetSeconds: 0)
        #expect(input.vitals.first?.restingHR == 52 && input.vitals.first?.hrvRmssdAvg == 48)
    }

    @Test func engineRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        let synthetic = SyntheticData.generate(days: 25, endingAt: now, utcOffsetSeconds: 7200)
        try db.saveProfile(synthetic.profile)
        try db.upsertSleepSessions(synthetic.sleepSessions)
        try db.mergeVitals(synthetic.vitals)
        try db.upsertHRMinutes(synthetic.hrFitbit + synthetic.hrWatch)
        try db.upsertActivityMinutes(synthetic.fitbitMinutes)
        try db.upsertActivities(synthetic.activities)
        try db.upsertDailyTotals(synthetic.dailyFitbitTotals, source: .googleHealth)
        try db.upsertVO2(synthetic.vo2max)
        let input = try db.metricsInput(now: now, utcOffsetSeconds: 7200)
        #expect(input.sleepSessions.count == synthetic.sleepSessions.count)
        #expect(input.activities.count == synthetic.activities.count)
        let out = MetricsEngine.run(input)
        let direct = MetricsEngine.run(synthetic)
        #expect(out.cycles.map(\.recovery.score) == direct.cycles.map(\.recovery.score))
        try db.saveMetrics(out, computedAt: now)
        let cycles = try db.recentCycles(limit: 100)
        #expect(cycles.count == out.cycles.count)
        #expect(cycles.last == out.cycles.last)
        #expect(try db.engineSummary()?.algorithmVersion == "0.1.0")
        // El pulso de un día, leído de la base de datos: el mismo que el del motor.
        for c in out.cycles.suffix(4) {
            let r = c.cycle.range(now: now)
            let expected = out.fusedHR.filter { $0.minute >= Int(r.start.timeIntervalSince1970) && $0.minute < Int(r.end.timeIntervalSince1970) }
            #expect(try db.fusedHeartRate(of: c, now: now) == expected && !expected.isEmpty)
        }
        #expect(try db.activities().count == out.cycles.flatMap(\.activities).count)
        // Al abrir la app se enseña esto mientras se recalcula: tiene que ser lo mismo, salvo la FC minuto a minuto.
        let last = try #require(try db.lastOutput())
        #expect(last.cycles == out.cycles && last.tonightNeed == out.tonightNeed && last.physioAge == out.physioAge && last.hrMax == out.hrMax)
        #expect(last.acuteLoad == out.acuteLoad && last.habitImpacts == out.habitImpacts && last.usualLatency == out.usualLatency)
        #expect(last.fusedActivities == out.cycles.flatMap(\.activities).map(\.activity) && last.fusedHR.isEmpty)
        #expect(try AppDatabase.inMemory().lastOutput() == nil)
    }

    /// Cuándo llegó cada noche: la primera vez que se guarda, aunque luego se vuelva a leer.
    @Test func aNightKeepsWhenItArrived() throws {
        let db = try AppDatabase.inMemory()
        var night = SleepSession(id: "n", start: now.addingTimeInterval(-9 * 3600), end: now.addingTimeInterval(-3600), utcOffsetSeconds: 0)
        try db.upsertSleepSessions([night], now: now)
        night.end = now.addingTimeInterval(-1800)
        try db.upsertSleepSessions([night], now: now.addingTimeInterval(7200))
        let read = try #require(try db.metricsInput(now: now, utcOffsetSeconds: 0).sleepSessions.first)
        #expect(read.arrivedAt == now && read.end == night.end)
        // Las que ya estaban antes de apuntarlo no lo llevan.
        try db.writer.write { try $0.execute(sql: "UPDATE sleep_session SET arrived_ts = NULL") }
        #expect(try db.metricsInput(now: now, utcOffsetSeconds: 0).sleepSessions.first?.arrivedAt == nil)
    }

    @Test func annotationsSurviveResync() throws {
        let db = try AppDatabase.inMemory()
        let a = ActivitySession(source: .appleHealth, sourceRecordID: "W1", kind: .running, start: now.addingTimeInterval(-3600),
                                end: now.addingTimeInterval(-600), utcOffsetSeconds: 0)
        try db.upsertActivities([a])
        try db.saveAnnotation(ActivityAnnotation(activityID: a.id, rpe: 7, notes: "Series"))
        try db.upsertActivities([a])
        let input = try db.metricsInput(now: now, utcOffsetSeconds: 0)
        #expect(input.activities.first?.rpe == 7)
        #expect(input.activities.first?.notes == "Series")
    }

    @Test func coachThreadsAndUsage() throws {
        let db = try AppDatabase.inMemory()
        let t = CoachThread(title: "Hola", provider: "anthropic", model: "claude-opus-5-5")
        try db.saveThread(t)
        try db.appendMessage(CoachMessageRecord(threadID: t.id, role: "user", model: nil, contentJSON: "[]", displayText: "¿Qué tal?"))
        try db.appendMessage(CoachMessageRecord(threadID: t.id, role: "assistant", model: "claude-opus-5-5", contentJSON: "[]",
                                                displayText: "Bien", costUSD: 0.09))
        #expect(try db.messages(threadID: t.id).count == 2)
        let usage = try db.coachUsage(since: .distantPast)
        #expect(usage.questions == 1 && abs(usage.costUSD - 0.09) < 1e-9)
        try db.deleteThread(id: t.id)
        #expect(try db.threads().isEmpty)
    }

    @Test func wipeAllRemovesEverything() throws {
        let db = try AppDatabase.inMemory()
        try db.saveSettings(AppSettings())
        try db.upsertHRMinutes([HRMinute(minute: 60, bpmAvg: 60, source: .googleHealth)])
        try db.wipeAll()
        let n = try db.writer.read { try Int.fetchOne($0, sql: "SELECT (SELECT COUNT(*) FROM hr_minute) + (SELECT COUNT(*) FROM app_state)") }
        #expect(n == 0)
    }

    @Test func strengthSessionsAndManualActivities() throws {
        let db = try AppDatabase.inMemory()
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let gym = ActivitySession(source: .manual, sourceRecordID: "gym-1", kind: .strength, start: start, end: start.addingTimeInterval(3600),
                                  utcOffsetSeconds: 7200, isManual: true, rpe: 7)
        try db.saveManualActivity(gym, strengthSets: [StrengthSet(exercise: "Sentadilla", reps: 5, weightKg: 100)])
        let older = ActivitySession(source: .manual, sourceRecordID: "gym-0", kind: .strength, start: start.addingTimeInterval(-86_400 * 3),
                                    end: start.addingTimeInterval(-86_400 * 3 + 2400), utcOffsetSeconds: 7200, isManual: true)
        try db.saveManualActivity(older, strengthSets: [StrengthSet(exercise: "Sentadilla", reps: 5, weightKg: 95)])
        // Una anotación sin series no cuenta.
        try db.saveAnnotation(ActivityAnnotation(activityID: "apple_health:x", rpe: 5))

        let all = try db.strengthSessions()
        #expect(all.map(\.activityID) == ["manual:gym-0", "manual:gym-1"])
        #expect(try db.strengthSessions(before: start).map(\.activityID) == ["manual:gym-0"])
        // La RPE de la actividad se conserva y las series viven en la anotación.
        let input = try db.metricsInput(now: start.addingTimeInterval(7200), utcOffsetSeconds: 7200)
        #expect(input.activities.first { $0.id == "manual:gym-1" }?.rpe == 7)

        try db.deleteManualActivity(id: "manual:gym-1")
        #expect(try db.strengthSessions().map(\.activityID) == ["manual:gym-0"])
        #expect(try db.annotation(for: "manual:gym-1") == nil)
    }

    @Test func reportsByPeriod() throws {
        let db = try AppDatabase.inMemory()
        try db.saveReport(id: "ai_morning:2026-09-29", type: "ai_morning", periodStart: "2026-09-29", json: "{\"a\":1}")
        try db.saveReport(id: "ai_morning:2026-09-29", type: "ai_morning", periodStart: "2026-09-29", json: "{\"a\":2}")
        #expect(try db.report(type: "ai_morning", periodStart: "2026-09-29") == "{\"a\":2}")
        #expect(try db.report(type: "ai_weekly", periodStart: "2026-09-29") == nil)
        #expect(try db.reports(type: "ai_morning").count == 1)
    }
}

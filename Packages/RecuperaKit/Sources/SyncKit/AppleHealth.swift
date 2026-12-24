import Foundation
import MetricsKit
import Store

/// Lo que llega de Salud (Apple Watch) en una importación incremental (doc. 16 §6).
public struct AppleHealthImport: Sendable {
    public var workouts: [ActivitySession]
    public var deletedWorkoutIDs: [String]
    public var workoutHeartRate: [String: [HRSample]]     // muestras por entrenamiento (id de origen)
    public var heartRateMinutes: [HRMinute]                // FC del Watch agregada por minuto
    public var routes: [String: [RoutePoint]]
    public var metricSamples: [String: [MetricSample]]
    /// Pausas, vueltas, segmentos, intervalos y meteo de cada entreno (id de origen).
    public var details: [String: ActivityDetail]
    public var vo2max: [VO2MaxValue]
    public var earliestAuthorized: Date?
    /// Hasta dónde se ha leído. Se guarda después de guardar lo leído: si iOS corta la app en medio, la próxima vez vuelve a llegar.
    public var anchors: [String: Data]

    public init(workouts: [ActivitySession] = [], deletedWorkoutIDs: [String] = [], workoutHeartRate: [String: [HRSample]] = [:],
                heartRateMinutes: [HRMinute] = [], routes: [String: [RoutePoint]] = [:], metricSamples: [String: [MetricSample]] = [:],
                details: [String: ActivityDetail] = [:], vo2max: [VO2MaxValue] = [], earliestAuthorized: Date? = nil,
                anchors: [String: Data] = [:]) {
        self.workouts = workouts
        self.deletedWorkoutIDs = deletedWorkoutIDs
        self.workoutHeartRate = workoutHeartRate
        self.heartRateMinutes = heartRateMinutes
        self.routes = routes
        self.metricSamples = metricSamples
        self.details = details
        self.vo2max = vo2max
        self.earliestAuthorized = earliestAuthorized
        self.anchors = anchors
    }

    public var isEmpty: Bool { workouts.isEmpty && deletedWorkoutIDs.isEmpty && heartRateMinutes.isEmpty && vo2max.isEmpty }
}

/// Anclas de las consultas incrementales de HealthKit, guardadas en la BD. Quien lee de Salud solo las consulta.
public protocol AnchorStore: Sendable {
    func anchor(for sampleType: String) throws -> Data?
}

extension AppDatabase: AnchorStore {}

/// Implementación en la app (HealthKit); en los tests, un simulador.
public protocol AppleHealthProvider: Sendable {
    var isAvailable: Bool { get }
    func requestAuthorization() async throws
    /// Lee lo nuevo desde las anclas guardadas (o `backfillDays` si no hay ancla) y devuelve las siguientes.
    func importChanges(anchors: AnchorStore, backfillDays: Int) async throws -> AppleHealthImport
    /// Historial completo: entrenamientos (con su detalle) y VO₂ máx. que empiezan en [from, to), sin tocar las anclas.
    func importHistory(from: Date, to: Date) async throws -> AppleHealthImport
    /// Fecha del entrenamiento o VO₂ máx. más antiguo que hay en Salud (`nil` si no hay ninguno).
    func earliestSampleDate() async -> Date?
}

extension AppleHealthProvider {
    public func importHistory(from: Date, to: Date) async throws -> AppleHealthImport { AppleHealthImport() }
    public func earliestSampleDate() async -> Date? { nil }
}

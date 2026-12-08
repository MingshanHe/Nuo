import Foundation
import HealthKit
import NutritionCore

/// 与 Apple 健康同步：写入饮食热量、三大营养素和饮水，读取体重和运动消耗。
/// 来自 Apple 健康的数据只用于本 App 的记录和推荐，不用于广告。
final class HealthKitService {
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private let energyType = HKQuantityType(.dietaryEnergyConsumed)
    private let proteinType = HKQuantityType(.dietaryProtein)
    private let fatType = HKQuantityType(.dietaryFatTotal)
    private let carbsType = HKQuantityType(.dietaryCarbohydrates)
    private let waterType = HKQuantityType(.dietaryWater)
    private let bodyMassType = HKQuantityType(.bodyMass)
    private let activeEnergyType = HKQuantityType(.activeEnergyBurned)

    private var writeTypes: [HKQuantityType] { [energyType, proteinType, fatType, carbsType, waterType] }

    func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        let share: Set<HKSampleType> = [energyType, proteinType, fatType, carbsType, waterType]
        let read: Set<HKObjectType> = [bodyMassType, activeEnergyType]
        do {
            try await store.requestAuthorization(toShare: share, read: read)
            return true
        } catch {
            return false
        }
    }

    private func metadata(for recordID: UUID) -> [String: Any] {
        [HKMetadataKeyExternalUUID: recordID.uuidString]
    }

    private func sample(_ type: HKQuantityType, unit: HKUnit, value: Double, date: Date, recordID: UUID) -> HKQuantitySample? {
        guard value > 0 else { return nil }
        return HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value),
                                start: date, end: date, metadata: metadata(for: recordID))
    }

    /// 写入一餐；同一条记录再次写入时先删掉旧的。
    func save(mealID: UUID, date: Date, nutrients: Nutrients) async {
        guard isAvailable else { return }
        await deleteSamples(recordID: mealID)
        let samples = [
            sample(energyType, unit: .kilocalorie(), value: nutrients.kcal, date: date, recordID: mealID),
            sample(proteinType, unit: .gram(), value: nutrients.protein, date: date, recordID: mealID),
            sample(fatType, unit: .gram(), value: nutrients.fat, date: date, recordID: mealID),
            sample(carbsType, unit: .gram(), value: nutrients.carbs, date: date, recordID: mealID),
        ].compactMap { $0 }
        guard !samples.isEmpty else { return }
        try? await store.save(samples)
    }

    func save(water: WaterEntry) async {
        guard isAvailable else { return }
        var samples: [HKQuantitySample] = []
        if let s = sample(waterType, unit: .literUnit(with: .milli), value: Double(water.ml), date: water.date, recordID: water.id) {
            samples.append(s)
        }
        let n = water.nutrients
        if let s = sample(energyType, unit: .kilocalorie(), value: n.kcal, date: water.date, recordID: water.id) {
            samples.append(s)
        }
        if let s = sample(carbsType, unit: .gram(), value: n.carbs, date: water.date, recordID: water.id) {
            samples.append(s)
        }
        guard !samples.isEmpty else { return }
        try? await store.save(samples)
    }

    func deleteSamples(recordID: UUID) async {
        guard isAvailable else { return }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                                    allowedValues: [recordID.uuidString])
        for type in writeTypes {
            _ = try? await store.deleteObjects(of: type, predicate: predicate)
        }
    }

    /// 最近若干天的体重，按时间正序。
    func recentWeights(days: Int) async -> [(date: Date, kg: Double)] {
        guard isAvailable else { return [] }
        let start = Calendar.current.date(byAdding: .day, value: -days, to: Date())
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: bodyMassType, predicate: predicate, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: [sort]) { _, samples, _ in
                let unit = HKUnit.gramUnit(with: .kilo)
                let result = (samples as? [HKQuantitySample] ?? []).map {
                    (date: $0.startDate, kg: $0.quantity.doubleValue(for: unit))
                }
                continuation.resume(returning: result)
            }
            store.execute(query)
        }
    }

    /// 今天的运动消耗（千卡）；没有数据或没有授权时为空。
    func activeEnergyToday() async -> Double? {
        guard isAvailable else { return nil }
        let start = Calendar.current.startOfDay(for: Date())
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date(), options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: activeEnergyType, quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, statistics, _ in
                let value = statistics?.sumQuantity()?.doubleValue(for: .kilocalorie())
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }
}

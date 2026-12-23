//
//  HealthTool.swift
//  FoundationLab
//
//  Created by Rudrank Riyam on 6/17/25.
//

import Foundation
import FoundationModels
import FoundationModelsKit
import HealthKit

/// A tool for reading health data from HealthKit.
///
/// Use `HealthTool` for read-only access to various health metrics including
/// steps, heart rate, workouts, sleep, active energy, and walking/running distance.
///
/// The following data types are supported:
/// - `steps`: Daily step count
/// - `heartRate`: Heart rate measurements
/// - `workouts`: Workout sessions
/// - `sleep`: Time asleep per night, reported on the day the night ends
/// - `activeEnergy`: Active calories burned
/// - `distance`: Walking and running distance
///
/// ```swift
/// let session = LanguageModelSession(tools: [HealthTool()])
/// let response = try await session.respond(to: "How many steps did I take this week?")
/// ```
///
/// - Important: Requires HealthKit capability, `NSHealthShareUsageDescription` in Info.plist,
///   and user permission at runtime for each data type.
public struct HealthTool: Tool {

  /// The name of the tool, used for identification.
  public let name = "accessHealth"
  /// A brief description of the tool's functionality.
  public let description =
    "Read health data including steps, heart rate, workouts, sleep, and activity metrics"

  /// Arguments for health data operations.
  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    /// Type of health data: "steps", "heartRate", "workouts", "sleep", "activeEnergy", "distance"
    @Guide(
      description:
        "Type of health data: 'steps', 'heartRate', 'workouts', 'sleep', 'activeEnergy', or 'distance'"
    )
    public var dataType: String?

    /// First day of the data query (YYYY-MM-DD format)
    @Guide(description: "First day of the data query (YYYY-MM-DD format)")
    public var startDate: String?

    /// Last day of the data query, included (YYYY-MM-DD format). A night of sleep counts on the day it ends.
    @Guide(
      description:
        "Last day of the data query, included (YYYY-MM-DD format). A night of sleep counts on the day it ends"
    )
    public var endDate: String?

    public init(
      dataType: String? = nil,
      startDate: String? = nil,
      endDate: String? = nil
    ) {
      self.dataType = dataType
      self.startDate = startDate
      self.endDate = endDate
    }
  }

  private let healthStore = HKHealthStore()
  private var dateFormat: ToolDateFormat { ToolDateFormat() }

  public init() {}

  public func call(arguments: Arguments) async throws -> some PromptRepresentable {
    // Check if HealthKit is available
    guard HKHealthStore.isHealthDataAvailable() else {
      return createErrorOutput(error: HealthError.healthKitNotAvailable)
    }

    guard let dataType = arguments.dataType else {
      return createErrorOutput(error: HealthError.missingDataType)
    }

    let range: HealthDateRange
    do {
      range = try HealthDateRange(
        startDate: arguments.startDate, endDate: arguments.endDate, now: Date())
    } catch {
      return createErrorOutput(error: error)
    }

    switch dataType.lowercased() {
    case "steps":
      return await querySteps(range: range)
    case "heartrate":
      return await queryHeartRate(range: range)
    case "workouts":
      return await queryWorkouts(range: range)
    case "sleep":
      return await querySleep(range: range)
    case "activeenergy":
      return await queryActiveEnergy(range: range)
    case "distance":
      return await queryDistance(range: range)
    default:
      return createErrorOutput(error: HealthError.invalidDataType)
    }
  }

    private func querySteps(range: HealthDateRange) async -> GeneratedContent {
    guard let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) else {
      return createErrorOutput(error: HealthError.dataTypeNotAvailable)
    }

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [stepType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let datePredicate = HKQuery.predicateForSamples(
      withStart: range.firstDay, end: range.end, options: .strictStartDate)
    let samplePredicate = HKSamplePredicate.quantitySample(type: stepType, predicate: datePredicate)

    let descriptor = HKStatisticsQueryDescriptor(
      predicate: samplePredicate,
      options: .cumulativeSum
    )

    do {
      let result = try await descriptor.result(for: healthStore)
      guard let sum = result?.sumQuantity() else {
        return createErrorOutput(error: HealthError.noData)
      }

      let steps = sum.doubleValue(for: HKUnit.count())

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "steps",
        "totalSteps": Int(steps),
        "startDate": dateFormat.dayString(from: range.firstDay),
        "endDate": dateFormat.dayString(from: range.lastDay),
        "dailyAverage": Int(steps / Double(range.dayCount)),
        "message": "Total steps: \(Int(steps)).\(range.partialDayNote)"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

    private func queryHeartRate(range: HealthDateRange) async -> GeneratedContent {
    guard let heartRateType = HKObjectType.quantityType(forIdentifier: .heartRate) else {
      return createErrorOutput(error: HealthError.dataTypeNotAvailable)
    }

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [heartRateType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let datePredicate = HKQuery.predicateForSamples(
      withStart: range.firstDay, end: range.end, options: .strictStartDate)
    let samplePredicate = HKSamplePredicate.quantitySample(
      type: heartRateType, predicate: datePredicate)

    let descriptor = HKStatisticsQueryDescriptor(
      predicate: samplePredicate,
      options: [.discreteAverage, .discreteMin, .discreteMax, .mostRecent]
    )

    do {
      let unit = HKUnit(from: "count/min")
      guard let statistics = try await descriptor.result(for: healthStore),
        let average = statistics.averageQuantity()?.doubleValue(for: unit),
        let min = statistics.minimumQuantity()?.doubleValue(for: unit),
        let max = statistics.maximumQuantity()?.doubleValue(for: unit),
        let latest = statistics.mostRecentQuantity()?.doubleValue(for: unit),
        let latestDate = statistics.mostRecentQuantityDateInterval()?.start
      else {
        return createErrorOutput(error: HealthError.noData)
      }

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "heartRate",
        "latestReading": "\(Int(latest)) bpm at \(dateFormat.string(from: latestDate))",
        "averageBPM": Int(average),
        "minBPM": Int(min),
        "maxBPM": Int(max),
        "startDate": dateFormat.dayString(from: range.firstDay),
        "endDate": dateFormat.dayString(from: range.lastDay),
        "message": "Average heart rate: \(Int(average)) bpm"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

    private func queryWorkouts(range: HealthDateRange) async -> GeneratedContent {
    let workoutType = HKObjectType.workoutType()

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [workoutType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let datePredicate = HKQuery.predicateForSamples(
      withStart: range.firstDay, end: range.end, options: .strictStartDate)
    let samplePredicate = HKSamplePredicate.workout(datePredicate)

    let descriptor = HKSampleQueryDescriptor(
      predicates: [samplePredicate],
      sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)]
    )

    do {
      let workouts = try await descriptor.result(for: healthStore)
      guard !workouts.isEmpty else {
        return createErrorOutput(error: HealthError.noData)
      }

      var entries: [WorkoutSummary.Workout] = []
      for workout in workouts {
        entries.append(
          WorkoutSummary.Workout(
            activity: workoutActivityName(workout.workoutActivityType),
            startDate: workout.startDate,
            duration: workout.duration,
            calories: await fetchActiveEnergyForWorkout(workout),
            meters: workout.totalDistance?.doubleValue(for: .meter()) ?? 0
          ))
      }
      let summary = WorkoutSummary(workouts: entries)

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "workouts",
        "workoutCount": entries.count,
        "totalDurationMinutes": Int(summary.totalDuration / 60),
        "totalCalories": Int(summary.totalCalories),
        "workouts": summary.list(format: dateFormat),
        "message": summary.message
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func fetchActiveEnergyForWorkout(_ workout: HKWorkout) async -> Double {
    guard let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
      return 0
    }
    if let recorded = workout.statistics(for: energyType)?.sumQuantity() {
      return recorded.doubleValue(for: .kilocalorie())
    }

    // Use the new async API for iOS 26/macOS 26
    let datePredicate = HKQuery.predicateForSamples(
      withStart: workout.startDate,
      end: workout.endDate,
      options: .strictStartDate
    )
    let samplePredicate = HKSamplePredicate.quantitySample(
      type: energyType,
      predicate: datePredicate
    )

    let descriptor = HKStatisticsQueryDescriptor(
      predicate: samplePredicate,
      options: .cumulativeSum
    )

    do {
      let statistics = try await descriptor.result(for: healthStore)
      return statistics?.sumQuantity()?.doubleValue(for: HKUnit.kilocalorie()) ?? 0
    } catch {
      return 0
    }
  }

    private func querySleep(range: HealthDateRange) async -> GeneratedContent {
    guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
      return createErrorOutput(error: HealthError.dataTypeNotAvailable)
    }

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [sleepType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let calendar = dateFormat.calendar
    let period = SleepSummary.queryPeriod(
      firstDay: range.firstDay, lastDay: range.lastDay, calendar: calendar)
    let datePredicate = HKQuery.predicateForSamples(withStart: period.start, end: period.end)
    let samplePredicate = HKSamplePredicate.categorySample(
      type: sleepType, predicate: datePredicate)

    let descriptor = HKSampleQueryDescriptor(
      predicates: [samplePredicate],
      sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)]
    )

    do {
      let sleepSamples = try await descriptor.result(for: healthStore)
      guard !sleepSamples.isEmpty else {
        return createErrorOutput(error: HealthError.noData)
      }

      let summary = SleepSummary(
        samples: sleepSamples.map {
          SleepSample(
            value: $0.value, interval: DateInterval(start: $0.startDate, end: $0.endDate))
        },
        firstDay: range.firstDay,
        lastDay: range.lastDay,
        calendar: calendar
      )
      guard !summary.nights.isEmpty else {
        return createErrorOutput(error: HealthError.noTimeAsleep)
      }

      let sleepDescription = summary.nights.prefix(7).map { night in
        "Night ending \(dateFormat.dayString(from: night.day)): "
          + "\(String(format: "%.1f", night.duration / 3600)) hours"
      }.joined(separator: "\n")
      let averageSleepHours = String(format: "%.1f", summary.averageDuration / 3600)

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "sleep",
        "averageSleepHours": averageSleepHours,
        "totalNights": summary.nights.count,
        "sleepData": sleepDescription,
        "message": "Average sleep: \(averageSleepHours) hours per night"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

    private func queryActiveEnergy(range: HealthDateRange) async -> GeneratedContent {
    guard let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
      return createErrorOutput(error: HealthError.dataTypeNotAvailable)
    }

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [energyType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let datePredicate = HKQuery.predicateForSamples(
      withStart: range.firstDay, end: range.end, options: .strictStartDate)
    let samplePredicate = HKSamplePredicate.quantitySample(
      type: energyType, predicate: datePredicate)

    let descriptor = HKStatisticsQueryDescriptor(
      predicate: samplePredicate,
      options: .cumulativeSum
    )

    do {
      let result = try await descriptor.result(for: healthStore)
      guard let sum = result?.sumQuantity() else {
        return createErrorOutput(error: HealthError.noData)
      }

      let calories = sum.doubleValue(for: .kilocalorie())
      let dailyAverage = calories / Double(range.dayCount)

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "activeEnergy",
        "totalCalories": Int(calories),
        "dailyAverage": Int(dailyAverage),
        "startDate": dateFormat.dayString(from: range.firstDay),
        "endDate": dateFormat.dayString(from: range.lastDay),
        "message": "Total active energy: \(Int(calories)) calories.\(range.partialDayNote)"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func queryDistance(range: HealthDateRange) async -> GeneratedContent {
    guard let distanceType = HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning)
    else {
      return createErrorOutput(error: HealthError.dataTypeNotAvailable)
    }

    // Request authorization
    do {
      try await healthStore.requestAuthorization(toShare: [], read: [distanceType])
    } catch {
      return createErrorOutput(error: HealthError.authorizationDenied)
    }

    let datePredicate = HKQuery.predicateForSamples(
      withStart: range.firstDay, end: range.end, options: .strictStartDate)
    let samplePredicate = HKSamplePredicate.quantitySample(
      type: distanceType, predicate: datePredicate)

    let descriptor = HKStatisticsQueryDescriptor(
      predicate: samplePredicate,
      options: .cumulativeSum
    )

    do {
      let result = try await descriptor.result(for: healthStore)
      guard let sum = result?.sumQuantity() else {
        return createErrorOutput(error: HealthError.noData)
      }

      let meters = sum.doubleValue(for: .meter())
      let kilometers = meters / 1000
      let miles = meters / 1609.344
      let dailyAverage = kilometers / Double(range.dayCount)

      return GeneratedContent(properties: [
        "status": "success",
        "dataType": "distance",
        "totalKilometers": String(format: "%.2f", kilometers),
        "totalMiles": String(format: "%.2f", miles),
        "dailyAverageKm": String(format: "%.2f", dailyAverage),
        "startDate": dateFormat.dayString(from: range.firstDay),
        "endDate": dateFormat.dayString(from: range.lastDay),
        "message": "Total distance: \(String(format: "%.2f", kilometers)) km.\(range.partialDayNote)"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func workoutActivityName(_ type: HKWorkoutActivityType) -> String {
    switch type {
    case .running: return "Running"
    case .walking: return "Walking"
    case .cycling: return "Cycling"
    case .swimming: return "Swimming"
    case .yoga: return "Yoga"
    case .functionalStrengthTraining: return "Strength Training"
    case .traditionalStrengthTraining: return "Weight Training"
    case .coreTraining: return "Core Training"
    case .elliptical: return "Elliptical"
    case .rowing: return "Rowing"
    case .stairClimbing: return "Stair Climbing"
    case .hiking: return "Hiking"
    case .dance: return "Dance"
    case .pilates: return "Pilates"
    default: return "Other Workout"
    }
  }

  private func createErrorOutput(error: Error) -> GeneratedContent {
    GeneratedContent(properties: [
      "status": "error",
      "error": error.localizedDescription,
      "message": "Failed to access health data"
    ])
  }
}

enum HealthError: Error, LocalizedError {
  case healthKitNotAvailable
  case authorizationDenied
  case invalidDataType
  case missingDataType
  case dataTypeNotAvailable
  case noData
  case noTimeAsleep
  case invalidDate
  case invalidDateRange
  case futureDateRange

  var errorDescription: String? {
    switch self {
    case .healthKitNotAvailable:
      return "HealthKit is not available on this device."
    case .authorizationDenied:
      return "Access to health data denied. Please grant permission in Settings."
    case .invalidDataType:
      return
        "Invalid data type. Use 'steps', 'heartRate', 'workouts', 'sleep', 'activeEnergy', or 'distance'."
    case .missingDataType:
      return "Data type is required."
    case .dataTypeNotAvailable:
      return "This health data type is not available."
    case .noData:
      return "No health data found for the specified period."
    case .noTimeAsleep:
      return "No time asleep was recorded for nights that end in the specified period."
    case .invalidDate:
      return "Invalid date. Use YYYY-MM-DD."
    case .invalidDateRange:
      return "The start date must not be after the end date."
    case .futureDateRange:
      return "The start date is in the future."
    }
  }
}

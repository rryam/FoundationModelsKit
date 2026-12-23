import Foundation

/// Totals over every workout in a query, and a description of the latest ones.
struct WorkoutSummary: Sendable {
  struct Workout: Sendable {
    let activity: String
    let startDate: Date
    let duration: TimeInterval
    let calories: Double
    let meters: Double
  }

  static let listLimit = 20

  /// Latest first.
  let workouts: [Workout]

  var totalDuration: TimeInterval { workouts.reduce(0) { $0 + $1.duration } }
  var totalCalories: Double { workouts.reduce(0) { $0 + $1.calories } }

  var message: String {
    let found = "Found \(workouts.count) workout(s)"
    return workouts.count > Self.listLimit ? "\(found), listing the latest \(Self.listLimit)" : found
  }

  func list(format: ToolDateFormat) -> String {
    workouts.prefix(Self.listLimit).enumerated().map { index, workout in
      var lines = [
        "\(index + 1). \(workout.activity)",
        "   Date: \(format.string(from: workout.startDate))",
        "   Duration: \(Int(workout.duration / 60)) minutes"
      ]
      if workout.calories > 0 {
        lines.append("   Calories: \(Int(workout.calories))")
      }
      if workout.meters > 0 {
        lines.append("   Distance: \(String(format: "%.2f", workout.meters / 1_000)) km")
      }
      return lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }
}

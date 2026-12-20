import SwiftData

/// The data model as shipped. When a model changes in a way lightweight
/// migration can't handle (a renamed or retyped property, a new property
/// without a default), add `SchemaV2` with copies of the changed models and a
/// `MigrationStage` below, instead of editing these in place — otherwise the
/// app can't open existing data and would lose access to years of history.
enum SchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [Cycle.self, CompletedWorkout.self, UserSettings.self, Exercise.self, WorkoutTemplate.self]
    }
}

enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

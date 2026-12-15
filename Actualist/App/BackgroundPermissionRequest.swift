import Foundation

/// The budget, server and connection a notification prompt was asked for.
/// Its answer applies only while all three still hold. A server change, erase
/// or demo removes every budget's entry and ends the connection
/// (`BackgroundTransactionWorkflow.endConnection()`), so even the same server
/// and budget ID coming back later do not revive it. A budget switch keeps it.
@MainActor
struct BackgroundPermissionRequest {
    let budgetID: String
    let serverURL: String
    let connection: Int

    init(budgetID: String, settings: AppSettings, workflow: BackgroundTransactionWorkflow) {
        self.budgetID = budgetID
        serverURL = settings.localFirstServerURLString
        connection = workflow.connection.current
    }

    func isCurrent(settings: AppSettings, workflow: BackgroundTransactionWorkflow) -> Bool {
        workflow.connection.isCurrent(connection, requiringNotCancelled: false)
            && serverURL == settings.localFirstServerURLString
            && settings.backgroundPreferencesByBudgetID[budgetID] != nil
    }
}

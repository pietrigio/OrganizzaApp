import Intents

/// Minimal SiriKit handler that satisfies legacy app-name synonym registration.
/// Calendar questions continue to run through AskOrganizzaIntent (App Intents).
final class IntentHandler: INExtension, INSearchForNotebookItemsIntentHandling {
    override func handler(for intent: INIntent) -> Any {
        self
    }

    func confirm(
        intent: INSearchForNotebookItemsIntent,
        completion: @escaping (INSearchForNotebookItemsIntentResponse) -> Void
    ) {
        completion(
            INSearchForNotebookItemsIntentResponse(code: .ready, userActivity: nil)
        )
    }

    func handle(
        intent: INSearchForNotebookItemsIntent,
        completion: @escaping (INSearchForNotebookItemsIntentResponse) -> Void
    ) {
        let activity = NSUserActivity(activityType: "it.personal.organizza.searchNotebookItems")
        activity.title = "Continua la ricerca in iLyfe"
        activity.userInfo = ["suggestedAction": "Chiedi a iLyfe"]
        completion(
            INSearchForNotebookItemsIntentResponse(
                code: .failureRequiringAppLaunch,
                userActivity: activity
            )
        )
    }
}

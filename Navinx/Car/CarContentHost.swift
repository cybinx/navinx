/// Where the car's scene finds its content, as `IntentServices.shared` is for intents (C71). Set once in
/// `NavinxApp.init`, before the car can connect; nil, the car shows an empty list.
@MainActor
enum CarContentHost {
    static var live: (any CarContent)?
}

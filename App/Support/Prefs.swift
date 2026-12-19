import Foundation

enum Prefs {
    static let lock = "lockEnabled", accent = "accent", appearance = "appearance", previews = "notificationPreviews"
    static let haptics = "haptics", toolDetails = "showToolSteps", speakReplies = "speakReplies",
        enterSends = "returnSends"
    static let reminders = "boardReminders", briefOn = "briefOn", briefTime = "briefTime", progress = "showProgress"
    static let hideInSwitcher = "hideInSwitcher", ntfyContents = "ntfyContents", agreed = "agreed",
        sendMode = "sendMode", dictation = "hermesDictation", hermesVoice = "hermesVoice", stopGuard = "stopGuard"
    static let voiceSpeed = "voiceSpeed", phoneVoice = "phoneVoice", notSuggested = "suggestionsTurnedDown"
}

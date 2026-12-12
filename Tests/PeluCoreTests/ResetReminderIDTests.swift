import Testing
@testable import PeluCore

@Test func startupOnlyRemovesOldPerMacReminders() {
    for provider in ProviderKind.allCases {
        for weekly in [false, true] {
            let prefix = weekly ? "weeklyreset" : "reset"
            for slot in ResetReminderID.Slot.allCases {
                let id = ResetReminderID.make(provider: provider, slot: slot, weekly: weekly)
                #expect(id == "\(prefix)-\(provider.rawValue)-\(slot.rawValue)")
                #expect(!ResetReminderID.isLegacyPerMac(id))
            }
            #expect(!ResetReminderID.isLegacyPerMac("\(prefix)-\(provider.rawValue)"))
            #expect(ResetReminderID.isLegacyPerMac("\(prefix)-mac-123-456-\(provider.rawValue)"))
        }
    }
    #expect(!ResetReminderID.isLegacyPerMac("lowquota-claude_code"))
}

/// Shared by the iOS scheduler and its migration of per-Mac reminders.
public enum ResetReminderID {
    public enum Slot: String, CaseIterable, Sendable {
        case primary, secondary
    }

    public static func make(provider: ProviderKind, slot: Slot, weekly: Bool) -> String {
        let prefix = weekly ? "weeklyreset" : "reset"
        return "\(prefix)-\(provider.rawValue)-\(slot.rawValue)"
    }

    public static func isLegacyPerMac(_ id: String) -> Bool {
        // Old format: reset-<macId>-<provider>. Mac IDs can contain hyphens.
        // Preserve both display formats (with and without a slot).
        guard let dash = id.firstIndex(of: "-"),
              ["reset", "weeklyreset"].contains(String(id[..<dash])) else { return false }
        let suffix = id[id.index(after: dash)...]
        return ProviderKind.allCases.contains { suffix.hasSuffix("-" + $0.rawValue) }
    }
}

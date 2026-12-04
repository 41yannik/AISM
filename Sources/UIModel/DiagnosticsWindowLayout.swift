import CoreGraphics

/// Geometry specific to the diagnostics window. Everything it shares with
/// Settings — width, card padding, card spacing, corner radius, label column,
/// row height, type scale — it takes directly from `SettingsWindowLayout`
/// instead of a parallel constant that happens to match today: the gear and
/// the diagnostics panel are one product surface, and duplicated numbers are
/// how two surfaces drift apart one "just this once" at a time.
///
/// The window used to be 440 pt wide with a 170 pt label column: a relay path
/// or a backup file name has nowhere near enough room there and truncated in
/// the middle of the string the row exists to show, with no way to select or
/// even see the rest — the version of "unreadable" that would matter most is
/// exactly the moment something is broken and the value IS the diagnosis.
public enum DiagnosticsWindowLayout {
    /// A channel row nested under its provider row. A real layout offset, not
    /// the two literal spaces the label string used to be prefixed with — a
    /// hack that could not line up with anything and was invisible to
    /// VoiceOver, which reads leading whitespace as nothing at all.
    public static let channelIndent: CGFloat = 20
    /// Initial window height. Content beyond it scrolls, like Settings.
    public static let height: CGFloat = 640
}

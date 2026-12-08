#if os(iOS)
import SwiftUI
import ScaleMulePush

@available(iOS 17, *)
public struct NotificationSettingsScreen: View {
    private let appName: String
    public init(push: PushNotifications, appName: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "this app") {
        self.push = push
        self.appName = appName
    }
    @Environment(\.socialScreenStyle) private var style
    @ObservedObject var push: PushNotifications
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var editingSchedule = false

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 40)).foregroundStyle(style.accent)
                Text("Stay in the loop.").font(.largeTitle.bold())
                Text("Choose whether \(appName) can send you alerts, with sounds and app icon badges. You can change your choice anytime.")
                    .foregroundStyle(.white.opacity(0.75))
                if push.permission == .denied {
                    Text("Notifications are off in iOS Settings. You can allow alerts, sounds and badges there.")
                    Button("Open iOS Settings") { openSystemSettings() }
                        .buttonStyle(.borderedProminent).tint(style.accent).foregroundStyle(style.onAccent)
                        .accessibilityIdentifier("pushOpenSystemSettings")
                } else if push.permission == .notDetermined {
                    Button("Enable notifications") { Task { await push.requestAuthorization() } }
                        .buttonStyle(.borderedProminent).tint(style.accent).foregroundStyle(style.onAccent)
                        .accessibilityIdentifier("pushEnable")
                } else {
                    Toggle("Notifications on this device", isOn: Binding(
                        get: { push.isEnabled }, set: { enabled in Task { await push.setEnabled(enabled) } }))
                        .tint(style.accent).accessibilityIdentifier("pushDeviceEnabled")
                    if push.isEnabled {
                        Text(push.isRegistered ? "This device is connected." : "Connecting this device…")
                            .font(.footnote).foregroundStyle(.white.opacity(0.65))
                    }
                    Button("Manage alerts, sounds and badges") { openSystemSettings() }
                        .tint(style.accent)
                }
                if push.isWorking { ProgressView().tint(style.accent) }
                if let error = push.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                        .accessibilityIdentifier("pushRegistrationError")
                    Button("Try again") { Task { await push.refresh() } }.tint(style.link)
                }
                quietHoursCard
                Text("Opening \(appName) clears its app icon badge. Delivery and sound also follow your iOS notification and Focus settings.")
                    .font(.footnote).foregroundStyle(.white.opacity(0.6))
            }
            .padding(24).padding(.bottom, 100)
        }
        .background(Color.black).foregroundStyle(.white)
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .refreshable { await push.refresh() }
        .sheet(isPresented: $editingSchedule) {
            if let schedule = push.quietHours { QuietHoursEditor(push: push, initial: schedule, appName: appName) }
        }
        .task { await push.refresh() }
        .onChange(of: scenePhase) { _, value in
            if value == .active { Task { await push.refresh() } }
        }
    }

    private var quietHoursCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Quiet hours", systemImage: "moon.stars.fill")
                .font(.headline).foregroundStyle(style.accent)
            if let schedule = push.quietHours {
                Toggle("Pause notifications", isOn: Binding(get: { schedule.enabled }, set: { enabled in
                    var updated = schedule; updated.enabled = enabled
                    Task { await push.setQuietHours(updated) }
                }))
                .tint(style.accent).disabled(push.isSavingQuietHours)
                .accessibilityIdentifier("quietHoursEnabled")
                Button { editingSchedule = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(scheduleDate(schedule.startMinutes).formatted(date: .omitted, time: .shortened)) – \(scheduleDate(schedule.endMinutes).formatted(date: .omitted, time: .shortened))")
                                .font(.title3.weight(.semibold)).foregroundStyle(.white)
                            Text(schedule.followsDevice ? "Follows your device timezone" : "Fixed timezone: \(timezoneName(schedule.timeZoneIdentifier ?? ""))")
                                .font(.footnote).foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(style.accent)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("quietHoursSchedule")
                Text("Routine notifications wait until quiet hours end. They’re still available in your Inbox. Important account alerts may arrive sooner.")
                    .font(.footnote).foregroundStyle(.white.opacity(0.65))
            } else if push.isLoadingQuietHours {
                ProgressView("Loading schedule…").tint(style.accent).font(.footnote)
            }
            if let error = push.quietHoursError {
                Text(error).font(.footnote).foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 24))
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
}


private func timezoneName(_ identifier: String) -> String {
    TimeZone(identifier: identifier)?.localizedName(for: .generic, locale: .current) ?? identifier.replacingOccurrences(of: "_", with: " ")
}

private func scheduleDate(_ minutes: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: minutes / 60, minute: minutes % 60)) ?? Date()
}

@available(iOS 17, *)
private struct QuietHoursEditor: View {
    let appName: String
    @Environment(\.socialScreenStyle) private var style
    @ObservedObject var push: PushNotifications
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PushQuietHours
    init(push: PushNotifications, initial: PushQuietHours, appName: String) { self.appName = appName; self.push = push; _draft = State(initialValue: initial) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Starts", selection: timeBinding(start: true), displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("quietHoursStart")
                    DatePicker("Ends", selection: timeBinding(start: false), displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("quietHoursEnd")
                } footer: { Text("Choose when routine notifications should pause.") }
                Section {
                    Toggle("Follow device timezone", isOn: Binding(get: { draft.followsDevice }, set: { follows in
                        draft.timeZoneIdentifier = follows ? nil : push.deviceTimeZoneIdentifier
                    })).accessibilityIdentifier("quietHoursFollowDevice")
                    Text(timezoneName(draft.timeZoneIdentifier ?? push.deviceTimeZoneIdentifier))
                        .font(.subheadline).foregroundStyle(.secondary)
                } footer: {
                    Text(draft.followsDevice ? "Your schedule updates when you travel and reopen \(appName)." : "This schedule stays in the timezone shown above, even when you travel.")
                }
                if !draft.isValid { Text("Choose different start and end times.").foregroundStyle(.red) }
                if let error = push.quietHoursError { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .tint(style.accent).navigationTitle("Quiet hours").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(push.isSavingQuietHours) }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { if await push.setQuietHours(draft) { dismiss() } }
                    } label: {
                        if push.isSavingQuietHours { ProgressView() } else { Text("Save").bold() }
                    }.disabled(!draft.isValid || push.isSavingQuietHours).accessibilityIdentifier("quietHoursSave")
                }
            }
            .interactiveDismissDisabled(push.isSavingQuietHours)
        }.preferredColorScheme(.dark).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    private func timeBinding(start: Bool) -> Binding<Date> {
        Binding(get: { scheduleDate(start ? draft.startMinutes : draft.endMinutes) }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            let value = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            if start { draft.startMinutes = value } else { draft.endMinutes = value }
        })
    }
}
#endif

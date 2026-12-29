import AppKit
import Carbon
import SwiftUI

/// Interactive Snipaste-style shortcut recorder row with `按下快捷键` placeholder,
/// inline `⊗` clear button, and live `✅` registration green checkmark.
public struct HotkeyRecorderRow: View {
    public let label: String
    @Binding public var binding: HotkeyBinding
    public let isRegistered: Bool
    public var onChanged: () -> Void

    @ObservedObject private var prefs = AppPreferences.shared
    @State private var isRecording: Bool = false
    @State private var localMonitor: Any?

    public init(
        label: String,
        binding: Binding<HotkeyBinding>,
        isRegistered: Bool,
        onChanged: @escaping () -> Void
    ) {
        self.label = label
        self._binding = binding
        self.isRegistered = isRegistered
        self.onChanged = onChanged
    }

    public var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .frame(width: 175, alignment: .trailing)
                .font(.system(size: 13))

            ZStack(alignment: .trailing) {
                Button {
                    toggleRecording()
                } label: {
                    HStack {
                        Spacer()
                        if isRecording {
                            Text(tr("请按下快捷键 (Esc 取消)...", "Press shortcut (Esc to cancel)..."))
                                .foregroundColor(.accentColor)
                                .font(.system(size: 12.5, weight: .medium))
                        } else if binding.isEnabled {
                            Text(binding.displayString)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.primary)
                        } else {
                            Text(tr("按下快捷键", "Press shortcut"))
                                .font(.system(size: 12.5))
                                .foregroundColor(.secondary.opacity(0.7))
                        }
                        Spacer()
                    }
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(NSColor.textBackgroundColor).opacity(0.75))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isRecording ? 1.5 : 1)
                            )
                    )
                }
                .buttonStyle(.plain)

                if binding.isEnabled && !isRecording {
                    Button {
                        binding = .unbound
                        onChanged()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                            .font(.system(size: 13))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 7)
                    .help(tr("清除快捷键", "Clear shortcut"))
                }
            }
            .frame(maxWidth: .infinity)

            Group {
                if binding.isEnabled {
                    Image(systemName: isRegistered ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(isRegistered ? .green : .orange)
                        .font(.system(size: 15))
                        .help(
                            isRegistered
                                ? tr("快捷键已生效", "Shortcut registered")
                                : tr("快捷键可能与其他应用冲突", "Shortcut may conflict with another app")
                        )
                } else {
                    Color.clear.frame(width: 15, height: 15)
                }
            }
            .frame(width: 22)
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let code = Int(event.keyCode)
            if code == kVK_Escape {
                stopRecording()
                return nil
            }
            if code == kVK_Delete || code == kVK_ForwardDelete {
                binding = .unbound
                stopRecording()
                onChanged()
                return nil
            }
            // Ignore standalone modifier key presses
            let modifierOnlyCodes: Set<Int> = [
                kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift,
                kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function
            ]
            if modifierOnlyCodes.contains(code) {
                return nil
            }

            let mods = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
            binding = HotkeyBinding(keyCode: UInt32(code), carbonModifiers: mods, isEnabled: true)
            stopRecording()
            onChanged()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }
}

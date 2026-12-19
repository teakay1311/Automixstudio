import SwiftUI

public enum StudioControlKind: String, Sendable {
    case select
    case slider
    case toggle
    case read
    case input
}

public struct StudioControlRow: View {
    @Environment(\.studioLanguage) private var lang
    public let label: String
    public let value: String
    public let kind: StudioControlKind
    public let isDisabled: Bool
    public let sliderProgress: CGFloat
    public let options: [String]
    public var onToggle: ((Bool) -> Void)?
    public var onChangeProgress: ((CGFloat) -> Void)?
    public var onChangeText: ((String) -> Void)?
    public var onSelectOption: ((String) -> Void)?
    public var onTap: (() -> Void)?

    @State private var internalProgress: CGFloat
    @State private var internalText: String

    public init(
        label: String,
        value: String,
        kind: StudioControlKind = .select,
        isDisabled: Bool = false,
        sliderProgress: CGFloat = 0.44,
        options: [String] = [],
        onToggle: ((Bool) -> Void)? = nil,
        onChangeProgress: ((CGFloat) -> Void)? = nil,
        onChangeText: ((String) -> Void)? = nil,
        onSelectOption: ((String) -> Void)? = nil,
        onTap: (() -> Void)? = nil
    ) {
        self.label = label
        self.value = value
        self.kind = kind
        self.isDisabled = isDisabled
        self.sliderProgress = sliderProgress
        self.options = options
        self.onToggle = onToggle
        self.onChangeProgress = onChangeProgress
        self.onChangeText = onChangeText
        self.onSelectOption = onSelectOption
        self.onTap = onTap
        self._internalProgress = State(initialValue: sliderProgress)
        self._internalText = State(initialValue: value)
    }

    public var body: some View {
        let fg = isDisabled ? StudioColors.faint : StudioColors.ink

        Group {
            switch kind {
        case .read:
            HStack {
                if !label.isEmpty {
                    Text(StudioStrings.t(label, language: lang))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(fg)
                    Spacer()
                }
                Text(value)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
            .frame(minHeight: 32)

        case .toggle:
            HStack {
                if !label.isEmpty {
                    Text(StudioStrings.t(label, language: lang))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(fg)
                    Spacer()
                }
                StudioToggle(
                    isOn: Binding(
                        get: { value == "Bật" && !isDisabled },
                        set: { onToggle?($0) }
                    ),
                    isDisabled: isDisabled
                )
            }
            .frame(minHeight: 32)

        case .slider:
            let displayedProgress = StudioRenderEnvironment.isSnapshotMode ? sliderProgress : internalProgress
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    if !label.isEmpty {
                        Text(StudioStrings.t(label, language: lang))
                            .studioFont(13, weight: .medium)
                            .foregroundStyle(fg)
                        Spacer()
                    }
                    Text(value)
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(fg)
                }
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    let clamped = min(max(displayedProgress, 0), 1)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(StudioColors.line)
                            .frame(height: 4)
                        Capsule()
                            .fill(isDisabled ? Color(hex: 0xB0B0B0) : StudioColors.ink)
                            .frame(width: w * clamped, height: 4)
                        Circle()
                            .fill(StudioColors.bg)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .stroke(isDisabled ? StudioColors.line : StudioColors.ink, lineWidth: 1.5)
                            )
                            .offset(x: max(0, w * clamped - 6))
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                guard !isDisabled else { return }
                                let p = min(max(drag.location.x / w, 0), 1)
                                internalProgress = p
                                onChangeProgress?(p)
                            }
                            .onEnded { _ in
                                if !isDisabled { onTap?() }
                            }
                    )
                }
                .frame(height: 14)
            }
            .frame(minHeight: 42)

        case .input:
            HStack {
                if !label.isEmpty {
                    Text(StudioStrings.t(label, language: lang))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(fg)
                    Spacer()
                }
                Group {
                    if StudioRenderEnvironment.isSnapshotMode {
                        Text(value)
                            .studioFont(12)
                            .foregroundStyle(fg)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("", text: Binding(
                            get: { internalText },
                            set: { newVal in
                                internalText = newVal
                                onChangeText?(newVal)
                            }
                        ))
                        .textFieldStyle(.plain)
                        .studioFont(12)
                        .foregroundStyle(fg)
                        .disabled(isDisabled)
                    }
                }
                .padding(.horizontal, 12)
                .frame(width: label.isEmpty ? nil : 154, height: 32)
                .frame(maxWidth: label.isEmpty ? .infinity : 154)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isDisabled ? StudioColors.soft : StudioColors.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(StudioColors.line, lineWidth: 1)
                )
            }
            .frame(minHeight: 32)

        case .select:
            HStack {
                if !label.isEmpty {
                    Text(StudioStrings.t(label, language: lang))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(fg)
                    Spacer()
                }
                if !StudioRenderEnvironment.isSnapshotMode && !options.isEmpty && !isDisabled {
                    Menu {
                        ForEach(options, id: \.self) { opt in
                            Button(StudioStrings.t(opt, language: lang)) {
                                onSelectOption?(opt)
                            }
                        }
                    } label: {
                        selectLabel(fg: fg)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: label.isEmpty ? nil : 154, height: 32)
                    .frame(maxWidth: label.isEmpty ? .infinity : 154)
                } else {
                    Button {
                        if !isDisabled { onTap?() }
                    } label: {
                        selectLabel(fg: fg)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                }
            }
            .frame(minHeight: 32)
            }
        }
        .onChange(of: sliderProgress) { _, newVal in
            internalProgress = newVal
        }
        .onChange(of: value) { _, newVal in
            internalText = newVal
        }
    }

    private func selectLabel(fg: Color) -> some View {
        HStack {
            Text(StudioStrings.t(value, language: lang))
                .studioFont(12)
                .foregroundStyle(fg)
                .lineLimit(1)
            Spacer()
            StudioIcon(.down, size: 15, color: fg)
        }
        .padding(.horizontal, 12)
        .frame(width: label.isEmpty ? nil : 154, height: 32)
        .frame(maxWidth: label.isEmpty ? .infinity : 154)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isDisabled ? StudioColors.soft : StudioColors.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(StudioColors.line, lineWidth: 1)
        )
    }
}

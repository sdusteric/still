import AppKit
import SnapCore
import SwiftUI

/// The history window's content (design 20.3, mockup 9): the 52 pt toolbar (title, subtitle, kind
/// filter, search), day sections of tiles, the empty and no-results states, and the 48 pt footer
/// with counts, size and the Pin, Copy and Show in Quick Access buttons. Selection, search and
/// filter change at once (M26); a trashed tile fades and shrinks while the rest spring (M28).
public struct HistoryView: View {
    @Bindable var model: HistoryWindowModel
    let thumbnails: any HistoryThumbnailProviding
    /// Shots draw the traffic lights the real window's title bar provides.
    let drawsTrafficLights: Bool
    /// False in shots: tiles get no AppKit event layer.
    let interactive: Bool

    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        model: HistoryWindowModel,
        thumbnails: any HistoryThumbnailProviding,
        drawsTrafficLights: Bool = false,
        interactive: Bool = true
    ) {
        self.model = model
        self.thumbnails = thumbnails
        self.drawsTrafficLights = drawsTrafficLights
        self.interactive = interactive
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            hairline
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            hairline
            footer
        }
        .background(Theme.Colors.desk.color)
        .overlay(alignment: .bottom) {
            ToastView(state: model.toast)
                .padding(.bottom, 58)
        }
        .onChange(of: model.searchFocusRequest) { searchFocused = true }
    }

    private var hairline: some View {
        Rectangle().fill(Theme.Colors.deskSeparator.color).frame(height: 1)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: Theme.History.toolbarSpacing) {
            if drawsTrafficLights {
                HStack(spacing: 8) {
                    ForEach([UInt32(0xFF5F57), 0xFEBC2E, 0x28C840], id: \.self) { hex in
                        Circle().fill(Color(nsColor: ThemeRGBA(hex: hex).nsColor)).frame(width: 12, height: 12)
                    }
                }
            } else {
                Color.clear.frame(width: 52, height: 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("History")
                    .font(Theme.History.titleStyle.font)
                    .foregroundStyle(Theme.Colors.deskText.color)
                Text(HistoryCopy.subtitle(model.retention))
                    .font(Theme.History.subtitleStyle.font)
                    .foregroundStyle(Theme.Colors.deskText2.color)
            }
            .padding(.leading, Theme.History.titleLeadingInset)
            Spacer(minLength: 0)
            HistoryFilterControl(selection: $model.filter)
            searchField
        }
        .padding(.horizontal, 18)
        // The hairline under it is part of the 52 pt.
        .frame(height: Theme.History.toolbarHeight - 1)
        .background(Theme.Colors.deskBar.color)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.Colors.deskText2.color)
            TextField("App, date or text", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(Theme.Typography.body.font)
                .focused($searchFocused)
                .onExitCommand { model.clearSearch() }
            if !model.searchText.isEmpty {
                Button { model.clearSearch() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.deskText2.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(width: Theme.History.searchFieldSize.width, height: Theme.History.searchFieldSize.height)
        .background(
            RoundedRectangle(cornerRadius: Theme.History.searchFieldRadius, style: .continuous)
                .fill(Theme.Colors.deskFill.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.History.searchFieldRadius, style: .continuous)
                .strokeBorder(searchFocused ? Theme.Colors.accent.color : .clear, lineWidth: 1.5)
        )
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch model.content {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .grid:
            grid
        case .empty:
            emptyState
        case .noResults(let text):
            let filterNote = model.filter == .all ? nil : AttributedString("Filtering by \(model.filter.title.lowercased()).")
            message(
                symbol: "magnifyingglass", title: "No captures match \u{201C}\(text)\u{201D}", text: filterNote,
                button: ("Clear Search", { model.clearSearch() }),
                secondaryButton: model.filter == .all ? nil : ("Show All", { model.filter = .all })
            )
        case .emptyFilter(let filter):
            message(
                symbol: filter == .videos ? "record.circle" : "photo",
                title: HistoryCopy.filterEmpty(videos: filter == .videos, model.retention),
                text: nil, button: nil
            )
        case .failed:
            message(
                symbol: "exclamationmark.triangle",
                title: "Could not read your captures",
                text: AttributedString("Check the captures folder or try reading it again."),
                button: ("Try Again", { model.reload() }),
                secondaryButton: ("Open Folder", { model.actions.openFolder() })
            )
        }
    }

    private var grid: some View {
        let context = model.context
        let columns = max(model.columns, 1)
        return ScrollViewReader { proxy in ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.sections) { section in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(section.title)
                            .font(Theme.History.sectionHeadingStyle.font)
                            .foregroundStyle(Theme.Colors.deskText.color)
                        Text("\(section.items.count)")
                            .font(Theme.History.sectionCountStyle.font)
                            .foregroundStyle(Theme.Colors.deskText2.color)
                            .padding(.horizontal, Theme.History.sectionCountPadding)
                            .background(Capsule().fill(Theme.Colors.deskFill.color))
                    }
                    .padding(.top, Theme.History.sectionTopSpacing)
                    .padding(.bottom, Theme.History.sectionBottomSpacing)
                    // One layout per section, so a tile keeps its identity when a trash moves it to
                    // another row and can spring there (M28).
                    HistoryTileGrid(columns: columns) {
                        ForEach(section.items) { item in
                            tile(item, context: context)
                                .id(item.id)
                                .transition(HistoryMotion.tileRemoval(reduceMotion: reduceMotion))
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.History.sidePadding)
            .padding(.top, Theme.History.bodyTopPadding)
            .padding(.bottom, Theme.History.sectionTopSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        // A Shelf search result: jump to the tile, no animation.
        .onChange(of: model.scrollTarget, initial: true) { _, target in
            if let target { proxy.scrollTo(target, anchor: .center) }
        }
        }
        .onGeometryChange(for: Int.self) { proxy in
            HistoryWindowModel.columns(forWidth: proxy.size.width)
        } action: { columns in
            if model.columns != columns { model.columns = columns }
        }
    }

    private func tile(_ item: CaptureItem, context: HistoryDateContext) -> some View {
        let id = item.id
        let handler = interactive ? HistoryTileHandler(
            select: { [model] mode in model.select(id, mode: mode) },
            open: { [model] in model.open(id) },
            dragURLs: { [model] in model.dragURLs(for: id) },
            menu: { [model] in model.contextMenu(for: id) },
            perform: { [model] command in model.perform(command) }
        ) : nil
        return HistoryTile(
            item: item, time: context.timeText(for: item.createdAt), isSelected: model.isSelected(id),
            thumbnails: thumbnails, generation: model.loadGeneration, handler: handler
        )
    }

    // MARK: Empty states

    private var emptyState: some View {
        message(symbol: "clock.arrow.circlepath", title: HistoryCopy.emptyTitle(model.retention), text: emptyText, button: nil)
    }

    /// The shortcut is a key cap, the real current one, or the menu item when it is unset.
    private var emptyText: AttributedString {
        var text = AttributedString(HistoryCopy.emptyBody(model.retention))
        if let shortcut = model.captureAreaShortcut {
            text += AttributedString("Press ")
            var key = AttributedString("\u{2009}\(shortcut)\u{2009}")
            key.font = .system(size: 12, weight: .semibold)
            key.foregroundColor = Theme.Colors.deskText.color
            key.backgroundColor = Theme.Colors.deskFill.color
            text += key
            text += AttributedString(" to take one.")
        } else {
            text += AttributedString("Use Capture Area in the menu bar to take one.")
        }
        return text
    }

    private func message(
        symbol: String, title: String, text: AttributedString?,
        button: (String, () -> Void)?, secondaryButton: (String, () -> Void)? = nil
    ) -> some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(Theme.Colors.deskText2.color)
                .frame(width: Theme.History.emptyIconSize, height: Theme.History.emptyIconSize)
                .background(
                    RoundedRectangle(cornerRadius: Theme.History.emptyIconRadius, style: .continuous)
                        .fill(Theme.Colors.deskFill.color)
                )
                .padding(.bottom, Theme.History.emptyIconGap)
            Text(title)
                .font(Theme.History.emptyTitleStyle.font)
                .foregroundStyle(Theme.Colors.deskText.color)
            if let text {
                Text(text)
                    .font(Theme.Typography.body.font)
                    .foregroundStyle(Theme.Colors.deskText2.color)
                    .multilineTextAlignment(.center)
                    .lineSpacing(Theme.Typography.body.lineSpacing)
                    .frame(maxWidth: Theme.History.emptyTextMaxWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.History.emptyTextGap)
            }
            if button != nil || secondaryButton != nil {
                HStack(spacing: Theme.Spacing.xs) {
                    if let button {
                        Button(button.0, action: button.1)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                    if let secondaryButton {
                        Button(secondaryButton.0, action: secondaryButton.1)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                }
                .padding(.top, Theme.Spacing.s)
            }
        }
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.History.footerSpacing) {
            HStack(spacing: 7) {
                ForEach(Array(model.footerParts.enumerated()), id: \.offset) { index, part in
                    if index > 0 {
                        Circle()
                            .fill(Theme.Colors.historyFooterDot.color)
                            .frame(width: Theme.History.footerDotSize, height: Theme.History.footerDotSize)
                    }
                    Text(part)
                }
            }
            .font(Theme.History.footerStyle.font)
            .foregroundStyle(Theme.Colors.deskText2.color)
            .lineLimit(1)
            Spacer(minLength: 0)
            if model.items.isEmpty {
                Button { model.actions.openFolder() } label: {
                    Label("Open Folder", systemImage: "folder")
                        .font(Theme.Typography.button.font)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Colors.deskText2.color)
                .help("Open the history folder in Finder")
            } else {
                Button { model.actions.openFolder() } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Colors.deskText2.color)
                .help("Open History Folder")
                .accessibilityLabel("Open History Folder")
                .padding(.trailing, Theme.Spacing.xxs)
                if model.canStitch {
                    Button { model.perform(.stitch) } label: {
                        Label("Stitch", systemImage: "rectangle.stack")
                    }
                    .help("Stitch Selected Screenshots")
                }
                Button { model.perform(.pin) } label: {
                    Label("Pin", systemImage: "pin")
                }
                .disabled(!model.canPin)
                .help("Pin to Screen (P)")
                Button { model.perform(.copy) } label: {
                    Label("Copy", systemImage: "square.on.square")
                }
                .disabled(!model.canCopy)
                .help("Copy (\u{2318}C)")
                Button("Show in Quick Access") { model.perform(.showInQuickAccess) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.Colors.brand.color)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canShowInQuickAccess)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .padding(.leading, Theme.History.footerLeadingPadding)
        .padding(.trailing, Theme.History.footerTrailingPadding)
        .frame(height: Theme.History.footerHeight - 1)
        .background(Theme.Colors.deskBar.color)
    }
}

/// The kind filter, drawn as the mockup's segmented control (9): a `fill` track with radius 9 and
/// 2 pt padding, 22 pt segments with radius 7, the selected one raised.
struct HistoryFilterControl: View {
    @Binding var selection: HistoryQuery.KindFilter
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 1) {
            ForEach(HistoryQuery.KindFilter.allCases, id: \.self) { filter in
                let selected = filter == selection
                Button { selection = filter } label: {
                    Text(filter.title)
                        .font(.system(size: Theme.Typography.caption.size, weight: selected ? .medium : .regular))
                        .foregroundStyle(Theme.Colors.deskText.color)
                        .padding(.horizontal, 10)
                        .frame(height: Theme.Controls.segmentedHeight)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: Theme.HUD.segmentRadius, style: .continuous)
                                    .fill(Theme.Colors.deskGroup.color)
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.12), radius: 1, y: 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.HUD.segmentRadius, style: .continuous)
                                            .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.1), lineWidth: 0.5)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.HUD.segmentTrackRadius, style: .continuous)
                .fill(Theme.Colors.deskFill.color)
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }
}

/// Tiles in rows of `columns`, 16 pt apart, rows 14 pt apart, from the top-left. Lazy, so a long
/// history builds only the tiles near the visible rows; one grid per section keeps every tile a
/// direct child, so a trash still springs the rest into place (M28).
struct HistoryTileGrid<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Self.gridItems(columns), alignment: .leading, spacing: Theme.History.rowGap) {
            content
        }
    }

    static func gridItems(_ count: Int) -> [GridItem] {
        Array(
            repeating: GridItem(.fixed(Theme.History.tileSize.width), spacing: Theme.History.columnGap, alignment: .topLeading),
            count: max(count, 1)
        )
    }
}

/// History motion (design 20.12 M26 and M28).
public enum HistoryMotion {
    /// M28: a trashed tile fades and shrinks to 0.96 over 120 ms on the exit curve; under Reduce
    /// Motion it only fades in 100 ms.
    public static func tileRemoval(reduceMotion: Bool) -> AnyTransition {
        let insertion = AnyTransition.identity
        guard !reduceMotion else {
            return .asymmetric(insertion: insertion, removal: .opacity.animation(.easeOut(duration: Theme.Motion.reducedMotionFade)))
        }
        return .asymmetric(
            insertion: insertion,
            removal: .opacity.combined(with: .scale(scale: Theme.Motion.historyTileExitScale))
                .animation(Theme.Motion.exit(Theme.Motion.historyTileExit))
        )
    }

    /// The tiles that stay move to their new places on the spring, or jump under Reduce Motion.
    public static func reflow(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : Theme.Motion.spring
    }
}

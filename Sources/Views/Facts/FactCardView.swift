import SwiftUI

// Карточка фактов — не табличка настроек: без плиток-значков у каждой строки
// и линий между ними. Шапка — значок цвета карточки, название и подпись;
// поле — подпись над значением, воздух вместо разделителей. Вид выбирает
// агент или владелец (`FactCard.Style`), «Авто» подбирает его по полям:
// - «Акцент» — главный код или Wi-Fi крупно, короткие поля строкой под ним;
// - «Компакт» — короткие поля сеткой в две колонки;
// - «Заметка» — абзац с полосой цвета карточки;
// - «Минимал» — подписи над значениями.
// Адрес, ссылка, телефон и почта — не текст, а кнопка: касание открывает
// Карты, браузер, звонок или письмо. Остальное копируется касанием, как поля
// документа в чате. Долгое нажатие — «Скопировать», «Открыть», «Поделиться».
// Карточка живёт и на странице «Карточки», и в ответах чата, поэтому своей
// навигации у неё нет
struct FactCardView: View {
    let card: FactCard
    /// Поля, о которых спросили: «домофон Камилы» подсвечивает домофон
    var highlighted: Set<UUID> = []
    /// Касание шапки открывает карточку. nil — шапка не нажимается, вместо
    /// стрелки в ней «Скопировать всё»
    var onOpen: (() -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme

    /// Поле, у которого значок на миг стал галочкой
    @State private var copiedID: UUID?
    /// Счётчик копирований — повод для тактильного отклика
    @State private var copyTick = 0

    private var accent: Color { Theme.color(card.color) }
    private var isDark: Bool { scheme == .dark }
    private var items: [FactItem] { card.visibleItems }

    private static let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !items.isEmpty { content }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Тень — только у подложки: у всей карточки она легла бы ореолом
        // на каждую букву
        .background { surface.shadow(color: .black.opacity(isDark ? 0 : 0.05), radius: 14, y: 6) }
        .overlay { rim }
        .sensoryFeedback(.impact(weight: .light), trigger: copyTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("factCard-\(card.title)")
    }

    // MARK: - Поверхность

    /// Подложка карточки и свечение её цвета из верхнего угла: днём едва
    /// заметное, вечером — как подсветка папки
    private var surface: some View {
        ZStack {
            Self.cardShape.fill(Theme.card)
            Self.cardShape.fill(
                RadialGradient(
                    colors: [accent.opacity(isDark ? 0.15 : 0.07), accent.opacity(0)],
                    center: .topLeading, startRadius: 0, endRadius: 320
                )
            )
        }
    }

    /// Тонкая рамка: у верхнего края — цветом карточки, ниже — волосяная
    private var rim: some View {
        Self.cardShape.strokeBorder(
            LinearGradient(
                colors: [accent.opacity(isDark ? 0.36 : 0.24), Theme.hairline, Theme.hairline],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            lineWidth: 0.75
        )
    }

    // MARK: - Шапка

    @ViewBuilder
    private var header: some View {
        if let onOpen {
            Button(action: onOpen) {
                headerContent {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открыть карточку")
        } else {
            headerContent {
                if items.count > 1 { copyAllButton }
            }
        }
    }

    /// Значок стоит на строке названия, а не посередине шапки: при названии
    /// в две строки и подписи он иначе повисал бы в воздухе
    private func headerContent<Trailing: View>(@ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: FactSymbols.symbol(for: card))
                .font(.body.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(card.title)
                    .font(.headline)
                    .tracking(-0.2)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle = card.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
            trailing()
        }
        .contentShape(Rectangle())
    }

    private var copyAllButton: some View {
        let copied = copiedID == Self.allID
        return Button {
            Task { await copy(card.plainText, mark: Self.allID) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Скопировано" : "Всё")
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(copied ? accent : Theme.ink.opacity(0.8))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(copied ? accent.opacity(0.14) : Theme.well, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
            // Касание шире, чем капсула: 44 pt по высоте, а шапка не растёт
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .padding(.vertical, -7)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Скопировать все поля")
        .accessibilityIdentifier("factCopyAll")
    }

    /// Отметка «скопировано всё» в `copiedID`
    private static let allID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    // MARK: - Раскладки

    @ViewBuilder
    private var content: some View {
        switch card.resolvedStyle {
        case .hero: heroLayout
        case .compact: compactLayout
        case .note: noteLayout
        case .minimal, .auto: lines(items)
        }
    }

    /// «Акцент»: главное значение крупно, короткие поля — строкой ячеек,
    /// адрес и ссылки — строками
    @ViewBuilder
    private var heroLayout: some View {
        if let hero = card.heroItem {
            let rest = items.filter { $0.id != hero.id }
            let chips = rest.filter(Self.fitsChip)
            let others = rest.filter { !Self.fitsChip($0) }
            VStack(alignment: .leading, spacing: 10) {
                heroBlock(hero)
                if !chips.isEmpty { chipRows(chips) }
                if !others.isEmpty { lines(others) }
            }
        }
    }

    /// «Компакт»: короткие поля сеткой в две колонки, длинные — строками
    private var compactLayout: some View {
        let tiles = items.filter(\.isCompactValue)
        let others = items.filter { !$0.isCompactValue }
        return VStack(alignment: .leading, spacing: 12) {
            if !tiles.isEmpty { tileGrid(tiles) }
            if !others.isEmpty { lines(others) }
        }
    }

    /// «Заметка»: текст абзацами у полосы цвета карточки. Адрес, ссылка,
    /// телефон и почта остаются строками с действием — их не читают, а нажимают
    private var noteLayout: some View {
        let prose = items.filter { FactLinks.primaryAction(for: $0) == .copy }
        let others = items.filter { FactLinks.primaryAction(for: $0) != .copy }
        return VStack(alignment: .leading, spacing: 12) {
            if !prose.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Capsule()
                        .fill(accent.opacity(isDark ? 0.75 : 0.6))
                        .frame(width: 3)
                        .padding(.vertical, 4)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(prose) { proseBlock($0) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !others.isEmpty { lines(others) }
        }
    }

    // MARK: - Строка: подпись над значением

    /// Строки без линий: воздух между ними делает ту же работу. Подсветка
    /// выходит за край текста, а сам текст стоит ровно под шапкой
    private func lines(_ list: [FactItem]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(list) { line($0) }
        }
        .padding(.horizontal, -10)
    }

    private func line(_ item: FactItem) -> some View {
        let action = FactLinks.primaryAction(for: item)
        let lit = highlighted.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                fieldLabel(item, tint: lit ? accent : nil)
                Text(displayValue(item))
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
                    .multilineTextAlignment(.leading)
                    .lineLimit(item.kind == .note ? 8 : 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actionGlyph(item, action: action)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background { if lit { shape.fill(litFill) } }
        .interactive(shape: shape, item: item, action: action, card: self)
    }

    /// Подпись поля: лёгкий значок и название, без подложки. Безликого
    /// значка («≡» у текста, «#» у числа) нет совсем — он был бы шумом
    private func fieldLabel(_ item: FactItem, tint: Color? = nil, lines: Int = 1) -> some View {
        HStack(spacing: 5) {
            if let glyph = FactSymbols.labelGlyph(for: item) {
                Image(systemName: glyph)
                    .font(.caption2.weight(.semibold))
                    .opacity(tint == nil ? 0.8 : 1)
                    .accessibilityHidden(true)
            }
            Text(item.displayLabel)
                .lineLimit(lines)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint ?? Color.secondary)
    }

    /// Справа — что сделает касание: стрелка, карта, трубка — цветом
    /// карточки, копирование — бледным значком. Без кругов и подложек
    private func actionGlyph(_ item: FactItem, action: FactItemAction) -> some View {
        let copied = copiedID == item.id
        return Image(systemName: copied ? "checkmark" : FactSymbols.actionGlyph(for: action))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(copied || action != .copy ? accent : Theme.ink.opacity(isDark ? 0.34 : 0.28))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }

    // MARK: - «Акцент»

    private func heroBlock(_ item: FactItem) -> some View {
        let action = FactLinks.primaryAction(for: item)
        let lit = highlighted.contains(item.id)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                fieldLabel(item, tint: accent)
                Spacer(minLength: 8)
                actionGlyph(item, action: action)
            }
            Text(displayValue(item))
                .font(Self.heroFont(for: item))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(lit ? (isDark ? 0.26 : 0.17) : (isDark ? 0.12 : 0.075)), in: shape)
        .overlay(shape.strokeBorder(accent.opacity(lit ? 0.6 : (isDark ? 0.26 : 0.2)), lineWidth: lit ? 1 : 0.75))
        .interactive(shape: shape, item: item, action: action, card: self)
    }

    /// Чем длиннее значение, тем мельче: домофон — крупно, длинный пароль
    /// Wi-Fi — так, чтобы влез в одну-две строки. Коды и пароли —
    /// моноширинным средней жирности: «1» и «l», «0» и «O» не спутать, а
    /// полужирный SF Mono крупно выглядит тяжёлым
    private static func heroFont(for item: FactItem) -> Font {
        let count = item.trimmedValue.count
        let style: Font.TextStyle = count <= 12 ? .title : (count <= 20 ? .title2 : .title3)
        let isCode = item.kind == .code || item.kind == .wifi || item.kind == .number
        return .system(style, design: isCode ? .monospaced : .default, weight: isCode ? .medium : .semibold)
    }

    /// Ячейка под главным значением: «Подъезд 2», «Этаж 3», «Кв. 47» —
    /// значение и подпись короткие, иначе поле идёт строкой
    private static func fitsChip(_ item: FactItem) -> Bool {
        item.isCompactValue && item.trimmedValue.count <= 10 && item.displayLabel.count <= 14
    }

    /// По три ячейки в ряд, четыре — два ряда по две: колонки равной ширины
    private func chipRows(_ chips: [FactItem]) -> some View {
        let columns = chips.count == 4 ? 2 : min(3, chips.count)
        let rows = stride(from: 0, to: chips.count, by: columns).map { Array(chips[$0..<min($0 + columns, chips.count)]) }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: 6) {
                    ForEach(row) { chip($0) }
                    ForEach(0..<(columns - row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
            }
        }
        .padding(.horizontal, -10)
    }

    private func chip(_ item: FactItem) -> some View {
        let action = FactLinks.primaryAction(for: item)
        let lit = highlighted.contains(item.id)
        let copied = copiedID == item.id
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                fieldLabel(item, tint: lit || copied ? accent : nil)
                if copied {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .transition(.opacity.combined(with: .scale))
                }
            }
            Text(item.trimmedValue)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if lit { shape.fill(litFill) } }
        .interactive(shape: shape, item: item, action: action, card: self)
    }

    // MARK: - «Компакт»

    /// Две колонки; ячейки ряда одной высоты, нечётная последняя — в левой
    private func tileGrid(_ tiles: [FactItem]) -> some View {
        let rows = stride(from: 0, to: tiles.count, by: 2).map { Array(tiles[$0..<min($0 + 2, tiles.count)]) }
        return VStack(spacing: 8) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row) { tile($0) }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tile(_ item: FactItem) -> some View {
        let action = FactLinks.primaryAction(for: item)
        let lit = highlighted.contains(item.id)
        let copied = copiedID == item.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 5) {
            // В плитке подпись может занять две строки: «Обувь Николая (зимняя)»
            fieldLabel(item, tint: lit ? accent : nil, lines: 2)
            Text(item.trimmedValue)
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(lit ? litFill : Theme.ink.opacity(isDark ? 0.05 : 0.035), in: shape)
        .overlay(shape.strokeBorder(lit ? accent.opacity(0.5) : Theme.hairline.opacity(0.7), lineWidth: 0.75))
        .overlay(alignment: .topTrailing) {
            if copied {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(10)
                    .transition(.opacity.combined(with: .scale))
            }
        }
        .interactive(shape: shape, item: item, action: action, card: self)
    }

    // MARK: - «Заметка»

    private func proseBlock(_ item: FactItem) -> some View {
        let lit = highlighted.contains(item.id)
        let copied = copiedID == item.id
        // «Заметка» над заметкой ничего не добавляет — подпись только своя
        let ownLabel = !(item.kind == .note && (item.label.trimmingCharacters(in: .whitespaces).isEmpty || item.label == item.kind.title))
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            if ownLabel { fieldLabel(item, tint: lit ? accent : nil) }
            Text(item.trimmedValue)
                .font(.body)
                .foregroundStyle(Theme.ink.opacity(0.92))
                .lineSpacing(3)
                .multilineTextAlignment(.leading)
                .lineLimit(12)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if lit { shape.fill(litFill) } }
        .overlay(alignment: .topTrailing) {
            if copied {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(8)
                    .transition(.opacity.combined(with: .scale))
            }
        }
        // Касание и меню — на всю подсветку, а текст стоит ровно у полосы
        .interactive(shape: shape, item: item, action: .copy, card: self)
        .padding(.horizontal, -8)
    }

    /// Подложка подсвеченного поля — цветом карточки
    private var litFill: Color { accent.opacity(isDark ? 0.18 : 0.10) }

    private func displayValue(_ item: FactItem) -> String {
        item.kind == .link ? FactLinks.displayLink(item.value) : item.trimmedValue
    }

    // MARK: - Действия

    @ViewBuilder
    fileprivate func menu(for item: FactItem, action: FactItemAction) -> some View {
        Button {
            Task { await copy(item.value, mark: item.id) }
        } label: {
            Label("Скопировать", systemImage: "doc.on.doc")
        }
        if action != .copy {
            Button {
                perform(action, on: item)
            } label: {
                Label(action.title, systemImage: FactSymbols.actionGlyph(for: action))
            }
        }
        ShareLink(item: item.value) {
            Label("Поделиться", systemImage: "square.and.arrow.up")
        }
    }

    fileprivate func perform(_ action: FactItemAction, on item: FactItem) {
        if action != .copy, let url = FactLinks.url(for: item) {
            openURL(url)
        } else {
            Task { await copy(item.value, mark: item.id) }
        }
    }

    private func copy(_ value: String, mark: UUID) async {
        FactClipboard.copy(value)
        copyTick &+= 1
        withAnimation(.snappy(duration: 0.2)) { copiedID = mark }
        try? await Task.sleep(for: .seconds(1.5))
        if copiedID == mark {
            withAnimation(.snappy(duration: 0.2)) { copiedID = nil }
        }
    }
}

private extension View {
    /// Общее для любого поля: касание — главное действие, долгое нажатие —
    /// меню, для VoiceOver — одна кнопка «Подпись: значение»
    func interactive(shape: some Shape, item: FactItem, action: FactItemAction, card: FactCardView) -> some View {
        contentShape(shape)
            .contentShape(.contextMenuPreview, shape)
            .onTapGesture { card.perform(action, on: item) }
            .contextMenu { card.menu(for: item, action: action) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(item.displayLabel): \(item.value)")
            .accessibilityHint(action.hint)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { card.perform(action, on: item) }
            .accessibilityIdentifier("factItem-\(item.displayLabel)")
    }
}

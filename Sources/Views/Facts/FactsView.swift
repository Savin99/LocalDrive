import SwiftUI

// Третья страница главного экрана — библиотека карточек фактов. Карточки
// стоят одной колонкой целиком: домофон и адрес видны и нажимаются сразу,
// без перехода внутрь. Шапка карточки открывает её экран с правкой и
// удалением, «+» — редактор новой. Фон — точечный со свечением, как у чата
// и главного экрана
struct FactsView: View {
    @Environment(FactStore.self) private var store

    @State private var query = ""
    @State private var isCreating = false
    /// Открытые карточки. По глубине главный экран прячет переключатель страниц
    @State private var path: [UUID] = []

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppBackdrop()

                if store.cards.isEmpty {
                    emptyState
                } else if isSearching {
                    results
                } else {
                    list(store.cards.map { FactSearch.Match(card: $0, itemIDs: [], score: 0) })
                }
            }
            .accessibilityIdentifier("factsPage")
            .navigationTitle("Карточки")
            .navigationBarTitleDisplayMode(.inline)
            // Посередине шапки стоит общий переключатель страниц, как у «Файлов»
            .toolbar(removing: .title)
            .searchable(text: $query, prompt: "Найти: дом Камилы, домофон")
            // Страница за краем экрана прячется от VoiceOver изнутри, см. MainView
            .hiddenWhenOffscreenPage()
            .navigationDestination(for: UUID.self) { id in
                FactDetailView(cardID: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isCreating = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("Новая карточка")
                    .accessibilityIdentifier("factAdd")
                }
            }
            .sheet(isPresented: $isCreating) {
                FactEditorView(card: nil) { card in
                    withAnimation(.snappy) { store.add(card) }
                }
            }
        }
        .preference(key: FactsNavigationDepthKey.self, value: path.count)
    }

    @ViewBuilder
    private var results: some View {
        let found = store.matches(query)
        if found.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "Ничего не нашлось",
                subtitle: "Попробуйте имя или название поля: «Камила», «домофон»"
            )
            .transition(.opacity)
        } else {
            list(found)
        }
    }

    private func list(_ matches: [FactSearch.Match]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(isSearching
                     ? "Найдено: " + pluralize(matches.count, "карточка", "карточки", "карточек")
                     : pluralize(matches.count, "карточка", "карточки", "карточек"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 6)

                ForEach(matches, id: \.card.id) { match in
                    FactCardView(card: match.card, highlighted: match.itemIDs) {
                        path.append(match.card.id)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.immediately)
        .animation(.snappy(duration: 0.28), value: matches.map(\.card))
        .animation(.snappy(duration: 0.28), value: matches.map(\.itemIDs))
    }

    // MARK: - Пустая страница

    /// Три карточки-наброска веером — какие бывают карточки, без выдуманных
    /// данных — и что сказать чату
    private var emptyState: some View {
        VStack(spacing: 22) {
            sketches
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Карточек пока нет")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text("Попросите чат: «запомни: у Камилы домофон 45, этаж 3, адрес Тверская 5» — или нажмите +")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 36)

            Button {
                isCreating = true
            } label: {
                Label("Создать карточку", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .frame(height: 44)
                    .primaryCapsule()
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }

    private var sketches: some View {
        ZStack {
            sketch(symbol: "wifi", color: "blue", widths: [58, 40])
                .rotationEffect(.degrees(-9))
                .offset(x: -70, y: 14)
            sketch(symbol: "car.fill", color: "orange", widths: [52, 34])
                .rotationEffect(.degrees(8))
                .offset(x: 70, y: 12)
            sketch(symbol: "house.fill", color: "teal", widths: [72, 48])
                .offset(y: -4)
        }
        .frame(height: 132)
    }

    private func sketch(symbol: String, color: String, widths: [CGFloat]) -> some View {
        let tint = Theme.color(color)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 9) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Capsule().fill(Theme.ink.opacity(0.16)).frame(width: widths[0], height: 7)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(height: 22)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.55)).frame(width: widths[1], height: 6).padding(.leading, 8)
                }
        }
        .padding(13)
        .frame(width: 124, height: 100, alignment: .topLeading)
        .background(Theme.card, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
    }
}

/// Глубина навигации «Карточек»: открыта ли карточка. Главный экран по ней
/// выключает листание, как по `FilesNavigationDepthKey`
struct FactsNavigationDepthKey: PreferenceKey {
    static let defaultValue = 0

    static func reduce(value: inout Int, nextValue: () -> Int) {
        value = max(value, nextValue())
    }
}
